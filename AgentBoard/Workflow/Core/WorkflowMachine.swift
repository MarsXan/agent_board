import Foundation

/// Moves a run through its workflow. Pure: it changes the `RunState` and says what must happen next;
/// the caller starts consoles, runs commands and reports back with `finish` or `answer`.
struct WorkflowMachine {
    let workflow: WorkflowDefinition
    var roles: [AgentRole] = []

    func start(_ run: inout RunState) -> [RunEffect] {
        run.status = .running
        run.log("Started \(workflow.name)")
        return activate(workflow.start, from: nil, feedback: nil, in: &run)
    }

    /// A step ended. `record` holds its verdict, summary and findings.
    func finish(_ record: StepRecord, in run: inout RunState) -> [RunEffect] {
        // A step that was stopped, retried or cancelled meanwhile ignores its late result.
        guard let node = workflow.node(record.node), run.status == .running || run.status == .waiting,
              run.node(node.id).status == .running else { return [] }
        var state = run.node(node.id)
        state.status = .done
        state.verdict = record.verdict
        run.nodes[node.id] = state
        run.records.append(record)
        run.log("\(title(node)): \(record.verdict)\(record.summary.isEmpty ? "" : " — \(record.summary)")", node: node.id)
        return route(from: node.id, arrivals: [record.verdict], in: &run)
    }

    /// A person answered a waiting run.
    func answer(_ answer: HumanAnswer, note: String?, in run: inout RunState) -> [RunEffect] {
        guard run.status == .waiting, let wait = run.waiting else { return [] }
        run.status = .running
        run.waiting = nil
        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let noteText = (trimmedNote?.isEmpty ?? true) ? nil : trimmedNote
        if wait.isGate {
            let record = StepRecord(node: wait.node, round: run.node(wait.node).round, verdict: answer.rawValue,
                                    summary: noteText ?? "", output: noteText)
            return finish(record, in: &run)
        }
        // The run stopped at a step with no path forward.
        switch answer {
        case .approved:
            run.log("Continued past \(workflow.node(wait.node).map(title) ?? wait.node)", node: wait.node)
            return route(from: wait.node, arrivals: [successVerdict(for: wait.node)], in: &run)
        case .rejected:
            return cancel(&run, reason: "Cancelled")
        case .sentBack:
            run.log("Retrying \(workflow.node(wait.node).map(title) ?? wait.node)", node: wait.node)
            // Retrying a wait step re-runs the steps that feed it.
            if workflow.node(wait.node)?.kind == .join {
                return workflow.incoming(wait.node).flatMap { activate($0.from, from: nil, feedback: noteText, in: &run) }
            }
            return activate(wait.node, from: nil, feedback: noteText, in: &run)
        }
    }

    /// Stops the run at a step and asks a person (a missing verdict, a timeout, a console that exited).
    func stop(at node: String, reason: String, detail: String? = nil, in run: inout RunState) -> [RunEffect] {
        var state = run.node(node)
        if state.status != .done { state.status = .done }
        run.nodes[node] = state
        run.status = .waiting
        run.waiting = WaitReason(node: node, message: reason, isGate: false, detail: detail)
        run.log("Waiting for you: \(reason)", node: node)
        return [.waitForPerson(node: node)]
    }

    func cancel(_ run: inout RunState, reason: String) -> [RunEffect] {
        run.status = .cancelled
        run.waiting = nil
        for (id, state) in run.nodes where state.status == .running || state.status == .queued {
            run.nodes[id]?.status = .done
        }
        run.log(reason)
        return [.finished(.cancelled)]
    }

    // MARK: Routing

    private func route(from nodeID: String, arrivals: [String], in run: inout RunState) -> [RunEffect] {
        let firing = EdgeCondition.firing(from: nodeID, arrivals: arrivals, in: workflow)
        guard !firing.isEmpty else {
            let node = workflow.node(nodeID)
            let said = Array(Set(arrivals)).sorted().joined(separator: ", ")
            let summary = run.latestRecord(nodeID)?.summary
            return stop(at: nodeID, reason: "\(node.map(title) ?? nodeID) said \(said), and the workflow has no step for that",
                        detail: summary, in: &run)
        }
        let feedback = feedback(from: nodeID, arrivals: arrivals, in: run)
        var effects: [RunEffect] = []
        for edge in firing {
            let key = "\(edge.from)->\(edge.to)#\(edge.when ?? "")"
            let count = run.edgeCounts[key, default: 0]
            if let max = edge.max, count >= max {
                if let exhausted = edge.exhausted {
                    run.log("\(edge.from) → \(edge.to) has run \(max) time\(max == 1 ? "" : "s"); going to \(exhausted)", node: edge.from)
                    effects += activate(exhausted, from: nodeID, feedback: feedback, in: &run)
                } else {
                    effects += stop(at: nodeID, reason: "\(edge.from) → \(edge.to) has already run \(max) time\(max == 1 ? "" : "s")",
                                    detail: feedback, in: &run)
                }
                continue
            }
            run.edgeCounts[key] = count + 1
            effects += activate(edge.to, from: nodeID, feedback: feedback, in: &run)
        }
        return effects
    }

    private func activate(_ nodeID: String, from source: String?, feedback: String?, in run: inout RunState) -> [RunEffect] {
        guard let node = workflow.node(nodeID) else {
            return stop(at: source ?? nodeID, reason: "The workflow names a step \"\(nodeID)\" that doesn't exist", in: &run)
        }
        var state = run.node(nodeID)

        if node.kind == .join {
            if let source { run.arrivals[nodeID, default: [:]][source] = run.node(source).verdict ?? "pass" }
            let sources = Set(workflow.incoming(nodeID).map(\.from))
            let stillRunning = sources.contains { run.node($0).status == .running || run.node($0).status == .queued }
            guard !stillRunning, let arrived = run.arrivals[nodeID], !arrived.isEmpty else { return [] }
            run.arrivals[nodeID] = nil
            state.round += 1
            state.status = .done
            let verdicts = arrived.keys.sorted().compactMap { arrived[$0] }
            state.verdict = verdicts.joined(separator: ",")
            run.nodes[nodeID] = state
            run.log("\(title(node)): " + arrived.keys.sorted().map { "\($0) \(arrived[$0]!)" }.joined(separator: ", "), node: nodeID)
            return route(from: nodeID, arrivals: verdicts, in: &run)
        }

        state.round += 1
        state.status = .running
        state.verdict = nil
        state.feedback = feedback
        state.startedAt = Date()
        state.nudged = false
        run.nodes[nodeID] = state

        switch node.kind {
        case .agent:
            run.log("\(title(node)) started\(state.round > 1 ? " (round \(state.round))" : "")", node: nodeID)
            return [.startAgent(node: nodeID, round: state.round)]
        case .check:
            run.log("\(title(node)) running", node: nodeID)
            return [.runCheck(node: nodeID)]
        case .git:
            return [.runGit(node: nodeID, action: node.action ?? .merge)]
        case .workflow:
            return [.startChildren(node: nodeID)]
        case .human:
            run.status = .waiting
            run.waiting = WaitReason(node: nodeID, message: node.ask ?? "\(title(node)): waiting for you", isGate: true, detail: feedback)
            run.log("Waiting for you at \(title(node))", node: nodeID)
            return [.waitForPerson(node: nodeID)]
        case .end:
            state.status = .done
            run.nodes[nodeID] = state
            run.status = node.outcome == .done ? .done : .cancelled
            run.waiting = nil
            run.log(node.outcome == .done ? "Done" : "Stopped at \(title(node))", node: nodeID)
            return [.finished(run.status)]
        case .join:
            return []
        }
    }

    /// What the next step should address: non-passing findings from a join's sources, a failed check's
    /// output, a person's note, or a reviewer's findings.
    private func feedback(from nodeID: String, arrivals: [String], in run: RunState) -> String? {
        guard let node = workflow.node(nodeID) else { return nil }
        if arrivals.allSatisfy({ EdgeCondition.successVerdicts.contains($0) }) { return nil }
        let sources = node.kind == .join ? workflow.incoming(nodeID).map(\.from) : [nodeID]
        var parts: [String] = []
        for source in sources {
            guard let record = run.latestRecord(source), !EdgeCondition.successVerdicts.contains(record.verdict) else { continue }
            let name = workflow.node(source).map(title) ?? source
            var lines = ["\(name) (\(record.verdict)): \(record.summary)"]
            lines += record.findings.map { "- \($0.oneLine)" }
            if let output = record.output, !output.isEmpty, record.summary != output { lines.append(output) }
            parts.append(lines.joined(separator: "\n"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    private func successVerdict(for nodeID: String) -> String {
        guard let node = workflow.node(nodeID) else { return "pass" }
        let verdicts = node.verdicts(role: roles.first { $0.name == node.role })
        return verdicts.first { EdgeCondition.successVerdicts.contains($0) } ?? "pass"
    }

    func title(_ node: WorkflowNode) -> String {
        if let title = node.title { return title }
        if let role = node.role, let match = roles.first(where: { $0.name == role }) { return match.title }
        // "needs-human" reads "Needs human".
        return AgentRole(name: node.role ?? node.id).title
    }
}
