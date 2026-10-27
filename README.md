# AgentBoard

A native macOS board for running a team of coding agents side by side: live Claude Code consoles on one
zoomable canvas, grouped into teams with roles, with live status from Claude's own hooks, a command bar you
can talk to, a mission map, and an orchestrator that splits a request across the team.

## Run it

Requires macOS 14+, Xcode 26, [xcodegen](https://github.com/yonaskolb/XcodeGen) and Claude Code (`claude` on your shell's PATH).

```sh
scripts/run.sh
```

That generates `AgentBoard.xcodeproj` from `project.yml`, builds into `build/`, and opens the app.
To work in Xcode, run `xcodegen generate` and open the project. Xcode asks once to trust SwiftTerm's build plugin.

## Using it

**Consoles**

| Action | How |
|---|---|
| New console in the project folder | **New console** or ⌘T |
| Four at once | **Spawn 4** or ⇧⌘T |
| Ready-made teams with roles | **Presets**: Feature squad (Frontend, Backend, Testers, Reviewers), Builder and reviewer, Three builders |
| Change the project folder | Folder chip or ⌘O (affects new consoles) |
| Focus a console | Click it. Until a tile is focused, clicks and scrolls over it go to the board |
| Select several | Shift-click title bars |
| Move / resize | Drag the title bar / the bottom-right corner |
| Rename, edit role, restart, new session, move to team | Double-click or right-click the title bar |
| Close many at once | **Clear**: the selection, exited consoles, idle and done consoles, a whole team, or the whole board (⇧⌘⌫); also **Ungroup All Teams**. Anything that stops a running agent asks first |

**Teams**

| Action | How |
|---|---|
| Make a team from the selection | **Group** or ⌘G (name and optional role) |
| Move a whole team | Drag its header |
| Edit, add a console, restart, ungroup, close | Double-click or right-click the team header |

**Directing agents**

| Action | How |
|---|---|
| Message a team or console | Type `@Frontend fix the header` (or `@Ada …`, `@all …`) in the command bar, ⌘K to focus it. Tab completes names |
| Let the orchestrator split the work | Type a request without any `@`. It plans one task per agent; review the plan, then **Send** |
| Speak instead of typing | Hold Space in the empty command bar (or click the mic), release, then press Return |
| Interrupt every working console / continue them | **Pause all** (⌥⌘P) / **Resume all** (⌥⌘R) |
| See everything at once | **Map** (⇧⌘M): orchestrator → teams → consoles, with filters and search; double-click a console to jump to it |

**Board**: pan by scrolling or dragging the background; zoom with a pinch, ⌘-scroll, ⌘= / ⌘- / ⌘0, or ⌘9 to fit;
**Tidy** (⌥⌘L) lays teams out in blocks.

**Settings** (gear chip), for consoles started afterwards: which CLI new consoles run (Claude Code, Codex, Gemini CLI,
or a shell), Claude's permission mode, and whether each new console gets its own git worktree.

## How it works

- Each tile is a real terminal ([SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)) whose shell runs the agent in the
  tile's folder. A Claude console runs `claude --session-id <id>` (or `--resume <id>` once it has a transcript), so it keeps
  its conversation across restarts. When the agent exits, a normal shell is left in its place.
- **Status** comes from Claude Code hooks. Claude consoles start with `--settings` pointing at
  `~/Library/Application Support/AgentBoard/hooks/settings.json`, whose hooks run `report.sh`; it appends one line per event
  (session start, prompt, tool use, notification, stop, session end) to a log the app watches.
  Codex, Gemini CLI and shell consoles only show running or exited.
- **Roles**: every Claude console gets `--append-system-prompt` with its name, its team, the team's role and its own role.
  The system prompt is read at launch, so changes apply after a restart (the app offers one).
- **Messages** are typed into the console's prompt, in small pieces (a terminal's input queue holds about 1 KB), then Return.
  Consoles that aren't at Claude's prompt (starting, waiting for permission, exited) are skipped and named in a toast.
- **The orchestrator** runs `claude -p` in the project folder with editing tools disallowed, gets back JSON assignments,
  and shows them for review. Nothing is sent until you press Send.
- **Worktrees** go in `~/.agentboard/worktrees/<repo>/` on branches named `agentboard/<console>-<id>`. They're left in place
  when a console closes, so no work is lost; remove them with `git worktree remove`.
- **Notifications**: when the app is in the background, a console that needs you or finishes posts a notification;
  the dock badge counts consoles that need you.
- The PATH comes from your interactive login shell (`zsh -l -i`), so `claude` is found even when the app is opened from Finder.
- Closing a tile hangs up its terminal, which stops the agent too.
- The board (tiles, teams, folder, zoom, settings) is saved to `~/Library/Application Support/AgentBoard/board.json`.
  Set `AGENTBOARD_BOARD_FILE` to use a different file.

Every console is a full agent process (Claude Code uses about 190 MB of memory when idle), and every agent counts
against your plan's usage limits.

## Known limits

- A Claude console reads as **Starting** until Claude's first hook arrives, which happens after you trust the folder.
  If hooks are disabled in your Claude settings, statuses won't update and the command bar won't send to those consoles.
- Interrupting a console yourself (Esc or ⌃C in it) is noticed; other ways of stopping Claude mid-turn show up as
  **Done** once Claude reports it has been idle for a minute.
- Dictation uses macOS speech recognition in your system language, on the Mac when it supports that.
