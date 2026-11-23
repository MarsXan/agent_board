import SwiftUI

enum ItemColumn: String, CaseIterable, Identifiable {
    case backlog, active, needsYou, done

    var id: String { rawValue }

    var title: String {
        switch self {
        case .backlog: "Backlog"
        case .active: "In progress"
        case .needsYou: "Needs you"
        case .done: "Done"
        }
    }

    var color: Color {
        switch self {
        case .backlog: .secondary
        case .active: Color(nsColor: Theme.working)
        case .needsYou: Color(nsColor: Theme.needsYou)
        case .done: Color(nsColor: Theme.done)
        }
    }
}

/// The project's work as a board: each item sits in the column its latest run puts it in.
struct ItemsView: View {
    @ObservedObject var workspace: ProjectWorkspace
    @ObservedObject var runs: RunCoordinator
    @ObservedObject var board: BoardController
    @State private var selected: String?
    @State private var creating: ItemKind?
    @State private var query = ""
    @State private var designing = false
    @State private var reporting = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                header
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(ItemColumn.allCases) { column in columnView(column) }
                    }
                    .padding(.bottom, 8)
                }
            }
            .padding(20)
            if let id = selected, let item = workspace.item(id) {
                Divider()
                ItemDetailView(item: item, workspace: workspace, runs: runs, board: board, close: { selected = nil })
                    .frame(width: 460)
            }
        }
        .sheet(item: $creating) { kind in
            NewItemSheet(kind: kind, workspace: workspace, board: board) { selected = $0 }
        }
        .sheet(isPresented: $reporting) {
            ProjectReportSheet(workspace: workspace, runs: runs)
        }
        .sheet(isPresented: $designing) {
            DesignerSheet(workspace: workspace, board: board, idea: board.designerIdea ?? "")
        }
        .onAppear(perform: openDesignerIfAsked)
        .onChange(of: board.designerIdea) { _, _ in openDesignerIfAsked() }
    }

    private func openDesignerIfAsked() {
        guard board.designerIdea != nil else { return }
        designing = true
    }

    private func setAutopilot(_ on: Bool) {
        var config = workspace.config
        config.autopilot = on
        do {
            try workspace.save(config)
            runs.autopilotChanged()
            board.showToast(on ? "Autopilot on: gates approve themselves when every step before them passed"
                               : "Autopilot off: every gate asks you")
        } catch {
            board.showError("Couldn't save autopilot: \(error.localizedDescription)")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Items").font(.system(size: 20, weight: .semibold))
                Text(summary).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            TextField("Search", text: $query)
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
            Toggle(isOn: Binding(get: { workspace.config.autopilot }, set: setAutopilot)) {
                Label("Autopilot", systemImage: "airplane")
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .help("Gates approve themselves when every step before them passed. An escalation, a loop out of rounds, failing checks or files that need your approval still ask you.")
            Button {
                reporting = true
            } label: {
                Label("Report", systemImage: "chart.bar")
            }
            .buttonStyle(ChipButtonStyle())
            .help("How the workflows do: time, cost, rework, and where runs wait for you")
            .disabled(runs.runs.isEmpty)
            Button {
                designing = true
            } label: {
                Label("From an idea…", systemImage: "lightbulb")
            }
            .buttonStyle(ChipButtonStyle())
            .help("Describe an idea; AgentBoard designs the team, the workflows and the first backlog")
            Menu {
                ForEach(ItemKind.allCases) { kind in
                    Button { creating = kind } label: { Label(kind.title, systemImage: kind.symbol) }
                }
            } label: {
                Label("New item", systemImage: "plus")
            } primaryAction: {
                creating = .feature
            }
            .menuStyle(.button)
            .buttonStyle(ChipButtonStyle())
            .fixedSize()
            Menu {
                let done = workspace.items.filter { column(for: $0) == .done }
                Button("Clear Done (\(done.count))…") {
                    board.deleteItems(Set(done.map(\.id)), title: "Delete the done items?")
                }
                .disabled(done.isEmpty)
                Divider()
                Button("Clear All Items (\(workspace.items.count))…", role: .destructive) {
                    board.deleteItems(Set(workspace.items.map(\.id)), title: "Delete all \(workspace.items.count) items?")
                }
                .disabled(workspace.items.isEmpty)
            } label: {
                Label("Clear", systemImage: "trash")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(ChipButtonStyle())
            .fixedSize()
            .help("Delete items in bulk")
            .accessibilityLabel("Clear")
        }
    }

    private var summary: String {
        let waiting = runs.needsYouRuns.count
        let active = runs.activeRuns.count
        var parts = ["\(workspace.items.count) item\(workspace.items.count == 1 ? "" : "s")"]
        if active > 0 { parts.append("\(active) running") }
        if waiting > 0 { parts.append("\(waiting) waiting for you") }
        return parts.joined(separator: " · ")
    }

    private func items(in column: ItemColumn) -> [WorkItem] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let order: [ItemPriority] = [.urgent, .high, .medium, .low]
        return workspace.items
            .filter { self.column(for: $0) == column }
            .filter { needle.isEmpty || $0.title.lowercased().contains(needle) || $0.body.lowercased().contains(needle) }
            .sorted {
                let left = runs.latestRun(for: $0.id)?.updatedAt ?? $0.created
                let right = runs.latestRun(for: $1.id)?.updatedAt ?? $1.created
                if column == .backlog {
                    return (order.firstIndex(of: $0.priority) ?? 9, $0.created) < (order.firstIndex(of: $1.priority) ?? 9, $1.created)
                }
                return left > right
            }
    }

    private func delete(_ item: WorkItem) {
        board.deleteItems([item.id], title: "Delete “\(item.title)”?")
    }

    private func column(for item: WorkItem) -> ItemColumn {
        guard let run = runs.latestRun(for: item.id) else { return .backlog }
        if run.needsPerson { return .needsYou }
        switch run.status {
        case .waiting:
            return .needsYou
        case .running:
            _ = board.revision
            let blocked = board.tiles.contains { $0.runID == run.id && $0.status == .needsYou }
            return blocked ? .needsYou : .active
        case .done, .failed, .cancelled:
            return .done
        }
    }

    private func columnView(_ column: ItemColumn) -> some View {
        let entries = items(in: column)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(column.color).frame(width: 7, height: 7)
                Text(column.title).font(.system(size: 12, weight: .semibold))
                Text("\(entries.count)").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 4)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(entries) { item in
                        Button { selected = item.id } label: {
                            ItemCard(item: item, run: runs.latestRun(for: item.id), workspace: workspace, runs: runs,
                                     isSelected: selected == item.id)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Delete…", role: .destructive) { delete(item) }
                        }
                        // One button per card, even when the card holds a progress bar.
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(item.title)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { selected = item.id }
                        .accessibilityAction(named: "Delete") { delete(item) }
                    }
                    if entries.isEmpty {
                        Text(column == .backlog ? "New items wait here until they start" : "Nothing here")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 270)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.03)))
    }
}

struct ItemCard: View {
    let item: WorkItem
    let run: RunState?
    let workspace: ProjectWorkspace
    let runs: RunCoordinator
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: item.kind.symbol).font(.system(size: 11))
                Text(item.kind.title).font(.system(size: 10, weight: .semibold))
                Spacer()
                if let size = item.size { Badge(text: "\(size.rawValue) item") }
                if item.priority == .high || item.priority == .urgent {
                    Badge(text: item.priority.rawValue, color: item.priority == .urgent ? .red : Color(nsColor: Theme.needsYou))
                }
            }
            .foregroundStyle(.secondary)
            Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(3)
            Text(status).font(.system(size: 11)).foregroundStyle(run?.tint ?? .secondary).lineLimit(2)
            if let children = childProgress {
                ProgressView(value: children.done, total: max(children.total, 1))
                    .controlSize(.small)
                Text("\(Int(children.done)) of \(Int(children.total)) backlog items done").font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(isSelected ? 0.12 : 0.06)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isSelected ? Color(nsColor: Theme.accent) : Color.white.opacity(0.06)))
        .contentShape(RoundedRectangle(cornerRadius: 10))
    }

    private var status: String {
        guard let run else {
            let waits = item.dependsOn.filter { workspace.item($0) != nil && runs.latestRun(for: $0)?.status != .done }
                .compactMap { workspace.item($0)?.title }
            if !waits.isEmpty { return "Waits for " + waits.joined(separator: ", ") }
            return "Not started · \(workspace.workflow(for: item)?.name ?? "no workflow")"
        }
        if let hold = run.hold, !run.status.isFinished { return "Paused: \(hold.message)" }
        switch run.status {
        case .waiting: return run.waiting?.message ?? "Waiting for you"
        case .running:
            if run.pullRequests?.isEmpty == false { return "Waiting for its pull request to merge" }
            let steps = run.activeNodes.map { node in
                let round = run.node(node).round
                return runs.title(of: node, in: run) + (round > 1 ? " · round \(round)" : "")
            }
            return steps.isEmpty ? "Starting" : steps.joined(separator: ", ")
        case .done: return run.pullRequestURL == nil ? "Done" : "Done · pull request merged"
        case .cancelled: return "Stopped"
        case .failed: return "Failed"
        }
    }

    private var childProgress: (done: Double, total: Double)? {
        let children = workspace.items.filter { $0.parent == item.id }
        guard !children.isEmpty else { return nil }
        let done = children.filter { runs.latestRun(for: $0.id)?.status == .done }.count
        return (Double(done), Double(children.count))
    }
}

/// An item and its run: the steps, the gate when it's waiting, every verdict, artifacts and the log.
struct ItemDetailView: View {
    let item: WorkItem
    @ObservedObject var workspace: ProjectWorkspace
    @ObservedObject var runs: RunCoordinator
    @ObservedObject var board: BoardController
    let close: () -> Void
    @State private var note = ""
    @State private var expanded: Set<UUID> = []

    private var run: RunState? { runs.latestRun(for: item.id) }
    private var workflow: WorkflowDefinition? { run.flatMap { workspace.workflow($0.workflowID) } ?? workspace.workflow(for: item) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if !item.body.isEmpty {
                    Text(item.body).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                }
                actions
                if let run, let hold = run.hold, !run.status.isFinished { spendingHold(run, hold) }
                if let run, let wait = run.waiting { gate(run, wait) }
                if let run, let workflow { steps(run, workflow) }
                if let run, !run.records.isEmpty { report(run) }
                children
                if let run, !run.records.isEmpty { timeline(run) }
                if let run { screenshots(run) }
                if let run { artifacts(run) }
                if let run { log(run) }
            }
            .padding(18)
        }
        .background(Color(nsColor: Theme.tile))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(item.kind.title, systemImage: item.kind.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Badge(text: "\(item.priority.rawValue) priority")
                if let size = item.size { Badge(text: "\(size.rawValue) item") }
                if let run { Badge(text: run.hold != nil && !run.status.isFinished ? "paused" : run.status.rawValue, color: run.tint) }
                if let run, let spent = run.spent, spent > 0 {
                    Text(spendingText(run, spent)).font(.system(size: 10)).foregroundStyle(.secondary)
                        .help("What this run's agents cost so far, as Claude estimates it")
                }
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.borderless).help("Close")
            }
            Text(item.title).font(.system(size: 17, weight: .semibold)).textSelection(.enabled)
            HStack(spacing: 6) {
                if let workflow { Badge(text: workflow.name, color: Color(nsColor: Theme.accent)) }
                ForEach(item.components, id: \.self) { Badge(text: $0) }
                if let run { Text(run.branch).font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1) }
            }
            let needs = item.dependsOn.compactMap { workspace.item($0) }
            if !needs.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Text("Waits for").font(.system(size: 11)).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(needs) { need in
                            let done = runs.latestRun(for: need.id)?.status == .done
                            Label(need.title, systemImage: done ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 11))
                                .foregroundStyle(done ? Color(nsColor: Theme.done) : .secondary)
                        }
                    }
                }
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if run == nil || run?.status.isFinished == true {
                Button {
                    board.startRun(item)
                } label: {
                    Label(run == nil ? "Start \(workflow?.name ?? "")" : "Run again", systemImage: "play.fill")
                }
                .buttonStyle(ChipButtonStyle())
                .disabled(workflow == nil)
            }
            if let run {
                // A done run's consoles are closed; its conversations stay in Claude's history.
                if board.tiles.contains(where: { $0.runID == run.id }) {
                    Button {
                        board.mode = .board
                        board.revealRun(run.id)
                    } label: {
                        Label("Show consoles", systemImage: "rectangle.3.group")
                    }
                    .buttonStyle(ChipButtonStyle())
                }
                if !run.status.isFinished {
                    Button(role: .destructive) {
                        Prompts.confirm(in: board.window, title: "Cancel this run?", message: "Its consoles stay open so you can look at them; the branch is kept.",
                                        confirm: "Cancel Run") { if $0 { runs.cancel(run.id) } }
                    } label: {
                        Label("Cancel", systemImage: "stop.fill")
                    }
                    .buttonStyle(ChipButtonStyle())
                }
                if let url = run.pullRequestURL.flatMap(URL.init(string:)) {
                    Link(destination: url) { Label("Pull request", systemImage: "arrow.up.right.square") }
                        .font(.system(size: 12, weight: .medium))
                }
            }
            Spacer()
            Button(role: .destructive) {
                board.deleteItems([item.id], title: "Delete “\(item.title)”?")
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .buttonStyle(ChipButtonStyle())
            .help("Delete this item, its backlog items and its runs")
        }
    }

    private func gate(_ run: RunState, _ wait: WaitReason) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(wait.isGate ? runs.title(of: wait.node, in: run) : "Stopped at \(runs.title(of: wait.node, in: run))",
                  systemImage: "hand.raised.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(nsColor: Theme.needsYou))
            Text(wait.message).font(.system(size: 12)).textSelection(.enabled)
            if let detail = wait.detail, !detail.isEmpty {
                ScrollView {
                    Text(detail).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.3)))
            }
            TextField(wait.isGate ? "Note for the team (sent with Send back)" : "Note for the retry (optional)", text: $note, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
            HStack {
                if wait.isGate {
                    Button("Approve") { answer(.approved) }.keyboardShortcut(.defaultAction)
                    Button("Send Back") { answer(.sentBack) }
                    Button("Reject", role: .destructive) { answer(.rejected) }
                } else {
                    Button("Continue") { answer(.approved) }
                        .help("Carry on as if the step succeeded")
                    Button("Retry Step") { answer(.sentBack) }
                        .help("Run the step again, with your note")
                    Button("Cancel Run", role: .destructive) { answer(.rejected) }
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: Theme.needsYou).opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: Theme.needsYou).opacity(0.5)))
    }

    /// "$4.20 of $25"
    private func spendingText(_ run: RunState, _ spent: Double) -> String {
        Spending.dollars(spent) + (runs.limit(of: run).map { " of \(Spending.dollars($0))" } ?? "")
    }

    private func spendingHold(_ run: RunState, _ hold: SpendingHold) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(hold.until == nil ? "Paused for spending" : "Waiting for Claude's usage limit",
                  systemImage: hold.until == nil ? "dollarsign.circle.fill" : "hourglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(nsColor: Theme.needsYou))
            Text(hold.message + (hold.until == nil
                    ? ". Steps that were working are interrupted, and no new step starts until you allow more."
                    : ". Steps already working finish; no new step starts until then. Continue Anyway starts them now."))
                .font(.system(size: 12)).textSelection(.enabled)
            HStack {
                // No Return shortcut: allowing more spending takes a deliberate click.
                Button(runs.continueTitle(for: run)) { runs.continueSpending(run.id) }
                    .help("Interrupted steps carry on where they were")
                Button("Cancel Run", role: .destructive) { runs.cancel(run.id) }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: Theme.needsYou).opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: Theme.needsYou).opacity(0.5)))
    }

    private func answer(_ answer: HumanAnswer) {
        guard let run else { return }
        runs.answer(run.id, answer, note: note)
        note = ""
    }

    /// The workflow's steps in reading order, with where the run is.
    private func steps(_ run: RunState, _ workflow: WorkflowDefinition) -> some View {
        // End steps show only once a run reaches them.
        let ordered = WorkflowLayout.readingOrder(workflow).filter { id in
            workflow.node(id)?.kind != .end || run.node(id).status != .idle
        }
        return VStack(alignment: .leading, spacing: 6) {
            Text("Steps").font(.system(size: 12, weight: .semibold))
            ForEach(ordered, id: \.self) { nodeID in
                let state = run.node(nodeID)
                let kind = workflow.node(nodeID)?.kind ?? .agent
                HStack(spacing: 8) {
                    stepIcon(state, waiting: run.waiting?.node == nodeID)
                    Image(systemName: kind.symbol).font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14)
                    Text(runs.title(of: nodeID, in: run)).font(.system(size: 12))
                    if state.round > 1 { Text("round \(state.round)").font(.system(size: 10)).foregroundStyle(.secondary) }
                    Spacer()
                    if let verdict = state.verdict, kind != .join { Badge(text: verdict, color: verdictColor(verdict)) }
                    if let tileID = state.tileID, board.tile(id: tileID) != nil {
                        Button {
                            board.mode = .board
                            board.reveal(tileID: tileID)
                        } label: { Image(systemName: "terminal") }
                            .buttonStyle(.borderless)
                            .help("Show this step's console")
                    }
                }
                .opacity(state.round == 0 ? 0.45 : 1)
            }
        }
    }

    @ViewBuilder
    private func stepIcon(_ state: NodeRunState, waiting: Bool) -> some View {
        if waiting {
            Image(systemName: "hand.raised.fill").foregroundStyle(Color(nsColor: Theme.needsYou))
        } else {
            switch state.status {
            case .running: ProgressView().controlSize(.mini)
            case .queued: Image(systemName: "clock").foregroundStyle(.secondary)
            case .stopped: Image(systemName: "hand.raised").foregroundStyle(Color(nsColor: Theme.needsYou))
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(verdictColor(state.verdict ?? "pass"))
            case .idle: Image(systemName: "circle").foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private var children: some View {
        let backlog = workspace.items.filter { $0.parent == item.id }
        if !backlog.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Backlog (\(backlog.count))").font(.system(size: 12, weight: .semibold))
                ForEach(backlog) { child in
                    let childRun = runs.latestRun(for: child.id)
                    HStack {
                        Image(systemName: child.kind.symbol).font(.system(size: 10)).foregroundStyle(.secondary)
                        Text(child.title).font(.system(size: 12)).lineLimit(1)
                        Spacer()
                        Badge(text: childRun?.status.rawValue ?? "backlog", color: childRun?.tint ?? .secondary)
                    }
                }
            }
        }
    }

    private func timeline(_ run: RunState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Timeline").font(.system(size: 12, weight: .semibold))
            ForEach(run.records.reversed()) { record in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Badge(text: record.verdict, color: verdictColor(record.verdict))
                        Text(runs.title(of: record.node, in: run)).font(.system(size: 12, weight: .medium))
                        if record.round > 1 { Text("round \(record.round)").font(.system(size: 10)).foregroundStyle(.secondary) }
                        Spacer()
                        Text(record.finishedAt, style: .time).font(.system(size: 10)).foregroundStyle(.tertiary)
                    }
                    if !record.summary.isEmpty {
                        Text(record.summary).font(.system(size: 11)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if !record.findings.isEmpty || (record.output ?? "").count > record.summary.count {
                        DisclosureGroup(isExpanded: Binding(get: { expanded.contains(record.id) },
                                                            set: { if $0 { expanded.insert(record.id) } else { expanded.remove(record.id) } })) {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(record.findings.enumerated()), id: \.offset) { _, finding in
                                    Text("• " + finding.oneLine).font(.system(size: 11)).textSelection(.enabled)
                                }
                                if let output = record.output, !output.isEmpty, output != record.summary {
                                    Text(output).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        } label: {
                            Text(record.findings.isEmpty ? "Output" : "\(record.findings.count) finding\(record.findings.count == 1 ? "" : "s")")
                                .font(.system(size: 11))
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04)))
            }
        }
    }

    /// Where the run's time and money went.
    private func report(_ run: RunState) -> some View {
        let report = RunReport.make(run: run, workflow: workflow, title: { runs.title(of: $0, in: run) })
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(report.steps.enumerated()), id: \.offset) { _, step in
                    HStack(spacing: 8) {
                        Text(step.title + (step.round > 1 ? " · round \(step.round)" : "")).font(.system(size: 11)).lineLimit(1)
                        Spacer()
                        Badge(text: step.verdict, color: verdictColor(step.verdict))
                        Text(step.kind == .human ? "—" : RunReport.duration(step.seconds))
                            .font(.system(size: 10)).monospacedDigit().frame(width: 62, alignment: .trailing)
                        Text(step.spent > 0 ? Spending.dollars(step.spent) : "")
                            .font(.system(size: 10)).monospacedDigit().frame(width: 54, alignment: .trailing)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 4)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Report").font(.system(size: 12, weight: .semibold))
                Text("\(RunReport.duration(report.totalSeconds)) in all: agents \(RunReport.duration(report.agentSeconds)), checks and git \(RunReport.duration(report.machineSeconds)), waiting for you \(RunReport.duration(report.waitingSeconds))"
                     + (report.spent > 0 ? " · \(Spending.dollars(report.spent))" : "")
                     + (report.reworkRounds > 0 ? " · \(report.reworkRounds) rework round\(report.reworkRounds == 1 ? "" : "s")" : ""))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    /// What the reviewers saw, as thumbnails; a click opens the picture.
    @ViewBuilder
    private func screenshots(_ run: RunState) -> some View {
        let pictures = runs.screenshots(of: run.id)
        if !pictures.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Screenshots (\(pictures.count))").font(.system(size: 12, weight: .semibold))
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(pictures, id: \.self) { url in
                            Button { NSWorkspace.shared.open(url) } label: {
                                VStack(spacing: 3) {
                                    if let image = NSImage(contentsOf: url) {
                                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(height: 150)
                                            .clipShape(RoundedRectangle(cornerRadius: 6))
                                    }
                                    Text(url.deletingPathExtension().lastPathComponent).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            .help(url.path)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func artifacts(_ run: RunState) -> some View {
        // Screenshots show above, as pictures.
        let screenshots = runs.screenshotsFolder(run.id).path
        let files = Array(Set(run.records.flatMap(\.artifacts))).filter { !$0.hasPrefix(screenshots) }.sorted()
        if !files.isEmpty, let place = run.worktrees.min(by: { $0.value < $1.value }) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Artifacts").font(.system(size: 12, weight: .semibold))
                ForEach(files, id: \.self) { file in
                    Button {
                        // A done run's worktree is removed; then the file comes from its branch.
                        let copies = workspace.files.runsFolder.appendingPathComponent(run.id).appendingPathComponent("artifacts")
                        if let path = RunGit.artifactPath(file, worktree: place.value, repository: place.key, branch: run.branch,
                                                          copies: copies) {
                            NSWorkspace.shared.open(URL(fileURLWithPath: path))
                        } else {
                            board.showToast("\(file) isn't in the run's worktree, its branch \(run.branch) or \(place.key)")
                        }
                    } label: {
                        Label(file, systemImage: "doc.text").font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
    }

    private func log(_ run: RunState) -> some View {
        DisclosureGroup("Run log (\(run.ledger.count))") {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(run.ledger.enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .top, spacing: 8) {
                        Text(entry.at, style: .time).font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                        Text(entry.text).font(.system(size: 11)).textSelection(.enabled)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12, weight: .semibold))
    }
}

/// A new item: what it is, which workflow it runs, and whether to start it now.
struct NewItemSheet: View {
    @State var kind: ItemKind
    @ObservedObject var workspace: ProjectWorkspace
    let board: BoardController
    let created: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var details = ""
    @State private var priority = ItemPriority.medium
    @State private var size: ItemSize?
    @State private var components: Set<String> = []
    @State private var startNow = true

    init(kind: ItemKind, workspace: ProjectWorkspace, board: BoardController, created: @escaping (String) -> Void) {
        _kind = State(initialValue: kind)
        self.workspace = workspace
        self.board = board
        self.created = created
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New item").font(.title3.weight(.semibold))
            Picker("Kind", selection: $kind) {
                ForEach(ItemKind.allCases) { kind in Label(kind.title, systemImage: kind.symbol).tag(kind) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            TextField(placeholder, text: $title)
                .textFieldStyle(.roundedBorder)
            VStack(alignment: .leading, spacing: 4) {
                Text("Details").font(.system(size: 11)).foregroundStyle(.secondary)
                TextEditor(text: $details)
                    .font(.system(size: 12))
                    .frame(height: 140)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.12)))
            }
            HStack {
                Picker("Priority", selection: $priority) {
                    ForEach(ItemPriority.allCases) { Text($0.rawValue.capitalized).tag($0) }
                }
                .frame(width: 200)
                Picker("Size", selection: $size) {
                    Text("Decided by its first step").tag(ItemSize?.none)
                    ForEach(ItemSize.allCases) { Text($0.title).tag(ItemSize?.some($0)) }
                }
                .frame(width: 260)
                .help("Small items skip the spec, most reviews and the approver, and run at medium effort")
                Spacer()
                Text(workspace.workflows.first { $0.forKinds.contains(kind) }.map { "Runs the \($0.name) workflow" } ?? "No workflow handles \(kind.rawValue) items yet")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            if !workspace.config.components.isEmpty {
                HStack(spacing: 10) {
                    Text("Components").font(.system(size: 11)).foregroundStyle(.secondary)
                    ForEach(workspace.config.components) { component in
                        Toggle(component.id, isOn: Binding(get: { components.contains(component.id) },
                                                           set: { if $0 { components.insert(component.id) } else { components.remove(component.id) } }))
                            .toggleStyle(.checkbox)
                    }
                }
            }
            Toggle("Start it now", isOn: $startNow)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(startNow ? "Create and Start" : "Create") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 620)
    }

    private var placeholder: String {
        switch kind {
        case .idea: "The product in one line"
        case .feature: "What should it do?"
        case .bug: "What's wrong?"
        case .chore: "What needs tidying?"
        case .release: "Release name, like 1.4.0"
        case .hotfix: "What's broken in production?"
        case .spike: "What do you want to find out?"
        }
    }

    private func create() {
        do {
            let item = try workspace.addItem(kind: kind, title: title.trimmingCharacters(in: .whitespaces),
                                             body: details.trimmingCharacters(in: .whitespacesAndNewlines),
                                             priority: priority, size: size, components: Array(components).sorted())
            created(item.id)
            if startNow { board.startRun(item) }
            dismiss()
        } catch {
            board.showError("Couldn't create the item: \(error.localizedDescription)")
        }
    }
}

/// How the project's workflows do across all their runs.
struct ProjectReportSheet: View {
    @ObservedObject var workspace: ProjectWorkspace
    @ObservedObject var runs: RunCoordinator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let report = ProjectReport.make(runs: runs.runs, workflows: workspace.workflows, title: { runs.title(of: $1, in: $0) })
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Report").font(.title3.weight(.semibold))
                Spacer()
                Text("\(runs.runs.count) runs · \(Spending.dollars(report.spent)) · waited for you \(RunReport.duration(report.waitingSeconds))")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    section("Workflows") {
                        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                            GridRow {
                                ForEach(["Workflow", "Runs", "Done", "Stopped", "Typical time", "Typical cost", "Sent back"], id: \.self) {
                                    Text($0).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                                }
                            }
                            ForEach(report.workflows, id: \.id) { line in
                                GridRow {
                                    Text(line.name).font(.system(size: 12, weight: .medium))
                                    Text("\(line.runs)")
                                    Text("\(line.done)")
                                    Text("\(line.failed)")
                                    Text(line.medianSeconds > 0 ? RunReport.duration(line.medianSeconds) : "—")
                                    Text(line.medianSpent > 0 ? Spending.dollars(line.medianSpent) : "—")
                                    Text("\(line.reworked)")
                                }
                                .font(.system(size: 12))
                            }
                        }
                        Text("Typical: the median of runs that got done. Sent back: runs where an agent had to redo its step (changes asked for, failing checks).")
                            .font(.system(size: 10)).foregroundStyle(.tertiary)
                    }
                    section("Steps that cost the most") { stepList(report.costliest) { Spending.dollars($0.spent) } }
                    section("Steps that take the longest") { stepList(report.slowest) { RunReport.duration($0.seconds) } }
                }
                .padding(18)
            }
            Divider()
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 720, height: 560)
    }

    private func stepList(_ lines: [ProjectReport.StepLine], value: @escaping (ProjectReport.StepLine) -> String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if lines.isEmpty { Text("Nothing yet").font(.system(size: 11)).foregroundStyle(.tertiary) }
            ForEach(lines, id: \.title) { line in
                HStack {
                    Text(line.title).font(.system(size: 12))
                    Text("\(line.count) round\(line.count == 1 ? "" : "s")").font(.system(size: 10)).foregroundStyle(.secondary)
                    Spacer()
                    Text(value(line)).font(.system(size: 11)).monospacedDigit()
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold))
            content()
        }
    }
}
