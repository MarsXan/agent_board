# AgentBoard workflows: build plan

Design: [`docs/specs/2026-10-27-workflows-design.md`](../specs/2026-10-27-workflows-design.md)

Each phase ends the same way: build, test end to end in a scratch project (never your real boards), then
commit and push to `MarsXan/agent_board`.

## Phase 1: files and model

| Task | Done when |
|---|---|
| T1 Models for project, role, workflow (nodes, edges with `when`/`max`/`exhausted`), item and run. Load and save `.agentboard/` with Yams; agents and items as Markdown with frontmatter; the edge shorthand `a -> b, c` | every built-in file round-trips unchanged; a project with components in two repositories loads |
| T2 Validation: unknown role, unreachable node, a loop without `max`, a join with one input, a missing `end`, a `when` that names a verdict its source can't return | each case gives one clear error on the right node |
| T3 Built-in roles with default prompts and the verdict contract. Product strategist, architect, security architect, planner, spec writer, builder, fixer, triage, reproducer; reviewers for security, UX, UI, code, performance, API contract, migrations and infrastructure; approver, release manager, docs writer | each role's prompt asks for the JSON verdict its `verdicts` allow |
| T4 Built-in workflows: feature (the drawing), bug, idea → project, chore, release, hotfix, spike | all validate; the feature graph matches the drawing node for node |
| T5 Open a project: pick a folder, then create `.agentboard/` from the templates, or load the one that is there | a new folder gets a working default; an existing one loads without changes |

## Phase 2: the engine

| Task | Done when |
|---|---|
| T6 Launch a role: `--agents` and `--agent`, `--model`, `--effort`, `--permission-mode`, `--plugin-dir`; one console per run and node; `session: resume` reuses it | `ps` shows the right flags for each node; a read-only reviewer can't edit a file |
| T7 Verdicts: the hook reporter keeps each console's full Stop payload; the engine parses the JSON block at the end of the final message, nudges once when it's missing, then escalates | a step with no JSON gets one nudge and then escalates |
| T8 Scheduler: activation, parallel branches, joins (`all`, `any`), conditions, loop counters, `max` and `exhausted`, timeouts, the console cap | a mock-agent test covers every edge type, including two rounds of changes followed by `exhausted` |
| T9 Human gates; check nodes (commands and exit codes); git nodes (a branch and worktree per repository, commit, local merge, pull request via `gh`); `human-review-paths` | a merge into a dirty checkout or a protected path stops with Needs you |
| T10 Persistence: `state.json`, step results, ledger; resume after a relaunch | quitting mid-review and reopening finishes the run |

**Phase 2 is done when** the feature workflow runs end to end on a test repository with real agents. The
run must include a forced round of changes, an escalation answered with `/factory approve`, and a merge.

## Phase 3: items and runs on screen

| Task | Done when |
|---|---|
| T11 The Board · Items · Workflows · Agents switch; the Items board; a new-item sheet; item detail with the timeline, findings, artifacts and gate buttons | an item moves across the columns as its run advances |
| T12 Command bar: `/idea`, `/feature`, `/bug`, `/chore`, `/release`, `/hotfix`, `/factory approve · reject · back · status · pause · resume` | each command works with and without an item name |
| T13 Each run gets a team box on the board; the Mission Map gets a runs layer; gates notify you | a gate in the background posts a notification that opens the item |

## Phase 4: the editor and the roster

| Task | Done when |
|---|---|
| T14 Graph editor: the canvas, nodes, edges, drag, connect, delete, auto-layout | the feature workflow can be rebuilt from an empty canvas |
| T15 Inspector: role, model, effort, permission, tools, packs, session, prompt and verdicts for nodes; condition, `max` and `exhausted` for edges | changing a reviewer's model shows in the YAML and in the next run's `ps` |
| T16 YAML tab with live validation; a dry run with verdicts you pick | the dry run reaches every node of the feature workflow |
| T17 Agents view: the roster, editing, importing Claude agent files (`~/.claude/agents`, mobile-core) | mobile-core's reviewer imports and can be used in a workflow |

## Phase 5: the designer

| Task | Done when |
|---|---|
| T18 The idea sheet; a JSON Schema for the bundle; `claude -p --json-schema … --no-session-persistence` with Opus at high effort; reading existing repositories | a backend + admin + devops idea (no mobile, no web) gets no UI scaffold and no mobile reviewers |
| T19 The draft opens in the editor; Save writes `.agentboard/`; the idea workflow's planner creates backlog items; a `workflow` node runs the factory over them | an idea becomes a backlog, and approving the skeleton starts the first feature run |

## Phase 6: packs

| Task | Done when |
|---|---|
| T20 Packs become `--plugin-dir`; `mobile verify` and `mobile risk` as check nodes; `release-check` in the release workflow | a Flutter component's steps load the Flutter pack |
