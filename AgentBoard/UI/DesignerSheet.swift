import AppKit
import SwiftUI

/// Runs the workflow designer: one `claude -p` call held to the design schema.
@MainActor
final class DesignerModel: ObservableObject {
    @Published var idea = ""
    @Published var parts: Set<String> = []
    @Published var stack = ""
    @Published var quality = "product"
    @Published var budget = "balanced"
    /// How much process the idea gets; a guess from the idea until the person picks one.
    @Published var scope = IdeaScope.medium
    @Published var scopeChosen = false
    /// Other folders the product already has code in.
    @Published var repositories: [URL] = []
    @Published private(set) var isDesigning = false
    @Published private(set) var started: Date?
    @Published private(set) var proposal: DesignProposal?
    @Published private(set) var failure: String?
    /// How long the design took and what it cost, when claude reported it.
    @Published private(set) var stats: String?
    /// What the designer did lately, newest last.
    @Published private(set) var activity: [String] = []
    /// The part of the design being written and how much of it there is, once Claude starts writing it.
    @Published private(set) var writing: (section: String?, characters: Int)?
    private var process: Process?

    init(idea: String = "") {
        self.idea = idea
        scope = IdeaScope.suggest(idea: idea, parts: [])
    }

    static let partChoices: [(title: String, kind: String)] = [
        ("Backend API", "backend"), ("Admin dashboard", "dashboard"), ("Web app", "web"), ("Game server", "game-server"),
        ("iOS", "mobile-ios"), ("Android", "mobile-android"), ("Flutter", "flutter"), ("React Native", "react-native"),
        ("Kotlin Multiplatform", "kmp"), ("DevOps", "devops"),
    ]

    private func request(for workspace: ProjectWorkspace) -> DesignRequest {
        var existing = workspace.config.components.isEmpty ? ComponentDetector.detect(in: workspace.root) : workspace.config.components
        let known = Set(existing.map(\.path))
        existing += WorkflowDesigner.components(inRepositories: repositories, from: workspace.root).filter { !known.contains($0.path) }
        return DesignRequest(projectName: workspace.config.name, idea: idea.trimmingCharacters(in: .whitespacesAndNewlines),
                             parts: Self.partChoices.map(\.kind).filter(parts.contains), stack: stack,
                             quality: quality, budget: budget, scope: scope.rawValue, existing: existing,
                             mobileToolkit: MobileToolkit.installedFolder != nil || workspace.config.packs.contains { $0.name == "mobile-core" },
                             repositories: repositories.map(\.path))
    }

    func design(for workspace: ProjectWorkspace) {
        if let refusal = BoardController.shared.checkDailySpending(for: "Designing") {
            failure = refusal
            return
        }
        let request = request(for: workspace)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["claude", "-p", WorkflowDesigner.prompt(request), "--output-format", "stream-json", "--verbose",
                             // A medium idea's design is smaller, and Sonnet writes it in a fraction of Opus's time.
                             "--include-partial-messages", "--json-schema", WorkflowDesigner.schema, "--model", request.scope == "medium" ? "sonnet" : "opus",
                             "--effort", "high", "--no-session-persistence", "--tools", "Read,Glob,Grep"]
            + repositories.flatMap { ["--add-dir", $0.path] }
            + Self.leanArguments()
        process.environment = AgentLauncher.baseEnvironment()
        process.currentDirectoryURL = workspace.root
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            failure = "Couldn't start claude: \(error.localizedDescription)"
            Log.error("Couldn't start the workflow designer", error)
            return
        }
        Log.info("Designing workflows for \(workspace.root.path)")
        self.process = process
        isDesigning = true
        started = Date()
        failure = nil
        proposal = nil
        stats = nil
        activity = []
        writing = nil
        let designs = Self.designsFolder(workspace)
        let run = DesignRun()
        DispatchQueue.main.asyncAfter(deadline: .now() + 900) {
            guard self.process === process else { return }
            run.timedOut = true
            process.terminate()
        }

        DispatchQueue.global().async {
            run.errors = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var progress = DesignProgress()
            var result: String?
            var pending = Data()
            let reader = output.fileHandleForReading
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                while let end = pending.firstIndex(of: 0x0A) {
                    let line = String(decoding: pending[pending.startIndex..<end], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...end)
                    var updates: [DesignProgress.Event] = []
                    for event in progress.read(line) {
                        if case .result(let text) = event { result = text } else { updates.append(event) }
                    }
                    if !updates.isEmpty {
                        DispatchQueue.main.async { if self.process === process { self.apply(updates) } }
                    }
                }
            }
            process.waitUntilExit()
            if let result { Self.keep(result, in: designs) }
            let cost = result.flatMap(Spending.resultCost)
            DispatchQueue.main.async {
                if let cost { BoardController.shared.spending.add(cost, for: "The workflow designer") }
                guard self.process === process else { return }
                self.process = nil
                self.isDesigning = false
                if run.timedOut {
                    self.failure = "The designer took too long (15 minutes)"
                } else {
                    self.read(result ?? "", request: request, otherwise: run.errors.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        }
    }

    /// What a design run's threads share: whether it timed out, and what claude wrote to stderr.
    private final class DesignRun: @unchecked Sendable {
        var timedOut = false
        var errors = ""
    }

    private func apply(_ events: [DesignProgress.Event]) {
        for event in events {
            switch event {
            case .activity(let text):
                if activity.last != text { activity.append(text) }
                if activity.count > 6 { activity.removeFirst(activity.count - 6) }
            case .writing(let design):
                writing = (DesignProgress.section(of: design), design.utf8.count)
            case .result:
                break
            }
        }
    }

    /// Opens a design kept from an earlier run, without asking claude again.
    func reopen(_ url: URL, for workspace: ProjectWorkspace) {
        guard let text = Log.attempt("Couldn't read the design \(url.path)", { try String(contentsOf: url, encoding: .utf8) }) else {
            failure = "Couldn't read \(url.lastPathComponent)"
            return
        }
        failure = nil
        read(text, request: request(for: workspace), otherwise: "")
    }

    /// Turns claude's JSON reply into a proposal, or says why it can't.
    private func read(_ text: String, request: DesignRequest, otherwise output: String) {
        guard let data = text.data(using: .utf8),
              let wrapper = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            failure = "The designer failed: \(output.isEmpty ? "claude returned nothing" : String(output.prefix(400)))"
            Log.error("The workflow designer returned no result: \(output.prefix(2_000))")
            return
        }
        stats = Self.stats(wrapper)
        if wrapper["is_error"] as? Bool == true {
            failure = "The designer failed: \((wrapper["result"] as? String).map { String($0.prefix(400)) } ?? "no details")"
            return
        }
        guard let design = wrapper["structured_output"] as? [String: Any] else {
            failure = (wrapper["result"] as? String).map { "The design came back without its structure: \($0.prefix(300))" } ?? "The design came back empty"
            return
        }
        if idea.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            idea = (design["project"] as? [String: Any])?["idea"] as? String ?? ""
        }
        proposal = WorkflowDesigner.proposal(from: design, request: request)
    }

    /// No plugins or MCP servers for a one-off `claude -p` call that only reads files: it starts faster and costs less.
    static func leanArguments() -> [String] {
        let lean = AgentLauncher.lean(account: ClaudeAccounts.selected, keepPlugins: [], keepMCP: [], project: nil)
        return ["--settings", lean.settings, "--strict-mcp-config"]
    }

    static func designsFolder(_ workspace: ProjectWorkspace) -> URL {
        workspace.files.runsFolder.appendingPathComponent("designs", isDirectory: true)
    }

    /// The newest design kept for this project.
    static func lastDesign(in workspace: ProjectWorkspace) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: designsFolder(workspace), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.max { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Keeps claude's raw reply in `.agentboard/runs/designs/` (git-ignored), to look into or apply again.
    private nonisolated static func keep(_ output: String, in folder: URL) {
        guard !output.isEmpty else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        Log.attempt("Couldn't keep the design in \(folder.path)") {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try output.write(to: folder.appendingPathComponent("design-\(formatter.string(from: Date())).json"), atomically: true, encoding: .utf8)
        }
    }

    /// "Designed in 2 min 14 s for $1.92"
    private static func stats(_ wrapper: [String: Any]) -> String? {
        guard let milliseconds = (wrapper["duration_ms"] as? NSNumber)?.intValue else { return nil }
        let seconds = milliseconds / 1000
        var text = "Designed in " + (seconds >= 60 ? "\(seconds / 60) min \(seconds % 60) s" : "\(seconds) s")
        if let cost = (wrapper["total_cost_usd"] as? NSNumber)?.doubleValue { text += String(format: " for $%.2f", cost) }
        return text
    }

    func cancel() {
        process?.terminate()
        process = nil
        isDesigning = false
    }

    func startOver() {
        proposal = nil
        failure = nil
    }
}

/// From an idea to a team and workflows: describe it, let the designer propose, review, save.
struct DesignerSheet: View {
    @ObservedObject var workspace: ProjectWorkspace
    @ObservedObject var board: BoardController
    @StateObject private var model: DesignerModel
    @Environment(\.dismiss) private var dismiss

    init(workspace: ProjectWorkspace, board: BoardController, idea: String = "") {
        self.workspace = workspace
        self.board = board
        _model = StateObject(wrappedValue: DesignerModel(idea: idea))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("New project from an idea", systemImage: "lightbulb").font(.title3.weight(.semibold))
                Spacer()
                Text((workspace.root.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.head)
            }
            .padding(18)
            Divider()
            Group {
                if let proposal = model.proposal {
                    review(proposal)
                } else if model.isDesigning {
                    designing
                } else {
                    form
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer.padding(14)
        }
        .frame(width: 780, height: 720)
        .onDisappear {
            model.cancel()
            board.designerIdea = nil
        }
    }

    // MARK: Form

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("The idea").font(.system(size: 12, weight: .semibold))
                    TextEditor(text: $model.idea)
                        .font(.system(size: 13))
                        .frame(height: 140)
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.12)))
                    Text("Who it's for, what they do with it, and anything you already know: platforms, scale, payments, languages.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Size").font(.system(size: 12, weight: .semibold))
                    Picker("Size", selection: Binding(get: { model.scope }, set: { model.scope = $0; model.scopeChosen = true })) {
                        ForEach(IdeaScope.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 300)
                    Text(model.scope.help + (model.scopeChosen ? "" : " A guess from your idea: change it if it's wrong."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("What it needs").font(.system(size: 12, weight: .semibold))
                    FlexibleRow(items: DesignerModel.partChoices.map(\.kind)) { kind in
                        let title = DesignerModel.partChoices.first { $0.kind == kind }?.title ?? kind
                        Toggle(title, isOn: Binding(get: { model.parts.contains(kind) }, set: { on in
                            if on { model.parts.insert(kind) } else { model.parts.remove(kind) }
                        }))
                        .toggleStyle(.button)
                        .font(.system(size: 12))
                    }
                    Text("Leave them all off to let the designer decide. Only what you pick gets builders and reviewers.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Stack hints (optional)").font(.system(size: 12, weight: .semibold))
                    TextField("NestJS, Postgres, Redis, React admin, Docker Compose on a VPS", text: $model.stack)
                        .textFieldStyle(.roundedBorder)
                }
                if model.scope != .small {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Existing repositories (optional)").font(.system(size: 12, weight: .semibold))
                        ForEach(model.repositories, id: \.self) { repository in
                            HStack(spacing: 6) {
                                Image(systemName: "folder").font(.system(size: 11)).foregroundStyle(.secondary)
                                Text((repository.path as NSString).abbreviatingWithTildeInPath)
                                    .font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.head)
                                Spacer()
                                Button { model.repositories.removeAll { $0 == repository } } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.borderless)
                                    .help("Remove")
                            }
                        }
                        Button("Add Repository…", action: addRepositories)
                        Text("Other folders the product already has code in, such as a separate backend. The designer reads them, and their components join the project.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    HStack(alignment: .top, spacing: 24) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Quality bar").font(.system(size: 12, weight: .semibold))
                            Picker("Quality", selection: $model.quality) {
                                Text("Prototype").tag("prototype")
                                Text("Product").tag("product")
                                Text("Critical").tag("critical")
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            Text(qualityHelp).font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 300, alignment: .leading)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Model budget").font(.system(size: 12, weight: .semibold))
                            Picker("Budget", selection: $model.budget) {
                                Text("Economy").tag("economy")
                                Text("Balanced").tag("balanced")
                                Text("Best").tag("best")
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            Text(budgetHelp).font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 300, alignment: .leading)
                        }
                    }
                }
                if let failure = model.failure {
                    Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.system(size: 12))
                }
            }
            .padding(20)
        }
        .onChange(of: model.idea) { _, _ in suggestScope() }
        .onChange(of: model.parts) { _, _ in suggestScope() }
    }

    /// Until the person picks a size, it follows what they write.
    private func suggestScope() {
        guard !model.scopeChosen else { return }
        model.scope = IdeaScope.suggest(idea: model.idea, parts: model.parts)
    }

    private func addRepositories() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = workspace.root.deletingLastPathComponent()
        panel.message = "Choose folders the product already has code in"
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        let project = workspace.root.resolvingSymlinksInPath().path
        for url in panel.urls where url.resolvingSymlinksInPath().path != project && !model.repositories.contains(url) {
            model.repositories.append(url)
        }
    }

    private var qualityHelp: String {
        switch model.quality {
        case "prototype": "Fast: one code review and checks."
        case "critical": "Strict: every reviewer that applies, tests first, you approve every merge."
        default: "A spec, tests, parallel reviews and an approver; you decide escalations."
        }
    }

    private var budgetHelp: String {
        switch model.budget {
        case "economy": "Haiku and Sonnet; Opus only for the architect and approver."
        case "best": "Opus everywhere, with high effort."
        default: "Opus where mistakes are costly, Sonnet for building and routine reviews."
        }
    }

    // MARK: Designing

    private var designing: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(spacing: 14) {
                ProgressView().controlSize(.large)
                Text("Designing the team and workflows…").font(.system(size: 14, weight: .semibold))
                if let started = model.started {
                    let seconds = Int(context.date.timeIntervalSince(started))
                    let elapsed = seconds >= 60 ? "\(seconds / 60) min \(seconds % 60) s" : "\(seconds) s"
                    if let writing = model.writing {
                        Text("\(elapsed) · writing \(writing.section ?? "the design") · "
                             + ByteCountFormatter.string(fromByteCount: Int64(writing.characters), countStyle: .file))
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    } else {
                        Text("\(elapsed) · Opus is reading the idea\(workspace.config.components.isEmpty ? "" : " and the project") and planning the work")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                if !model.activity.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(model.activity.enumerated()), id: \.offset) { index, line in
                            Text(line).font(.system(size: 11)).lineLimit(1)
                                .foregroundStyle(index == model.activity.count - 1 ? .secondary : .tertiary)
                        }
                    }
                    .frame(width: 560, alignment: .leading)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04)))
                }
                Text("A design usually takes 5 to 10 minutes.").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: Review

    private func review(_ proposal: DesignProposal) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let stats = model.stats {
                    Text(stats).font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                if !proposal.notes.isEmpty {
                    Text(proposal.notes).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                }
                section("Components") {
                    ForEach(proposal.config.components) { component in
                        HStack(alignment: .top) {
                            Badge(text: component.kind, color: Color(nsColor: Theme.accent))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(component.id) · \(component.path)").font(.system(size: 12, weight: .medium))
                                Text(component.stack).font(.system(size: 11)).foregroundStyle(.secondary)
                                if !component.checks.isEmpty {
                                    Text(component.checks.map { "\($0.name): \($0.value)" }.joined(separator: " · "))
                                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                }
                section("Team (\(proposal.roles.count))") {
                    FlexibleRow(items: proposal.roles.map(\.name)) { name in
                        let role = proposal.roles.first { $0.name == name }
                        HStack(spacing: 4) {
                            Text(role?.title ?? name).font(.system(size: 11, weight: .medium))
                            Text("\(role?.model ?? "default") · \(role?.effort ?? "default")").font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.06)))
                    }
                }
                section("Workflows") {
                    ForEach(proposal.workflows) { workflow in
                        let issues = WorkflowValidator.validate(workflow, roles: proposal.roles, workflows: proposal.workflows.map(\.id))
                        HStack {
                            Text(workflow.name).font(.system(size: 12, weight: .medium))
                            Text("\(workflow.nodes.filter { $0.kind == .agent }.count) agent steps, \(workflow.nodes.count) in all")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                            Spacer()
                            if issues.contains(where: { $0.severity == .error }) {
                                Badge(text: "needs fixing", color: .red)
                            } else {
                                Badge(text: "valid", color: Color(nsColor: Theme.done))
                            }
                        }
                    }
                    if !proposal.repairs.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(proposal.repairs, id: \.self) { repair in
                                Label(repair, systemImage: "wrench").font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                section("First backlog (\(proposal.backlog.count))") {
                    ForEach(Array(proposal.backlog.enumerated()), id: \.offset) { index, item in
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(index + 1).").font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
                            Image(systemName: item.kind.symbol).font(.system(size: 10)).foregroundStyle(.secondary)
                            Text(item.title).font(.system(size: 12))
                            Spacer()
                            ForEach(item.components, id: \.self) { Badge(text: $0) }
                        }
                    }
                }
                Text(saveNote(proposal)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(20)
        }
    }

    /// What Save does, naming the files you changed that it would overwrite.
    private func saveNote(_ proposal: DesignProposal) -> String {
        let roles = proposal.roles.filter { role in
            guard let current = workspace.role(role.name) else { return false }
            return current != role && current != BuiltInRoles.role(role.name)
        }.map { "agents/\($0.name).md" }
        let workflows = proposal.workflows.filter { workflow in
            guard let current = workspace.workflow(workflow.id) else { return false }
            return current != workflow && current != BuiltInWorkflows.all.first { $0.id == workflow.id }
        }.map { "workflows/\($0.id).yml" }
        let replaced = roles + workflows
        var note = "Saving writes the design into .agentboard/ and adds the idea with its backlog to Items. You can edit everything afterwards."
        if !replaced.isEmpty {
            note += " It replaces \(replaced.count) file\(replaced.count == 1 ? "" : "s") you changed: \(replaced.joined(separator: ", "))."
        }
        return note
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold))
            content()
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if model.proposal != nil {
                Button("Change the Idea") { model.startOver() }
            } else if !model.isDesigning, let last = DesignerModel.lastDesign(in: workspace) {
                Button("Reopen Last Design") { model.reopen(last, for: workspace) }
                    .help("Opens the design from \(last.deletingPathExtension().lastPathComponent) without asking Claude again")
            }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            if model.isDesigning {
                Button("Stop") { model.cancel() }
            } else if let proposal = model.proposal {
                Button("Save") { save(proposal, start: false) }
                Button("Save and Start") { save(proposal, start: true) }.keyboardShortcut(.defaultAction)
            } else if model.scope == .small {
                Button("Build It") { buildQuick() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.idea.trimmingCharacters(in: .whitespacesAndNewlines).count < 10)
                    .help("One agent builds it with tests, then the checks and a code review side by side, and a merge, with no design first")
            } else {
                Button("Design Team and Workflows") { model.design(for: workspace) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.idea.trimmingCharacters(in: .whitespacesAndNewlines).count < 10)
            }
        }
    }

    /// A small idea: the Quick build workflow runs at once, with no design.
    private func buildQuick() {
        do {
            let idea = model.idea.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = DesignerModel.partChoices.filter { model.parts.contains($0.kind) }.map(\.title)
            let item = try workspace.startQuick(idea: idea, parts: parts, stack: model.stack.trimmingCharacters(in: .whitespaces))
            dismiss()
            board.startRun(item)
            board.mode = .items
        } catch {
            board.showError("Couldn't start the build: \(error.localizedDescription)")
        }
    }

    private func save(_ proposal: DesignProposal, start: Bool) {
        do {
            let idea = model.idea.trimmingCharacters(in: .whitespacesAndNewlines)
            let item = try workspace.apply(proposal, idea: idea.isEmpty ? proposal.config.idea : idea)
            dismiss()
            if start {
                board.startRun(item)
                board.mode = .items
            } else {
                board.focusWorkflow = proposal.workflows.first { $0.id == "idea" }?.id
                board.mode = .workflows
                board.showToast("Saved the design: \(proposal.roles.count) agents, \(proposal.workflows.count) workflows, \(proposal.backlog.count) backlog items")
            }
        } catch {
            board.showError("Couldn't save the design: \(error.localizedDescription)")
        }
    }
}
