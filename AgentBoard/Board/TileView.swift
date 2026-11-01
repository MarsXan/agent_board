import AppKit
import SwiftTerm

@MainActor
protocol TileViewDelegate: AnyObject {
    func tileDidRequestFocus(_ tile: TileView, extendingSelection: Bool)
    func tileDidRequestClose(_ tile: TileView)
    /// Something worth saving changed: position, size, name, role or session.
    func tileDidChange(_ tile: TileView)
    /// Called live while the tile is dragged or resized.
    func tileFrameDidChange(_ tile: TileView)
    /// Status or current task changed.
    func tileActivityDidChange(_ tile: TileView, previousStatus: AgentStatus)
    func launchSpec(for tile: TileView) -> AgentLauncher.LaunchSpec
    func tileWillShowMenu(_ tile: TileView, menu: NSMenu)
    /// The Claude account consoles start in now: a config folder, or "" for the default one.
    var claudeAccountForNewConsoles: String { get }
    /// Whether to answer Claude's "trust this folder" prompt for this console (see `TrustPrompt.mayAnswer`).
    func mayTrustFolder(of tile: TileView) -> Bool
}

/// A view that re-runs `layout()` whenever its size changes.
class FlippedView: NSView {
    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }
}

/// One console on the board: a header to drag it by, a live terminal running an agent, and a resize grip.
final class TileView: FlippedView {
    static let headerHeight: CGFloat = 30
    static let minimumSize = NSSize(width: 360, height: 220)

    let id: UUID
    let kind: AgentKind
    let cwd: String
    let worktreeOf: String?
    /// The workflow run and step this console works for, if any.
    let runID: String?
    let nodeID: String?
    private(set) var name: String
    private(set) var sessionID: UUID
    var role: String?
    var teamID: UUID?
    /// The Claude account this console runs in (see `ClaudeAccounts.environmentValue`).
    private(set) var claudeConfigDir: String?
    var teamColor: NSColor? { didSet { header.teamColor = teamColor } }
    private(set) var terminal: LocalProcessTerminalView
    private(set) var status: AgentStatus = .starting
    /// The last prompt the agent was given.
    private(set) var task = ""
    /// The tool it's running, what it's waiting for, or its last reply.
    private(set) var activity = ""
    var isFocused = false { didSet { updateAppearance() } }
    var isSelected = false { didSet { updateAppearance() } }
    var zIndex = 0
    weak var delegate: TileViewDelegate?

    private let header = TileHeaderView()
    private let grip = TileResizeGrip()
    private var terminalTitle = ""
    /// Bumped on every launch; hook events from an earlier launch are ignored.
    private(set) var generation = 0
    /// Set when a Claude console didn't start in time, with why (a trust or login prompt), until it starts.
    private var startWarning: String?
    /// When a console last answered Claude's trust prompt, so answers go a moment apart.
    private static var lastTrustAnswer = Date.distantPast

    /// Identifies this launch in hook reports: "<tile id>/<generation>".
    var consoleTag: String { "\(id.uuidString)/\(generation)" }

    init(record: TileRecord) {
        id = record.id
        kind = record.kind ?? .claude
        cwd = record.cwd
        worktreeOf = record.worktreeOf
        runID = record.runID
        nodeID = record.nodeID
        name = record.name
        sessionID = record.sessionID
        role = record.role
        teamID = record.teamID
        claudeConfigDir = record.claudeConfigDir
        terminal = Self.makeTerminal()
        super.init(frame: record.frame)

        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.backgroundColor = Theme.tile.cgColor
        header.tile = self
        grip.tile = self
        terminal.processDelegate = self
        addSubview(header)
        addSubview(terminal)
        addSubview(grip)
        updateHeader()
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var record: TileRecord {
        var record = TileRecord(id: id, name: name, cwd: cwd, sessionID: sessionID, frame: frame)
        record.kind = kind
        record.teamID = teamID
        record.role = role
        record.worktreeOf = worktreeOf
        record.runID = runID
        record.nodeID = nodeID
        record.claudeConfigDir = claudeConfigDir
        return record
    }

    var displayPath: String { (cwd as NSString).abbreviatingWithTildeInPath }

    private static func makeTerminal() -> LocalProcessTerminalView {
        let terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        terminal.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        terminal.nativeBackgroundColor = Theme.tile
        terminal.nativeForegroundColor = Theme.terminalText
        terminal.caretColor = Theme.accent
        return terminal
    }

    override func layout() {
        super.layout()
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
        terminal.frame = NSRect(x: 6, y: Self.headerHeight + 4,
                                width: bounds.width - 12, height: bounds.height - Self.headerHeight - 10)
        grip.frame = NSRect(x: bounds.width - 16, y: bounds.height - 16, width: 16, height: 16)
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        delegate?.tileFrameDidChange(self)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        delegate?.tileFrameDidChange(self)
    }

    // MARK: Process

    func start() {
        generation += 1
        layoutSubtreeIfNeeded()
        let spec = delegate?.launchSpec(for: self) ?? AgentLauncher.LaunchSpec(kind: kind, sessionID: sessionID, account: claudeConfigDir)
        terminal.startProcess(executable: AgentLauncher.shell,
                              args: ["-c", AgentLauncher.launchScript(spec)],
                              environment: AgentLauncher.environment(console: consoleTag, name: name, account: spec.account),
                              currentDirectory: cwd)
        task = ""
        activity = ""
        startWarning = nil
        setStatus(kind == .claude ? .starting : .running)
        if kind == .claude { checkStarted(launch: generation) }
    }

    /// Watches a Claude console's screen until Claude reports starting; a trust or login prompt sends no hooks.
    /// Claude's trust prompt is answered for the open project's folders and shown as needing you at once for
    /// others; anything else that holds Claude up shows as needing you after `waitBeforeWarning`. No key is sent
    /// after the answer, so nothing reaches Claude's own prompt.
    private func checkStarted(launch: Int, since started: Date = Date(), keys: Int = 0, answered: Date? = nil) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.generation == launch, self.status == .starting, self.isRunning else { return }
            let screen = self.terminal.visibleRowsText(0..<300).joined(separator: "\n")
            let now = Date()
            var keys = keys
            var answered = answered
            if StartupScreen.isTrustPrompt(screen) {
                guard self.delegate?.mayTrustFolder(of: self) == true else {
                    return self.warnNotStarted(StartupScreen.problem(onScreen: screen))
                }
                if answered == nil, keys < 6, let key = TrustPrompt.nextKey(onScreen: screen) {
                    // Each answer makes that console's Claude save the account's settings, and two saving at once
                    // can lose one: when another console just answered, this one answers on its next look.
                    if key != TrustPrompt.confirm || now.timeIntervalSince(Self.lastTrustAnswer) >= 1.5 {
                        self.terminal.send(txt: key)
                        keys += 1
                        if key == TrustPrompt.confirm {
                            answered = now
                            Self.lastTrustAnswer = now
                            Log.info("\(self.name): answered Claude's trust prompt for \(self.cwd), a folder of the open project")
                        }
                    }
                } else if now.timeIntervalSince(answered ?? started) > 10 {
                    // Still asking after the answer, or a prompt that can't be read: a person answers it.
                    return self.warnNotStarted(StartupScreen.problem(onScreen: screen))
                }
            } else if now.timeIntervalSince(started) >= StartupScreen.waitBeforeWarning {
                return self.warnNotStarted(StartupScreen.problem(onScreen: screen))
            }
            self.checkStarted(launch: launch, since: started, keys: keys, answered: answered)
        }
    }

    /// Shows a console that hasn't started as needing you, with why.
    private func warnNotStarted(_ reason: String) {
        let previous = status
        startWarning = reason
        activity = reason
        setStatus(.needsYou)
        updateHeader()
        Log.warning("\(name) hasn't started: \(reason)")
        delegate?.tileActivityDidChange(self, previousStatus: previous)
    }

    /// Stops the console: the agent (or whatever the shell runs) and the shell. Claude ignores a hangup, and once
    /// its terminal is gone it can sit through a terminate as well, living on unseen with its session and memory,
    /// so the console's process groups get both, and a kill 3 seconds later if they're still there. Returns those
    /// groups, for a caller that can't wait (quitting) to finish them off itself.
    @discardableResult
    func stop() -> [pid_t] {
        guard let process = terminal.process, process.running else { return [] }
        let shell = process.shellPid
        // The shell leads its own session (forkpty), so its group holds the agent too; never AgentBoard's own.
        let groups = Array(Set([getpgid(shell), tcgetpgrp(process.childfd)].filter { $0 > 1 && $0 != getpgrp() }))
        for group in groups {
            kill(-group, SIGHUP)
            kill(-group, SIGTERM)
        }
        kill(shell, SIGHUP)
        terminal.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
            for group in groups where kill(-group, 0) == 0 { kill(-group, SIGKILL) }
        }
        return groups
    }

    /// The terminal's size and the last lines on its screen, for the log when a console misbehaves.
    func screenDiagnosis(lines: Int = 15) -> String {
        let text = terminal.visibleRowsText(0..<300).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.suffix(lines)
        return "terminal \(Int(terminal.frame.width))×\(Int(terminal.frame.height)) pt, screen:\n" + text.joined(separator: "\n")
    }

    /// Restarts in a fresh terminal; Claude resumes this tile's session unless `newSession` is set.
    func restart(newSession: Bool) {
        terminal.processDelegate = nil
        stop()
        terminal.removeFromSuperview()
        // A new session has no conversation to keep, so it moves to the account new consoles use.
        if newSession {
            sessionID = UUID()
            claudeConfigDir = delegate?.claudeAccountForNewConsoles
        }
        terminal = Self.makeTerminal()
        terminal.processDelegate = self
        addSubview(terminal, positioned: .below, relativeTo: grip)
        terminalTitle = ""
        needsLayout = true
        start()
        if isFocused { window?.makeFirstResponder(terminal) }
        delegate?.tileDidChange(self)
    }

    var isRunning: Bool { terminal.process?.running ?? false }

    // MARK: Status

    func apply(_ event: HookEvent) {
        guard event.generation == generation else { return }
        let previous = status
        let previousTask = task
        switch event.name {
        case "session_start":
            if let id = UUID(uuidString: event.detail), id != sessionID {
                sessionID = id
                delegate?.tileDidChange(self)
            }
            // Also sent after a compaction mid-task, which shouldn't reset a working agent.
            if [.starting, .exited, .done].contains(status) || startWarning != nil {
                if startWarning != nil { activity = "" }
                startWarning = nil
                setStatus(.idle)
            }
        case "prompt":
            // "continue" after Resume All carries on the same task.
            if event.detail.lowercased() != "continue" || task.isEmpty { task = event.detail }
            activity = ""
            setStatus(.working)
        case "tool":
            switch event.detail {
            case "AskUserQuestion":
                activity = "Has a question for you"
                setStatus(.needsYou)
            case "ExitPlanMode":
                activity = "Plan ready for your review"
                setStatus(.needsYou)
            default:
                activity = event.detail
                if status != .paused { setStatus(.working) }
            }
        case "tool_done":
            activity = ""
            if status == .needsYou { setStatus(.working) }
        case "notification":
            let message = event.detail.lowercased()
            if message.contains("permission") || message.contains("approv") || message.contains("needs your") {
                activity = event.detail
                setStatus(.needsYou)
            } else if message.contains("waiting for your input"), status == .working {
                // Sent after a minute idle at the prompt, so a console still marked working has finished;
                // this also clears a tool event that arrived after the turn ended.
                activity = ""
                setStatus(.done)
            }
        case "stop":
            activity = event.detail
            setStatus(isFocused && NSApp.isActive ? .idle : .done)
        case "stop_failure":
            // The turn ended on an API error; the error text is in the saved payload.
            let message = HookBridge.shared.lastMessage(console: consoleTag) ?? event.detail
            activity = message
            setStatus(APIFailure.kind(of: event.detail) == .needsPerson ? .needsYou : .done)
        case "session_end", "exited":
            activity = ""
            setStatus(.exited)
        default:
            return
        }
        updateHeader()
        if status != previous || task != previousTask {
            delegate?.tileActivityDidChange(self, previousStatus: previous)
        }
    }

    /// Done → idle once the user has looked at the console.
    func markSeen() {
        guard status == .done else { return }
        let previous = status
        setStatus(.idle)
        updateHeader()
        delegate?.tileActivityDidChange(self, previousStatus: previous)
    }

    /// Esc or ⌃C typed into a working Claude console interrupts it, and Claude sends no hook for that.
    func noteUserInterrupt() {
        guard kind == .claude, status == .working || status == .needsYou else { return }
        let previous = status
        activity = "Interrupted"
        setStatus(.idle)
        updateHeader()
        delegate?.tileActivityDidChange(self, previousStatus: previous)
    }

    private func setStatus(_ newStatus: AgentStatus) {
        guard newStatus != status else { return }
        status = newStatus
        header.setStatus(newStatus)
        updateAppearance()
    }

    // MARK: Messages

    var canReceiveMessages: Bool {
        switch kind {
        case .claude: [.idle, .done, .working, .paused].contains(status)
        case .codex, .gemini: status == .running
        case .shell: false
        }
    }

    /// Types the message into the agent's prompt and presses Return. Line breaks become spaces, since
    /// a Return in the middle would submit early.
    func sendMessage(_ text: String) {
        let message = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !message.isEmpty else { return }
        let terminal = terminal
        // A terminal's input queue holds about 1 KB on macOS, and writing more than that in one go loses
        // the start of the text, so long messages are typed in small pieces.
        let pieces = Self.pieces(of: message, maxBytes: 200)
        for (index, piece) in pieces.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02 * Double(index)) { [weak self] in
                guard self?.terminal === terminal else { return }
                terminal.send(txt: piece)
            }
        }
        // Return goes on its own a moment later, so the TUI handles it as a keypress rather than as
        // part of the typed text.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02 * Double(pieces.count) + 0.15) { [weak self] in
            guard self?.terminal === terminal else { return }
            terminal.send(txt: "\r")
        }
    }

    /// Splits between characters, so no piece ends in the middle of a multi-byte character.
    private static func pieces(of text: String, maxBytes: Int) -> [String] {
        var pieces: [String] = []
        var current = ""
        for character in text {
            if !current.isEmpty && current.utf8.count + character.utf8.count > maxBytes {
                pieces.append(current)
                current = ""
            }
            current.append(character)
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    /// Presses Return in the console.
    func sendReturn() {
        terminal.send(txt: "\r")
    }

    /// Interrupts a working Claude console with Esc.
    func pause() {
        guard kind == .claude, status == .working else { return }
        let previous = status
        terminal.send(txt: "\u{1b}")
        activity = "Paused"
        setStatus(.paused)
        updateHeader()
        delegate?.tileActivityDidChange(self, previousStatus: previous)
    }

    func resume() {
        guard status == .paused else { return }
        sendMessage("continue")
    }

    // MARK: Focus

    /// Until a tile is focused, clicks and scrolls over its terminal belong to the board: a click focuses
    /// the tile, and scrolling pans the board instead of the terminal's scrollback.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if !isFocused, let hit, hit === terminal || hit.isDescendant(of: terminal) { return self }
        return hit
    }

    override func mouseDown(with event: NSEvent) {
        delegate?.tileDidRequestFocus(self, extendingSelection: event.modifierFlags.contains(.shift))
    }

    private func updateAppearance() {
        let border: (NSColor, CGFloat)
        if status == .needsYou {
            border = (Theme.needsYou, 2)
        } else if isFocused {
            border = (Theme.accent, 2)
        } else if isSelected {
            border = (Theme.accent.withAlphaComponent(0.55), 2)
        } else if status == .working {
            border = (Theme.working.withAlphaComponent(0.5), 1)
        } else {
            border = (Theme.tileBorder, 1)
        }
        layer?.borderColor = border.0.cgColor
        layer?.borderWidth = border.1
    }

    private func updateHeader() {
        let subtitle: String
        switch status {
        case .needsYou:
            subtitle = activity.isEmpty ? "Waiting for you" : activity
        case .working:
            subtitle = [task, activity].filter { !$0.isEmpty }.joined(separator: "  ·  ")
        case .done, .paused:
            subtitle = activity.isEmpty ? task : activity
        case .exited:
            subtitle = "\(kind.title) exited, shell is open"
        case .idle where !activity.isEmpty:
            subtitle = activity
        default:
            subtitle = terminalTitle.isEmpty ? displayPath : terminalTitle
        }
        var tooltip = [displayPath, "\(kind.title) · session \(sessionID.uuidString.lowercased())"]
        if worktreeOf != nil { tooltip.append("Own git worktree") }
        if kind == .claude {
            tooltip.append("Claude account: " + (ClaudeAccounts.configFolder(for: claudeConfigDir) as NSString).abbreviatingWithTildeInPath)
        }
        if let role, !role.isEmpty { tooltip.append("Role: \(role)") }
        header.update(name: name, subtitle: subtitle, tooltip: tooltip.joined(separator: "\n"))
        header.setStatus(status)
    }

    // MARK: Menu actions

    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        add("Rename…", #selector(renameFromMenu))
        if kind == .claude { add("Edit Role…", #selector(editRoleFromMenu)) }
        menu.addItem(.separator())
        add(kind == .claude ? "Restart (Resume Session)" : "Restart", #selector(restartFromMenu))
        if kind == .claude {
            add("Restart with New Session", #selector(restartWithNewSessionFromMenu))
            add("Copy Session ID", #selector(copySessionID))
        }
        add("Show Folder in Finder", #selector(revealFolder))
        delegate?.tileWillShowMenu(self, menu: menu)
        menu.addItem(.separator())
        add("Close", #selector(closeFromMenu))
        return menu
    }

    func promptRename() {
        Prompts.text(in: window, title: "Rename console", value: name, confirm: "Rename") { [weak self] newName in
            guard let self, let newName, !newName.isEmpty else { return }
            self.name = newName
            self.updateHeader()
            self.delegate?.tileDidChange(self)
            self.delegate?.tileActivityDidChange(self, previousStatus: self.status)
        }
    }

    @objc private func editRoleFromMenu() {
        Prompts.text(in: window, title: "Role for \(name)",
                     message: "Added to Claude's system prompt. It takes effect when the console restarts.",
                     value: role ?? "", multiline: true, confirm: "Save and Restart") { [weak self] newRole in
            guard let self, let newRole else { return }
            self.role = newRole.isEmpty ? nil : newRole
            self.restart(newSession: false)
        }
    }

    @objc private func renameFromMenu() { promptRename() }
    @objc func restartFromMenu() { restart(newSession: false) }
    @objc private func restartWithNewSessionFromMenu() { restart(newSession: true) }
    @objc func closeFromMenu() { delegate?.tileDidRequestClose(self) }

    @objc private func copySessionID() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sessionID.uuidString.lowercased(), forType: .string)
    }

    @objc private func revealFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
    }
}

extension TileView: LocalProcessTerminalViewDelegate {
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, source === self.terminal else { return }
            self.terminalTitle = title
            self.updateHeader()
        }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, source === self.terminal else { return }
            let previous = self.status
            self.setStatus(.exited)
            self.updateHeader()
            self.delegate?.tileActivityDidChange(self, previousStatus: previous)
        }
    }
}

/// The tile's title bar: team stripe, status dot, name, status, what the agent is doing, restart and close.
final class TileHeaderView: FlippedView {
    weak var tile: TileView?
    var teamColor: NSColor? { didSet { stripe.layer?.backgroundColor = teamColor?.cgColor; stripe.isHidden = teamColor == nil } }
    private let stripe = NSView()
    private let dot = NSView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private lazy var restartButton = iconButton("arrow.clockwise", "Restart (resumes the Claude session)", #selector(restartPressed))
    private lazy var closeButton = iconButton("xmark", "Close console", #selector(closePressed))
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.tileHeader.cgColor
        stripe.wantsLayer = true
        stripe.isHidden = true
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        nameLabel.textColor = .labelColor
        statusLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        for view in [stripe, dot, nameLabel, statusLabel, subtitleLabel, restartButton, closeButton] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(name: String, subtitle: String, tooltip: String) {
        nameLabel.stringValue = name
        subtitleLabel.stringValue = subtitle
        toolTip = tooltip
        needsLayout = true
    }

    func setStatus(_ status: AgentStatus) {
        dot.layer?.backgroundColor = status.color.cgColor
        statusLabel.stringValue = status.label.uppercased()
        statusLabel.textColor = status.color
        if status == .working {
            guard dot.layer?.animation(forKey: "pulse") == nil else { return }
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.25
            pulse.duration = 0.7
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            dot.layer?.add(pulse, forKey: "pulse")
        } else {
            dot.layer?.removeAnimation(forKey: "pulse")
        }
        needsLayout = true
    }

    private func iconButton(_ symbol: String, _ help: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: help)!, target: self, action: action)
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = help
        return button
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        stripe.frame = NSRect(x: 0, y: 0, width: 4, height: height)
        dot.frame = NSRect(x: 13, y: (height - 8) / 2, width: 8, height: 8)
        nameLabel.sizeToFit()
        nameLabel.setFrameOrigin(NSPoint(x: 28, y: (height - nameLabel.frame.height) / 2))
        statusLabel.sizeToFit()
        statusLabel.setFrameOrigin(NSPoint(x: nameLabel.frame.maxX + 8, y: (height - statusLabel.frame.height) / 2))
        closeButton.frame = NSRect(x: bounds.width - 30, y: (height - 22) / 2, width: 22, height: 22)
        restartButton.frame = NSRect(x: bounds.width - 54, y: (height - 22) / 2, width: 22, height: 22)
        subtitleLabel.sizeToFit()
        let subtitleX = statusLabel.frame.maxX + 8
        subtitleLabel.frame = NSRect(x: subtitleX, y: (height - subtitleLabel.frame.height) / 2,
                                     width: max(0, restartButton.frame.minX - 8 - subtitleX), height: subtitleLabel.frame.height)
    }

    /// Everything but the buttons drags the tile.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
    }

    override func mouseDown(with event: NSEvent) {
        guard let tile, let canvas = tile.superview else { return }
        if event.clickCount == 2 {
            tile.promptRename()
            return
        }
        tile.delegate?.tileDidRequestFocus(tile, extendingSelection: event.modifierFlags.contains(.shift))
        dragStart = (canvas.convert(event.locationInWindow, from: nil), tile.frame.origin)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let tile, let canvas = tile.superview, let start = dragStart else { return }
        let point = canvas.convert(event.locationInWindow, from: nil)
        tile.setFrameOrigin(NSPoint(x: (start.origin.x + point.x - start.mouse.x).rounded(),
                                    y: (start.origin.y + point.y - start.mouse.y).rounded()))
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil, let tile else { return }
        dragStart = nil
        tile.delegate?.tileDidChange(tile)
    }

    override func menu(for event: NSEvent) -> NSMenu? { tile?.contextMenu() }

    @objc private func restartPressed() { tile?.restartFromMenu() }
    @objc private func closePressed() { tile?.closeFromMenu() }
}

/// Bottom-right corner handle that resizes the tile.
final class TileResizeGrip: FlippedView {
    weak var tile: TileView?
    private var dragStart: (mouse: NSPoint, size: NSSize)?

    override func draw(_ dirtyRect: NSRect) {
        let lines = NSBezierPath()
        lines.lineWidth = 1.2
        for inset: CGFloat in [6, 10] {
            lines.move(to: NSPoint(x: bounds.maxX - inset, y: bounds.maxY - 3))
            lines.line(to: NSPoint(x: bounds.maxX - 3, y: bounds.maxY - inset))
        }
        NSColor(white: 1, alpha: 0.3).setStroke()
        lines.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        guard let tile, let canvas = tile.superview else { return }
        tile.delegate?.tileDidRequestFocus(tile, extendingSelection: false)
        dragStart = (canvas.convert(event.locationInWindow, from: nil), tile.frame.size)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let tile, let canvas = tile.superview, let start = dragStart else { return }
        let point = canvas.convert(event.locationInWindow, from: nil)
        tile.setFrameSize(NSSize(width: max(TileView.minimumSize.width, (start.size.width + point.x - start.mouse.x).rounded()),
                                 height: max(TileView.minimumSize.height, (start.size.height + point.y - start.mouse.y).rounded())))
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil, let tile else { return }
        dragStart = nil
        tile.delegate?.tileDidChange(tile)
    }
}
