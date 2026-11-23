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
        record.claudeConfigDir = claudeConfigDir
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
        let waiting = workspace?.runs.needsYouRuns.count ?? 0
        Notifier.shared.setBadge(count: tiles.filter { $0.status == .needsYou }.count + waiting)
    }

    func runNeedsYou(run: RunState, item: WorkItem, message: String) {
        showToast("\(item.title) needs you: \(message)")
        updateBadge()
        guard !NSApp.isActive else { return }
        Notifier.shared.post(title: "\(item.title) needs you", body: message, runID: run.id)
        NSApp.requestUserAttention(.informationalRequest)
    }

    /// Autopilot approved a gate: worth knowing, not worth interrupting for.
    func runApprovedByAutopilot(run: RunState, item: WorkItem, gate: String) {
        showToast("Autopilot approved \(gate) for \(item.title)")
        if !NSApp.isActive { Notifier.shared.post(title: item.title, body: "Autopilot approved \(gate); the run carries on.", runID: run.id) }
    }

    func runFinished(run: RunState, item: WorkItem) {
        var outcome: String
        switch run.status {
        case .done: outcome = run.pullRequestURL == nil ? "done" : "done, its pull request merged"
        case .cancelled: outcome = "stopped"
        default: outcome = run.status.rawValue
        }
        if let spent = run.spent, spent > 0 { outcome += ", \(Spending.dollars(spent))" }
        showToast("\(item.title): \(outcome)")
        updateBadge()
        if !NSApp.isActive { Notifier.shared.post(title: item.title, body: "The \(item.kind.rawValue) is \(outcome).", runID: run.id) }
    }

    /// Closes every console of a run. Their conversations stay in Claude's history.
    func closeRunConsoles(_ runID: String) {
        tiles.filter { $0.runID == runID }.forEach(remove)
    }

    /// A run's merge step opened a pull request and now waits for it to merge on GitHub.
    func runOpenedPullRequest(run: RunState, item: WorkItem, url: String) {
        showToast("\(item.title): waiting for \(url) to merge")
        guard !NSApp.isActive else { return }
        Notifier.shared.post(title: "\(item.title): pull request opened",
                             body: "Merge \(url) on GitHub and the run goes on by itself.", runID: run.id)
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
            let title = WorkItem.title(from: text)
            do {
                let item = try workspace.addItem(kind: kind, title: title, body: text.trimmingCharacters(in: .whitespacesAndNewlines) == title ? "" : text)
                self?.startRun(item)
            } catch {
                self?.showError("Couldn't add the \(kind.rawValue): \(error.localizedDescription)")
            }
        }
    }

    func startRun(_ item: WorkItem) {
        guard let workspace else { return }
        do {
            let run = try workspace.runs.start(item)
            showToast("Started \(workspace.workflow(run.workflowID)?.name ?? "the workflow") for \(item.title)")
        } catch let error as WorkflowError where error.needsGit {
            offerGit(for: item, in: workspace)
        } catch {
            showError(error.localizedDescription)
        }
    }

    /// Asks to make the folders runs need into repositories, then starts the run. Refuses folders like Desktop
    /// that hold other projects, since one commit of everything in them is never what you want.
    private func offerGit(for item: WorkItem, in workspace: ProjectWorkspace) {
        guard activity == nil else { return }
        let folders = workspace.foldersNeedingGit
        if let (folder, reason) = folders.lazy.compactMap({ folder in RunGit.tooBroadForRepository(folder).map { (folder, $0) } }).first {
            var message = reason + " Runs need a project folder of their own."
            if FileManager.default.fileExists(atPath: folder + "/.git"), !RunGit.hasCommits(folder) {
                message += "\n\n\(folder) is a git repository with no commits yet, so the project inside it counts as part of it. If it was made by mistake, delete its .git folder."
            }
            Prompts.confirm(in: window, title: "Can't use git in \((folder as NSString).lastPathComponent)", message: message,
                            confirm: "Choose Another Folder…") { [weak self] confirmed in
                if confirmed { self?.chooseProject() }
            }
            return
        }
        let names = folders.map { ($0 as NSString).lastPathComponent }
        let title = folders == [workspace.folders[0]] ? "Make \(names[0]) a git repository?" : "Set up git for \(names.joined(separator: ", "))?"
        Prompts.confirm(in: window, title: title,
                        message: "Runs work on their own branches, so each folder needs git with a first commit. This runs git init where there's no repository (making missing folders) and commits what's in them now:\n\n\(folders.joined(separator: "\n"))",
                        confirm: "Initialize Git") { [weak self] confirmed in
            guard confirmed, let self else { return }
            self.activity = "Committing what's in \(names.joined(separator: ", "))…"
            workspace.initializeGit(folders) { [weak self] error in
                guard let self else { return }
                self.activity = nil
                if let error {
                    self.showError("Couldn't set up git: \(error.localizedDescription)")
                } else {
                    self.startRun(item)
                }
            }
        }
    }

    /// Deletes items after one confirmation that says what goes with them and what stays.
    func deleteItems(_ ids: Set<String>, title: String) {
        guard let workspace, !ids.isEmpty else { return showToast("There are no items to delete") }
        let all = workspace.withBacklog(ids)
        let running = all.compactMap { workspace.runs.latestRun(for: $0) }.filter { !$0.status.isFinished }.count
        var message = "Their files in .agentboard/items and their runs' history go."
        if all.count > ids.count {
            let backlog = all.count - ids.count
            message = "This also deletes \(backlog) backlog item\(backlog == 1 ? "" : "s") under \(ids.count == 1 ? "it" : "them"). " + message
        }
        if running > 0 {
            message += " \(running) run\(running == 1 ? " stops" : "s stop"), interrupting \(running == 1 ? "its" : "their") consoles."
        }
        message += " Branches and consoles stay; worktrees without uncommitted changes go once their consoles are closed."
        Prompts.confirm(in: window, title: title, message: message,
                        confirm: all.count == 1 ? "Delete" : "Delete \(all.count)") { [weak self] confirmed in
            guard confirmed, let self else { return }
            do {
                try workspace.deleteItems(ids)
                self.showToast("Deleted \(all.count) item\(all.count == 1 ? "" : "s")")
            } catch {
                self.showError("Couldn't delete every item: \(error.localizedDescription)")
            }
        }
    }

    /// Runs `body` with the project's workspace, offering to set one up first.
    func withWorkspace(_ body: @escaping (ProjectWorkspace) -> Void) {
        if let workspace { return body(workspace) }
        Prompts.confirm(in: window, title: "Set up workflows in \(projectName)?",
                        message: "This adds an .agentboard folder with the built-in agents and workflows (feature, bug, idea, quick build, chore, release, hotfix and spike) and finds your project's test, lint and build commands. You can edit all of it.",
                        confirm: "Set Up") { [weak self] confirmed in
            guard confirmed, let self else { return }
            do {
                let workspace = try ProjectWorkspace.setUp(self.projectPath)
                workspace.runs.board = self
                self.workspace = workspace
                self.revision += 1
                body(workspace)
            } catch {
                self.showError("Couldn't set up workflows: \(error.localizedDescription)")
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
            let candidates = action == "cancel" ? workspace.runs.activeRuns : workspace.runs.needsYouRuns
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
            if let hold = run.hold { return "\(title): paused (\(hold.message))" }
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
