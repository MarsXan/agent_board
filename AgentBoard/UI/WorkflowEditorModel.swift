import SwiftUI

/// The workflow being edited: a draft copy, what's selected, its problems, and an optional dry run.
@MainActor
final class WorkflowEditorModel: ObservableObject {
    enum Selection: Equatable {
        case node(String)
        case edge(UUID)
    }

    @Published private(set) var workflow: WorkflowDefinition?
    @Published private(set) var originalID: String?
    @Published private(set) var dirty = false
    @Published var selection: Selection?
    @Published private(set) var issues: [WorkflowIssue] = []
    @Published private(set) var dryRun: DryRun?
    private(set) var roles: [AgentRole] = []
    private(set) var workflowIDs: [String] = []

    static let nodeSize = CGSize(width: 196, height: 58)

    func load(_ workflow: WorkflowDefinition?, roles: [AgentRole], workflowIDs: [String], keepDirty: Bool = false) {
        self.roles = roles
        self.workflowIDs = workflowIDs
        guard var workflow else {
            self.workflow = nil
            originalID = nil
            return
        }
        if workflow.nodes.contains(where: { $0.x == nil || $0.y == nil }) { Self.place(&workflow) }
        self.workflow = workflow
        if !keepDirty { originalID = workflow.id }
        dirty = keepDirty
        selection = nil
        dryRun = nil
        validate()
    }

    func markSaved() {
        dirty = false
        originalID = workflow?.id
    }

    func change(_ body: (inout WorkflowDefinition) -> Void) {
        guard var draft = workflow else { return }
        body(&draft)
        workflow = draft
        dirty = true
        validate()
    }

    func validate() {
        guard let workflow else { return issues = [] }
        issues = WorkflowValidator.validate(workflow, roles: roles, workflows: workflowIDs)
    }

    func issues(for node: String) -> [WorkflowIssue] { issues.filter { $0.node == node } }

    // MARK: Nodes and edges

    func point(of node: WorkflowNode) -> CGPoint { CGPoint(x: node.x ?? 120, y: node.y ?? 60) }

    /// Moves without validating, since dragging calls this many times a second.
    func move(_ id: String, to point: CGPoint) {
        guard var draft = workflow, let index = draft.nodes.firstIndex(where: { $0.id == id }) else { return }
        draft.nodes[index].x = max(Self.nodeSize.width / 2 + 10, (point.x / 10).rounded() * 10)
        draft.nodes[index].y = max(Self.nodeSize.height / 2 + 10, (point.y / 10).rounded() * 10)
        workflow = draft
        dirty = true
    }

    @discardableResult
    func addNode(_ kind: NodeKind, near anchor: CGPoint? = nil) -> String {
        guard let workflow else { return "" }
        let base = kind == .agent ? "step" : kind.rawValue
        var id = base
        var number = 2
        while workflow.node(id) != nil {
            id = "\(base)-\(number)"
            number += 1
        }
        var node = WorkflowNode(id: id, kind: kind)
        if kind == .agent { node.role = roles.first { $0.name == "builder" }?.name ?? roles.first?.name }
        if kind == .git { node.action = .merge }
        if kind == .human { node.ask = "Approve to continue, send it back with a note, or reject it." }
        let selected: CGPoint? = {
            if case .node(let current) = selection, let node = workflow.node(current) { return point(of: node) }
            return nil
        }()
        let origin = anchor ?? selected.map { CGPoint(x: $0.x, y: $0.y + 120) } ?? CGPoint(x: 160, y: 80)
        node.x = origin.x
        node.y = origin.y
        change { $0.nodes.append(node) }
        selection = .node(id)
        return id
    }

    func connect(_ from: String, _ to: String) {
        guard from != to, let workflow, workflow.node(from) != nil, workflow.node(to) != nil else { return }
        let edge = WorkflowEdge(from: from, to: to)
        change { $0.edges.append(edge) }
        selection = .edge(edge.id)
    }

    func deleteSelection() {
        switch selection {
        case .node(let id):
            change { workflow in
                workflow.nodes.removeAll { $0.id == id }
                workflow.edges.removeAll { $0.from == id || $0.to == id }
                for index in workflow.edges.indices where workflow.edges[index].exhausted == id { workflow.edges[index].exhausted = nil }
                if workflow.start == id { workflow.start = workflow.nodes.first?.id ?? "" }
            }
        case .edge(let id):
            change { $0.edges.removeAll { $0.id == id } }
        case nil:
            return
        }
        selection = nil
    }

    /// Renames a node everywhere it's referenced. Returns false when the new ID is taken or empty.
    @discardableResult
    func rename(_ old: String, to new: String) -> Bool {
        let id = new.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "-")
        guard !id.isEmpty, id != old, workflow?.node(id) == nil else { return id == old }
        change { workflow in
            for index in workflow.nodes.indices where workflow.nodes[index].id == old { workflow.nodes[index].id = id }
            for index in workflow.edges.indices {
                if workflow.edges[index].from == old { workflow.edges[index].from = id }
                if workflow.edges[index].to == old { workflow.edges[index].to = id }
                if workflow.edges[index].exhausted == old { workflow.edges[index].exhausted = id }
            }
            if workflow.start == old { workflow.start = id }
        }
        selection = .node(id)
        return true
    }

    func autoLayout() {
        change { Self.place(&$0) }
    }

    private static func place(_ workflow: inout WorkflowDefinition) {
        let positions = WorkflowLayout.autoLayout(workflow)
        for index in workflow.nodes.indices {
            let point = positions[workflow.nodes[index].id] ?? CGPoint(x: 140, y: 70)
            workflow.nodes[index].x = point.x
            workflow.nodes[index].y = point.y
        }
    }

    // MARK: Dry run

    /// A run with no agents: you pick each step's verdict and watch the workflow route.
    struct DryRun {
        var run = RunState(id: "dry-run", itemID: "dry-run", workflowID: "", branch: "dry-run")
        /// Steps waiting for you to pick a verdict, with the verdicts they can give.
        var pending: [(node: String, options: [String], isPerson: Bool)] = []
        var trace: [String] = []
    }

    func startDryRun() {
        guard let workflow else { return }
        var dry = DryRun()
        dry.run.workflowID = workflow.id
        let effects = WorkflowMachine(workflow: workflow, roles: roles).start(&dry.run)
        dryRun = dry
        absorb(effects)
    }

    func stopDryRun() {
        dryRun = nil
    }

    func choose(_ verdict: String, for node: String) {
        guard let workflow, var dry = dryRun, let index = dry.pending.firstIndex(where: { $0.node == node }) else { return }
        let entry = dry.pending.remove(at: index)
        let machine = WorkflowMachine(workflow: workflow, roles: roles)
        let title = workflow.node(node).map(machine.title) ?? node
        dry.trace.append("\(title): \(verdict)")
        let effects: [RunEffect]
        if entry.isPerson, let answer = HumanAnswer(rawValue: verdict) {
            effects = machine.answer(answer, note: nil, in: &dry.run)
        } else {
            let record = StepRecord(node: node, round: dry.run.node(node).round, verdict: verdict, summary: "Dry run")
            effects = machine.finish(record, in: &dry.run)
        }
        dryRun = dry
        absorb(effects)
    }

    private func absorb(_ effects: [RunEffect]) {
        guard let workflow, var dry = dryRun else { return }
        for effect in effects {
            switch effect {
            case .startAgent(let node, _), .runCheck(let node), .runGit(let node, _), .startChildren(let node):
                var options = ["pass"]
                if let step = workflow.node(node) { options = step.verdicts(role: roles.first { $0.name == step.role }) }
                dry.pending.append((node, options, false))
            case .waitForPerson(let node):
                dry.pending.append((node, HumanAnswer.allCases.map(\.rawValue), true))
                if let wait = dry.run.waiting, !wait.isGate { dry.trace.append("Stopped: \(wait.message)") }
            case .approvedByAutopilot(let node):
                dry.trace.append("Autopilot approved \(node)")
            case .finished(let status):
                dry.trace.append("Finished: \(status.rawValue)")
            }
        }
        dryRun = dry
    }

    func dryState(of node: String) -> NodeRunState? {
        guard let dryRun, dryRun.run.nodes[node] != nil else { return nil }
        return dryRun.run.node(node)
    }

    func isPendingInDryRun(_ node: String) -> Bool {
        dryRun?.pending.contains { $0.node == node } ?? false
    }
}
