# AgentBoard workflows: design

Status: draft for review · 2026-10-27

## 1. What this adds

Today AgentBoard runs consoles that you direct by hand. This design adds the layer that turns it into a
delivery tool, from an idea to a shipped product and every change after that:

- **Items** are the work: an idea, a feature, a bug, a chore, a release.
- **Workflows** say how an item gets done. Each is a graph of agent steps, parallel reviews, loops with
  limits, human gates and git actions. Every item kind has one.
- **Agents** are the roles those steps use. Each has its own model, effort, permission mode, tools and
  knowledge packs.
- **Runs** are items going through their workflow, live on the board. They survive a restart and keep a
  timeline you can audit.
- **The workflow designer** takes an idea and proposes the project's components, the team and every
  workflow. You edit the proposal before anything runs.

Everything is plain files in the project (`.agentboard/`), so workflows are versioned, reviewed and
shared like code.

## 2. Goals and non-goals

Goals:

1. Take an idea to a running product, then run every later change through a standard flow. This works
   for any project shape: mobile only; backend, devops and an admin dashboard (like Hokm); web; a game
   server; one repository or several.
2. An expert designer generates the workflows. You then edit them visually or as YAML, and add new ones.
3. Model, effort, permission mode, tools and packs are one click away for every agent, and any step can
   override them.
4. People stay in charge where it matters. Gates, escalations and merges that touch risky paths wait for
   you and notify you.
5. Reuse what already exists: Claude Code agent files, the mobile-coding-agents plugins, and the
   project's own test, lint and build commands.
6. Stay fast. The only gates are the ones a workflow asks for. There are no extra guard hooks slowing
   agents down, and no keel.

Not in v1: cloud runners, several users, or a general-purpose automation tool.

## 3. Concepts

### 3.1 Project: `.agentboard/project.yml`

```yaml
name: Hokm
idea: Online Hokm (Persian trick-taking card game) with ranked rooms and an admin panel
components:
  - id: backend
    kind: backend            # mobile-ios | mobile-android | flutter | react-native | kmp | backend
                             # | web | dashboard | devops | game-client | docs
    path: ../hokm_backend    # relative to this folder; may be another repository
    stack: NestJS, Postgres, Redis, Socket.IO
    checks: { test: pnpm test, lint: pnpm lint, build: pnpm build }
  - id: admin
    kind: dashboard
    path: ../hokm-admin-dashboard
    stack: React, Vite, TanStack Query
    checks: { test: pnpm test, build: pnpm build }
  - id: devops
    kind: devops
    path: ../hokm_backend/deploy
    stack: Docker Compose, GitHub Actions, Nginx
defaults: { model: sonnet, effort: medium, permission: auto }
merge: pull-request          # pull-request | local-merge
main: main
concurrency: 6               # consoles running at once
human-review-paths:          # a merge touching these always waits for you
  - "**/payments/**"
  - "**/migrations/**"
  - "deploy/**"
packs:                       # knowledge packs are Claude Code plugins, loaded with --plugin-dir
  mobile-core: ~/Developer/mobile-coding-agents/core
  mobile-flutter: ~/Developer/mobile-coding-agents/Flutter
```

### 3.2 Agent: `.agentboard/agents/<id>.md`

The format is a Claude Code agent file, so existing agents (yours in `~/.claude/agents`, and
mobile-core's) import as they are. AgentBoard reads a few extra fields.

```markdown
---
name: security-reviewer
description: Reviews a change for vulnerabilities, leaked secrets and missing authorization.
model: opus              # fable | opus | sonnet | haiku | a full model ID
effort: high             # low | medium | high | xhigh | max
tools: Read, Grep, Glob, Bash(git diff:*), Bash(git log:*)
permission: plan         # AgentBoard: manual | acceptEdits | auto | plan | dontAsk | bypassPermissions
packs: [mobile-core]     # AgentBoard: plugin folders loaded with --plugin-dir
verdicts: [pass, changes, escalate]
color: red
---
You look for what an attacker would do with this change. You never edit.
…
```

A step running this role starts Claude Code like this:

```
claude --agents '<this file as JSON>' --agent security-reviewer --model opus --effort high \
       --permission-mode plan --plugin-dir … --settings <AgentBoard hooks>
```

With `--agent`, the role becomes the session's own system prompt. Claude Code enforces its `tools` list,
so the prompt doesn't have to ask for it.

### 3.3 Workflow: `.agentboard/workflows/<id>.yml`

A workflow is a graph of nodes and edges.

| Node kind | What it does | What it ends with |
|---|---|---|
| `agent` | runs a role in a console, with a prompt | the role's verdict: `pass`, `changes`, `escalate`, `approve`, `fail`… |
| `join` | waits for its incoming branches (`all` or `any`) and combines their verdicts | `all(pass)`, `any(changes)`… |
| `human` | a gate that waits for you, with a notification and a Needs you badge | `approved`, `rejected`, `sent-back` |
| `check` | runs commands: tests, lint, build, `mobile verify` | `pass` or `fail`, from the exit code |
| `git` | `branch`, `commit`, `merge`, `pull-request` or `tag` | `pass` or `fail` |
| `workflow` | runs another workflow for each item in a list, e.g. the feature factory over a backlog | when every sub-run ends |
| `end` | done or cancelled | nothing |

Options for an `agent` node:

- `role`, `prompt` and `component` (where the step works).
- `session: fresh | resume`. With `resume`, a loop that comes back to the step continues the same Claude
  session; this is "resume builder" in the drawing.
- Overrides for `model`, `effort` and `permission`, and a `timeout`.

An edge has `from`, `to`, `when` (a condition on the verdict) and `label`. It can also have `max` (how
many times the edge may be taken in one run) and `exhausted` (where to go after that).

This is the feature workflow from the drawing:

```yaml
id: feature
name: Feature (factory)
for: [feature]
start: spec
nodes:
  spec:        { kind: agent, role: spec-writer }
  build:       { kind: agent, role: builder, session: resume }
  security:    { kind: agent, role: security-reviewer }
  ux:          { kind: agent, role: ux-reviewer }
  ui:          { kind: agent, role: ui-reviewer }
  code:        { kind: agent, role: code-reviewer }
  reviews:     { kind: join, wait: all }
  approver:    { kind: agent, role: approver }
  merge:       { kind: git, action: merge }
  needs-human: { kind: human, ask: "The approver escalated. Approve to merge, or send it back with a note." }
  done:        { kind: end }
edges:
  - spec -> build
  - build -> security, ux, ui, code
  - security, ux, ui, code -> reviews
  - { from: reviews, to: build, when: any(changes), max: 2, exhausted: needs-human, label: "changes (max 2)" }
  - { from: reviews, to: approver, when: all(pass), label: all pass }
  - { from: approver, to: merge, when: approve }
  - { from: approver, to: needs-human, when: escalate }
  - { from: needs-human, to: merge, when: approved, label: /factory approve }
  - { from: needs-human, to: build, when: sent-back }
  - merge -> done
```

Every role has a standard prompt for each node kind. A node only needs its own template when it differs
(variables are in §5).

### 3.4 Item: `.agentboard/items/<id>.md`

```markdown
---
kind: feature        # idea | feature | bug | chore | release | hotfix | spike
title: Ranked rooms
priority: high
components: [backend, admin]
workflow: feature    # defaults to the workflow whose `for` lists this kind
status: backlog      # set by its runs
---
Players join a ranked queue … (description, acceptance notes, links, screenshots)
```

Items come from three places: the Items view, the command bar (`/feature …`, `/bug …`), and the planner
during the idea workflow, which is how an idea becomes a backlog. Items are committed with the project.
Syncing with GitHub issues comes later.

### 3.5 Run: `.agentboard/runs/<run-id>/` (git-ignored)

A run keeps three things:

- `state.json`: the current nodes, loop counters, verdicts and consoles.
- `steps/<node>-<round>.json`: each step's result.
- `ledger.jsonl`: an append-only timeline.

Each run works on its own branch, `ab/<kind>/<slug>`, in a worktree for every repository it touches. Runs
never step on each other or on your own checkout.

## 4. How a run executes

1. **Start.** The run begins at `start`. It creates its branch and worktrees, and makes a team box on the
   board named after the item.
2. **Agent steps.** An `agent` node gets a console, or reuses its own with `session: resume`. The console
   starts with the role's model, effort, permissions, tools and packs. When Claude is ready, the engine
   types the step prompt.
3. **Verdicts.** A step ends when Claude's Stop hook fires. The engine reads the verdict from the final
   message: a JSON block with the verdict and findings. If there is no verdict, it nudges once; if there
   is still none, it escalates.
4. **Edges.** Every edge whose `when` matches fires. When several match, their branches run in parallel,
   and a `join` waits for them. Edge counters enforce `max`; going past it takes `exhausted` instead.
5. **Loops.** On a loop back with `changes`, the target gets `{{feedback}}`: every finding from that
   round, grouped by reviewer.
6. **Human gates.** A `human` node shows Needs you on the item and on the board, sends a notification and
   waits. You answer with Approve, Reject or Send back, either with the buttons or with
   `/factory approve <item>` in the command bar.
7. **Commands and git.** `check` and `git` nodes run without a model. `merge` refuses when a file in
   `human-review-paths` changed and no human gate has passed in this run.
8. **Ledger and restarts.** Everything goes into the ledger. Quitting the app pauses runs. Reopening it
   resumes the Claude sessions, and the engine picks up where it stopped.

Every agent step ends its final message with this verdict contract:

```json
{"verdict": "changes", "summary": "One high-risk issue.",
 "findings": [{"severity": "high", "file": "src/auth/login.ts", "line": 42, "rule": "security",
               "evidence": "…", "suggestion": "…", "confidence": 90}],
 "artifacts": ["docs/specs/ranked-rooms.md"]}
```

## 5. Prompt templates

Templates can use these variables:

- **The item:** `{{item.title}}`, `{{item.body}}`, `{{item.kind}}`, `{{item.slug}}`
- **The project:** `{{project.name}}`, `{{project.components}}`, `{{component.path}}`, `{{component.checks}}`
- **The run:** `{{run.branch}}`, `{{round}}`, `{{feedback}}`, `{{diff.stat}}`
- **Earlier steps:** `{{steps.<node>.summary}}`, `{{steps.<node>.artifacts}}`

## 6. The workflow designer: from an idea to expert workflows

1. **Describe it.** Write the idea and tick what it needs: mobile platforms, backend, admin dashboard,
   web, devops, game server. Add stack hints, a quality bar (prototype, product or critical) and a model
   budget (economy, balanced or best).
2. **Optional repos.** Existing repositories are read, read-only, to detect stacks and commands. This
   uses `mobile detect` when the mobile toolkit is installed.
3. **Generate.** The designer runs `claude -p --json-schema <bundle schema> --no-session-persistence`
   with Opus at high effort. It returns:
   - the components
   - the team: roles with a model and effort chosen by how costly a mistake is in that role
   - workflows for idea, feature, bug, chore, release and hotfix
   - the first backlog
4. **Review.** The proposal opens as a draft in the editor. Nothing is written until you press Save.

The designer and the built-in templates follow these expert defaults:

- **Only the parts the project has.**
  - No UX or UI reviewers without a UI.
  - A backend gets API-contract, migration and performance reviewers.
  - Devops gets infrastructure and secrets review.
  - Mobile gets accessibility and release checks.
- **Order of work.** A spec comes before code, and a failing test before a bug fix. Checks (tests, lint,
  build) are commands, not opinions.
- **Reviews.** Reviewers run in parallel with fresh context. After two fix rounds, a person decides.
- **Models by cost of a mistake.**
  - Opus at high effort where mistakes are costly: spec, architecture, security, the approver, and the
    fixer of hard bugs.
  - Sonnet at medium effort for builders and routine reviews.
  - Haiku at low effort for triage and docs.
  - The budget presets shift these.
- **Human gates.** Changes to payments, auth, data migrations and infrastructure always pass a human gate.
- **Packs.** Mobile components load the mobile-coding-agents pack for their platform (§9).

## 7. Built-in workflows

### Feature (from the drawing)

```mermaid
flowchart TD
  F([Feature]) --> S[Spec writer · opus]
  S --> B[Builder · opus]
  B --> R1[Security · opus] & R2[UX · sonnet] & R3[UI design · sonnet] & R4[Code · sonnet]
  R1 & R2 & R3 & R4 --> J{Wait for all 4 reviews}
  J -- any changes, max 2 --> B
  J -- still changes after 2 rounds --> H[/Needs you/]
  J -- all pass --> A[Approver · opus]
  A -- approve --> M[(Merge to main)]
  A -- escalate --> H
  H -- /factory approve --> M
  H -- send back with a note --> B
```

### Bug

```mermaid
flowchart TD
  G([Bug report]) --> T[Triage · haiku]
  T -- needs info / not a bug --> H[/Needs you/]
  T -- confirmed --> R[Reproducer · sonnet<br/>writes a failing test]
  R --> X[Fixer · opus]
  X --> C[[Checks: test, lint, build]]
  C -- fail, max 2 --> X
  C -- pass --> V[Code review · sonnet] & K[Regression risk · opus]
  V & K --> J{All reviews in}
  J -- changes, max 2 --> X
  J -- all pass --> A[Approver · opus]
  A -- approve --> M[(Merge)]
  A -- escalate --> H
  H -- /factory approve --> M
```

### Idea → project (zero to hero)

```mermaid
flowchart TD
  I([Idea]) --> D[Product strategist · opus<br/>PRD: users, scope, metrics]
  D --> G1[/You approve the PRD/]
  G1 --> AR[Architect · opus · high<br/>components, stack, data, APIs, ADRs]
  AR --> SR[Security architect · opus] & DR[DevOps reviewer · sonnet]
  SR & DR --> J1{Reviews in}
  J1 -- changes, max 2 --> AR
  J1 -- pass --> G2[/You approve the architecture/]
  G2 --> P[Planner · opus<br/>milestones and backlog items]
  P --> S1[Backend scaffold] & S2[Dashboard scaffold] & S3[Mobile scaffold] & S4[DevOps: CI, environments]
  S1 & S2 & S3 & S4 --> IC[[Integration checks]]
  IC --> G3[/You approve the skeleton/]
  G3 --> FF[[Feature factory: each backlog item runs its workflow]]
  FF --> RL[Release workflow]
```

The scaffold steps exist only for the components the project has. A backend-and-dashboard project like
Hokm gets no mobile scaffold.

### The other built-in workflows

| Workflow | Steps |
|---|---|
| Chore / refactor | planner → builder (resume) → checks → code review (changes, max 2) → merge |
| Release | release manager (changelog, version) → full checks → per-platform release checks (mobile `release-check`, backend migrations) → your approval → tag and deploy |
| Hotfix | fixer (opus) → checks → security review → your approval → merge |
| Spike | researcher → findings document; nothing is merged |

## 8. Screens

The mode switch at the top reads **Board · Items · Workflows · Agents**. Board is today's canvas: each run
gets a team box named after its item, with consoles named by role ("Builder · Ada").

**Items** is a board whose columns come from run states:

```
Backlog        Spec           Build             Review              Approve      Needs you          Done
┌───────────┐ ┌───────────┐  ┌───────────────┐ ┌─────────────────┐              ┌───────────────┐  ┌──────────┐
│✚ Login    │ │◆ Dark mode│  │◆ Leaderboard  │ │◆ Payments       │              │◆ Chat         │  │◆ Rooms ✓ │
│  feature  │ │ spec·opus │  │ builder·round2│ │ ●●●○ 3/4 in     │              │ escalated     │  │ merged   │
└───────────┘ └───────────┘  └───────────────┘ └─────────────────┘              │[Approve][Back]│  └──────────┘
                                                                                 └───────────────┘
```

Opening an item shows its run:

- the timeline of steps, verdicts and durations
- its artifacts, such as the spec
- a table of findings
- Approve, Reject, Send back, Retry step and Cancel
- Show consoles, which zooms the board to the run's team

**Workflows** is the editor:

```
┌ Workflows ─────────┬──────────────────────────────────────────────────┬ Inspector ──────────────────┐
│● Feature (factory) │                ┌──────────────┐                  │ Security review             │
│○ Bug               │                │ Spec writer  │ opus·high        │ Role    [security-reviewer▾]│
│○ Idea → project    │                └──────┬───────┘                  │ Model   Fable Opus Sonnet Haiku
│○ Release           │                ┌──────▼───────┐◀── changes ≤2 ─┐ │ Effort  low ─────●── max    │
│○ Hotfix            │                │ Builder      │ opus·resume    │ │ Mode    [Plan only ▾]       │
│+ New workflow      │                └─┬───┬───┬───┬┘                │ │ Tools   ◉ read  ○ edit ○ all│
│                    │        ┌─────────┘   │   │   └────────┐        │ │ Packs  ☑ mobile-core ☐ iOS  │
│ Validate · YAML    │   ┌────▼───┐ ┌───▼┐ ┌▼───┐ ┌────▼─┐         │ │ Session ◉ fresh ○ resume    │
│ Auto-layout        │   │Security│ │ UX │ │ UI │ │ Code │         │ │ Prompt  ┌──────────────────┐│
│ Dry run            │   └────┬───┘ └─┬──┘ └─┬──┘ └──┬───┘         │ │         │Review the change…││
│                    │        └───────┴──┬───┴───────┘             │ │         └──────────────────┘│
│                    │            ┌──────▼──────┐  all pass         │ │ Verdicts pass·changes·escalate
│                    │            │ Wait for all│───────────────────┘ │                             │
│                    │            └──────┬──────┘                     │                             │
│                    │            ┌──────▼──────┐                     │                             │
│                    │            │ Approver    │ opus                │                             │
│                    │            └──┬───────┬──┘                     │                             │
│                    │      approve  ▼       ▼ escalate               │                             │
│                    │   [Merge to main]  [Needs you] ◀ /factory approve                            │
└────────────────────┴──────────────────────────────────────────────────┴─────────────────────────────┘
```

- **Nodes:** drag to move, drag from a node's edge to connect, Delete to remove, + to add.
- **Edges:** select an edge to edit its condition, `max` and `exhausted` target.
- **YAML:** a tab shows the same workflow as YAML; edits in either view apply to both.
- **Validate:** flags unreachable nodes, joins with one input, loops without `max`, and roles that don't
  exist.
- **Dry run:** steps through the workflow with verdicts you pick, so you can test the graph without
  spending any model time.

**Agents** is the roster:

- one card per role, with model and effort badges and a quick edit
- import from `~/.claude/agents` or mobile-core
- each pack shows which roles load it

Command bar additions:

| Command | Does |
|---|---|
| `/idea <text>` | opens the designer with the idea filled in |
| `/feature <title>` · `/bug <title>` · `/chore <title>` | creates the item and starts its workflow (or `--backlog` to only create it) |
| `/release` · `/hotfix <title>` | starts those workflows |
| `/factory status` | runs and what each is waiting for |
| `/factory approve [item]` · `/factory reject [item] <why>` · `/factory back [item] <note>` | answers a human gate (the item can be left out when only one is waiting) |
| `/factory pause` · `/factory resume` | pauses or resumes every run |

The Mission Map gains a runs layer: orchestrator → runs → steps → consoles.

## 9. Working with mobile-coding-agents

- A component's `packs` become `--plugin-dir` for every step that works on it, so a Flutter step gets
  the Flutter pack and an iOS step gets the iOS pack.
- `mobile verify --level test` and `mobile risk` are ready-made `check` nodes for mobile components.
- The release workflow runs the `release-check` skill.
- mobile-core's cartographer and reviewer appear in the Agents view as roles you can drop into any
  workflow.

## 10. Safety

- **Branches.** Runs work on branches in worktrees. Only a `merge` node reaches main, and it stops with
  Needs you on a dirty checkout, a conflict, or a protected path without a human gate.
- **Read-only roles.** A read-only role gets a read-only tool list, which Claude Code enforces.
- **Permission modes.**
  - Each role has its own.
  - Consoles default to `auto`, so routine commands don't stop for approval.
  - `bypassPermissions` needs an explicit choice for that role and shows in red.
- **Limits.** A project-wide cap on consoles, and a timeout for every step.
- **Auditing.** Every action, verdict and gate answer goes into the run's ledger.

## 11. Decisions to confirm

1. **Where the files live.** Workflows, agents and items are files in the project's `.agentboard/` folder,
   versioned with the code. The alternative is keeping them inside the app only.
2. **How runs merge.** By default, a run opens a pull request when the repository has a GitHub remote,
   and merges locally otherwise. Your drawing merges to main. This can be set per project and per node.
3. **What runs use.** Runs use the same interactive consoles you can watch and type into, not hidden
   background processes.
4. **File formats.** Workflows and the project file are YAML, which adds the Yams package to the app.
   Agents and items are Markdown with frontmatter.

## 12. Later

- GitHub issues ↔ items, and pull request status on cards.
- Cost per run, read from session transcripts, and per-run budgets.
- Schedules, such as a weekly audit workflow.
- Exporting and importing workflow packs.
- Linear and Jira.
