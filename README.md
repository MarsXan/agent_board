# AgentBoard

A native macOS board for running a team of coding agents side by side: live Claude Code consoles on one
zoomable canvas, grouped into teams with roles, with live status from Claude's own hooks, a command bar you
can talk to, a mission map, and an orchestrator that splits a request across the team.

**Workflows** take that further: describe an idea and AgentBoard designs the team, the workflows and the first
backlog, then runs every idea, feature and bug through editable workflows (spec, build, parallel reviews, an
approver, your gates and the merge) with each step as a live console on the board.

![Items](docs/images/items.png)

## Run it

Requires macOS 14+, Xcode 26, [xcodegen](https://github.com/yonaskolb/XcodeGen) and Claude Code (`claude` on your shell's PATH).

```sh
scripts/run.sh
```

That generates `AgentBoard.xcodeproj` from `project.yml`, builds into `build/`, and opens the app. When your keychain
has an Apple Development (or Developer ID) certificate, the app is signed with it, so macOS knows every build as the
same app and remembers what you allowed it (reading your Desktop folder, notifications). Without one, the build is
signed ad hoc and macOS asks again after each rebuild, holding up the launch until you answer.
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
| Message a team or console | Type `@Frontend fix the header` (or `@Ada …`, `@all …`) in the command bar, ⌘K to focus it. Typing `@` lists `@all`, every team and every console with what each one is; keep typing to narrow it, ↑↓ to choose, Tab or Return to pick, Esc to close |
| Let the orchestrator split the work | Type a request without any `@`. It plans one task per agent; review the plan, then **Send** |
| Speak instead of typing | Hold Space in the empty command bar (or click the mic), release, then press Return |
| Interrupt every working console / continue them | **Pause all** (⌥⌘P) / **Resume all** (⌥⌘R) |
| See everything at once | **Map** (⇧⌘M): orchestrator → teams → consoles, with filters and search; double-click a console to jump to it |

**Board**: pan by scrolling or dragging the background; zoom with a pinch, ⌘-scroll, ⌘= / ⌘- / ⌘0, or ⌘9 to fit;
**Tidy** (⌥⌘L) lays teams out in blocks.

**Settings** (gear chip), for consoles started afterwards: which CLI new consoles run (Claude Code, Codex, Gemini CLI,
or a shell), Claude's permission mode, whether each new console gets its own git worktree, and the **Claude account**.
The same menu sets the **spending limits** and shows what was spent today.

### Claude accounts

If you use several Claude Code accounts through `CLAUDE_CONFIG_DIR` (say `alias claudeP="CLAUDE_CONFIG_DIR=~/.claude-accountP
claude"`), pick the one AgentBoard uses in the gear menu. It lists `~/.claude`, every folder a shell alias points
`CLAUDE_CONFIG_DIR` at (named after the alias), and other `~/.claude-*` folders with an account in them.

- New consoles, and AgentBoard's own `claude -p` calls (the designer, the orchestrator), use the chosen account.
- A console keeps the account it started in, since its conversation lives there; **Restart with New Session** moves it
  to the chosen one.
- The choice is saved with the board. A board from before this setting keeps the account AgentBoard was started in.
- Each account has its own login, usage limits and trusted folders, so Claude asks again whether to trust a folder in
  another account. AgentBoard answers that for the open project's folders (see Known limits).

### Spending limits

AgentBoard counts what its Claude sessions cost, using Claude Code's own estimate. Each console's status line reports
its session's `cost.total_cost_usd`, and the designer and orchestrator report what their `claude -p` calls cost.
On a Claude subscription this is what the usage would cost, not what you pay.

- **Per run** (default $25): when a run's agent steps reach it, the run pauses. Steps that are working get interrupted,
  and no new step starts. The item shows **Paused for spending**, and the Items badge, the dock badge and a
  notification tell you. **Allow $25 More** (or `/factory approve`) lets the interrupted steps carry on where they were.
- **Per day** (default $100): when everything AgentBoard spent today reaches it, every run pauses the same way, and the
  designer and orchestrator won't start. Consoles you started yourself keep working; you get one warning.
  **Raise Today's Limit** adds another day's limit, for today only.
- Either limit can be off. They're saved with today's spending in `spending.json` beside the board file.

Your own Claude status line still shows: AgentBoard's status line records the cost, then runs yours.

### Plan usage limits

On a Claude subscription, the status line also reports how much of the 5-hour and 7-day usage limits is used, and the
gear menu shows it. Past **Hold runs at plan usage** (90% by default; 80%, 95% or never), runs start no new agent
step: steps already working finish, and the run carries on by itself once the limit resets. **Continue Anyway**, on
the item, starts them now. A step that hits the limit mid-turn ("You've hit your limit · resets 5:30pm") holds its run
until that time and then picks up where it was. Other API errors that end a turn are handled too: an overloaded or
failing API is retried for about an hour (1, 2, 5, 10, 20 and 30 minutes apart), since there's nothing you could do
sooner, and an expired login, a billing problem or a refused request stops the run with Claude's message.

## Workflows

### Quick start

1. Open the project folder (folder chip or ⌘O).
2. Type `/idea <what you want to build>` in the command bar, or press **Items › From an idea…**. The designer proposes
   the components, the team and the workflows; review them and press **Save and Start**.
   On a project that already has code, start with `/feature <description>` or `/bug <description>` instead.
   The first time, AgentBoard offers to set up `.agentboard/` with the built-in agents and workflows.
3. Each step runs as a console in the run's team box. When a run needs you, its card moves to **Needs you** and you get
   a notification. Answer in the item's detail, or with `/factory approve`.

### Modes

| Mode | What it's for |
|---|---|
| **Board** (⌘1) | The consoles. Each run gets a team box with a console per step |
| **Items** (⌘2) | Ideas, features, bugs and the rest on a board by status, with each run's steps, timeline, findings and gates |
| **Workflows** (⌘3) | Edit workflows as a graph (the main flow runs down one column, gates and stops beside it) or as YAML, check them, and dry-run them by picking each step's verdict |
| **Agents** (⌘4) | The team: each agent's model, effort, permission mode, tools, packs, verdicts and prompt; Project settings |

![Workflow editor](docs/images/workflow.png)

### The designer

You describe the idea, tick the parts it needs (backend, admin dashboard, web app, game server, iOS, Android, Flutter,
React Native, Kotlin Multiplatform, devops), and say how big it is. The size, guessed from what you write until you pick
one, decides how much process the idea gets:

- **Small** (one screen or tool: a calculator, a timer, a script): no design at all. **Build It** runs the Quick build
  workflow: one builder makes the whole thing with its tests, then the checks and one code review side by side, and a
  merge. The first
  checks find the components the builder made (an XcodeGen project is generated before its tests run). A simple
  calculator used to go through a PRD, an architecture with 11 decision records, two reviews, a 13-item backlog and 51
  agent steps (12.8 million tokens); now it's one builder session and one review.
- **Medium** (an app with a few features): a design with Sonnet, asking for a one-page spec instead of a PRD and
  decision records, three to six backlog items, and a light pipeline for each (builder, checks, one code review; specs
  and further reviewers only for medium and large items, an approver only for large ones).
- **Large** (a product with several parts): the full design below.

For medium and large ideas you also pick a quality bar and a model budget. One `claude -p` call with read-only tools
(Sonnet for a medium idea, Opus at high effort for a large one), held to a JSON schema, proposes:

- the components, with real check commands for their stack;
- the team, with a model and effort per agent by how costly a mistake is in that role. Opus goes to the spec,
  architecture, security and the approver, Sonnet to builders and routine reviews, and Haiku to triage and docs;
- the idea, feature, bug, chore, release and hotfix workflows. Only parts the project has get reviewers, so there are
  no UI reviewers without a UI;
- a first backlog, ordered so foundations come first. Items keep that order, and when the design names no
  dependencies at all they're built one at a time, since nothing says which can safely go side by side.

A step that names an agent nobody defined gets the built-in one, and an invalid workflow is replaced by the built-in.
The review screen lists every repair. A four-part design takes about 7 minutes and costs about $2 (the review shows
both). While it works, the sheet shows what Claude reads and which part of the design it's writing. Every reply is kept
in `.agentboard/runs/designs/`, and **Reopen Last Design** opens the newest one without asking Claude again.

Add **Existing repositories** when the product already has code in other folders, such as a separate backend. The
designer reads them, and their components join the project with paths relative to it.

![Designer](docs/images/designer.png)

### Commands

Type `/` in the command bar to list them with what each does, and `/factory ` to list its actions. Return on a
whole command that needs nothing more, like `/factory status`, runs it.

| Command | Does |
|---|---|
| `/feature`, `/bug`, `/chore`, `/release`, `/hotfix`, `/spike <text>` | Adds the item and starts its workflow |
| `/idea [text]` | Opens the designer, with the text when there is one |
| `/factory status` | What every run is doing |
| `/factory approve`, `reject`, `back [name][: note]` | Answers a run that waits for you; `back` sends it back with the note |
| `/factory cancel [name]` | Stops a run and interrupts its consoles |

### Files

Everything lives in the project, so it can be reviewed and committed like code:

```
.agentboard/
  project.yml          components and their checks, defaults, merge policy, packs, human-review paths
  agents/<name>.md     one agent: model, effort, tools, permission, packs, verdicts; the body is its prompt
  workflows/<id>.yml   steps and the edges between them
  items/<id>.md        ideas, features, bugs…
  runs/                run state, task files and kept designs (git-ignored)
  .gitignore           keeps runs/ out of git; your project's own .gitignore isn't touched
```

A workflow's edges say which verdict goes where. The first condition that matches wins, and every edge with that
condition fires, so one verdict can start parallel steps:

```yaml
id: feature
for: [feature]
start: spec
nodes:
  spec: { kind: agent, role: spec-writer }
  build: { kind: agent, role: builder, session: resume }
  security: { kind: agent, role: security-reviewer }
  code: { kind: agent, role: code-reviewer }
  reviews: { kind: join, title: Wait for all reviews }
  approver: { kind: agent, role: approver }
  needs-human: { kind: human, ask: "Approve to merge, send it back, or reject it." }
  merge: { kind: git, action: merge }
  done: { kind: end }
edges:
  - spec -> build
  - build -> security, code
  - security, code -> reviews
  - { from: reviews, to: needs-human, when: any(escalate) }
  - { from: reviews, to: build, when: any(changes), max: 2, exhausted: needs-human }
  - { from: reviews, to: approver, when: all(pass) }
  - { from: approver, to: merge, when: approve }
  - { from: approver, to: needs-human, when: escalate }
  - { from: needs-human, to: merge, when: approved }
  - merge -> done
```

Step kinds: `agent` (a console running one agent), `join` (waits for every parallel step), `human` (waits for you), `check`
(runs commands), `git` (merge, pull request, commit or tag), `workflow` (runs another workflow, or the backlog a planner
made) and `end`.

### How a run works

- A run gets a branch `ab/<kind>/<slug>-<time>` and a worktree in `~/.agentboard/worktrees/<repo>/<run>`, made from
  `main`.
- An agent step starts a console running
  `claude --agents '<the agent>' --agent <name> --model … --effort … --permission-mode … --plugin-dir …`.
  It writes the step's task to a file, with the item, earlier steps, feedback to address and the verdict to end with.
  The console gets one line: "Read your task in … and do it". Delivery is confirmed through Claude's hooks and retried.
  The verdict JSON comes from the Stop hook, and a step that forgets it gets one reminder. The task tells an agent that
  may escalate to decide details and open choices itself, saying what it chose, and to escalate only when it can't go
  on (an item it builds on isn't there yet, missing access, requirements that change what the product is).
- Items have a size: small, medium or large. A step can run for some sizes only (`sizes: [medium, large]`) and passes
  at once for the others, so a small feature runs just the builder, the checks and the code review, a medium one adds
  the spec and the security, UX and UI reviews, and a large one adds the approver. A small bug goes straight to the
  fixer, who writes the failing test first, then one code review; triage and the reproducer are for medium and large
  bugs. Small items also run at medium effort at most, unless a step sets its own. You can pick the size for a new
  item, and the planner and the designer size backlog items. An item without a size, like one from `/feature` or
  `/chore`, gets one from a **quick look** before its first step: Haiku reads the item and the project (read only, about
  a cent and well under a minute) and says small, medium or large, and which components it touches when the project
  has several. When it's unsure it picks the larger, sign-in, permissions, payments, stored data and public APIs are
  never small, and small work that names two components counts as medium. The look is for a run's first step only;
  if it fails, the first step decides, as before. Small items
  also run on Sonnet at most where their agent would use Opus (or Fable), unless a step names its own model.
- Every agent step's task starts with a **code map** of the branch it works on: each component's folders with how many
  files they hold, its key files (entry points, manifests, schemas), the docs (PRD, architecture, ADRs, specs,
  `CLAUDE.md`) and where work happened lately, with every folder and its files in `codemap.md` in the run's folder.
  It's made from git's file list for each step, so it's free and current, and agents explore less.
- **Reviewers look at the running app.** AgentBoard puts three commands on its consoles' PATH: `ab-screenshot-web`
  (a page in headless Chrome, or Playwright), `ab-screenshot-ios` (builds the app, runs it on an iPhone simulator of
  the newest iOS with a clean status bar, and captures it; `-dark`, `-url <deep link>`, and `-done` to shut down the
  simulator only if it started it) and `ab-screenshot-android` (a running emulator). An agent whose instructions
  mention screenshots, like the UI and UX reviewers, gets a "Seeing the app" section in its task with the right
  commands for the components and a folder in the run; it reads the pictures and points to them in its findings,
  and the item shows them.
- A step that works on one component passes at once, without a console, when the item lists the components it touches
  and that one isn't among them. That keeps per-component builders and scoped reviewers fast. An item that names no
  components gets them from its first agent step, which is asked which components the change touches.
- Loops are bounded (`max`, then `exhausted`), and a verdict with no edge stops the run and asks you.
- **Autopilot** (the switch above the items, or `autopilot: true` in `project.yml`): a gate a run reaches after every
  step before it passed approves itself, and you get a notification instead of a question. An escalation, a loop out
  of rounds, failing checks or files that need your approval still ask you. Switching it on approves the gates runs
  are already waiting at that it would have approved.
- A console that exits mid-step, is gone after a relaunch, or doesn't take its task is started again once, resuming
  its conversation, before anyone is asked. Stopping a console stops its Claude for sure: Claude ignores a hangup, and
  a frozen one even a terminate, so whatever is left after 3 seconds is killed (and on quit, after 1.5 seconds; a
  plain `kill` of AgentBoard quits it the same way).
- A step that still stops (it times out, ends without a verdict after the reminder, or its console exits again) waits
  for you, and a wait step it feeds waits too: parallel reviews never go on without one of them. **Continue** counts
  it as passed, and the timeline says you carried on past it; **Retry Step** runs it again. When several things need
  you at once, you're asked one at a time.
- `merge` follows the project's policy. With `auto`, a repository with a GitHub remote gets a pull request through `gh`,
  and any other repository gets a local merge. A run with a pull request waits until it has merged on GitHub (it looks
  every minute, and you get a notification when it opens), then fast-forwards your `main` from origin and goes on, so
  the next step or backlog item builds on it. A pull request closed without merging, or one gh can't read for five
  minutes, stops the run: **Retry Step** opens a new one (or looks again), **Continue** goes on without it. A step
  that waits again (a retry, another pull request) never lands what already landed. The merge is made in a temporary
  worktree and `main` then moves to it,
  as a fast-forward where it's checked out: uncommitted changes in your checkout (AgentBoard's own included) don't
  stop it, and only uncommitted work in files the merge changes makes it ask you, with those files named.
  Changes that touch a human-review path (payments, auth, migrations, infrastructure…) wait for you first. A merge
  with nothing to merge in any repository asks you too, since most likely no step did its work; **Continue** carries
  on past it.
- Before it lands, the merge brings the latest `main` into the run's branch, so parallel runs never overwrite each
  other. When that changed the code (or nothing has checked these commits yet), it runs the checks of the components
  the item touches on exactly what will land. Merges into the same repository go one at a time. A conflict
  (verdict `conflict`) goes to the **merge resolver** agent, which keeps both sides' work and commits the merge;
  checks failing on the merged result (`fail`) go back to the builder. A workflow without those steps stops and asks
  you, with the merge left in progress in the run's worktree to resolve by hand before **Retry Step**.
- The feature workflow runs the checks alongside its four reviewers; failing checks go back to the builder with the
  review findings.
- When a run is done, its consoles close (their conversations stay in Claude's history), and then its worktrees are
  removed; its branch stays. A cancelled or stopped run keeps its consoles to look into.
- Backlog items can depend on each other (`depends-on` in an item's file; the planner and the designer fill it in).
  The idea workflow builds three items at a time, each starting once the items it depends on are merged. When nothing
  can start any more (an item it depends on failed), the backlog step ends and names what's blocked.
- Built-in workflows and agents you haven't edited are updated when you open a project, and a toast lists them.
- A new run worktree starts with your checkout's dependency folders (`node_modules`, also in workspace packages,
  `Pods`, `.dart_tool`, `.build`, `.gradle`, `vendor/bundle`) as APFS clones: no time or disk space until a file
  changes, and your checkout is never touched. Install checks (named install, setup, deps…, or running `npm ci`,
  `pod install`, `flutter pub get` and the like) are skipped while the lockfiles they install from haven't changed
  since they last succeeded in that worktree; the check output says so.
- Runs survive a relaunch: the consoles resume their sessions and the steps carry on, with their timeouts set again.
- Opening another project folder pauses this project's runs where they are; a check or merge that finishes meanwhile
  is done again when you open the project again, and consoles that finished unheard are asked to report again.
- A check step with no commands passes but says "Nothing ran", so a project without tests doesn't look tested.
- Setting up a project finds its components and their check commands: Node and TypeScript (NestJS, Express, Fastify,
  Hono, Next.js, Nuxt, Remix, Astro, SvelteKit, React, Vue, Svelte, Angular), Deno, Flutter, React Native and Expo,
  Android, Kotlin Multiplatform, Java and Kotlin on Gradle or Maven (Spring Boot, Ktor), Swift packages, iOS and macOS
  apps (tests on an iPhone simulator of the newest iOS, or on the Mac), .NET, Go, Rust, Ruby and Rails, PHP and
  Laravel, Elixir and Phoenix, Python (Django, FastAPI, Flask, ruff), C and C++ with CMake, Unity and Godot, and
  Terraform, Helm and Docker Compose. Electron, Tauri and Mac apps are **desktop** components.
- Web, dashboard and desktop components get the **frontend-design** pack (Claude's official skill for distinctive,
  production-grade interfaces) when its marketplace is installed. Language servers (the official `*-lsp` plugins)
  give agents go-to-definition and diagnostics; install the ones for your stacks in Claude Code, and workflow agents
  keep them even when starting lean.
- A run's worktree is removed once the run is done or deleted and no console works in it. The branch stays, and git
  keeps a worktree that has uncommitted changes. A failed or cancelled run keeps its worktree for a retry.
- New projects default to Sonnet, medium effort and the `auto` permission mode for speed. Agents and single steps
  override them.
- Workflow agents start **lean**: without your Claude account's plugins and MCP servers (`--strict-mcp-config`, and
  their plugins switched off in the agent's settings), while your hooks, settings and permissions, and the project's
  knowledge packs, still apply. On an account with seven plugins that made each request about 18% smaller (39.9k
  instead of 48.7k tokens) and a one-turn step 40% cheaper once cached. Project settings › Workflow agents names the
  plugins and MCP servers agents keep (or `all`). The designer and the orchestrator start lean too; consoles you open
  yourself keep everything.
- Each item shows a **report** of its run: every step's rounds with how long each took and what it cost, and the
  run's time split into agents, checks and git, and waiting for you. **Report** above the items does it for the whole
  project: each workflow's runs, how many finished or stopped, their typical time and cost (the median of finished
  runs), how many had an agent redo its step, and the steps that cost and take the most.

### Packs

A pack is a Claude Code plugin folder. A step loads its agent's packs and the packs of the components it works on, as
`--plugin-dir`. Their `bin/` folders go on PATH for consoles and checks, and the task lists them.

[mobile-coding-agents](https://github.com/MarsXan/mobile-coding-agents) is picked up from where Claude Code installs it
(`~/.claude/plugins/marketplaces/mobile-coding-agents`), or from **Project settings › Add mobile-coding-agents**:

- mobile components get the core pack and their platform's pack;
- the release workflow gets a release check per mobile component;
- check steps offer `mobile verify` and `mobile risk`;
- **Agents › Pack agents** adds the agents the packs ship, such as `mobile-reviewer`.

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
  when a console closes, so no work is lost; remove them with `git worktree remove`. A worktree whose repository was
  deleted or moved goes to the Trash at the next launch, since git can't use it and Claude would ask to trust it as a
  new folder.
- **Reopening the board**: consoles whose folder is gone, or whose worktree lost its repository, aren't reopened, and a
  missing project folder falls back to your home folder. A message says what was skipped, and their session IDs go to
  the log. A board file that can't be read is copied aside before an empty board replaces it.
- **The log** is at `~/Library/Logs/AgentBoard/agentboard.log` (**Help › Show Log**), and in Console.app under
  `com.marsxan.AgentBoard`. Errors you see, failed saves and reads, runs that stop or pause, spending and worktree
  cleanup all go there. After a crash, the next launch points to macOS's crash report.
- **Notifications**: when the app is in the background, a console that needs you or finishes posts a notification;
  the dock badge counts consoles that need you.
- The PATH comes from your interactive login shell (`zsh -l -i`), so `claude` is found even when the app is opened from Finder.
- Closing a tile hangs up its terminal, which stops the agent too.
- The board (tiles, teams, folder, zoom, settings) is saved to `~/Library/Application Support/AgentBoard/board.json`.
  Set `AGENTBOARD_BOARD_FILE` to use a different file, `AGENTBOARD_WORKTREES` for another worktrees folder, and
  `AGENTBOARD_LOG_FILE` for another log.

Every console is a full agent process (Claude Code uses about 190 MB of memory when idle), and every agent counts
against your plan's usage limits.

## Development

```sh
xcodebuild test -project AgentBoard.xcodeproj -scheme AgentBoard -derivedDataPath build \
  -destination "platform=macOS,arch=$(uname -m)" -skipPackagePluginValidation -skipMacroValidation \
  -only-testing:AgentBoardTests
```

The tests cover `AgentBoard/Workflow/Core` (models, files, rules, the engine, the designer's repairs and packs, spending,
worktree cleanup and the log) without launching the app. `scripts/dev/` drives a second AgentBoard on a scratch board,
so your own board is untouched: `test-instance.sh` opens it (with its own worktrees folder and log) and prints its PID, `axtool` presses its buttons and fills its fields through Accessibility,
`shot.sh` screenshots it, and `trust.exp` accepts Claude's folder-trust prompt in a test folder.

## Known limits

- A Claude console reads as **Starting** until Claude's first hook arrives, and Claude sends none while it asks
  whether to trust the folder. AgentBoard watches the screen and answers **Yes, I trust this folder** for the open
  project's folders: the project folder, folders inside it, and worktrees of it, which covers every workflow step. You
  chose them by opening the project, and its workflows run their code anyway. Claude then remembers the whole
  repository in that account, so it's asked once per project and account; the log notes each answer. A console in
  any other folder shows **Needs you** as soon as the prompt appears, and AgentBoard never answers for it (nor for
  your home folder, which the board shows when no project is open). Anything else that holds Claude up (logging in,
  an API key) shows **Needs you** after 45 seconds, with what its screen asks, and you get a notification; a run's
  step waits for it instead of timing out. If hooks are disabled in your Claude settings, statuses won't update and
  the command bar won't send to those consoles.
- Interrupting a console yourself (Esc or ⌃C in it) is noticed; other ways of stopping Claude mid-turn show up as
  **Done** once Claude reports it has been idle for a minute.
- Dictation uses macOS speech recognition in your system language, on the Mac when it supports that.
