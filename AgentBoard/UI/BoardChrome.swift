import SwiftUI

struct ContentView: View {
    @ObservedObject private var board = BoardController.shared

    var body: some View {
        ZStack {
            // Hidden behind the other modes, so their screens sit on a plain background.
            Color(nsColor: Theme.canvas)
                .ignoresSafeArea()
            BoardCanvas(board: board, isShown: board.mode == .board)
                .ignoresSafeArea()
            if board.mode == .board {
                if board.tileCount == 0 {
                    EmptyBoardHint(board: board)
                }
                if board.showMap {
                    MissionMapView(board: board, orchestrator: board.orchestrator)
                        .padding(.horizontal, 20)
                        .padding(.top, 56)
                        .padding(.bottom, 132)
                }
            } else {
                ModePanel(board: board)
                    .padding(.horizontal, 16)
                    .padding(.top, 56)
                    .padding(.bottom, 82)
            }
            VStack {
                ModeSwitcher(board: board)
                    .padding(.top, 10)
                Spacer()
            }
            VStack(spacing: 10) {
                Spacer()
                if let activity = board.activity {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(activity).font(.system(size: 12))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                }
                if let toast = board.toast {
                    ToastView(toast: toast, dismiss: board.dismissToast)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                PlanCard(orchestrator: board.orchestrator, board: board)
                if board.mode == .board {
                    ChipBar(board: board)
                }
                CommandBar(board: board, voice: board.voice, orchestrator: board.orchestrator)
            }
            .padding(.bottom, 16)
            if board.mode == .board {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        ZoomControls(board: board)
                    }
                }
                .padding(16)
            }
        }
        .animation(.easeOut(duration: 0.15), value: board.toast)
        .frame(minWidth: 960, minHeight: 620)
        .preferredColorScheme(.dark)
    }
}

/// A short message above the command bar. Errors get an icon, wrap onto a few lines and close when clicked.
struct ToastView: View {
    let toast: Toast
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if toast.isError {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
            Text(toast.text)
                .font(.system(size: 12))
                .lineLimit(toast.isError ? 6 : 2)
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
            if toast.isError {
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Close")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: 640)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(toast.isError ? Color.red.opacity(0.5) : Color.white.opacity(0.08)))
        .padding(.horizontal, 20)
    }
}

/// The row of actions above the command bar, in the spirit of the reel's chips.
struct ChipBar: View {
    @ObservedObject var board: BoardController

    var body: some View {
        // Icons only when the window is too narrow for the labels.
        ViewThatFits(in: .horizontal) {
            chips(showSummary: true).labelStyle(.titleAndIcon)
            chips(showSummary: false).labelStyle(.iconOnly)
        }
    }

    private func chips(showSummary: Bool) -> some View {
        HStack(spacing: 6) {
            Button(action: board.chooseProject) {
                Label(board.projectName, systemImage: "folder")
            }
            .help("New consoles start in \(board.projectDisplayPath) (⌘O to change)")
            divider
            Button(action: board.newConsole) {
                Label("New console", systemImage: "plus")
            }
            .help("New \(board.defaultKind.title) console (⌘T)")
            Button { board.spawn(4) } label: {
                Label("Spawn 4", systemImage: "square.grid.2x2")
            }
            .help("Spawn 4 consoles (⇧⌘T)")
            Button(action: board.groupSelection) {
                Label("Group", systemImage: "rectangle.3.group")
            }
            .help("Make a team from the selected consoles (⌘G). Shift-click to select several.")
            .disabled(board.selectionCount == 0)
            Menu {
                ForEach(BoardController.presets) { preset in
                    Button {
                        board.spawnPreset(preset)
                    } label: {
                        Text(preset.title)
                        Text(preset.detail)
                    }
                }
            } label: {
                Label("Presets", systemImage: "square.stack.3d.up")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Presets")
            Button(action: board.pauseAll) {
                Label("Pause all", systemImage: "pause")
            }
            .help("Interrupt every working Claude console (⌥⌘P)")
            Button(action: board.resumeAll) {
                Label("Resume all", systemImage: "play")
            }
            .help("Tell paused consoles to continue (⌥⌘R)")
            Button { board.showMap.toggle() } label: {
                Label("Map", systemImage: "point.3.connected.trianglepath.dotted")
            }
            .help("Mission map (⇧⌘M)")
            Button(action: board.tidy) {
                Label("Tidy", systemImage: "rectangle.grid.2x2")
            }
            .help("Arrange teams and consoles in grids (⌥⌘L)")
            .disabled(board.tileCount == 0)
            ClearMenu(board: board)
            SettingsMenu(board: board)
            if showSummary {
                divider
                Text(summary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
        .buttonStyle(ChipButtonStyle())
        .padding(8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08)))
        .shadow(color: .black.opacity(0.4), radius: 14, y: 4)
    }

    private var summary: String {
        _ = board.revision
        var parts = ["\(board.tileCount) console\(board.tileCount == 1 ? "" : "s")"]
        if board.workingCount > 0 { parts.append("\(board.workingCount) working") }
        if board.needsYouCount > 0 { parts.append("\(board.needsYouCount) need\(board.needsYouCount == 1 ? "s" : "") you") }
        return parts.joined(separator: " · ")
    }

    private var divider: some View {
        Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 18).padding(.horizontal, 2)
    }
}

/// Closing consoles in bulk. Anything that stops a running agent asks first.
struct ClearMenu: View {
    @ObservedObject var board: BoardController

    var body: some View {
        let _ = board.revision
        Menu {
            Button("Close Selected (\(board.selectionCount))…", action: board.closeSelected)
                .disabled(board.selectionCount == 0)
            Button("Close Exited (\(board.exitedTiles.count))", action: board.closeExited)
                .disabled(board.exitedTiles.isEmpty)
            Button("Close Idle and Done (\(board.finishedTiles.count))…", action: board.closeFinished)
                .disabled(board.finishedTiles.isEmpty)
            if !board.teams.isEmpty {
                Divider()
                Menu("Close Team") {
                    ForEach(board.teams) { team in
                        Button("\(team.name) (\(board.members(of: team.id).count))…") { board.closeTeam(team.id) }
                    }
                }
                Button("Ungroup All Teams", action: board.ungroupAll)
            }
            Divider()
            Button("Clear Board…", role: .destructive, action: board.clearBoard)
                .disabled(board.tileCount == 0)
        } label: {
            Label("Clear", systemImage: "trash")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Close consoles in bulk")
        .accessibilityLabel("Clear")
    }
}

struct SettingsMenu: View {
    @ObservedObject var board: BoardController
    @ObservedObject var spending: SpendingTracker

    init(board: BoardController) {
        _board = ObservedObject(wrappedValue: board)
        _spending = ObservedObject(wrappedValue: board.spending)
    }

    var body: some View {
        Menu {
            Picker("New consoles run", selection: $board.defaultKind) {
                ForEach(AgentKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            Picker("Claude permission mode", selection: $board.permissionMode) {
                Text("Claude's default (asks first)").tag(String?.none)
                Text("Accept edits").tag(String?.some("acceptEdits"))
                Text("Auto mode").tag(String?.some("auto"))
                Text("Plan only").tag(String?.some("plan"))
                Text("Bypass permissions (no checks)").tag(String?.some("bypassPermissions"))
            }
            Toggle("Own git worktree for each new console", isOn: $board.useWorktrees)
            Picker("Claude account", selection: $board.claudeConfigDir) {
                ForEach(ClaudeAccounts.detect()) { account in
                    Text(account.label).tag(account.folder)
                }
            }
            Text("These apply to consoles started from now on")
            Text("Open consoles keep their Claude account, so their conversations resume.")
            Divider()
            Picker("Spending limit per run", selection: $spending.limits.perRun) {
                Text("No limit").tag(Double?.none)
                ForEach(SpendingLimits.runChoices, id: \.self) { Text(Spending.dollars($0)).tag(Double?.some($0)) }
            }
            Picker("Spending limit per day", selection: $spending.limits.perDay) {
                Text("No limit").tag(Double?.none)
                ForEach(SpendingLimits.dayChoices, id: \.self) { Text(Spending.dollars($0)).tag(Double?.some($0)) }
            }
            if spending.overDailyLimit, let perDay = spending.limits.perDay {
                Button("Raise Today's Limit by \(Spending.dollars(perDay))", action: spending.raiseToday)
            }
            Text(spending.todaySummary + " (Claude's estimate)")
            Divider()
            Picker("Hold runs at plan usage", selection: $spending.planLimit) {
                Text("Never").tag(Double?.none)
                ForEach(SpendingTracker.planLimitChoices, id: \.self) { Text("\(Int($0))%").tag(Double?.some($0)) }
            }
            Text(spending.usageSummary(account: board.currentAccountFolder) ?? "Plan usage shows once a Claude console is open")
        } label: {
            Image(systemName: "gearshape")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Settings for new consoles, and spending limits")
        .accessibilityLabel("Settings")
    }
}

/// "Hold space to speak · @ to direct · / for commands": @team or @agent sends straight to them, a /command
/// runs, and anything else goes to the orchestrator.
struct CommandBar: View {
    @ObservedObject var board: BoardController
    @ObservedObject var voice: VoiceInput
    @ObservedObject var orchestrator: Orchestrator
    @FocusState private var focused: Bool
    /// The highlighted row of the @ or / list.
    @State private var highlighted = 0
    /// The text the list was closed at with Esc; it opens again once the text changes.
    @State private var dismissedAt: String?

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if orchestrator.isPlanning {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "sparkles").foregroundStyle(Color(nsColor: Theme.accent))
                }
            }
            .frame(width: 18)
            TextField(placeholder, text: $board.commandText)
                .accessibilityLabel("Command")
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .onSubmit { board.submitCommand() }
                .onKeyPress(keys: [.tab, .return, .upArrow, .downArrow, .escape]) { press in
                    handleListKey(press.key)
                }
            if orchestrator.isPlanning {
                Button("Cancel planning") { orchestrator.cancel() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
            }
            Button(action: voice.toggle) {
                Image(systemName: voice.isListening ? "mic.fill" : "mic")
                    .foregroundStyle(voice.isListening ? Color(nsColor: Theme.accent) : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help("Dictate, or hold Space while the command bar is empty")
            .accessibilityLabel(voice.isListening ? "Stop dictating" : "Dictate")
            Button(action: board.submitCommand) {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 18))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Send")
            .disabled(board.commandText.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 700)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14)
            .strokeBorder(voice.isListening ? Color(nsColor: Theme.accent) : Color.white.opacity(0.1),
                          lineWidth: voice.isListening ? 1.5 : 1))
        // Floats above the bar, over the chips, so nothing on the board moves while it's open: the list's bottom
        // sits on a line of no height along the bar's top edge.
        .overlay(alignment: .top) {
            Color.clear.frame(height: 0)
                .overlay(alignment: .bottom) {
                    if !suggestions.isEmpty {
                        SuggestionList(rows: suggestions, highlighted: $highlighted) { board.commandText = $0.completion }
                            .padding(.bottom, 8)
                    }
                }
        }
        .onChange(of: focused) { _, isFocused in board.commandBarFocused = isFocused }
        .onChange(of: board.commandFocusRequest) { _, _ in focused = true }
        .onChange(of: board.commandText) { _, _ in
            highlighted = 0
            if dismissedAt != board.commandText { dismissedAt = nil }
        }
    }

    private var placeholder: String {
        if voice.isListening { return "Listening… release Space when you're done" }
        if orchestrator.isPlanning { return "The orchestrator is planning…" }
        return "Hold space to speak · @ to direct · / for commands · or describe what to build"
    }

    /// After a trailing @: everyone, the teams and the consoles the typed name finds. After a /: the commands.
    private var suggestions: [SuggestionRow] {
        let text = board.commandText
        guard dismissedAt != text else { return [] }
        if let prefix = Mentions.prefix(in: text) {
            _ = board.revision
            return board.mentionSuggestions(prefix: prefix).map { SuggestionRow($0, completing: text) }
        }
        return SlashCommands.matching(text).map(SuggestionRow.init)
    }

    /// While the list is open: ↑↓ move through it, Tab or Return picks, Esc closes it. Return on a whole command
    /// that needs nothing more still runs it.
    private func handleListKey(_ key: KeyEquivalent) -> KeyPress.Result {
        let rows = suggestions
        guard !rows.isEmpty else { return .ignored }
        let row = min(highlighted, rows.count - 1)
        switch key {
        case .downArrow: highlighted = min(row + 1, rows.count - 1)
        case .upArrow: highlighted = max(row - 1, 0)
        case .escape: dismissedAt = board.commandText
        case .return where rows[row].runsAsTyped
            && board.commandText.trimmingCharacters(in: .whitespaces).lowercased() == rows[row].label.lowercased():
            return .ignored
        default: board.commandText = rows[row].completion
        }
        return .handled
    }
}

/// One row of the command bar's list: an @mention or a /command.
struct SuggestionRow {
    /// What the row shows in the accent color: "@Frontend", "/feature".
    let label: String
    /// What goes after it, like "<text>"; empty for mentions.
    let argument: String
    let detail: String
    let icon: String
    /// The command bar's text once the row is picked.
    let completion: String
    /// Return on exactly this text runs it, like "/factory status", rather than completing it.
    let runsAsTyped: Bool

    init(_ target: MentionTarget, completing text: String) {
        label = "@" + target.name
        argument = ""
        detail = target.detail
        icon = switch target.kind {
        case .everyone: "person.3"
        case .team: "square.stack.3d.up"
        case .console: "terminal"
        }
        completion = Mentions.complete(text, with: target.name)
        runsAsTyped = false
    }

    init(_ command: SlashCommand) {
        label = command.text
        argument = command.argument
        detail = command.detail
        icon = switch command.text {
        case "/feature": "star"
        case "/bug": "ladybug"
        case "/chore": "wrench.and.screwdriver"
        case "/release": "shippingbox"
        case "/hotfix": "flame"
        case "/spike": "magnifyingglass"
        case "/idea": "lightbulb"
        case "/factory": "gearshape.2"
        case "/factory status": "list.bullet"
        case "/factory approve": "checkmark.circle"
        case "/factory reject": "xmark.circle"
        case "/factory back": "arrow.uturn.backward"
        case "/factory cancel": "stop.circle"
        default: "chevron.right"
        }
        completion = command.text + " "
        runsAsTyped = command.runsAlone
    }
}

/// The list the command bar opens above itself after an @ or a /: every match, with what each one is.
struct SuggestionList: View {
    let rows: [SuggestionRow]
    @Binding var highlighted: Int
    let pick: (SuggestionRow) -> Void

    private let rowHeight: CGFloat = 30
    private let visibleRows = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.label) { index, row in
                            self.row(row, isHighlighted: index == min(highlighted, rows.count - 1))
                                .id(index)
                                .onHover { if $0 { highlighted = index } }
                        }
                    }
                    .padding(.horizontal, 6)
                }
                .scrollIndicators(rows.count > visibleRows ? .automatic : .never)
                .frame(height: rowHeight * CGFloat(min(rows.count, visibleRows)))
                .onChange(of: highlighted) { _, row in proxy.scrollTo(row) }
            }
            .padding(.top, 6)
            Text("↑↓ to choose · Tab or Return to pick · Esc to close")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
        }
        .frame(width: 700, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.1)))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
    }

    private func row(_ row: SuggestionRow, isHighlighted: Bool) -> some View {
        Button { pick(row) } label: {
            HStack(spacing: 12) {
                Image(systemName: row.icon)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                (Text(row.label).font(.system(size: 13, weight: .semibold)).foregroundColor(Color(nsColor: Theme.accent))
                    + Text(row.argument.isEmpty ? "" : " " + row.argument).font(.system(size: 12)).foregroundColor(.secondary))
                    .lineLimit(1)
                    .frame(width: 250, alignment: .leading)
                Text(row.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: rowHeight)
            .background(RoundedRectangle(cornerRadius: 7).fill(isHighlighted ? Color.white.opacity(0.1) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.label)
        .accessibilityHint(row.detail)
    }
}

/// The orchestrator's plan, waiting for the user to send or discard it.
struct PlanCard: View {
    @ObservedObject var orchestrator: Orchestrator
    let board: BoardController

    var body: some View {
        if let plan = orchestrator.plan {
            let ready = plan.assignments.filter { $0.tileID != nil }.count
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "sparkles").foregroundStyle(Color(nsColor: Theme.accent))
                    Text("Orchestrator plan").font(.headline)
                    Spacer()
                    Text(plan.request).lineLimit(1).foregroundStyle(.secondary).font(.system(size: 11)).frame(maxWidth: 320, alignment: .trailing)
                }
                if !plan.summary.isEmpty {
                    Text(plan.summary).foregroundStyle(.secondary).font(.system(size: 12))
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(plan.assignments) { assignment in
                            HStack(alignment: .top, spacing: 10) {
                                Text("@" + assignment.agent)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(assignment.tileID == nil ? Color.red : Color(nsColor: Theme.accent))
                                    .frame(width: 80, alignment: .leading)
                                Text(assignment.task)
                                    .font(.system(size: 12))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .frame(maxHeight: 240)
                HStack {
                    if ready < plan.assignments.count {
                        Text("Names in red aren't on the board and will be skipped")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Discard") { orchestrator.plan = nil }
                    Button("Send \(ready) Task\(ready == 1 ? "" : "s")") { orchestrator.send(plan, board: board) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(ready == 0)
                }
            }
            .padding(16)
            .frame(width: 700)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color(nsColor: Theme.accent).opacity(0.5)))
        }
    }
}

struct ZoomControls: View {
    @ObservedObject var board: BoardController

    var body: some View {
        HStack(spacing: 4) {
            Button(action: board.zoomOut) { Image(systemName: "minus") }
                .help("Zoom out (⌘-)")
                .accessibilityLabel("Zoom out")
            Button(action: board.zoomToActualSize) {
                Text("\(board.zoomPercent)%").monospacedDigit().frame(minWidth: 36)
            }
            .help("Actual size (⌘0)")
            Button(action: board.zoomIn) { Image(systemName: "plus") }
                .help("Zoom in (⌘=)")
                .accessibilityLabel("Zoom in")
            Button(action: board.zoomToFitAll) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .help("Zoom to fit (⌘9)")
                .accessibilityLabel("Zoom to fit")
                .disabled(board.tileCount == 0)
        }
        .buttonStyle(ChipButtonStyle())
        .padding(6)
        .background(.regularMaterial, in: Capsule())
    }
}

struct ChipButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0.06)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14)))
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.4)
    }
}

struct EmptyBoardHint: View {
    @ObservedObject var board: BoardController

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.3.group")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text("Your board is empty")
                .font(.title3.weight(.semibold))
            Text("New consoles start in \(board.projectDisplayPath)")
                .foregroundStyle(.secondary)
            HStack {
                Button("Choose Folder…", action: board.chooseProject)
                Button("Feature Squad") { board.spawnPreset(BoardController.presets[0]) }
                Button("New Console", action: board.newConsole)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 6)
        }
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}
