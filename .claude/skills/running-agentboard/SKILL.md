---
name: running-agentboard
description: Use when asked to run, launch, drive or screenshot AgentBoard, or to check a change in the real app (such as a live workflow run on a scratch project) rather than only in unit tests.
---

# Running AgentBoard

## Overview

Drive a second AgentBoard, the test instance, on a scratch board and a scratch git project. You address it by
its PID through Accessibility with `build/dev/axtool`. The person's own AgentBoard, its board and its consoles
stay untouched: never drive, quit or kill an AgentBoard PID you didn't start (`pgrep -lx AgentBoard` lists them all).

Run every command from the repo root. Each Bash call starts a fresh shell, so begin later calls with
`pid=$(cat build/dev/test.pid)` and set `P` again.

For unit tests alone, `xcodebuild test … -only-testing:AgentBoardTests` is enough; this skill is for the real app.

## 1. Build

```sh
xcodegen generate --quiet
xcodebuild -project AgentBoard.xcodeproj -scheme AgentBoard -configuration Debug -derivedDataPath build \
  -destination "platform=macOS,arch=$(uname -m)" -skipPackagePluginValidation -skipMacroValidation -quiet build
scripts/dev/build.sh
```

An up-to-date build takes seconds, and a clean one takes minutes, so give this call a 10-minute timeout. Don't
use `scripts/run.sh` here: it opens the app on the person's own board.

## 2. Make a scratch project

Make a tiny git repo outside this repo, in your scratchpad:

```sh
P=<your scratchpad>/footer-demo
rm -rf "$P" && mkdir -p "$P" && cd "$P"
printf '<footer>© 2026 Acme. All rigths reserved.</footer>\n' > index.html
git init -q -b main && git add -A && git -c user.name=Test -c user.email=test@example.com commit -qm Initial
```

Items with no size get one from a quick look before their first step, and that sets how many steps run. A text
or copy change like this one is sized small: the run takes about a minute and 25 cents. On purpose, anything that
touches sign-in, permissions, payments or prices, stored data or a public API is sized medium or larger. Then
more steps run, and a run costs about 90 cents. Pick the fixture to match the size you want to see.

## 3. Launch it and bring it forward

```sh
pid=$(scripts/dev/test-instance.sh "$P") && echo $pid > build/dev/test.pid && sleep 4
build/dev/axtool $pid front
```

`test-instance.sh` resets `build/dev/board.json` to an empty board on `$P`. Its worktrees, log and spending sit
in `build/dev`.

`front` prints `ok` only once the test instance is frontmost. Its window then shows on the person's screen, so
tell them, or say so in your report. `not in front` (exit 1) means macOS kept another app in front, and the window
can't be driven. Ask the person to click the test AgentBoard's window, then run `front` again.

## 4. Drive it

```sh
build/dev/axtool $pid set Command "/feature Fix the footer typo: it says rigths" && build/dev/axtool $pid confirm Command
sleep 2 && build/dev/axtool $pid press "Set Up"; scripts/dev/run-status.sh "$P"
```

- The first command in a project without `.agentboard` opens the alert "Set up workflows in <name>?". The run
  starts once Set Up is pressed. If someone at the screen pressed it first, you get `no button Set Up`. That's
  fine when `run-status.sh` then shows the run.
- The command bar takes `/feature`, `/bug`, `/chore`, `/spike`, `/hotfix`, `/release` or `/idea`, each followed by
  a description. `/factory status|approve|reject|back|cancel [note]` answers a run.
- `axtool $pid press <title>` presses a button, such as Board, Items, Workflows or Agents.
- `axtool $pid dump | grep -v AXMenu` lists the window's controls and text.
- `scripts/dev/shot.sh $pid <name>` takes a screenshot and prints its path. Open it with Read. Terminals draw only
  while the window is on screen.

## 5. Watch the run

```sh
scripts/dev/run-status.sh "$P" --wait
```

It returns once the run finishes or waits for a person, or after 15 minutes. It prints the item and the size
it got, the status and spend, each step's status and the run's log, for example "Sized small by a quick look …"
or "Skipped: this step is for medium and large items".

- Without `--wait` it prints the same at once: use that to keep an eye on spend.
- `waiting`: a step needs a person. Read the `waiting at` line, then answer with `/factory …` in the command bar.
- Live detail: `tail -5 "$HOME/Library/Application Support/AgentBoard/run/events-$pid.log"`.
- The app's log is `build/dev/agentboard.log`.

## 6. Check the result, then clean up

```sh
/usr/bin/git -C "$P" log --oneline --graph -4   # the run's merge on main
git -C "$P" worktree list                      # only main: the run's worktree is gone after the merge
kill $pid; sleep 3; ps -p $pid >/dev/null && echo "still running" || echo "closed"
```

Use `/usr/bin/git` for the log: a shell hook such as rtk can rewrite plain `git log` so it leaves out merge
commits. The run's branch stays, and `.agentboard/` stays uncommitted in the project; both are expected. `kill` quits the
test instance properly, stopping its consoles, even with an alert open. `axtool $pid quit` asks
"Quit AgentBoard?" while consoles run.

## When it goes wrong

| Symptom | Cause | Fix |
|---|---|---|
| `no field Command`, or `dump` shows only `AXMenuBar` | The window isn't on screen (another app or Space is in front) | `axtool $pid front` until it prints `ok` |
| `not in front` | macOS kept another app in front | Ask the person to click the test window |
| `could not create image from window` | The terminal has no Screen Recording permission | Use `dump` and `run-status.sh` instead, or ask the person to allow it |
| `dump` prints nothing at all | The terminal has no Accessibility permission | Ask the person to allow it in Privacy & Security > Accessibility |
| `Build the app first` | No build at `build/Build/Products/Debug` | Do step 1 |
| A console stops at "trust this folder" | Claude asks once per new folder, and the default is No | `cd <folder> && expect <repo>/scripts/dev/trust.exp` |
| Sized medium when you wanted small | The fixture touches prices, sign-in, data or a public API | Use a text-only change |
