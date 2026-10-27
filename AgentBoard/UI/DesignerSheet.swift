import SwiftUI

/// Runs the workflow designer: one `claude -p` call held to the design schema.
@MainActor
final class DesignerModel: ObservableObject {
    @Published var idea = ""
    @Published var parts: Set<String> = []
    @Published var stack = ""
    @Published var quality = "product"
    @Published var budget = "balanced"
    @Published private(set) var isDesigning = false
    @Published private(set) var started: Date?
    @Published private(set) var proposal: DesignProposal?
    @Published private(set) var failure: String?
    private var process: Process?

    init(idea: String = "") {
        self.idea = idea
    }

    static let partChoices: [(title: String, kind: String)] = [
        ("Backend API", "backend"), ("Admin dashboard", "dashboard"), ("Web app", "web"), ("Game server", "game-server"),
        ("iOS", "mobile-ios"), ("Android", "mobile-android"), ("Flutter", "flutter"), ("React Native", "react-native"),
        ("Kotlin Multiplatform", "kmp"), ("DevOps", "devops"),
    ]

    func design(for workspace: ProjectWorkspace) {
        let existing = workspace.config.components.isEmpty ? ComponentDetector.detect(in: workspace.root) : workspace.config.components
        let request = DesignRequest(projectName: workspace.config.name, idea: idea.trimmingCharacters(in: .whitespacesAndNewlines),
                                    parts: Self.partChoices.map(\.kind).filter(parts.contains), stack: stack,
                                    quality: quality, budget: budget, existing: existing)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["claude", "-p", WorkflowDesigner.prompt(request), "--output-format", "json",
                             "--json-schema", WorkflowDesigner.schema, "--model", "opus", "--effort", "high",
                             "--no-session-persistence", "--tools", "Read,Glob,Grep"]
        process.environment = AgentLauncher.baseEnvironment()
        process.currentDirectoryURL = workspace.root
        self.process = process
        isDesigning = true
        started = Date()
        failure = nil
        proposal = nil

        DispatchQueue.global(qos: .userInitiated).async {
            let output = ProcessRunner.run(process, timeout: 900)
            DispatchQueue.main.async {
                guard self.process === process else { return }
                self.process = nil
                self.isDesigning = false
                guard let data = output.output.data(using: .utf8),
                      let wrapper = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    self.failure = output.status == -2 ? "The designer took too long" : (output.error.isEmpty ? "claude returned nothing usable" : output.error)
                    return
                }
                guard let design = wrapper["structured_output"] as? [String: Any] else {
                    self.failure = (wrapper["result"] as? String).map { "The design came back without its structure: \($0.prefix(300))" } ?? "The design came back empty"
                    return
                }
                self.proposal = WorkflowDesigner.proposal(from: design, request: request)
            }
        }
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
                Text(workspace.root.path).font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary).lineLimit(1)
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
                if let failure = model.failure {
                    Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.system(size: 12))
                }
            }
            .padding(20)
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
                    Text("\(Int(context.date.timeIntervalSince(started))) s · Opus is reading the idea\(workspace.config.components.isEmpty ? "" : " and the project") and planning the work")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Text("This usually takes one to three minutes.").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: Review

    private func review(_ proposal: DesignProposal) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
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
                Text("Saving writes these into .agentboard/ (existing files with the same names are replaced) and adds the idea with its backlog to Items. You can edit everything afterwards.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(20)
        }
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
            }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            if model.isDesigning {
                Button("Stop") { model.cancel() }
            } else if let proposal = model.proposal {
                Button("Save") { save(proposal, start: false) }
                Button("Save and Start") { save(proposal, start: true) }.keyboardShortcut(.defaultAction)
            } else {
                Button("Design Team and Workflows") { model.design(for: workspace) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.idea.trimmingCharacters(in: .whitespacesAndNewlines).count < 10)
            }
        }
    }

    private func save(_ proposal: DesignProposal, start: Bool) {
        do {
            let item = try workspace.apply(proposal, idea: model.idea.trimmingCharacters(in: .whitespacesAndNewlines))
            dismiss()
            if start {
                board.startRun(item)
                board.mode = .items
            } else {
                board.mode = .workflows
                board.showToast("Saved the design: \(proposal.roles.count) agents, \(proposal.workflows.count) workflows, \(proposal.backlog.count) backlog items")
            }
        } catch {
            board.showToast("Couldn't save the design: \(error.localizedDescription)")
        }
    }
}
