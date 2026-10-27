import AppKit

/// Workflow runs on the board: their consoles, notifications, and the command bar's slash commands.
extension BoardController {
    func tile(id: UUID) -> TileView? {
        tiles.first { $0.id == id }
    }

    /// A console for a run's step, placed in the run's team box (made on first use).
    func makeRunConsole(runID: String, nodeID: String, name: String, workdir: String,
                        teamName: String, teamID: UUID?) -> (tile: TileView, teamID: UUID) {
        let size = Self.defaultTileSize
        let team: TeamRecord
        if let existing = self.team(teamID) {
            team = existing
        } else {
            team = TeamRecord(id: teamID ?? UUID(), name: teamName, role: nil, colorIndex: nextTeamColor())
            teams.append(team)
        }
        let members = members(of: team.id)
        let origin: NSPoint
        if let first = members.min(by: { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }) {
            let index = members.count
            origin = NSPoint(x: first.frame.minX + CGFloat(index % 4) * (size.width + Self.gap),
                             y: first.frame.minY + CGFloat(index / 4) * (size.height + Self.gap))
        } else {
            let occupied = (tiles.map(\.frame) + teamFrames.values.map(\.frame)).reduce(NSRect.null) { $0.union($1) }
            origin = occupied.isNull ? freeSlot(for: size)
                : NSPoint(x: occupied.minX, y: occupied.maxY + Self.gap * 3 + TeamFrameView.headerHeight)
        }
        var record = TileRecord(name: uniqueName(name), cwd: workdir, frame: NSRect(origin: origin, size: size))
        record.kind = .claude
        record.teamID = team.id
        record.runID = runID
        record.nodeID = nodeID
        let tile = addTile(record)
        tile.start()
        refreshTeamFrame(team.id)
        if members.isEmpty, let frame = teamFrames[team.id] { zoomToFit(frame.frame) }
        revision += 1
        scheduleSave()
        return (tile, team.id)
    }

    func uniqueName(_ base: String) -> String {
        let taken = Set(tiles.map { mentionKey($0.name) })
        guard taken.contains(mentionKey(base)) else { return base }
        var number = 2
        while taken.contains(mentionKey("\(base) \(number)")) { number += 1 }
        return "\(base) \(number)"
    }

    func runsChanged() {
        revision += 1
        updateBadge()
    }

    func updateBadge() {
        let waiting = workspace?.runs.waitingRuns.count ?? 0
        Notifier.shared.setBadge(count: tiles.filter { $0.status == .needsYou }.count + waiting)
    }

    func runNeedsYou(run: RunState, item: WorkItem, message: String) {
        showToast("\(item.title) needs you: \(message)")
        updateBadge()
        guard !NSApp.isActive else { return }
        Notifier.shared.post(title: "\(item.title) needs you", body: message, runID: run.id)
        NSApp.requestUserAttention(.informationalRequest)
    }

    func runFinished(run: RunState, item: WorkItem) {
        let outcome: String
        switch run.status {
        case .done: outcome = run.pullRequestURL.map { "pull request \($0)" } ?? "done"
        case .cancelled: outcome = "stopped"
        default: outcome = run.status.rawValue
        }
        showToast("\(item.title): \(outcome)")
        updateBadge()
        if !NSApp.isActive { Notifier.shared.post(title: item.title, body: "The \(item.kind.rawValue) is \(outcome).", runID: run.id) }
    }

    /// Shows a run's consoles: its waiting step's console, or its team.
    func revealRun(_ runID: String) {
        guard let run = workspace?.runs.run(runID) else { return }
        showMap = false
        if let node = run.waiting?.node ?? run.activeNodes.first, let id = run.node(node).tileID, tile(id: id) != nil {
            reveal(tileID: id)
        } else if let teamID = run.teamID, let frame = teamFrames[teamID] {
            zoomToFit(frame.frame)
        }
    }

    // MARK: Slash commands

    /// `/feature …`, `/bug …` and the other item kinds start work; `/factory …` answers and manages runs.
    func runSlashCommand(_ text: String) -> Bool {
        let parts = text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let first = parts.first else { return false }
        let command = first.dropFirst().lowercased()
        let rest = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if command == "idea" {
            withWorkspace { [weak self] _ in
                self?.designerIdea = rest
                self?.mode = .items
            }
            return true
        }
        if let kind = ItemKind(rawValue: command) {
            startWork(kind, rest)
            return true
        }
        if command == "factory" {
            factory(rest)
            return true
        }
        return false
    }

    func startWork(_ kind: ItemKind, _ text: String) {
        guard !text.isEmpty else {
            showToast("Say what the \(kind.rawValue) is: /\(kind.rawValue) <description>")
            return
        }
        withWorkspace { [weak self] workspace in
            let firstLine = text.components(separatedBy: .newlines).first ?? text
            let title = String(firstLine.prefix(80))
            do {
                let item = try workspace.addItem(kind: kind, title: title, body: text.count > title.count ? text : "")
                self?.startRun(item)
            } catch {
                self?.showToast("Couldn't add the \(kind.rawValue): \(error.localizedDescription)")
            }
        }
    }

    func startRun(_ item: WorkItem) {
        guard let workspace else { return }
        do {
            let run = try workspace.runs.start(item)
            showToast("Started \(workspace.workflow(run.workflowID)?.name ?? "the workflow") for \(item.title)")
        } catch let error as WorkflowError where error.needsGit {
            Prompts.confirm(in: window, title: "Make \(workspace.root.lastPathComponent) a git repository?",
                            message: "Runs work on their own branches, so the project needs git. This runs git init and commits what's in the folder now.",
                            confirm: "Initialize Git") { [weak self] confirmed in
                guard confirmed, let self else { return }
                do {
                    try workspace.initializeGit()
                    self.startRun(item)
                } catch {
                    self.showToast(error.localizedDescription)
                }
            }
        } catch {
            showToast(error.localizedDescription)
        }
    }

    /// Runs `body` with the project's workspace, offering to set one up first.
    func withWorkspace(_ body: @escaping (ProjectWorkspace) -> Void) {
        if let workspace { return body(workspace) }
        Prompts.confirm(in: window, title: "Set up workflows in \(projectName)?",
                        message: "This adds an .agentboard folder with the built-in agents and workflows (feature, bug, idea, chore, release, hotfix and spike) and finds your project's test, lint and build commands. You can edit all of it.",
                        confirm: "Set Up") { [weak self] confirmed in
            guard confirmed, let self else { return }
            do {
                let workspace = try ProjectWorkspace.setUp(self.projectPath)
                workspace.runs.board = self
                self.workspace = workspace
                self.revision += 1
                body(workspace)
            } catch {
                self.showToast("Couldn't set up workflows: \(error.localizedDescription)")
            }
        }
    }

    func factory(_ text: String) {
        guard let workspace else {
            showToast("No workflows here yet: /feature, /bug or /idea will offer to set them up")
            return
        }
        let words = text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        let action = words.first.map { $0.lowercased() } ?? "status"
        let rest = words.count > 1 ? String(words[1]) : ""
        switch action {
        case "status":
            showToast(statusSummary())
        case "approve", "reject", "back", "cancel":
            let candidates = action == "cancel" ? workspace.runs.activeRuns : workspace.runs.waitingRuns
            guard let (run, note) = pickRun(candidates, rest) else { return }
            switch action {
            case "approve": workspace.runs.answer(run.id, .approved, note: note)
            case "reject": workspace.runs.answer(run.id, .rejected, note: note)
            case "back": workspace.runs.answer(run.id, .sentBack, note: note)
            default: workspace.runs.cancel(run.id)
            }
        default:
            showToast("Try /factory status, approve, reject, back or cancel")
        }
    }

    func statusSummary() -> String {
        guard let workspace else { return "No workflows here yet" }
        let active = workspace.runs.activeRuns
        guard !active.isEmpty else { return "No runs in progress" }
        return active.map { run in
            let title = workspace.item(run.itemID)?.title ?? run.itemID
            if let wait = run.waiting { return "\(title): waiting for you (\(wait.message))" }
            let steps = run.activeNodes.map { workspace.runs.title(of: $0, in: run) }
            return "\(title): \(steps.isEmpty ? "starting" : steps.joined(separator: ", "))"
        }.joined(separator: " · ")
    }

    /// The run a `/factory` command means: named ("name: note" or a name), or the only candidate.
    private func pickRun(_ candidates: [RunState], _ text: String) -> (RunState, String?)? {
        guard !candidates.isEmpty else {
            showToast("Nothing is waiting for you")
            return nil
        }
        let parts = text.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 2, let match = match(candidates, parts[0]) { return (match, parts[1]) }
        if let match = match(candidates, text) { return (match, nil) }
        if candidates.count == 1 { return (candidates[0], text.isEmpty ? nil : text) }
        let names = candidates.compactMap { workspace?.item($0.itemID)?.title }.joined(separator: ", ")
        showToast("Several runs are waiting (\(names)). Name one: /factory approve <name>")
        return nil
    }

    private func match(_ candidates: [RunState], _ name: String) -> RunState? {
        let key = mentionKey(name)
        guard !key.isEmpty else { return nil }
        let matches = candidates.filter { run in
            guard let item = workspace?.item(run.itemID) else { return false }
            return mentionKey(item.title).hasPrefix(key) || mentionKey(item.id).contains(key)
        }
        return matches.count == 1 ? matches[0] : nil
    }
}
