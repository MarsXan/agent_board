import AppKit

/// Carries out what the workflow machine decides: a console for each agent step, commands for checks,
/// git for merges, sub-runs for a backlog. Runs are saved after every change and resume after a relaunch.
@MainActor
final class RunCoordinator: ObservableObject {
    @Published private(set) var runs: [RunState] = []
    /// The workspace owns this coordinator. Work finishing in the background holds the coordinator only weakly,
    /// so it never outlives its workspace.
    unowned let workspace: ProjectWorkspace
    weak var board: BoardController?
    /// Set when another project folder is opened: this project's runs pause where they are, and work that
    /// finishes afterwards is dropped, to be done again when the project opens again.
    private(set) var isClosed = false

    /// Messages to type into a console as soon as Claude is ready in it.
    private var pendingMessages: [UUID: String] = [:]
    /// Consoles restored after a relaunch whose step was mid-turn.
    private var resumeAfterRelaunch: Set<UUID> = []
    /// Agent steps waiting for a free console slot.
    private var queue: [(run: String, node: String)] = []
    /// Check and git steps to start again once the board is up.
    private var restartAfterRelaunch: [(run: String, node: String)] = []
    /// Messages typed into a console that Claude hasn't taken yet (no prompt event), with the attempt count.
    private var unconfirmed: [UUID: (message: String, attempt: Int)] = [:]
    /// Repositories a merge step is landing in right now; merges into the same repository go one at a time, so
    /// each one is checked against exactly what it lands on.
    private var mergingRepositories: Set<String> = []
    /// Merge steps waiting for those repositories.
    private var waitingMerges: [(run: String, node: String)] = []
    /// How many looks in a row gh couldn't say what a run's pull request is up to.
    private var pullRequestMisses: [String: Int] = [:]
    /// How often a merge step looks again at its open pull requests.
    private static let pullRequestPoll: TimeInterval = 60
    /// Steps waiting for a quick look to size their item.
    private var sizingWaits = SizingWaits()

    init(workspace: ProjectWorkspace) {
        self.workspace = workspace
        loadRuns()
    }

    // MARK: Queries

    func run(_ id: String?) -> RunState? {
        guard let id else { return nil }
        return runs.first { $0.id == id }
    }

    func latestRun(for itemID: String) -> RunState? {
        runs.filter { $0.itemID == itemID }.max { $0.createdAt < $1.createdAt }
    }

    var waitingRuns: [RunState] { runs.filter { $0.status == .waiting } }
    var activeRuns: [RunState] { runs.filter { !$0.status.isFinished } }
    /// Runs waiting for a person: at a step, or held for spending.
    var needsYouRuns: [RunState] { runs.filter(\.needsPerson) }

    func title(of nodeID: String, in run: RunState) -> String {
        guard let workflow = workspace.workflow(run.workflowID), let node = workflow.node(nodeID) else { return nodeID }
        return WorkflowMachine(workflow: workflow, roles: workspace.roles).title(node)
    }

    func taskFile(_ runID: String, _ nodeID: String, round: Int) -> URL {
        folder(runID).appendingPathComponent("prompts/\(nodeID)-\(round).md")
    }

    // MARK: Starting and answering

    @discardableResult
    func start(_ item: WorkItem, parentRun: String? = nil) throws -> RunState {
        guard let workflow = workspace.workflow(for: item) else {
            throw WorkflowError("No workflow handles \(item.kind.rawValue) items; add one in Workflows")
        }
        let errors = WorkflowValidator.validate(workflow, roles: workspace.roles, workflows: workspace.workflows.map(\.id))
            .filter { $0.severity == .error }
        if let first = errors.first {
            throw WorkflowError("The \(workflow.name) workflow needs fixing first: \(first.message)\(first.node.map { " (\($0))" } ?? "")")
        }
        if let folder = workspace.foldersNeedingGit.first {
            throw WorkflowError("\(folder) isn't a git repository with a commit yet", needsGit: true)
        }
        let (id, branch) = uniqueNames(for: item)
        var run = RunState(id: id, itemID: item.id, workflowID: workflow.id, branch: branch)
        run.parentRun = parentRun
        Log.info("Run \(id) started for \(item.id) with the \(workflow.id) workflow on \(branch)")
        runs.append(run)
        mutate(id) { run, machine in machine.start(&run) }
        return self.run(id) ?? run
    }

    func answer(_ runID: String, _ answer: HumanAnswer, note: String? = nil) {
        // Held for spending (and not also at a step): approving allows more, rejecting cancels.
        if let run = run(runID), run.hold != nil, run.status != .waiting {
            if answer == .rejected { cancel(runID) } else { continueSpending(runID) }
            return
        }
        guard let run = run(runID), run.status == .waiting, let wait = run.waiting,
              let workflow = workspace.workflow(run.workflowID) else { return }
        // Approving a merge that stopped on human-review-paths runs the merge again, now approved. A merge that
        // landed nothing, or whose pull request was closed or can't be read, has nothing to run again: Continue
        // carries on past it, without approving anything, and stops waiting for its pull requests.
        if !wait.isGate, answer == .approved, workflow.node(wait.node)?.kind == .git {
            if MergeOutcome.continueCarriesOn(wait.message) {
                update(runID) { $0.pullRequests = nil }
            } else {
                update(runID) { $0.mergeApproved = true }
                mutate(runID) { run, machine in machine.answer(.sentBack, note: note, in: &run) }
                return
            }
        }
        mutate(runID) { run, machine in machine.answer(answer, note: note, in: &run) }
    }

    func cancel(_ runID: String) {
        guard let run = run(runID), !run.status.isFinished else { return }
        for state in run.nodes.values where state.status == .running {
            if let id = state.tileID {
                pendingMessages[id] = nil
                board?.tile(id: id)?.pause()
            }
        }
        queue.removeAll { $0.run == runID }
        mutate(runID) { run, machine in machine.cancel(&run, reason: "Cancelled by you") }
    }

    /// Stops the items' runs and drops their state and task files. Their consoles and branches stay; the worktree
    /// cleanup removes their worktrees once no console uses them (unless they hold uncommitted changes).
    func forget(items itemIDs: Set<String>) {
        let gone = runs.filter { itemIDs.contains($0.itemID) }
        guard !gone.isEmpty else { return }
        // Oldest first, so a backlog run stops before the runs it started.
        for run in gone { cancel(run.id) }
        let ids = Set(gone.map(\.id))
        runs.removeAll { ids.contains($0.id) }
        queue.removeAll { ids.contains($0.run) }
        restartAfterRelaunch.removeAll { ids.contains($0.run) }
        for id in ids {
            Log.attempt("Couldn't delete the run folder \(folder(id).path)") { try FileManager.default.removeItem(at: folder(id)) }
        }
        Log.info("Deleted \(ids.count) run\(ids.count == 1 ? "" : "s"): \(ids.sorted().joined(separator: ", "))")
        board?.runsChanged()
        board?.scheduleWorktreeSweep()
    }

    // MARK: Console events

    func consoleEvent(_ event: HookEvent, tile: TileView) {
        guard !isClosed, let runID = tile.runID, let nodeID = tile.nodeID, event.generation == tile.generation else { return }
        switch event.name {
        case "session_start":
            // Give the TUI a moment to take input after its startup hooks.
            if let message = pendingMessages.removeValue(forKey: tile.id) {
                // Only while the step still wants it: a run cancelled while its console started gets nothing.
                if let run = run(runID), !run.status.isFinished, run.node(nodeID).status == .running {
                    deliver(message, to: tile, after: 2)
                }
            } else if run(runID)?.hold == nil, resumeAfterRelaunch.remove(tile.id) != nil, let run = run(runID),
                      run.node(nodeID).status == .running {
                deliver(StepPrompt.resume(taskFile: taskFile(runID, nodeID, round: run.node(nodeID).round).path), to: tile, after: 2)
            }
        case "prompt":
            unconfirmed[tile.id] = nil
        case "stop":
            stepEnded(runID, nodeID, tile: tile)
        case "stop_failure":
            stepFailed(runID, nodeID, tile: tile, error: event.detail)
        case "session_end", "exited":
            guard let run = run(runID), run.node(nodeID).status == .running, run.node(nodeID).tileID == tile.id else { return }
            let name = title(of: nodeID, in: run)
            if restartOnce(runID, nodeID, tile: tile, why: "\(name)'s console exited",
                           message: StepPrompt.resume(taskFile: taskFile(runID, nodeID, round: run.node(nodeID).round).path,
                                                      because: "Your console exited, and AgentBoard started it again")) { return }
            mutate(runID) { run, machine in machine.stop(at: nodeID, reason: "\(name)'s console exited", in: &run) }
        default:
            break
        }
    }

    /// A person closed a run's console.
    func consoleClosed(_ tile: TileView) {
        pendingMessages[tile.id] = nil
        guard let runID = tile.runID, let nodeID = tile.nodeID, let run = run(runID),
              run.node(nodeID).status == .running, run.node(nodeID).tileID == tile.id else { return }
        let name = title(of: nodeID, in: run)
        mutate(runID) { run, machine in machine.stop(at: nodeID, reason: "You closed \(name)'s console", in: &run) }
    }

    /// Picks runs up again: after a relaunch, once the board's consoles are back, and when the project is opened
    /// again. Agent steps whose console is gone stop; consoles that sat idle while the project was closed get their
    /// task again; steps get their timeout back; check, git and backlog steps run again.
    func boardRestored() {
        for run in activeRuns {
            guard let workflow = workspace.workflow(run.workflowID) else { continue }
            for (nodeID, state) in run.nodes where state.status == .running && workflow.node(nodeID)?.kind == .agent {
                guard let tileID = state.tileID else { continue }
                guard let tile = board?.tile(id: tileID) else {
                    let name = title(of: nodeID, in: run)
                    if (state.restarts ?? 0) < 1, run.hold == nil {
                        update(run.id) {
                            $0.nodes[nodeID]?.restarts = (state.restarts ?? 0) + 1
                            $0.nodes[nodeID]?.tileID = nil
                            $0.log("\(name)'s console was gone; starting the step again in a new one", node: nodeID)
                        }
                        startAgent(run.id, nodeID)
                        continue
                    }
                    mutate(run.id) { run, machine in machine.stop(at: nodeID, reason: "\(name)'s console is gone", in: &run) }
                    continue
                }
                scheduleTimeout(run.id, nodeID, round: state.round, minutes: workflow.node(nodeID)?.timeout ?? 90)
                // A console that just restarted gets its task on session start; one that kept running while the
                // project was closed may have finished unheard, so it's asked to finish and report again.
                if run.hold == nil, [.idle, .done].contains(tile.status) {
                    resumeAfterRelaunch.remove(tile.id)
                    deliver(StepPrompt.resume(taskFile: taskFile(run.id, nodeID, round: state.round).path,
                                              because: "AgentBoard lost track of this step while its project was closed"), to: tile)
                }
            }
        }
        let restart = restartAfterRelaunch
        restartAfterRelaunch = []
        for (runID, nodeID) in restart {
            guard let run = run(runID), let node = workspace.workflow(run.workflowID)?.node(nodeID) else { continue }
            switch node.kind {
            case .check: runCheck(runID, nodeID)
            case .git: runGit(runID, nodeID, node.action ?? .merge)
            case .workflow: advanceChildren(runID, nodeID)
            case .agent: startAgent(runID, nodeID)
            default: break
            }
        }
        // Steps that waited when AgentBoard quit (for a sizing look, a console or a hold) pick up again now; otherwise
        // they'd wait for some other step to end.
        dequeue()
    }

    func launchSpec(for tile: TileView) -> AgentLauncher.LaunchSpec? {
        guard let runID = tile.runID, let nodeID = tile.nodeID, let run = run(runID),
              let workflow = workspace.workflow(run.workflowID), let node = workflow.node(nodeID),
              let item = workspace.item(run.itemID) else { return nil }
        let role = workspace.role(node.role)
        let config = workspace.config
        // Small items don't need the heaviest model or deep thinking: Sonnet and medium effort at most, unless the step
        // itself asks for more.
        let model = AgentSettings.model(step: node.settings.model, role: role?.model, project: config.defaults.model, size: item.size)
        let effort = AgentSettings.effort(step: node.settings.effort, role: role?.effort, project: config.defaults.effort, size: item.size)
        var agentsJSON: String?
        if let role {
            var definition: [String: Any] = ["description": role.description.isEmpty ? role.title : role.description, "prompt": role.prompt]
            if let tools = role.tools { definition["tools"] = tools }
            if let model { definition["model"] = model }
            agentsJSON = (try? JSONSerialization.data(withJSONObject: [role.name: definition])).flatMap { String(data: $0, encoding: .utf8) }
        }
        let components = KnowledgePacks.components(of: node, item: item, in: config)
        let pluginDirs = KnowledgePacks.folders(role: role, components: components, in: config).map(\.value)
        let stepTitle = WorkflowMachine(workflow: workflow, roles: workspace.roles).title(node)
        // Without the account's plugins and MCP servers, unless the project keeps some: faster, smaller context.
        let lean = AgentLauncher.lean(account: tile.claudeConfigDir, keepPlugins: config.agentPlugins, keepMCP: config.agentMCP,
                                      project: workspace.root.path)
        return AgentLauncher.LaunchSpec(
            kind: .claude, sessionID: tile.sessionID,
            systemPrompt: StepPrompt.identity(stepTitle: stepTitle, item: item, workflow: workflow),
            permissionMode: node.settings.permission ?? role?.permission ?? config.defaults.permission,
            model: model, effort: effort,
            agentsJSON: agentsJSON, agentName: role?.name, pluginDirs: pluginDirs,
            pathAdditions: KnowledgePacks.binFolders(pluginDirs), addDirs: [folder(runID).path], account: tile.claudeConfigDir,
            settings: lean.settings, strictMCP: lean.strictMCP, mcpConfig: lean.mcpConfig)
    }

    // MARK: Changing runs

    /// Applies a machine transition, saves the run and performs what it asks for.
    private func mutate(_ runID: String, _ change: (inout RunState, WorkflowMachine) -> [RunEffect]) {
        guard !isClosed, let index = runs.firstIndex(where: { $0.id == runID }) else { return }
        guard let workflow = workspace.workflow(runs[index].workflowID) else {
            runs[index].status = .failed
            runs[index].log("The workflow \(runs[index].workflowID) no longer exists")
            save(runs[index])
            return
        }
        var run = runs[index]
        let effects = change(&run, WorkflowMachine(workflow: workflow, roles: workspace.roles, autopilot: workspace.config.autopilot))
        run.updatedAt = Date()
        runs[index] = run
        save(run)
        board?.runsChanged()
        perform(effects, runID: runID)
    }

    /// A bookkeeping change with nothing to perform.
    private func update(_ runID: String, _ change: (inout RunState) -> Void) {
        guard !isClosed, let index = runs.firstIndex(where: { $0.id == runID }) else { return }
        change(&runs[index])
        runs[index].updatedAt = Date()
        save(runs[index])
    }

    private func perform(_ effects: [RunEffect], runID: String) {
        for effect in effects {
            switch effect {
            case .startAgent(let node, _): startAgent(runID, node)
            case .runCheck(let node): runCheck(runID, node)
            case .runGit(let node, let action): runGit(runID, node, action)
            case .startChildren(let node): startChildren(runID, node)
            case .waitForPerson(let node): waiting(runID, node)
            case .approvedByAutopilot(let node): approvedByAutopilot(runID, node)
            case .finished(let status): finished(runID, status)
            }
        }
    }

    private func stop(_ runID: String, _ nodeID: String, _ reason: String, detail: String? = nil) {
        Log.warning("Run \(runID) stopped at \(nodeID): \(reason)")
        mutate(runID) { run, machine in machine.stop(at: nodeID, reason: reason, detail: detail, in: &run) }
    }

    // MARK: Agent steps

    private func startAgent(_ runID: String, _ nodeID: String) {
        guard let board, let run = run(runID), let workflow = workspace.workflow(run.workflowID),
              let node = workflow.node(nodeID), let item = workspace.item(run.itemID) else { return }
        // A step that waited (for a sizing look, a hold or a console) runs from here, so one whose item got a size
        // meanwhile finishes as skipped; each wait below marks it queued again.
        if run.node(nodeID).status == .queued { update(runID) { $0.nodes[nodeID]?.status = .running } }
        if let skipped = StepSkip.record(for: node, round: run.node(nodeID).round, item: item,
                                         role: workspace.role(node.role), project: workspace.config) {
            mutate(runID) { run, machine in machine.finish(skipped, in: &run) }
            return
        }
        // Over a spending limit: the step waits, queued, until a person allows more.
        if let hold = run.hold ?? spendingHold(for: run) {
            update(runID) {
                $0.nodes[nodeID]?.status = .queued
                $0.log("Held: \(hold.message)", node: nodeID)
            }
            if run.hold == nil { self.hold(runID, hold) }
            board.runsChanged()
            return
        }
        // An item with no size gets one from a quick look first, so a small one skips the steps it doesn't need.
        if sizingWaits.needsLook(item: item, workflow: workflow, run: run) {
            waitForSizing(runID, nodeID, item: item)
            return
        }
        let busy = runs.reduce(0) { total, other in
            let workflow = workspace.workflow(other.workflowID)
            return total + other.nodes.filter { id, state in
                state.status == .running && workflow?.node(id)?.kind == .agent && !(other.id == runID && id == nodeID)
            }.count
        }
        if busy >= max(1, workspace.config.concurrency) {
            update(runID) {
                $0.nodes[nodeID]?.status = .queued
                $0.log("Waiting for a free console (the limit is \(self.workspace.config.concurrency))", node: nodeID)
            }
            queue.append((runID, nodeID))
            board.runsChanged()
            return
        }

        let workdir: String
        do {
            workdir = try self.workdir(for: node, runID: runID)
        } catch {
            stop(runID, nodeID, error.localizedDescription)
            return
        }

        let machine = WorkflowMachine(workflow: workflow, roles: workspace.roles)
        let stepTitle = machine.title(node)
        let current = self.run(runID) ?? run
        let state = current.node(nodeID)
        let earlier = current.records.suffix(12).map { record in
            "\(workflow.node(record.node).map(machine.title) ?? record.node) (\(record.verdict)\(record.round > 1 ? ", round \(record.round)" : "")): \(record.summary)"
        }
        let backlog = workspace.items.filter { $0.parent == item.id }.map { "\($0.kind.rawValue): \($0.title)" }
        let packs = KnowledgePacks.folders(role: workspace.role(node.role),
                                           components: KnowledgePacks.components(of: node, item: item, in: workspace.config),
                                           in: workspace.config)
        let map = codeMap(for: workdir, runID: runID)
        let context = StepPrompt.Context(project: workspace.config, item: item, workflow: workflow, node: node,
                                         role: workspace.role(node.role), run: current, stepTitle: stepTitle,
                                         workdir: workdir, earlier: earlier, backlog: backlog, packs: packs,
                                         codeMap: map.map { CodeMap.summary(of: $0.text) }, codeMapFile: map.flatMap { $0.file.isEmpty ? nil : $0.file },
                                         screenshotsFolder: screenshotsFolder(runID).path)
        let file = taskFile(runID, nodeID, round: state.round)
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try StepPrompt.task(context).write(to: file, atomically: true, encoding: .utf8)
        } catch {
            stop(runID, nodeID, "Couldn't write the task for \(stepTitle): \(error.localizedDescription)")
            return
        }
        let message = StepPrompt.message(taskFile: file.path)

        if let id = state.tileID, let tile = board.tile(id: id), tile.isRunning {
            if node.session == .resume, tile.canReceiveMessages, tile.status != .working {
                deliver(message, to: tile)
            } else {
                pendingMessages[tile.id] = message
                tile.restart(newSession: node.session == .fresh)
            }
        } else {
            let made = board.makeRunConsole(runID: runID, nodeID: nodeID, name: stepTitle, workdir: workdir,
                                            teamName: "\(item.kind.title): \(item.title)", teamID: current.teamID)
            pendingMessages[made.tile.id] = message
            update(runID) {
                $0.nodes[nodeID]?.tileID = made.tile.id
                $0.teamID = made.teamID
            }
        }
        scheduleTimeout(runID, nodeID, round: state.round, minutes: node.timeout ?? 90)
    }

    /// Holds a step while a quick look sizes its item: one look per item, however many steps wait for it.
    private func waitForSizing(_ runID: String, _ nodeID: String, item: WorkItem) {
        // Queued again even when it was waiting already (something started it meanwhile), so it starts once the
        // look is back.
        var startLook = false
        update(runID) { startLook = self.sizingWaits.hold(&$0, node: nodeID, item: item) }
        board?.runsChanged()
        guard startLook else { return }
        if let refusal = board?.checkDailySpending(for: "Sizing \(item.title)") {
            finishSizing(item.id, nil, because: refusal)
            return
        }
        let arguments = ["claude"] + ItemSizing.arguments(prompt: ItemSizing.prompt(item: item, project: workspace.config))
            + DesignerModel.leanArguments()
        let environment = AgentLauncher.baseEnvironment()
        let folder = workspace.root.path
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let output = ProcessRunner.run("/usr/bin/env", arguments, in: folder, environment: environment, timeout: ItemSizing.timeout)
            DispatchQueue.main.async {
                guard let self, !self.isClosed else { return }
                if let cost = Spending.resultCost(output.output) { self.board?.spending.add(cost, for: "Sizing \(item.title)") }
                let result = ItemSizing.parse(output.output, project: self.workspace.config)
                let why = output.status == -2 ? "it took longer than \(Int(ItemSizing.timeout)) seconds"
                    : output.succeeded ? "its answer couldn't be read" : "claude exited with status \(output.status)"
                if result == nil { Log.warning("Sizing \(item.id) failed, \(why): \(String(output.combined.suffix(300)))") }
                self.finishSizing(item.id, result, because: why)
            }
        }
    }

    /// The look is back, or couldn't be had: the item gets the size when it still has none, and the steps that
    /// waited start (sized, or as before: their first step decides).
    private func finishSizing(_ itemID: String, _ result: ItemSizing.Result?, because failure: String) {
        let waiting = sizingWaits.release(itemID)
        var note = "Couldn't size it with a quick look (\(failure)); its first step decides"
        if let result, var item = workspace.item(itemID) {
            if let size = item.size {
                note = "Kept the size it was given meanwhile (\(size.rawValue)); the quick look said \(result.size.rawValue)"
            } else {
                item.size = result.size
                let components = item.components.isEmpty ? result.components : []
                if !components.isEmpty { item.components = components }
                do {
                    try workspace.save(item)
                    note = "Sized \(result.size.rawValue) by a quick look"
                        + (components.isEmpty ? "" : ", touching \(components.joined(separator: ", "))")
                        + (result.reason.isEmpty ? "" : ": \(result.reason)")
                } catch {
                    Log.warning("Couldn't save the size of \(itemID): \(error.localizedDescription)")
                    note = "Couldn't save the size a quick look gave (\(error.localizedDescription)); its first step decides"
                }
            }
        }
        for (runID, nodeID) in waiting.map({ ($0.run, $0.node) }) {
            guard let run = run(runID), !run.status.isFinished, run.node(nodeID).status == .queued else { continue }
            update(runID) { $0.log(note, node: nodeID) }
            startAgent(runID, nodeID)
        }
        board?.runsChanged()
        dequeue()
    }

    private func stepEnded(_ runID: String, _ nodeID: String, tile: TileView) {
        guard let run = run(runID), let workflow = workspace.workflow(run.workflowID), let node = workflow.node(nodeID),
              run.node(nodeID).status == .running, run.node(nodeID).tileID == tile.id else { return }
        let verdicts = node.verdicts(role: workspace.role(node.role))
        let message = HookBridge.shared.lastMessage(console: tile.consoleTag) ?? ""
        let stepTitle = title(of: nodeID, in: run)
        guard let parsed = VerdictParser.parse(message, allowed: verdicts) else {
            // Interrupted for spending: the step carries on when a person allows more.
            if run.hold != nil { return }
            if run.node(nodeID).nudged {
                stop(runID, nodeID, "\(stepTitle) finished without a verdict", detail: String(message.suffix(1_500)))
            } else {
                update(runID) {
                    $0.nodes[nodeID]?.nudged = true
                    $0.log("\(stepTitle) ended without a verdict; asking once more", node: nodeID)
                }
                deliver(StepPrompt.nudge(taskFile: taskFile(runID, nodeID, round: run.node(nodeID).round).path, verdicts: verdicts), to: tile)
            }
            return
        }
        if !parsed.items.isEmpty { addProposedItems(parsed.items, from: run) }
        if !parsed.components.isEmpty { setComponents(parsed.components, from: run, node: nodeID) }
        if let size = parsed.size { setSize(size, from: run, node: nodeID) }
        let record = StepRecord(node: nodeID, round: run.node(nodeID).round, verdict: parsed.verdict, summary: parsed.summary,
                                findings: parsed.findings, artifacts: parsed.artifacts, startedAt: run.node(nodeID).startedAt)
        mutate(runID) { run, machine in machine.finish(record, in: &run) }
        dequeue()
    }

    /// Types a message and makes sure Claude took it: text typed while a console is still starting can be
    /// lost, so with no prompt event after 10 seconds it presses Return (the text may be sitting in the
    /// input), then types the message again, up to three times.
    private func deliver(_ message: String, to tile: TileView, after delay: TimeInterval = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak tile] in
            guard let self, !self.isClosed, let tile, tile.isRunning else { return }
            let attempt = (self.unconfirmed[tile.id]?.attempt ?? 0) + 1
            self.unconfirmed[tile.id] = (message, attempt)
            tile.sendMessage(message)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak tile] in
                guard let self, let tile, self.unconfirmed[tile.id]?.attempt == attempt, tile.isRunning, tile.status != .working else { return }
                tile.sendReturn()
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self, weak tile] in
                    guard let self, let tile, self.unconfirmed[tile.id]?.attempt == attempt, tile.status != .working else { return }
                    if attempt < 3 {
                        self.deliver(message, to: tile)
                    } else {
                        self.unconfirmed[tile.id] = nil
                        if let runID = tile.runID, let nodeID = tile.nodeID, let run = self.run(runID), run.node(nodeID).status == .running {
                            let name = self.title(of: nodeID, in: run)
                            Log.warning("Run \(runID): \(name) didn't take its task after 3 tries; \(tile.screenDiagnosis())")
                            if self.restartOnce(runID, nodeID, tile: tile, why: "\(name) wasn't taking messages", message: message) { return }
                            self.stop(runID, nodeID, "\(name) isn't taking messages; check its console")
                        }
                    }
                }
            }
        }
    }

    /// Saves the components a step said the item changes, when the item didn't name any.
    private func setComponents(_ named: [String], from run: RunState, node nodeID: String) {
        guard var item = workspace.item(run.itemID), item.components.isEmpty else { return }
        var seen = Set<String>()
        let known = named.map { Slug.make($0) }.filter { workspace.config.component($0) != nil && seen.insert($0).inserted }
        guard !known.isEmpty else { return }
        item.components = known
        guard Log.attempt("Couldn't save the components of \(item.id)", { try workspace.save(item) }) != nil else { return }
        update(run.id) { $0.log("This \(item.kind.rawValue) changes \(known.joined(separator: ", "))", node: nodeID) }
    }

    /// Adds the backlog a step proposed (skipping items it already has), then records which items wait for which.
    /// The code map of the run's worktree that holds `workdir`, written to the run's folder for the agent to read in
    /// full. Made fresh for each step, so it matches the branch as it is.
    private func codeMap(for workdir: String, runID: String) -> (text: String, file: String)? {
        guard let run = run(runID),
              let (repo, worktree) = run.worktrees.first(where: { workdir == $0.value || workdir.hasPrefix($0.value + "/") }) else { return nil }
        let realRepo = URL(fileURLWithPath: repo).resolvingSymlinksInPath().path
        let components = workspace.config.components.compactMap { component -> (id: String, kind: String, path: String)? in
            let folder = workspace.root.appendingPathComponent(component.path).standardizedFileURL.resolvingSymlinksInPath().path
            guard folder == realRepo || folder.hasPrefix(realRepo + "/") else { return nil }
            let relative = String(folder.dropFirst(realRepo.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return (component.id, component.kind, relative.isEmpty ? "." : relative)
        }
        let text = CodeMap.make(root: worktree, components: components, main: workspace.config.main)
        let file = folder(runID).appendingPathComponent("codemap.md")
        guard Log.attempt("Couldn't write the code map for \(runID)", { try text.write(to: file, atomically: true, encoding: .utf8) }) != nil
        else { return (text, "") }
        return (text, file.path)
    }

    /// Where a run's reviewers keep their screenshots (inside the run's folder, which its agents may write to).
    func screenshotsFolder(_ runID: String) -> URL {
        folder(runID).appendingPathComponent("screenshots", isDirectory: true)
    }

    /// A run's screenshots, newest first.
    func screenshots(of runID: String) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: screenshotsFolder(runID), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func modified(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        return files.filter { ["png", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }.sorted { modified($0) > modified($1) }
    }

    /// Saves the size a step gave the item, when it had none.
    private func setSize(_ size: ItemSize, from run: RunState, node nodeID: String) {
        guard var item = workspace.item(run.itemID), item.size == nil else { return }
        item.size = size
        guard Log.attempt("Couldn't save the size of \(item.id)", { try workspace.save(item) }) != nil else { return }
        update(run.id) { $0.log("This \(item.kind.rawValue) is \(size.rawValue)", node: nodeID) }
    }

    private func addProposedItems(_ proposed: [ProposedItem], from run: RunState) {
        let siblings = workspace.items.filter { $0.parent == run.itemID }
        var ids: [String] = []
        var created: [WorkItem] = []
        let start = Date()
        for (index, item) in proposed.enumerated() {
            if let existing = siblings.first(where: { $0.title == item.title }) {
                ids.append(existing.id)
            } else if let added = Log.attempt("Couldn't add the backlog item \(item.title)", {
                try workspace.addItem(kind: item.kind, title: item.title, body: item.body, priority: item.priority, size: item.size,
                                      components: item.components, parent: run.itemID, created: start.addingTimeInterval(Double(index)))
            }) {
                ids.append(added.id)
                created.append(added)
            } else {
                ids.append("")
            }
        }
        let dependencies = Backlog.dependencies(of: proposed, ids: ids, existing: siblings)
        for (id, needs) in zip(ids, dependencies) where !needs.isEmpty {
            guard var item = created.first(where: { $0.id == id }) else { continue }
            item.dependsOn = needs.filter { !$0.isEmpty }
            Log.attempt("Couldn't save what \(item.title) depends on") { try workspace.save(item) }
        }
        let waiting = dependencies.filter { !$0.isEmpty }.count
        update(run.id) {
            $0.log("Added \(created.count) backlog item\(created.count == 1 ? "" : "s")\(waiting > 0 ? "; \(waiting) wait for others" : "")")
        }
    }

    private func dequeue() {
        while let next = queue.first {
            guard let run = run(next.run), !run.status.isFinished, run.node(next.node).status == .queued else {
                queue.removeFirst()
                continue
            }
            queue.removeFirst()
            startAgent(next.run, next.node)
            // Back in the queue means there's no free console yet. (A step held for spending is queued too,
            // but outside the queue, so the steps behind it still start.)
            if queue.contains(where: { $0.run == next.run && $0.node == next.node }) { break }
        }
    }

    private func scheduleTimeout(_ runID: String, _ nodeID: String, round: Int, minutes: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(minutes) * 60) { [weak self] in
            guard let self, !self.isClosed, let run = self.run(runID), run.node(nodeID).status == .running,
                  run.node(nodeID).round == round else { return }
            // Don't cut off a step paused for spending, or an agent still working or waiting on a permission prompt.
            if run.hold != nil {
                self.scheduleTimeout(runID, nodeID, round: round, minutes: 15)
                return
            }
            if let id = run.node(nodeID).tileID, let tile = self.board?.tile(id: id), [.working, .needsYou].contains(tile.status) {
                self.scheduleTimeout(runID, nodeID, round: round, minutes: 15)
                return
            }
            self.stop(runID, nodeID, "\(self.title(of: nodeID, in: run)) didn't finish within \(minutes) minutes")
        }
    }

    // MARK: Closing and names

    /// Another project was opened: this one's runs pause where they are. Their state on disk is left as it was,
    /// so opening the project again picks them up (`boardRestored`).
    func close() {
        guard !isClosed else { return }
        isClosed = true
        board = nil
        queue = []
        pendingMessages = [:]
        unconfirmed = [:]
        mergingRepositories = []
        waitingMerges = []
        Log.info("Closed the runs of \(workspace.root.path) (\(activeRuns.count) in progress)")
    }

    /// A run ID and branch nothing else uses. Two backlog items whose titles start alike can start in the same
    /// second, and an old run's branch could otherwise be picked up again.
    private func uniqueNames(for item: WorkItem) -> (id: String, branch: String) {
        let baseID = RunState.newID(for: item)
        let baseBranch = RunState.branchName(for: item, runID: baseID)
        let repositories = Set(workspace.folders.compactMap(RunGit.repositoryRoot))
        var suffix = ""
        var number = 1
        func taken() -> Bool {
            let id = baseID + suffix
            let branch = baseBranch + suffix
            return runs.contains { $0.id == id || $0.branch == branch }
                || FileManager.default.fileExists(atPath: folder(id).path)
                || repositories.contains { RunGit.branchExists(branch, in: $0) }
        }
        while taken() {
            number += 1
            suffix = "-\(number)"
        }
        return (baseID + suffix, baseBranch + suffix)
    }

    // MARK: Spending

    /// What a step's console spent: added to its run, which pauses once it reaches its limit.
    func spent(_ amount: Double, by tile: TileView) {
        guard let runID = tile.runID, let run = run(runID) else { return }
        update(runID) { $0.add(spent: amount, node: tile.nodeID) }
        if !run.status.isFinished, run.hold == nil, let hold = spendingHold(for: self.run(runID) ?? run) { self.hold(runID, hold) }
    }

    /// The run's own limit: what a person allowed, or the standard one.
    func limit(of run: RunState) -> Double? {
        run.allowance ?? board?.spending.limits.perRun
    }

    /// Why the run may not spend more, or nil when it may.
    private func spendingHold(for run: RunState) -> SpendingHold? {
        guard let spending = board?.spending else { return nil }
        let spent = run.spent ?? 0
        if let limit = limit(of: run), spent >= limit {
            return SpendingHold(message: "This run has spent \(Spending.dollars(spent)), reaching its \(Spending.dollars(limit)) limit", daily: false)
        }
        if spending.overDailyLimit {
            return SpendingHold(message: "AgentBoard reached today's spending limit (\(spending.todaySummary))", daily: true)
        }
        if let board, run.planOverride.map({ $0 <= Date() }) ?? true,
           let (message, until) = spending.planHold(account: board.currentAccountFolder) {
            return SpendingHold(message: message, daily: false, until: until)
        }
        return nil
    }

    /// Stops the run starting agent steps, interrupts the ones working, and tells the person.
    private func hold(_ runID: String, _ hold: SpendingHold) {
        guard let run = run(runID), !run.status.isFinished else { return }
        update(runID) {
            $0.hold = hold
            $0.log("Paused: \(hold.message)")
        }
        Log.warning("Run \(runID) paused: \(hold.message)")
        if let until = hold.until {
            // A usage limit: steps already working finish (stopping them would waste their work), no new step
            // starts, and the run carries on once the limit resets.
            liftPlanHolds(at: until)
        } else {
            for state in run.nodes.values where state.status == .running {
                if let id = state.tileID, let tile = board?.tile(id: id) { tile.pause() }
            }
        }
        board?.runsChanged()
        if let item = workspace.item(run.itemID) { board?.runNeedsYou(run: run, item: item, message: hold.message) }
    }

    /// Today's limit was reached: every active run pauses.
    func holdForDailyLimit() {
        for run in activeRuns where run.hold == nil {
            if let hold = spendingHold(for: run) { self.hold(run.id, hold) }
        }
    }

    /// The person changed the limits: runs held by a limit that no longer applies carry on.
    func spendingLimitsChanged() {
        for run in activeRuns where run.hold != nil && spendingHold(for: run) == nil { resume(run.id) }
    }

    /// Plan usage or the plan limit changed: runs past the limit hold new steps; held runs that are clear carry on.
    func planUsageChanged() {
        for run in activeRuns {
            if run.hold == nil {
                if let hold = spendingHold(for: run), hold.until != nil { self.hold(run.id, hold) }
            } else if run.hold?.until != nil, spendingHold(for: run) == nil {
                resume(run.id)
            }
        }
    }

    /// At `date` (a limit's reset), runs held for it carry on.
    private func liftPlanHolds(at date: Date) {
        let delay = max(5, date.timeIntervalSinceNow + 30)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.isClosed else { return }
            for run in self.activeRuns where (run.hold?.until).map({ $0 <= Date() }) ?? false {
                // Usage reported before the reset is out of date now; resume() checks the limits again.
                self.update(run.id) { $0.hold?.until = nil }
                self.resume(run.id)
            }
        }
    }

    /// A step's turn ended on an API error. A usage limit holds the run until it resets, and then the step picks
    /// up where it was; a passing error (an overloaded API) is retried a few times; anything else needs you.
    private func stepFailed(_ runID: String, _ nodeID: String, tile: TileView, error: String) {
        guard let run = run(runID), run.node(nodeID).status == .running, run.node(nodeID).tileID == tile.id else { return }
        let message = HookBridge.shared.lastMessage(console: tile.consoleTag) ?? error
        let stepTitle = title(of: nodeID, in: run)
        Log.warning("Run \(runID): \(stepTitle) ended on an API error (\(error)): \(message)")
        switch APIFailure.kind(of: error) {
        case .limit:
            let until = APIFailure.resetTime(in: message, after: Date())
                ?? board.flatMap { $0.spending.usage[$0.currentAccountFolder]?.over(0)?.window.resetsAt }
                ?? Date().addingTimeInterval(30 * 60)
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            formatter.dateStyle = Calendar.current.isDateInToday(until) ? .none : .short
            update(runID) { $0.log("\(stepTitle) hit Claude's usage limit: \(message)", node: nodeID) }
            hold(runID, SpendingHold(message: "\(stepTitle) hit Claude's usage limit; the run carries on after it resets, at \(formatter.string(from: until))",
                                     daily: false, until: until))
        case .transient:
            // Outages can last a while and there's nothing a person could do sooner, so it keeps trying, further
            // apart each time, for about an hour.
            let attempt = (run.node(nodeID).apiRetries ?? 0) + 1
            guard attempt <= Self.apiRetryMinutes.count else {
                stop(runID, nodeID, "\(stepTitle) kept failing on Claude's side for an hour: \(message)")
                return
            }
            let minutes = Self.apiRetryMinutes[attempt - 1]
            update(runID) {
                $0.nodes[nodeID]?.apiRetries = attempt
                $0.log("\(stepTitle) hit an API error (\(message)); trying again in \(minutes) minute\(minutes == 1 ? "" : "s")", node: nodeID)
            }
            let round = run.node(nodeID).round
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(minutes) * 60) { [weak self, weak tile] in
                guard let self, !self.isClosed, let tile, let run = self.run(runID), run.hold == nil,
                      run.node(nodeID).status == .running, run.node(nodeID).round == round else { return }
                self.deliver(StepPrompt.resume(taskFile: self.taskFile(runID, nodeID, round: round).path,
                                               because: "Your last turn ended on an API error"), to: tile)
            }
        case .needsPerson:
            stop(runID, nodeID, "\(stepTitle) couldn't go on: \(message)")
        }
    }

    /// Minutes between tries after a passing API error (an overloaded or failing API).
    private static let apiRetryMinutes = [1, 2, 5, 10, 20, 30]

    /// Starts a step's console again, resuming its conversation, and sends it `message` once it's up: the first
    /// time this round's console exits or stops taking messages. False when it already had its one restart.
    private func restartOnce(_ runID: String, _ nodeID: String, tile: TileView, why: String, message: String) -> Bool {
        guard let run = run(runID), run.hold == nil, (run.node(nodeID).restarts ?? 0) < 1 else { return false }
        update(runID) {
            $0.nodes[nodeID]?.restarts = (run.node(nodeID).restarts ?? 0) + 1
            $0.log("\(why); starting its console again", node: nodeID)
        }
        Log.warning("Run \(runID): \(why); restarting the console once")
        pendingMessages[tile.id] = message
        tile.restart(newSession: false)
        return true
    }

    /// What "continue" does for a held run, as a button title.
    func continueTitle(for run: RunState) -> String {
        if run.hold?.until != nil { return "Continue Anyway" }
        guard let spending = board?.spending else { return "Continue" }
        if let limit = limit(of: run), (run.spent ?? 0) >= limit {
            return "Allow \(Spending.dollars(spending.limits.perRun ?? limit)) More"
        }
        if spending.overDailyLimit, let perDay = spending.limits.perDay, let allowance = spending.dailyAllowance {
            return "Raise Today's Limit to \(Spending.dollars(allowance + perDay))"
        }
        return "Continue"
    }

    /// Lets a held run spend again: another run limit from what it has spent, and one more daily limit today
    /// if that was reached. Other runs held only by today's limit carry on too.
    func continueSpending(_ runID: String) {
        guard let run = run(runID), let current = run.hold, let spending = board?.spending else { return }
        // Past a plan limit: the person takes the risk until the limit resets.
        if let until = current.until {
            update(runID) { $0.planOverride = until }
            Log.info("Run \(runID) carries on past the plan limit until \(until)")
        }
        let spent = run.spent ?? 0
        if let limit = limit(of: run), spent >= limit {
            let allowance = spent + (spending.limits.perRun ?? limit)
            update(runID) { $0.allowance = allowance }
            Log.info("Run \(runID) may now spend up to \(Spending.dollars(allowance))")
        }
        // Raising today's limit releases the other runs it held, through spendingLimitsChanged.
        if spending.overDailyLimit { spending.raiseToday() }
        if self.run(runID)?.hold != nil { resume(runID) }
    }

    /// Clears a hold: interrupted steps carry on where they were, and held steps start.
    private func resume(_ runID: String) {
        guard let run = run(runID), run.hold != nil else { return }
        if let hold = spendingHold(for: run) {
            update(runID) { $0.hold = hold }
            if let until = hold.until { liftPlanHolds(at: until) }
            return
        }
        update(runID) {
            $0.hold = nil
            $0.log("Continued\(self.limit(of: run).map { "; this run may spend up to \(Spending.dollars($0))" } ?? "")")
        }
        board?.runsChanged()
        guard let workflow = workspace.workflow(run.workflowID) else { return }
        for (nodeID, state) in run.nodes.sorted(by: { $0.key < $1.key }) where workflow.node(nodeID)?.kind == .agent {
            switch state.status {
            case .running:
                // Interrupted (paused), or reopened after a relaunch while held.
                if let id = state.tileID, let tile = board?.tile(id: id), tile.isRunning,
                   [.paused, .idle, .done].contains(tile.status) {
                    resumeAfterRelaunch.remove(tile.id)
                    deliver(StepPrompt.resume(taskFile: taskFile(runID, nodeID, round: state.round).path,
                                              because: "You were paused while the run waited for more spending to be allowed"), to: tile)
                }
            case .queued where !queue.contains(where: { $0.run == runID && $0.node == nodeID }):
                startAgent(runID, nodeID)
            default:
                break
            }
        }
    }

    // MARK: Where steps work

    /// The step's folder inside the run's worktree of the repository that holds its component.
    private func workdir(for node: WorkflowNode, runID: String) throws -> String {
        let folder: URL
        if let component = workspace.config.component(node.component) {
            folder = workspace.root.appendingPathComponent(component.path)
        } else {
            folder = workspace.root
        }
        let path = folder.standardizedFileURL.resolvingSymlinksInPath().path
        guard let repo = RunGit.repositoryRoot(of: path) else {
            throw WorkflowError("\(path) isn't in a git repository", needsGit: true)
        }
        let worktree = try worktree(repo: repo, runID: runID)
        let realRepo = URL(fileURLWithPath: repo).resolvingSymlinksInPath().path
        let relative = path.hasPrefix(realRepo) ? String(path.dropFirst(realRepo.count)) : ""
        // A component folder that doesn't exist yet starts empty on the run's branch.
        try FileManager.default.createDirectory(atPath: worktree + relative, withIntermediateDirectories: true)
        return worktree + relative
    }

    private func worktree(repo: String, runID: String) throws -> String {
        guard let run = run(runID) else { throw WorkflowError("The run is gone") }
        if let existing = run.worktrees[repo], FileManager.default.fileExists(atPath: existing) { return existing }
        let path = WorktreeSweep.defaultRoot + "/\((repo as NSString).lastPathComponent)/\(runID)"
        let isNew = !FileManager.default.fileExists(atPath: path)
        let made = try RunGit.worktree(repo: repo, branch: run.branch, base: workspace.config.main, at: path)
        // Dependencies come along from your checkout (as clones), so agents and checks don't start from nothing.
        let realRepo = URL(fileURLWithPath: repo).resolvingSymlinksInPath().path
        let componentPaths = workspace.config.components.compactMap { component -> String? in
            let folder = workspace.root.appendingPathComponent(component.path).standardizedFileURL.resolvingSymlinksInPath().path
            guard folder == realRepo || folder.hasPrefix(realRepo + "/") else { return nil }
            return String(folder.dropFirst(realRepo.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        let primed = isNew ? WarmWorktree.prime(made, from: repo, componentPaths: componentPaths) : []
        update(runID) {
            $0.worktrees[repo] = made
            $0.log("Working on branch \(run.branch) in \(made)")
            if !primed.isEmpty { $0.log("Brought \(primed.joined(separator: ", ")) over from your checkout") }
        }
        return made
    }

    // MARK: Checks, git and sub-runs

    /// A project that started without components, like a small idea built from nothing, gets them from what the run
    /// built, so its checks have commands to run and later steps know the parts.
    private func adoptBuiltComponents(_ runID: String) {
        let project = workspace.root.resolvingSymlinksInPath().path
        guard let run = run(runID), let repo = RunGit.repositoryRoot(of: project), let worktree = run.worktrees[repo] else { return }
        // Where the project sits in its repository, the way workdir(for:) finds a component's folder.
        let realRepo = URL(fileURLWithPath: repo).resolvingSymlinksInPath().path
        let inside = project.hasPrefix(realRepo + "/") ? String(project.dropFirst(realRepo.count + 1)) : ""
        let root = URL(fileURLWithPath: worktree)
        let found = ComponentDetector.detect(in: inside.isEmpty ? root : root.appendingPathComponent(inside))
        guard !found.isEmpty else { return }
        if Log.attempt("Couldn't save the components the build made", { try workspace.adoptComponents(found) }) != nil {
            let names = found.map { "\($0.id) (\($0.stack.isEmpty ? $0.kind : $0.stack))" }.joined(separator: ", ")
            update(runID) { $0.log("Found what the build made: \(names)") }
            Log.info("Run \(runID): the project's components are now \(names)")
        }
    }

    private func runCheck(_ runID: String, _ nodeID: String) {
        guard let run = run(runID), let node = workspace.workflow(run.workflowID)?.node(nodeID) else { return }
        var checks: [(directory: String, name: String, command: String)] = []
        do {
            if !node.run.isEmpty {
                let directory = try workdir(for: node, runID: runID)
                checks = node.run.map { (directory, "", $0) }
            } else {
                if workspace.config.components.isEmpty { adoptBuiltComponents(runID) }
                let components = workspace.config.component(node.component).map { [$0] } ?? workspace.config.components
                for component in components where !component.checks.isEmpty {
                    let directory = try workdir(for: WorkflowNode(id: nodeID, kind: .check, component: component.id), runID: runID)
                    checks += component.checks.map { (directory, $0.name, $0.value) }
                }
            }
        } catch {
            stop(runID, nodeID, error.localizedDescription)
            return
        }
        let round = run.node(nodeID).round
        var environment = AgentLauncher.baseEnvironment()
        let packBins = KnowledgePacks.binFolders(workspace.config.packs.map(\.value))
        environment["PATH"] = KnowledgePacks.path(environment["PATH"], adding: packBins)
        let shell = AgentLauncher.shell
        // Installs whose lockfiles haven't changed since they last succeeded here are left out.
        let plan = WarmWorktree.plan(checks, installed: self.run(runID)?.installed ?? [:])
        let commands = plan.commands
        // With nothing to run, the step passes, but says so instead of claiming checks passed.
        if checks.isEmpty {
            Log.warning("Run \(runID): \(nodeID) has no check commands, so nothing ran")
        }
        let summary = checks.isEmpty ? "Nothing ran: no check commands are set for this step or its components (Project settings)" : nil
        // A step that ran every component's checks vouches for the commits it ran on, so the merge needn't run them
        // again unless the code changes.
        let coversAll = node.run.isEmpty && node.component == nil && !checks.isEmpty
        let worktrees = self.run(runID)?.worktrees ?? [:]
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = CheckRunner.run(commands, shell: shell, environment: environment)
            let heads = coversAll && result.passed ? worktrees.compactMapValues { RunGit.head($0) } : [:]
            let installs = WarmWorktree.passedInstalls(plan, completed: result.completed)
            let output = (plan.skipped + [result.output]).filter { !$0.isEmpty }.joined(separator: "\n\n")
            DispatchQueue.main.async {
                guard let self, !self.isClosed else { return }
                if !heads.isEmpty || !installs.isEmpty {
                    self.update(runID) {
                        if !heads.isEmpty { $0.checkedCommits = ($0.checkedCommits ?? [:]).merging(heads) { $1 } }
                        if !installs.isEmpty { $0.installed = ($0.installed ?? [:]).merging(installs) { $1 } }
                    }
                }
                let record = StepRecord(node: nodeID, round: round, verdict: result.passed ? "pass" : "fail",
                                        summary: summary ?? (result.passed ? "Checks passed" : "Checks failed"), output: output)
                self.mutate(runID) { run, machine in machine.finish(record, in: &run) }
            }
        }
    }

    private func runGit(_ runID: String, _ nodeID: String, _ action: GitAction) {
        guard let run = run(runID), let item = workspace.item(run.itemID) else { return }
        let config = workspace.config
        let merging = [.merge, .localMerge, .pullRequest].contains(action)
        let repositories = Set(run.worktrees.keys)
        if merging {
            guard repositories.isDisjoint(with: mergingRepositories) else {
                if !waitingMerges.contains(where: { $0.run == runID && $0.node == nodeID }) {
                    waitingMerges.append((runID, nodeID))
                    update(runID) { $0.log("Waiting for another run to finish merging into \(config.main)", node: nodeID) }
                    board?.runsChanged()
                }
                return
            }
            mergingRepositories.formUnion(repositories)
        }
        let title = "\(item.kind.title): \(item.title)"
        let personApproved = run.approvedByPerson
        let tagName = Self.tagName(from: run)
        let round = run.node(nodeID).round
        var environment = AgentLauncher.baseEnvironment()
        environment["PATH"] = KnowledgePacks.path(environment["PATH"], adding: KnowledgePacks.binFolders(config.packs.map(\.value)))
        let shell = AgentLauncher.shell
        let worktrees = run.worktrees.sorted { $0.key < $1.key }
        // Checks run again before landing when the code changed since they last passed. A person who approved this
        // merge after it stopped takes that on.
        let checks = merging && !run.mergeApproved ? mergeChecks(for: run, item: item) : []
        let checked = run.checkedCommits ?? [:]
        let installed = run.installed ?? [:]
        let message = "\(title)\n\nAgentBoard run \(runID)"
        let known = run.pullRequests ?? [:]
        // What earlier passes of this step landed: not landed (or opened as a pull request) again.
        let landedEarlier = run.landedCommits?[nodeID] ?? [:]

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var landedNow = landedEarlier
            var notes: [String] = []
            var needsApproval: [String] = []
            var conflicts: [String] = []
            var pullRequest: String?
            // Repository → its pull request that hasn't merged yet, from earlier passes and from this one.
            var pending = known
            // Repositories whose changes reached main in this pass.
            var landed = 0
            // A pull request gh couldn't say anything about in this pass.
            var unreadable: String?
            var failure: String?
            var checkFailure: String?
            var passedAt: [String: String] = [:]
            var passedInstalls: [String: String] = [:]
            let ghAvailable = ProcessRunner.run("/usr/bin/env", ["gh", "--version"], environment: environment).succeeded
            var toLand: [(repo: String, worktree: String, name: String, pullRequest: Bool)] = []
            for (repo, worktree) in worktrees {
                let name = (repo as NSString).lastPathComponent
                do {
                    switch action {
                    case .commit:
                        try RunGit.commitAll(in: worktree, message: message)
                        notes.append("Committed in \(name)")
                    case .tag:
                        try RunGit.commitAll(in: worktree, message: message)
                        try RunGit.tag(tagName, at: config.main, repo: repo, message: title)
                        notes.append("Tagged \(tagName) in \(name)")
                    case .merge, .localMerge, .pullRequest:
                        switch MergeOutcome.action(repo: repo, head: RunGit.head(worktree), pending: pending, landed: landedEarlier) {
                        case .poll(let url):
                            // A pull request from an earlier pass lands once it has merged on GitHub, and main follows it.
                            switch RunGit.pullRequestState(url, worktree: worktree, environment: environment) {
                            case .merged:
                                try RunGit.syncMain(config.main, repo: repo, environment: environment)
                                pending[repo] = nil
                                landedNow[repo] = RunGit.head(worktree)
                                notes.append("\(url) merged into \(config.main) in \(name)")
                                landed += 1
                            case .closed:
                                pending[repo] = nil
                                throw GitFailure(MergeOutcome.closedMessage(url))
                            case .open:
                                break
                            case nil:
                                unreadable = url
                            }
                            continue
                        case .landedEarlier:
                            notes.append("\(name): merged into \(config.main) earlier in this step")
                            landed += 1
                            continue
                        case .land:
                            break
                        }
                        let usePullRequest = action == .pullRequest || (action == .merge && (config.merge == .pullRequest
                            || (config.merge == .auto && ghAvailable && RunGit.hasGitHubRemote(repo))))
                        // Bring main in first, so what's checked and merged is what main will hold.
                        let base = RunGit.updateBase(main: config.main, repo: repo, pullRequest: usePullRequest, environment: environment)
                        switch try RunGit.update(worktree: worktree, base: base, message: message) {
                        case .conflicts(let files):
                            conflicts += files.map { "\(name)/\($0)" }
                            continue
                        case .merged:
                            notes.append("Brought in the latest \(base) in \(name)")
                        case .upToDate:
                            break
                        }
                        let changed = RunGit.changedFiles(repo: repo, base: base, branch: run.branch)
                        guard !changed.isEmpty else {
                            notes.append("\(name): nothing to merge")
                            continue
                        }
                        let sensitive = changed.filter { file in config.humanReviewPaths.contains { Glob.matches(file, $0) } }
                        if !sensitive.isEmpty, !personApproved {
                            needsApproval += sensitive.map { "\(name)/\($0)" }
                            continue
                        }
                        toLand.append((repo, worktree, name, usePullRequest))
                    }
                } catch {
                    failure = "\(name): \(error.localizedDescription)"
                    break
                }
            }
            // The checks, on exactly what would land, unless they already passed on these commits.
            if failure == nil, conflicts.isEmpty, needsApproval.isEmpty, !toLand.isEmpty {
                let heads = Dictionary(uniqueKeysWithValues: toLand.map { ($0.repo, RunGit.head($0.worktree) ?? "") })
                let stale = Set(heads.filter { checked[$0.key] != $0.value }.keys)
                let plan = WarmWorktree.plan(checks.filter { stale.contains($0.repo) }.map { ($0.directory, $0.name, $0.command) },
                                             installed: installed)
                if !plan.commands.isEmpty {
                    let result = CheckRunner.run(plan.commands, shell: shell, environment: environment)
                    passedInstalls = WarmWorktree.passedInstalls(plan, completed: result.completed)
                    if result.passed {
                        passedAt = heads
                        notes.append("Checks passed on what lands")
                    } else {
                        checkFailure = (plan.skipped + [result.output]).joined(separator: "\n\n")
                    }
                } else if !plan.skipped.isEmpty {
                    passedAt = heads
                }
            }
            if failure == nil, conflicts.isEmpty, needsApproval.isEmpty, checkFailure == nil {
                for entry in toLand {
                    do {
                        if entry.pullRequest {
                            let body = "Opened by AgentBoard run \(runID).\n\n" + item.body
                            let url = try RunGit.openPullRequest(branch: run.branch, base: config.main, title: title, body: body,
                                                                 worktree: entry.worktree, environment: environment)
                            pullRequest = url
                            pending[entry.repo] = url
                            notes.append("Opened \(url) for \(entry.name)")
                        } else {
                            try RunGit.merge(branch: run.branch, into: config.main, repo: entry.repo, message: "Merge \(title)")
                            notes.append("Merged into \(config.main) in \(entry.name)")
                            landedNow[entry.repo] = RunGit.head(entry.worktree)
                            landed += 1
                        }
                    } catch {
                        failure = "\(entry.name): \(error.localizedDescription)"
                        break
                    }
                }
            }
            DispatchQueue.main.async {
                guard let self, !self.isClosed else { return }
                if merging { self.mergeFinished(repositories) }
                if !passedInstalls.isEmpty { self.update(runID) { $0.installed = ($0.installed ?? [:]).merging(passedInstalls) { $1 } } }
                // Pull requests are saved before anything else, so neither a stop nor a retry opens one twice.
                // So are the repositories that landed, so a later pass or a retry doesn't land them again.
                let outcome = MergeOutcome.of(failure: failure, needsApproval: needsApproval, conflicts: conflicts,
                                              checkFailure: checkFailure, pending: pending, landed: landed, merging: merging)
                let landedToKeep = outcome == .done ? [:] : landedNow
                if pending != known || pullRequest != nil || landedToKeep != landedEarlier {
                    self.update(runID) { state in
                        state.pullRequests = pending.isEmpty ? nil : pending
                        if let pullRequest { state.pullRequestURL = pullRequest }
                        var landedCommits = state.landedCommits ?? [:]
                        landedCommits[nodeID] = landedToKeep.isEmpty ? nil : landedToKeep
                        state.landedCommits = landedCommits.isEmpty ? nil : landedCommits
                    }
                }
                switch outcome {
                case .failed(let failure):
                    self.stop(runID, nodeID, failure)
                case .needsApproval(let files):
                    self.stop(runID, nodeID, "This change touches files that need your approval before it merges",
                              detail: files.joined(separator: "\n"))
                case .conflicts(let conflicts):
                    let record = StepRecord(node: nodeID, round: round, verdict: "conflict",
                                            summary: "The latest \(config.main) conflicts with this branch in \(conflicts.joined(separator: ", "))",
                                            output: "The merge is in progress in the run's worktree. Resolve every conflict, `git add` the files and "
                                                + "`git commit --no-edit` to finish it; then this step runs again.\n\nConflicted files:\n"
                                                + conflicts.joined(separator: "\n"))
                    self.finishGit(runID, nodeID, record)
                case .checksFailed(let checkFailure):
                    let record = StepRecord(node: nodeID, round: round, verdict: "fail",
                                            summary: "Checks failed on the merged result, before landing in \(config.main)",
                                            output: String(checkFailure.suffix(4_000)))
                    self.finishGit(runID, nodeID, record)
                case .waiting(let urls):
                    let opened = pending.filter { known[$0.key] == nil }.values.sorted()
                    if !passedAt.isEmpty {
                        self.update(runID) { $0.checkedCommits = ($0.checkedCommits ?? [:]).merging(passedAt) { $1 } }
                    }
                    // A pass that landed or opened something says what, since the step's record comes only at its end.
                    if landed > 0 || !opened.isEmpty {
                        self.update(runID) { $0.log(notes.joined(separator: "; "), node: nodeID) }
                    }
                    self.awaitPullRequests(urls, opened: opened, unreadable: unreadable, runID: runID, nodeID: nodeID,
                                           action: action, round: round)
                case .nothingToMerge:
                    self.stop(runID, nodeID, MergeOutcome.nothingToMergeMessage,
                              detail: notes.isEmpty ? nil : notes.joined(separator: "\n"))
                case .done:
                    self.pullRequestMisses[runID] = nil
                    if !passedAt.isEmpty {
                        self.update(runID) { $0.checkedCommits = ($0.checkedCommits ?? [:]).merging(passedAt) { $1 } }
                    }
                    let summary = notes.isEmpty ? "Nothing to do: no step changed any files" : notes.joined(separator: "; ")
                    self.mutate(runID) { run, machine in machine.finish(StepRecord(node: nodeID, round: round, verdict: "pass", summary: summary), in: &run) }
                }
            }
        }
    }

    /// A merge step whose pull requests are still open waits for them to merge on GitHub: it says so once for each
    /// new one, then looks again every minute. The step stays running, so a relaunch picks the wait up again. Five
    /// looks in a row that gh can't answer stop it and ask.
    private func awaitPullRequests(_ urls: [String], opened: [String], unreadable: String?, runID: String, nodeID: String,
                                   action: GitAction, round: Int) {
        if let unreadable {
            let misses = (pullRequestMisses[runID] ?? 0) + 1
            pullRequestMisses[runID] = misses
            if misses >= 5 {
                pullRequestMisses[runID] = nil
                stop(runID, nodeID, MergeOutcome.unreadableMessage(unreadable))
                return
            }
        } else {
            pullRequestMisses[runID] = nil
        }
        if !opened.isEmpty, let run = run(runID), let item = workspace.item(run.itemID) {
            update(runID) { $0.log("Waiting for \(opened.joined(separator: ", ")) to merge on GitHub; the run goes on by itself once it has", node: nodeID) }
            board?.runsChanged()
            board?.runOpenedPullRequest(run: run, item: item, url: opened[0])
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pullRequestPoll) { [weak self] in
            guard let self, !self.isClosed, let run = self.run(runID), run.status == .running || run.status == .waiting,
                  run.node(nodeID).status == .running, run.node(nodeID).round == round else { return }
            self.runGit(runID, nodeID, action)
        }
    }

    /// A git step's conflict or failure goes where the workflow sends it (a resolver, the builder); a workflow
    /// with no step for it stops and asks you, with the details.
    private func finishGit(_ runID: String, _ nodeID: String, _ record: StepRecord) {
        guard let run = run(runID), let workflow = workspace.workflow(run.workflowID) else { return }
        if EdgeCondition.firing(from: nodeID, arrivals: [record.verdict], in: workflow).isEmpty {
            stop(runID, nodeID, record.summary, detail: record.output)
        } else {
            mutate(runID) { run, machine in machine.finish(record, in: &run) }
        }
    }

    /// A merge step finished with these repositories: the next merge waiting for them starts.
    private func mergeFinished(_ repositories: Set<String>) {
        mergingRepositories.subtract(repositories)
        var waiting = waitingMerges
        waitingMerges = []
        while !waiting.isEmpty {
            let next = waiting.removeFirst()
            guard let run = run(next.run), run.node(next.node).status == .running,
                  let node = workspace.workflow(run.workflowID)?.node(next.node) else { continue }
            runGit(next.run, next.node, node.action ?? .merge)
        }
    }

    /// The commands a merge runs to check what lands: the checks of the components the item touches (every
    /// component when it names none), in the run's worktree of each one's repository. Repositories the run didn't
    /// change aren't checked.
    private func mergeChecks(for run: RunState, item: WorkItem) -> [(repo: String, directory: String, name: String, command: String)] {
        let config = workspace.config
        let touched = item.components.compactMap(config.component)
        var list: [(repo: String, directory: String, name: String, command: String)] = []
        for component in (touched.isEmpty ? config.components : touched) where !component.checks.isEmpty {
            let folder = workspace.root.appendingPathComponent(component.path).standardizedFileURL.resolvingSymlinksInPath().path
            guard let repo = RunGit.repositoryRoot(of: folder), let worktree = run.worktrees[repo] else { continue }
            let realRepo = URL(fileURLWithPath: repo).resolvingSymlinksInPath().path
            let relative = folder.hasPrefix(realRepo) ? String(folder.dropFirst(realRepo.count)) : ""
            list += component.checks.map { (repo, worktree + relative, $0.name, $0.value) }
        }
        return list
    }

    /// A semantic version mentioned by the release manager, or a dated tag.
    private static func tagName(from run: RunState) -> String {
        let text = run.records.map { $0.summary + " " + $0.artifacts.joined(separator: " ") }.joined(separator: " ")
        if let range = text.range(of: #"v?\d+\.\d+\.\d+"#, options: .regularExpression) {
            let version = String(text[range])
            return version.hasPrefix("v") ? version : "v" + version
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return "release-" + formatter.string(from: Date())
    }

    private func startChildren(_ runID: String, _ nodeID: String) {
        update(runID) { $0.nodes[nodeID]?.childRuns = [] }
        advanceChildren(runID, nodeID)
    }

    /// Starts the backlog items that are ready (every item they depend on is done), up to the node's `parallel`,
    /// and finishes the node once nothing more can start.
    private func advanceChildren(_ runID: String, _ nodeID: String) {
        let order: [ItemPriority] = [.urgent, .high, .medium, .low]
        while true {
            guard let run = run(runID), run.node(nodeID).status == .running,
                  let node = workspace.workflow(run.workflowID)?.node(nodeID) else { return }
            let children = workspace.items.filter { $0.parent == run.itemID }
                .sorted { (order.firstIndex(of: $0.priority) ?? 9, $0.created) < (order.firstIndex(of: $1.priority) ?? 9, $1.created) }
            let childRuns = run.node(nodeID).childRuns.compactMap(self.run)
            let active = childRuns.filter { !$0.status.isFinished }.count
            // Items an earlier attempt already built count as done, so a retry builds only the rest.
            let plan = Backlog.plan(children: children, started: Set(childRuns.map(\.itemID)), active: active,
                                    parallel: node.parallel ?? 1, status: { self.latestRun(for: $0)?.status },
                                    exists: { self.workspace.item($0) != nil })
            if let next = plan.start.first, let item = workspace.item(next) {
                do {
                    let child = try start(item, parentRun: runID)
                    update(runID) {
                        $0.nodes[nodeID]?.childRuns.append(child.id)
                        $0.log("Started \(item.title)", node: nodeID)
                    }
                } catch {
                    stop(runID, nodeID, "Couldn't start \(item.title): \(error.localizedDescription)")
                    return
                }
                continue
            }
            guard plan.finished else { return }
            let done = children.filter { latestRun(for: $0.id)?.status == .done }.count
            var summary = children.isEmpty ? "No backlog items" : "\(done) of \(children.count) items done"
            let blocked = plan.waiting.keys.compactMap { workspace.item($0)?.title }.sorted()
            if !blocked.isEmpty {
                summary += "; \(blocked.count) couldn't start because an item they depend on isn't done: " + blocked.joined(separator: ", ")
            }
            let record = StepRecord(node: nodeID, round: run.node(nodeID).round, verdict: done == children.count ? "pass" : "fail",
                                    summary: summary)
            mutate(runID) { run, machine in machine.finish(record, in: &run) }
            return
        }
    }

    private func waiting(_ runID: String, _ nodeID: String) {
        guard let run = run(runID), let wait = run.waiting, let item = workspace.item(run.itemID) else { return }
        board?.runNeedsYou(run: run, item: item, message: wait.message)
    }

    private func approvedByAutopilot(_ runID: String, _ nodeID: String) {
        guard let run = run(runID), let item = workspace.item(run.itemID) else { return }
        Log.info("Run \(runID): autopilot approved \(nodeID)")
        board?.runApprovedByAutopilot(run: run, item: item, gate: title(of: nodeID, in: run))
    }

    /// Autopilot was switched on or off. On, the gates runs wait at that were reached with every step before them
    /// passing approve now, as they would have on arrival.
    func autopilotChanged() {
        guard workspace.config.autopilot else { return }
        for run in runs where run.status == .waiting {
            guard let wait = run.waiting, wait.isGate, run.node(wait.node).smooth == true else { continue }
            answer(run.id, .approved, note: "Approved by autopilot")
            approvedByAutopilot(run.id, wait.node)
        }
    }

    private func finished(_ runID: String, _ status: RunStatus) {
        guard let run = run(runID) else { return }
        Log.info("Run \(runID) finished: \(status.rawValue)\(run.spent.map { ", spent \(Spending.dollars($0))" } ?? "")")
        if run.hold != nil { update(runID) { $0.hold = nil } }
        queue.removeAll { $0.run == runID }
        if status == .done {
            // Each console is a live agent process, started again at every launch, and the worktree it works in
            // can't be cleaned up while it's open. A cancelled or failed run keeps its consoles to look into.
            board?.closeRunConsoles(runID)
            board?.scheduleWorktreeSweep()
        }
        if let item = workspace.item(run.itemID) { board?.runFinished(run: run, item: item) }
        if let parentID = run.parentRun, let parent = self.run(parentID),
           let nodeID = parent.nodes.first(where: { $0.value.childRuns.contains(runID) })?.key {
            advanceChildren(parentID, nodeID)
        }
        dequeue()
    }

    // MARK: Saving

    private func folder(_ runID: String) -> URL {
        workspace.files.runsFolder.appendingPathComponent(runID, isDirectory: true)
    }

    private func save(_ run: RunState) {
        let url = folder(run.id).appendingPathComponent("state.json")
        do {
            try FileManager.default.createDirectory(at: folder(run.id), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(run).write(to: url, options: .atomic)
        } catch {
            Log.error("Couldn't save run \(run.id) to \(url.path)", error)
        }
    }

    private func loadRuns() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let folders = (try? FileManager.default.contentsOfDirectory(at: workspace.files.runsFolder, includingPropertiesForKeys: nil)) ?? []
        runs = folders.compactMap { folder in
            let state = folder.appendingPathComponent("state.json")
            guard FileManager.default.fileExists(atPath: state.path) else { return nil }
            return Log.attempt("Couldn't read the run in \(state.path)") { try decoder.decode(RunState.self, from: Data(contentsOf: state)) }
        }.sorted { $0.createdAt < $1.createdAt }
        for run in activeRuns {
            guard let workflow = workspace.workflow(run.workflowID) else { continue }
            for (nodeID, state) in run.nodes.sorted(by: { $0.key < $1.key }) {
                switch (state.status, workflow.node(nodeID)?.kind) {
                case (.running, .agent?):
                    if let tileID = state.tileID { resumeAfterRelaunch.insert(tileID) }
                case (.running, .check?), (.running, .git?), (.running, .workflow?):
                    restartAfterRelaunch.append((run.id, nodeID))
                case (.queued, _):
                    queue.append((run.id, nodeID))
                default:
                    break
                }
            }
        }
    }
}
