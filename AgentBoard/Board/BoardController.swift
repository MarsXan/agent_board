import AppKit
import Combine

struct Toast: Equatable {
    let id = UUID()
    let text: String
    var isError = false
}

/// Owns the board: its consoles, teams, viewport and saved state.
@MainActor
final class BoardController: NSObject, ObservableObject {
    static let shared = BoardController()

    static let canvasSize: CGFloat = 40_000
    static let defaultTileSize = NSSize(width: 680, height: 440)
    static let gap: CGFloat = 32
    private static let names = ["Ada", "Bea", "Cy", "Dex", "Eli", "Fay", "Gus", "Hal", "Ivy", "Jax", "Kai", "Lux", "Max",
                                "Nia", "Oz", "Pia", "Quin", "Rex", "Sol", "Tia", "Uma", "Vic", "Wes", "Xan", "Yui", "Zed"]

    @Published private(set) var projectPath: String
    @Published private(set) var zoomPercent = 100
    @Published private(set) var tileCount = 0
    @Published private(set) var selectionCount = 0
    /// Bumps whenever something the bars or the mission map show changes: statuses, tasks, names, teams.
    @Published var revision = 0
    @Published var showMap = false
    @Published var mode = AppMode.board
    /// An agent to open in the Agents view, set by "Edit agent" in the workflow editor.
    @Published var focusRole: String?
    /// A workflow to open in the Workflows view, set when the designer saves.
    @Published var focusWorkflow: String?
    /// An idea to open the designer with, set by `/idea`.
    @Published var designerIdea: String?
    @Published private(set) var toast: Toast?
    /// Slow work in progress, shown with a spinner until it ends: "Committing what's in Calculator…".
    @Published var activity: String?
    @Published var commandText = ""
    /// Bumped to move keyboard focus to the command bar.
    @Published var commandFocusRequest = 0
    var commandBarFocused = false

    // Settings for consoles started from now on.
    /// The project's `.agentboard/` workflows, agents, items and runs, when it has them.
    @Published var workspace: ProjectWorkspace?

    @Published var defaultKind: AgentKind { didSet { scheduleSave() } }
    @Published var permissionMode: String? { didSet { scheduleSave() } }
    @Published var useWorktrees: Bool { didSet { scheduleSave() } }
    /// The Claude account new consoles (and AgentBoard's own `claude -p` calls) use: a config folder, or "" for
    /// the default account (~/.claude). Open consoles keep the account they started in.
    @Published var claudeConfigDir: String {
        didSet {
            guard claudeConfigDir != oldValue else { return }
            ClaudeAccounts.selected = claudeConfigDir
            Log.info("New consoles use the Claude account in \(ClaudeAccounts.configFolder(for: claudeConfigDir))")
            scheduleSave()
        }
    }

    let scrollView = BoardScrollView()
    let canvas = CanvasView(frame: NSRect(x: 0, y: 0, width: canvasSize, height: canvasSize))
    let orchestrator = Orchestrator()
    let voice = VoiceInput()
    let spending = SpendingTracker()

    var tiles: [TileView] = []
    var teams: [TeamRecord] = []
    var teamFrames: [UUID: TeamFrameView] = [:]
    var selection = Set<UUID>() { didSet { selectionCount = selection.count } }
    private var nextZ = 0
    private var savedBoard: BoardRecord?
    private var shellReady = false
    private var attached = false
    private(set) var restored = false
    private var pendingSave: DispatchWorkItem?
    /// Problems found while loading, shown once the board is up.
    private var startupProblems: [String] = []
    var pendingSweep: DispatchWorkItem?

    var window: NSWindow? { scrollView.window }
    var projectName: String { (projectPath as NSString).lastPathComponent }
    var projectDisplayPath: String { (projectPath as NSString).abbreviatingWithTildeInPath }
    var runningCount: Int { tiles.filter(\.isRunning).count }
    var agentTiles: [TileView] { tiles.filter { $0.kind != .shell } }

    private override init() {
        let saved = BoardStore.load()
        savedBoard = saved
        var project = saved?.projectPath ?? NSHomeDirectory()
        if let problem = BoardStore.loadProblem { startupProblems.append(problem) }
        // A project folder that was deleted, moved or is on a drive that isn't connected.
        if !Self.folderExists(project) {
            let shown = (project as NSString).abbreviatingWithTildeInPath
            Log.warning("The project folder \(project) is gone; starting in the home folder")
            startupProblems.append("The project folder \(shown) is gone, so new consoles start in your home folder. Choose the project again with ⌘O.")
            project = NSHomeDirectory()
        }
        projectPath = project
        defaultKind = saved?.defaultKind ?? .claude
        permissionMode = saved?.permissionMode
        useWorktrees = saved?.useWorktrees ?? false
        // A board saved before accounts could be chosen keeps the account AgentBoard was started in, now as a choice,
        // so it no longer depends on where AgentBoard is opened from.
        var account = saved?.claudeConfigDir ?? ClaudeAccounts.inheritedFolder() ?? ""
        if !account.isEmpty, !Self.folderExists(account) {
            Log.warning("The Claude account folder \(account) is gone; using the default account")
            startupProblems.append("The Claude account folder \((account as NSString).abbreviatingWithTildeInPath) is gone, so new consoles use the default account (~/.claude). Pick another in the gear menu.")
            account = ""
        }
        claudeConfigDir = account
        ClaudeAccounts.selected = account
        // Loaded before consoles restore, so workflow consoles can rebuild their launch settings.
        let opened = ProjectWorkspace.open(project)
        workspace = opened
        if opened == nil, let problem = ProjectWorkspace.openFailure { startupProblems.append(problem) }
        if let upgraded = opened?.upgradeBuiltIns(), !upgraded.isEmpty { startupProblems.append(Self.upgradeNote(upgraded)) }
        let crashes = CrashReports.sinceLastLaunch()
        if let latest = crashes.first {
            Log.error("AgentBoard quit unexpectedly last time; crash reports: \(crashes.map(\.path).joined(separator: ", "))")
            startupProblems.append("AgentBoard quit unexpectedly last time. The crash report is \((latest.path as NSString).abbreviatingWithTildeInPath).")
        }
        super.init()
        workspace?.runs.board = self
        Log.info("AgentBoard \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") started with \(project)")

        scrollView.documentView = canvas
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.1
        scrollView.maxMagnification = 2
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.backgroundColor = Theme.canvas
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        canvas.onBackgroundMouseDown = { [weak self] in self?.focus(nil) }

        HookBridge.shared.onEvent = { [weak self] event in
            guard let self else { return }
            // Spending counts whichever launch of the console reported it.
            if event.name == "cost" { return self.costReported(event) }
            if event.name == "limits" { return self.limitsReported(event) }
            guard let tile = self.tiles.first(where: { $0.id == event.tileID }) else { return }
            tile.apply(event)
            if tile.runID != nil { self.workspace?.runs.consoleEvent(event, tile: tile) }
        }
        HookBridge.shared.start()
        ScreenshotTools.install()
        Notifier.shared.onOpen = { [weak self] id in self?.reveal(tileID: id) }
        Notifier.shared.onOpenRun = { [weak self] id in self?.revealRun(id) }
        Notifier.shared.setUp()
        voice.onTranscript = { [weak self] text in self?.commandText = text }
        voice.onError = { [weak self] message in self?.showToast(message) }
        spending.onDailyLimitReached = { [weak self] in self?.dailyLimitReached() }
        spending.onLimitsChanged = { [weak self] in self?.workspace?.runs.spendingLimitsChanged() }
        spending.onUsageChanged = { [weak self] in self?.workspace?.runs.planUsageChanged() }
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            return self.handleKey(event)
        }

        // Consoles start once the shell PATH is known and the viewport has a size to restore into.
        scrollView.onAttach = { [weak self] in
            self?.attached = true
            self?.restoreIfReady()
        }
        AgentLauncher.resolveUserPath { [weak self] in
            self?.shellReady = true
            self?.restoreIfReady()
        }
    }

    private func restoreIfReady() {
        guard shellReady, attached, !restored else { return }
        restored = true
        if let board = savedBoard {
            teams = board.teams ?? []
            var skipped: [TileRecord] = []
            for record in board.tiles {
                if let problem = Self.problem(reopening: record) {
                    Log.warning("Didn't reopen \(record.name) (session \(record.sessionID.uuidString.lowercased())): \(problem)")
                    skipped.append(record)
                    continue
                }
                addTile(record).start()
            }
            // Teams whose every console was skipped go with them.
            let emptied = Set(skipped.compactMap(\.teamID)).subtracting(tiles.compactMap(\.teamID))
            teams.removeAll { emptied.contains($0.id) }
            if !skipped.isEmpty {
                let names = skipped.map(\.name)
                let list = names.count <= 4 ? names.joined(separator: ", ") : names.prefix(3).joined(separator: ", ") + " and \(names.count - 3) more"
                let why = skipped.count == 1 ? "its folder is gone, or its git worktree lost its repository"
                    : "their folders are gone, or their git worktrees lost their repository"
                startupProblems.append("Didn't reopen \(skipped.count) console\(skipped.count == 1 ? "" : "s") (\(list)): \(why). Their Claude conversations are still in Claude's history, and the session IDs are in the log (Help › Show Log).")
            }
            for team in teams { refreshTeamFrame(team.id) }
            scrollView.magnification = board.magnification
            center(on: NSPoint(x: board.visibleCenterX, y: board.visibleCenterY))
        } else {
            center(on: NSPoint(x: Self.canvasSize / 2, y: Self.canvasSize / 2))
        }
        savedBoard = nil
        viewportChanged()
        revision += 1
        workspace?.runs.boardRestored()
        if !startupProblems.isEmpty {
            showError(startupProblems.joined(separator: "\n\n"))
            startupProblems = []
        }
        // Once the board has settled, so the toast above shows first.
        scheduleWorktreeSweep(after: 5)
    }

    /// Why a saved console can't start again: its folder is gone, or it's in a git worktree whose repository is
    /// gone (git fails there, and Claude asks to trust it as a new folder). Nil when it can.
    static func problem(reopening record: TileRecord) -> String? {
        guard folderExists(record.cwd) else { return "its folder \(record.cwd) is gone" }
        if let repository = record.worktreeOf, !folderExists(repository) { return "its repository \(repository) is gone" }
        if WorktreeSweep.isOrphaned(record.cwd) { return "its git worktree \(record.cwd) lost its repository" }
        return nil
    }

    /// "Updated the built-in files you hadn't changed in .agentboard: workflows/feature.yml, agents/merge-resolver.md"
    static func upgradeNote(_ files: [String]) -> String {
        "Updated the built-in files you hadn't changed in .agentboard: " + files.joined(separator: ", ")
    }

    static func folderExists(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
    }

    // MARK: Consoles

    func newConsole() {
        guard restored else { return }
        let tile = makeConsole()
        if !scrollView.documentVisibleRect.contains(tile.frame) { zoomToFit(tile.frame) }
        focus(tile)
        scheduleSave()
    }

    func spawn(_ count: Int) {
        guard restored else { return }
        let created = (0..<count).map { _ in makeConsole() }
        zoomToFit(created.map(\.frame).reduce(NSRect.null) { $0.union($1) })
        focus(created.first)
        scheduleSave()
    }

    /// Creates and starts a console, in its own git worktree when that setting is on.
    @discardableResult
    func makeConsole(kind: AgentKind? = nil, teamID: UUID? = nil, role: String? = nil, at origin: NSPoint? = nil) -> TileView {
        let kind = kind ?? defaultKind
        let name = nextName()
        var cwd = projectPath
        var worktreeOf: String?
        if useWorktrees && kind != .shell {
            switch Worktrees.create(in: projectPath, for: name) {
            case .success(let created):
                cwd = created.path
                worktreeOf = created.repository
            case .failure(let failure):
                showToast("\(name) works in the project folder: \(failure.localizedDescription)")
            }
        }
        let size = Self.defaultTileSize
        var record = TileRecord(name: name, cwd: cwd, frame: NSRect(origin: origin ?? freeSlot(for: size), size: size))
        record.kind = kind
        record.teamID = teamID
        record.role = role
        record.worktreeOf = worktreeOf
        record.claudeConfigDir = claudeConfigDir
        let tile = addTile(record)
        tile.start()
        refreshTeamFrame(teamID)
        revision += 1
        return tile
    }

    @discardableResult
    func addTile(_ record: TileRecord) -> TileView {
        let tile = TileView(record: record)
        tile.delegate = self
        nextZ += 1
        tile.zIndex = nextZ
        canvas.addSubview(tile)
        tiles.append(tile)
        tileCount = tiles.count
        return tile
    }

    func remove(_ tile: TileView) {
        if tile.runID != nil { workspace?.runs.consoleClosed(tile) }
        if tile.runID != nil || tile.worktreeOf != nil { scheduleWorktreeSweep() }
        tile.stop()
        tile.removeFromSuperview()
        tiles.removeAll { $0 === tile }
        selection.remove(tile.id)
        tileCount = tiles.count
        refreshTeamFrame(tile.teamID)
        updateBadge()
        revision += 1
        scheduleSave()
    }

    private func nextName() -> String {
        let used = Set(tiles.map(\.name))
        return Self.names.first { !used.contains($0) } ?? "Agent\(tiles.count + 1)"
    }

    /// First grid slot, reading from the top-left of the viewport, that doesn't overlap a tile or team.
    func freeSlot(for size: NSSize) -> NSPoint {
        let visible = scrollView.documentVisibleRect
        let gap = Self.gap
        let taken = tiles.map(\.frame) + teamFrames.values.map(\.frame)
        let columns = max(1, Int((visible.width - gap) / (size.width + gap)))
        for index in 0..<500 {
            let slot = NSRect(x: (visible.minX + gap + CGFloat(index % columns) * (size.width + gap)).rounded(),
                              y: (visible.minY + gap + CGFloat(index / columns) * (size.height + gap)).rounded(),
                              width: size.width, height: size.height)
            if !taken.contains(where: { $0.insetBy(dx: -gap / 2, dy: -gap / 2).intersects(slot) }) {
                return slot.origin
            }
        }
        return NSPoint(x: visible.minX + gap, y: visible.minY + gap)
    }

    /// Tells each Claude console who it is and who it works with, plus its team's and its own role.
    private func systemPrompt(for tile: TileView) -> String {
        let team = team(tile.teamID)
        var intro = "You are \(tile.name), one of several AI coding agents working in parallel on an AgentBoard"
        if let team { intro += ", on the \(team.name) team" }
        intro += ". Other agents may be changing files in this project at the same time, so keep your changes focused on your task and avoid unrelated edits."
        if tile.worktreeOf != nil {
            intro += " You work in your own git worktree on its own branch; commit your work there so it can be merged."
        }
        var parts = [intro]
        if let role = team?.role, !role.isEmpty { parts.append("Team role: \(role)") }
        if let role = tile.role, !role.isEmpty { parts.append("Your role: \(role)") }
        return parts.joined(separator: "\n\n")
    }

    // MARK: Focus and selection

    func focus(_ tile: TileView?) {
        selection = tile.map { [$0.id] } ?? []
        for candidate in tiles {
            candidate.isFocused = candidate === tile
            candidate.isSelected = selection.contains(candidate.id)
        }
        guard let tile else {
            window?.makeFirstResponder(canvas)
            return
        }
        nextZ += 1
        tile.zIndex = nextZ
        // Reorders in place; removing and re-adding the tile would interrupt a drag that just started on it.
        // Team boxes (not tiles) sort below every tile.
        canvas.sortSubviews({ a, b, _ in
            let za = (a as? TileView)?.zIndex ?? -1
            let zb = (b as? TileView)?.zIndex ?? -1
            return za == zb ? .orderedSame : za < zb ? .orderedAscending : .orderedDescending
        }, context: nil)
        window?.makeFirstResponder(tile.terminal)
        tile.markSeen()
    }

    func updateSelectionAppearance() {
        for tile in tiles { tile.isSelected = selection.contains(tile.id) }
    }

    /// Zooms to a console if it's off screen or too small to read, and focuses it.
    func reveal(tileID: UUID) {
        guard let tile = tiles.first(where: { $0.id == tileID }) else { return }
        showMap = false
        if !scrollView.documentVisibleRect.contains(tile.frame) || scrollView.magnification < 0.5 {
            zoomToFit(tile.frame)
        }
        focus(tile)
    }

    // MARK: Viewport

    func zoomIn() { setZoom(scrollView.magnification * 1.25) }
    func zoomOut() { setZoom(scrollView.magnification / 1.25) }
    func zoomToActualSize() { setZoom(1) }

    func zoomToFitAll() {
        guard !tiles.isEmpty else { return }
        zoomToFit((tiles.map(\.frame) + teamFrames.values.map(\.frame)).reduce(NSRect.null) { $0.union($1) })
    }

    private func setZoom(_ value: CGFloat) {
        let visible = scrollView.documentVisibleRect
        scrollView.setMagnification(value, centeredAt: NSPoint(x: visible.midX, y: visible.midY))
    }

    /// Fits `rect` in the viewport, never zooming in past 100%.
    func zoomToFit(_ rect: NSRect) {
        let padded = rect.insetBy(dx: -60, dy: -60)
        let viewport = scrollView.contentSize
        let fit = min(viewport.width / padded.width, viewport.height / padded.height)
        scrollView.magnification = min(1, max(scrollView.minMagnification, fit))
        center(on: NSPoint(x: padded.midX, y: padded.midY))
    }

    private func center(on point: NSPoint) {
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: point.x - clip.bounds.width / 2, y: point.y - clip.bounds.height / 2))
        scrollView.reflectScrolledClipView(clip)
    }

    @objc private func viewportChanged() {
        let percent = Int((scrollView.magnification * 100).rounded())
        if percent != zoomPercent {
            zoomPercent = percent
            canvas.needsDisplay = true
        }
        scheduleSave()
    }

    // MARK: Project

    func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: projectPath)
        panel.prompt = "Use Folder"
        panel.message = "New consoles start in this folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let active = workspace?.runs.activeRuns.count, active > 0 {
            showToast("\(active) run\(active == 1 ? "" : "s") in \(projectName) pause until you open it again")
        }
        // The old project's runs stop acting, so a check or merge finishing later can't touch the closed project.
        workspace?.runs.close()
        projectPath = url.path
        workspace = ProjectWorkspace.open(url.path)
        workspace?.runs.board = self
        // Runs paused when this project was closed carry on.
        if restored { workspace?.runs.boardRestored() }
        Log.info("Opened \(url.path)")
        if workspace == nil, let problem = ProjectWorkspace.openFailure { showError(problem) }
        if let upgraded = workspace?.upgradeBuiltIns(), !upgraded.isEmpty { showToast(Self.upgradeNote(upgraded)) }
        revision += 1
        scheduleSave()
    }

    // MARK: Saving

    func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Does nothing until the saved board has been restored, so startup can't overwrite it with an empty one.
    func saveNow() {
        guard restored else { return }
        pendingSave?.cancel()
        let visible = scrollView.documentVisibleRect
        BoardStore.save(BoardRecord(projectPath: projectPath,
                                    magnification: scrollView.magnification,
                                    visibleCenterX: visible.midX,
                                    visibleCenterY: visible.midY,
                                    tiles: tiles.sorted { $0.zIndex < $1.zIndex }.map(\.record),
                                    teams: teams,
                                    defaultKind: defaultKind,
                                    permissionMode: permissionMode,
                                    useWorktrees: useWorktrees,
                                    claudeConfigDir: claudeConfigDir))
    }

    func shutdown() {
        saveNow()
        spending.save()
        let groups = tiles.flatMap { $0.stop() }
        // The app is going away, so the kill stop() schedules wouldn't happen: give the consoles a moment to exit
        // cleanly, then kill what's left, or Claude processes would live on without a window.
        let deadline = Date().addingTimeInterval(1.5)
        while Date() < deadline, groups.contains(where: { kill(-$0, 0) == 0 }) { usleep(100_000) }
        for group in groups where kill(-group, 0) == 0 { kill(-group, SIGKILL) }
        HookBridge.shared.stop()
        Log.info("AgentBoard quit")
        Log.flush()
    }

    func showToast(_ text: String) {
        show(Toast(text: text), seconds: 4)
    }

    /// A toast marked as an error, which stays long enough to read (or until clicked).
    func showError(_ text: String) {
        Log.error(text)
        show(Toast(text: text, isError: true), seconds: min(30, 8 + Double(text.count) / 30))
    }

    func dismissToast() {
        toast = nil
    }

    private func show(_ toast: Toast, seconds: Double) {
        self.toast = toast
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.toast == toast { self?.toast = nil }
        }
    }
}

extension BoardController: TileViewDelegate {
    func tileDidRequestFocus(_ tile: TileView, extendingSelection: Bool) {
        if extendingSelection {
            if selection.contains(tile.id) { selection.remove(tile.id) } else { selection.insert(tile.id) }
            updateSelectionAppearance()
        } else if !tile.isFocused || selection != [tile.id] {
            focus(tile)
        }
    }

    func tileDidRequestClose(_ tile: TileView) {
        guard tile.isRunning else { return remove(tile) }
        var message = "This stops the console."
        if tile.kind == .claude {
            message += " Its Claude session can still be resumed with “claude --resume \(tile.sessionID.uuidString.lowercased())”."
        }
        if tile.worktreeOf != nil { message += " Its git worktree stays at \(tile.displayPath)." }
        Prompts.confirm(in: window, title: "Close \(tile.name)?", message: message, confirm: "Close") { [weak self] confirmed in
            if confirmed { self?.remove(tile) }
        }
    }

    func tileDidChange(_ tile: TileView) {
        scheduleSave()
    }

    func tileFrameDidChange(_ tile: TileView) {
        if tile.teamID != nil, restored { refreshTeamFrame(tile.teamID) }
    }

    func tileActivityDidChange(_ tile: TileView, previousStatus: AgentStatus) {
        refreshTeamFrame(tile.teamID)
        revision += 1
        updateBadge()
        guard tile.status != previousStatus, !NSApp.isActive else { return }
        switch tile.status {
        case .needsYou:
            Notifier.shared.post(title: "\(tile.name) needs you",
                                 body: tile.activity.isEmpty ? "Waiting for your answer" : tile.activity, tileID: tile.id)
            NSApp.requestUserAttention(.informationalRequest)
        case .done where previousStatus == .working:
            Notifier.shared.post(title: "\(tile.name) is done",
                                 body: tile.activity.isEmpty ? tile.task : tile.activity, tileID: tile.id)
        default:
            break
        }
    }

    func launchSpec(for tile: TileView) -> AgentLauncher.LaunchSpec {
        if tile.runID != nil, let spec = workspace?.runs.launchSpec(for: tile) { return spec }
        return AgentLauncher.LaunchSpec(kind: tile.kind, sessionID: tile.sessionID,
                                 systemPrompt: tile.kind == .claude ? systemPrompt(for: tile) : nil,
                                 permissionMode: tile.kind == .claude ? permissionMode : nil,
                                 account: tile.claudeConfigDir)
    }

    var claudeAccountForNewConsoles: String { claudeConfigDir }

    func mayTrustFolder(of tile: TileView) -> Bool {
        TrustPrompt.mayAnswer(isWorkflowStep: tile.runID != nil, folders: [tile.cwd, tile.worktreeOf].compactMap { $0 },
                              project: projectPath)
    }

    func tileWillShowMenu(_ tile: TileView, menu: NSMenu) {
        addTeamItems(for: tile, to: menu)
    }
}
