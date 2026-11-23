import Foundation

/// An edge's `when`. `ok` means a success verdict; `always` matches anything; `a|b` either verdict.
/// On a join, `any(x)` matches when one arrival says x and `all(x)` when every one does; a bare
/// verdict on a join means `all`.
struct EdgeCondition: Equatable {
    enum Quantifier { case one, any, all }

    let quantifier: Quantifier
    /// Empty for `ok` and `always`.
    let verdicts: [String]
    let isAlways: Bool

    static let successVerdicts: Set<String> = ["pass", "approve", "approved", "confirmed", "done"]

    init(_ text: String) {
        var body = text.trimmingCharacters(in: .whitespaces).lowercased()
        var quantifier = Quantifier.one
        for (prefix, kind) in [("any(", Quantifier.any), ("all(", Quantifier.all)] where body.hasPrefix(prefix) && body.hasSuffix(")") {
            body = String(body.dropFirst(prefix.count).dropLast())
            quantifier = kind
        }
        self.quantifier = quantifier
        isAlways = ["always", "*", "done-any"].contains(body)
        verdicts = isAlways || body == "ok" ? [] : body.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// The condition an edge uses: its `when`, or `ok` (`always` for an edge into a join).
    static func of(_ edge: WorkflowEdge, in workflow: WorkflowDefinition) -> EdgeCondition {
        if let when = edge.when, !when.trimmingCharacters(in: .whitespaces).isEmpty { return EdgeCondition(when) }
        return EdgeCondition(workflow.node(edge.to)?.kind == .join ? "always" : "ok")
    }

    var isOk: Bool { !isAlways && verdicts.isEmpty }

    /// `arrivals` holds one verdict for a normal node, and every arriving verdict for a join.
    func matches(_ arrivals: [String], isJoin: Bool = false) -> Bool {
        guard !arrivals.isEmpty else { return false }
        if isAlways { return true }
        let accepted: (String) -> Bool = { verdict in
            self.isOk ? EdgeCondition.successVerdicts.contains(verdict) : self.verdicts.contains(verdict)
        }
        switch quantifier {
        case .any: return arrivals.contains(where: accepted)
        case .all: return arrivals.allSatisfy(accepted)
        case .one: return isJoin ? arrivals.allSatisfy(accepted) : accepted(arrivals[0])
        }
    }

    /// The edges that fire for a verdict: the first condition (in file order) that matches wins, and every
    /// edge with that same condition fires. Edges sharing a condition fan out; different conditions route.
    static func firing(from node: String, arrivals: [String], in workflow: WorkflowDefinition) -> [WorkflowEdge] {
        let isJoin = workflow.node(node)?.kind == .join
        let outgoing = workflow.outgoing(node)
        for edge in outgoing {
            let condition = EdgeCondition.of(edge, in: workflow)
            guard condition.matches(arrivals, isJoin: isJoin) else { continue }
            return outgoing.filter { EdgeCondition.of($0, in: workflow) == condition }
        }
        return []
    }
}

struct WorkflowIssue: Identifiable, Equatable {
    enum Severity { case error, warning }

    let id = UUID()
    let severity: Severity
    let message: String
    var node: String?

    static func == (a: WorkflowIssue, b: WorkflowIssue) -> Bool {
        a.severity == b.severity && a.message == b.message && a.node == b.node
    }
}

enum WorkflowValidator {
    static func validate(_ workflow: WorkflowDefinition, roles: [AgentRole], workflows: [String] = []) -> [WorkflowIssue] {
        var issues: [WorkflowIssue] = []
        func error(_ message: String, _ node: String? = nil) { issues.append(WorkflowIssue(severity: .error, message: message, node: node)) }
        func warning(_ message: String, _ node: String? = nil) { issues.append(WorkflowIssue(severity: .warning, message: message, node: node)) }

        let ids = workflow.nodes.map(\.id)
        let known = Set(ids)
        let roleNames = Set(roles.map(\.name))

        if Set(ids).count != ids.count { error("Two nodes share an ID") }
        if !known.contains(workflow.start) { error("The start node \"\(workflow.start)\" doesn't exist") }

        for node in workflow.nodes {
            switch node.kind {
            case .agent:
                if let role = node.role {
                    if !roleNames.contains(role) { error("No agent called \"\(role)\"", node.id) }
                } else {
                    error("Pick an agent for this step", node.id)
                }
            case .join where workflow.incoming(node.id).count < 2:
                warning("A wait step with one input has nothing to wait for", node.id)
            case .git where node.action == nil:
                error("Pick a git action", node.id)
            case .workflow:
                if let target = node.workflow {
                    if target != "children", !workflows.isEmpty, !workflows.contains(target) {
                        error("No workflow called \"\(target)\"", node.id)
                    }
                } else {
                    error("Pick the workflow to run", node.id)
                }
            default:
                break
            }
            // The engine waits for every incoming step; going on at the first would need the others stopped.
            if node.kind == .join, node.wait == .any {
                warning("\"wait: any\" isn't supported; this step waits for every incoming step", node.id)
            }
            if node.kind != .end, workflow.outgoing(node.id).isEmpty {
                warning("Nothing comes after this step, so the run stops here", node.id)
            }
        }

        for edge in workflow.edges {
            for (end, label) in [(edge.from, "from"), (edge.to, "to"), (edge.exhausted, "exhausted")] {
                if let end, !known.contains(end) { error("An edge's \(label) names \"\(end)\", which doesn't exist") }
            }
            if edge.exhausted != nil, edge.max == nil {
                warning("\(edge.from) → \(edge.to) has an exhausted target but no max", edge.from)
            }
            // The condition must name verdicts its source can return.
            guard let source = workflow.node(edge.from) else { continue }
            let condition = EdgeCondition.of(edge, in: workflow)
            let possible = possibleVerdicts(of: source, in: workflow, roles: roles)
            let unknown = condition.verdicts.filter { !possible.contains($0) }
            if !possible.isEmpty, !unknown.isEmpty {
                error("\(edge.from) never says \(unknown.joined(separator: " or ")); it can say \(possible.sorted().joined(separator: ", "))", edge.from)
            }
        }

        // Every node should be reachable from the start, and some end should be.
        var reachable: Set<String> = []
        var queue = [workflow.start]
        while let next = queue.popLast() {
            guard known.contains(next), reachable.insert(next).inserted else { continue }
            for edge in workflow.outgoing(next) {
                queue.append(edge.to)
                if let exhausted = edge.exhausted { queue.append(exhausted) }
            }
        }
        for node in workflow.nodes where !reachable.contains(node.id) {
            warning("No path reaches this step", node.id)
        }
        if !workflow.nodes.contains(where: { $0.kind == .end && reachable.contains($0.id) }) {
            error("The workflow never reaches an end")
        }

        // A loop needs one edge with a max, or a person deciding (an edge out of a human gate).
        let unbounded = workflow.edges.filter { $0.max == nil && workflow.node($0.from)?.kind != .human }
        for edge in unbounded where canReach(edge.to, edge.from, in: workflow, using: unbounded) {
            error("\(edge.from) → \(edge.to) is in a loop with no max on any edge", edge.from)
        }
        return issues
    }

    static func possibleVerdicts(of node: WorkflowNode, in workflow: WorkflowDefinition, roles: [AgentRole]) -> Set<String> {
        switch node.kind {
        case .join:
            let sources = workflow.incoming(node.id).compactMap { workflow.node($0.from) }
            return sources.reduce(into: Set<String>()) { $0.formUnion(possibleVerdicts(of: $1, in: workflow, roles: roles)) }
        default:
            return Set(node.verdicts(role: roles.first { $0.name == node.role }))
        }
    }

    /// Whether `target` is reachable from `start`, along `edges` (default: all of them, with exhausted targets).
    static func canReach(_ start: String, _ target: String, in workflow: WorkflowDefinition, using edges: [WorkflowEdge]? = nil) -> Bool {
        var seen: Set<String> = []
        var queue = [start]
        while let next = queue.popLast() {
            if next == target { return true }
            guard seen.insert(next).inserted else { continue }
            for edge in (edges ?? workflow.edges) where edge.from == next {
                queue.append(edge.to)
                if edges == nil, let exhausted = edge.exhausted { queue.append(exhausted) }
            }
        }
        return false
    }
}
