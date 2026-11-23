import XCTest

final class WorkflowEngineTests: XCTestCase {
    private func workflow(_ id: String) throws -> WorkflowDefinition {
        try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == id })
    }

    /// Plays a workflow: agent and check steps answer from `verdicts` (by node, one per round, repeating
    /// the last), and each wait takes the next of `answers`. Returns the run and a trace of what happened.
    private func play(_ workflow: WorkflowDefinition, verdicts: [String: [String]] = [:],
                      answers: [(HumanAnswer, String?)] = []) -> (run: RunState, trace: [String]) {
        let machine = WorkflowMachine(workflow: workflow, roles: BuiltInRoles.all)
        var run = RunState(id: "r1", itemID: "i1", workflowID: workflow.id, branch: "ab/test")
        var pending = machine.start(&run)
        var trace: [String] = []
        var answers = answers
        var steps = 0
        func step(_ node: String, _ round: Int) {
            let script = verdicts[node] ?? []
            let verdict = script.isEmpty ? defaultVerdict(node, workflow) : script[min(round - 1, script.count - 1)]
            trace.append("\(node)#\(round):\(verdict)")
            let findings = verdict == "changes" ? [Finding(severity: "high", file: "a.swift", line: 1, evidence: "bug")] : []
            pending += machine.finish(StepRecord(node: node, round: round, verdict: verdict, summary: "\(node) said \(verdict)",
                                                 findings: findings), in: &run)
        }
        while !pending.isEmpty, steps < 200 {
            steps += 1
            let effect = pending.removeFirst()
            switch effect {
            case .startAgent(let node, let round):
                step(node, round)
            case .runCheck(let node):
                step(node, run.node(node).round)
            case .runGit(let node, let action):
                trace.append("\(node):\(action.rawValue)")
                let round = run.node(node).round
                let script = verdicts[node] ?? []
                let verdict = script.isEmpty ? "pass" : script[min(round - 1, script.count - 1)]
                if verdict != "pass" { trace.append("\(node)#\(round):\(verdict)") }
                pending += machine.finish(StepRecord(node: node, round: round, verdict: verdict), in: &run)
            case .startChildren(let node):
                trace.append("\(node):children")
                pending += machine.finish(StepRecord(node: node, round: 1, verdict: "pass"), in: &run)
            case .waitForPerson(let node):
                trace.append("wait:\(node)")
                guard !answers.isEmpty else { return (run, trace) }
                let (answer, note) = answers.removeFirst()
                trace.append("answer:\(answer.rawValue)")
                pending += machine.answer(answer, note: note, in: &run)
            case .approvedByAutopilot(let node):
                trace.append("autopilot:\(node)")
            case .finished(let status):
                trace.append("finished:\(status.rawValue)")
            }
        }
        return (run, trace)
    }

    private func defaultVerdict(_ node: String, _ workflow: WorkflowDefinition) -> String {
        let verdicts = workflow.node(node)?.verdicts(role: BuiltInRoles.role(workflow.node(node)?.role ?? "")) ?? ["pass"]
        return verdicts.first { EdgeCondition.successVerdicts.contains($0) } ?? "pass"
    }

    func testFeatureHappyPath() throws {
        let (run, trace) = play(try workflow("feature"))
        XCTAssertEqual(run.status, .done)
        XCTAssertEqual(trace.filter { $0.contains("#") }, ["spec#1:pass", "build#1:pass", "checks#1:pass", "security#1:pass", "ux#1:pass",
                                                           "ui#1:pass", "code#1:pass", "approver#1:approve"])
        XCTAssertEqual(Array(trace.suffix(2)), ["merge:merge", "finished:done"])
    }

    func testChangesTwiceThenNeedsYouThenApprove() throws {
        let (run, trace) = play(try workflow("feature"), verdicts: ["code": ["changes"]], answers: [(.approved, nil)])
        XCTAssertEqual(run.node("build").round, 3, "the builder resumes at most twice")
        XCTAssertEqual(trace.filter { $0.hasPrefix("code#") }, ["code#1:changes", "code#2:changes", "code#3:changes"])
        XCTAssertTrue(trace.contains("wait:needs-human"))
        XCTAssertFalse(trace.contains { $0.hasPrefix("approver") }, "the approver never ran")
        XCTAssertEqual(Array(trace.suffix(2)), ["merge:merge", "finished:done"])
        let feedback = run.records.first { $0.node == "needs-human" }
        XCTAssertEqual(feedback?.verdict, "approved")
    }

    func testFeedbackReachesTheBuilder() throws {
        let machine = WorkflowMachine(workflow: try workflow("feature"), roles: BuiltInRoles.all)
        var run = RunState(id: "r1", itemID: "i1", workflowID: "feature", branch: "b")
        _ = machine.start(&run)
        _ = machine.finish(StepRecord(node: "spec", round: 1, verdict: "pass"), in: &run)
        _ = machine.finish(StepRecord(node: "build", round: 1, verdict: "pass"), in: &run)
        for node in ["checks", "security", "ux", "ui"] { _ = machine.finish(StepRecord(node: node, round: 1, verdict: "pass"), in: &run) }
        XCTAssertEqual(run.node("build").status, .done, "the join waits for the fourth review")
        let effects = machine.finish(StepRecord(node: "code", round: 1, verdict: "changes", summary: "Two problems",
                                                findings: [Finding(severity: "high", file: "Login.swift", line: 42, evidence: "force unwrap", suggestion: "guard let")]),
                                     in: &run)
        XCTAssertEqual(effects, [.startAgent(node: "build", round: 2)])
        let feedback = try XCTUnwrap(run.node("build").feedback)
        XCTAssertTrue(feedback.contains("Two problems"))
        XCTAssertTrue(feedback.contains("Login.swift:42"))
        XCTAssertFalse(feedback.contains("Security"), "passing reviewers add nothing")
    }

    func testEscalationSentBackWithANote() throws {
        let (run, trace) = play(try workflow("feature"), verdicts: ["approver": ["escalate", "approve"]],
                                answers: [(.sentBack, "Use the existing session store")])
        XCTAssertEqual(run.status, .done)
        XCTAssertEqual(run.node("build").round, 2)
        XCTAssertTrue(trace.contains("approver#2:approve"))
        XCTAssertTrue(run.ledger.contains { $0.text.contains("Use the existing session store") })
    }

    func testStepWithNoPathStopsAndRetries() throws {
        let (run, trace) = play(try workflow("feature"), verdicts: ["build": ["escalate", "pass"]], answers: [(.sentBack, "try again")])
        XCTAssertTrue(trace.contains("wait:build"))
        XCTAssertEqual(run.node("build").round, 2)
        XCTAssertEqual(run.node("build").feedback, "try again")
        XCTAssertEqual(run.status, .done)
    }

    func testRejectStops() throws {
        let (run, trace) = play(try workflow("feature"), verdicts: ["approver": ["escalate"]], answers: [(.rejected, nil)])
        XCTAssertEqual(run.status, .cancelled)
        XCTAssertEqual(trace.last, "finished:cancelled")
    }

    func testBugFlow() throws {
        let (run, trace) = play(try workflow("bug"), verdicts: ["triage": ["needs-info", "confirmed"], "checks": ["fail", "pass"]],
                                answers: [(.approved, "It is a bug")])
        XCTAssertEqual(run.status, .done)
        XCTAssertTrue(trace.contains("wait:triage-gate"))
        XCTAssertEqual(run.node("fix").round, 2, "a failing check sends the fix back once")
        XCTAssertTrue(trace.contains("approver#1:approve"))
    }

    func testIdeaFlowReachesTheFactory() throws {
        let (run, trace) = play(try workflow("idea"), answers: [(.approved, nil), (.approved, nil), (.approved, nil)])
        XCTAssertEqual(run.status, .done)
        XCTAssertEqual(trace.filter { $0.hasPrefix("wait:") }, ["wait:prd-gate", "wait:arch-gate", "wait:skeleton-gate"])
        XCTAssertTrue(trace.contains("factory:children"))
    }

    // MARK: Verdicts

    func testVerdictParsing() {
        let fenced = """
        Done. I added the tests.

        ```json
        {"verdict": "pass", "summary": "Added login", "artifacts": ["Login.swift"]}
        ```
        """
        XCTAssertEqual(VerdictParser.parse(fenced)?.verdict, "pass")
        XCTAssertEqual(VerdictParser.parse(fenced)?.artifacts, ["Login.swift"])

        let bare = #"Two issues. {"verdict": "changes", "summary": "use {x} not {y}", "findings": [{"severity": "high", "file": "a.ts", "line": "7", "issue": "no auth"}]}"#
        let parsed = VerdictParser.parse(bare)
        XCTAssertEqual(parsed?.verdict, "changes")
        XCTAssertEqual(parsed?.findings.first?.line, 7)
        XCTAssertEqual(parsed?.findings.first?.evidence, "no auth")

        XCTAssertNil(VerdictParser.parse(#"{"verdict": "pass|changes|escalate"}"#, allowed: ["pass", "changes", "escalate"]))
        XCTAssertNil(VerdictParser.parse("I couldn't finish."))
        XCTAssertEqual(VerdictParser.parse(#"{"verdict": " Approve "}"#, allowed: ["approve", "escalate"])?.verdict, "approve")

        let planner = #"{"verdict": "pass", "summary": "8 items", "items": [{"kind": "feature", "title": "Ranked queue", "priority": "high", "components": ["backend"], "body": "x"}, {"title": ""}]}"#
        XCTAssertEqual(VerdictParser.parse(planner)?.items, [ProposedItem(kind: .feature, title: "Ranked queue", body: "x", priority: .high, components: ["backend"])])
    }

    func testTaskPrompt() throws {
        let feature = try workflow("feature")
        var run = RunState(id: "r1", itemID: "i1", workflowID: "feature", branch: "ab/feature/login")
        run.nodes["build"] = NodeRunState(status: .running, round: 2, feedback: "Code reviewer (changes): fix it")
        let context = StepPrompt.Context(project: ProjectConfig(name: "Hokm"), item: WorkItem(id: "i1", kind: .feature, title: "Login"),
                                         workflow: feature, node: try XCTUnwrap(feature.node("build")), role: BuiltInRoles.role("builder"),
                                         run: run, stepTitle: "Builder", workdir: "/tmp/w", earlier: ["Spec writer (pass): wrote the spec"])
        let task = StepPrompt.task(context)
        for fragment in ["round 2", "`/tmp/w`", "ab/feature/login", "fix it", "wrote the spec", "`pass`, `escalate`", "docs/specs/login.md"] {
            XCTAssertTrue(task.contains(fragment), "missing \(fragment) in:\n\(task)")
        }
    }

    func testStepsNameTheComponentsOfItemsThatDont() throws {
        let feature = try workflow("feature")
        var project = ProjectConfig(name: "Hokm")
        project.components = [ProjectComponent(id: "backend", kind: "backend", path: "backend"),
                              ProjectComponent(id: "dashboard", kind: "dashboard", path: "dashboard")]
        var context = StepPrompt.Context(project: project, item: WorkItem(id: "i1", kind: .feature, title: "Bans page"),
                                         workflow: feature, node: try XCTUnwrap(feature.node("spec")), role: BuiltInRoles.role("spec-writer"),
                                         run: RunState(id: "r1", itemID: "i1", workflowID: "feature", branch: "b"),
                                         stepTitle: "Spec writer", workdir: "/tmp/w", earlier: [])
        XCTAssertTrue(StepPrompt.task(context).contains("\"components\": [\"component ids\"]"))
        XCTAssertTrue(StepPrompt.task(context).contains("`backend`, `dashboard`"))

        context.item.components = ["dashboard"]
        XCTAssertFalse(StepPrompt.needsComponents(context), "not once the item names them")
        context.item.components = []
        context.node.component = "backend"
        XCTAssertFalse(StepPrompt.needsComponents(context), "not from a step tied to one component")
        context.node.component = nil
        context.project.components.removeLast()
        XCTAssertFalse(StepPrompt.needsComponents(context), "not with one component")

        let reply = #"Done. {"verdict": "pass", "summary": "Spec written", "components": ["dashboard", "backend"]}"#
        XCTAssertEqual(VerdictParser.parse(reply)?.components, ["dashboard", "backend"])
        XCTAssertEqual(VerdictParser.parse(#"{"verdict": "pass"}"#)?.components, [])
    }

    func testStepsForUntouchedComponentsAreSkipped() throws {
        var project = ProjectConfig(name: "Hokm")
        project.components = [ProjectComponent(id: "backend", kind: "backend", path: "backend"),
                              ProjectComponent(id: "dashboard", kind: "dashboard", path: "dashboard")]
        var item = WorkItem(id: "i1", kind: .feature, title: "Bans page")
        let builder = WorkflowNode(id: "build-backend", kind: .agent, role: "builder", component: "backend")
        let skip = { (node: WorkflowNode, role: AgentRole?) in
            StepSkip.record(for: node, round: 1, item: item, role: role, project: project)
        }

        XCTAssertNil(skip(builder, BuiltInRoles.role("builder")), "an item that names no components runs every step")
        item.components = ["dashboard"]
        let record = try XCTUnwrap(skip(builder, BuiltInRoles.role("builder")))
        XCTAssertEqual(record.verdict, "pass")
        XCTAssertEqual(record.node, "build-backend")
        XCTAssertTrue(record.summary.contains("only touches dashboard"))
        XCTAssertEqual(skip(WorkflowNode(id: "approve", kind: .agent, role: "approver", component: "backend"), BuiltInRoles.role("approver"))?.verdict,
                       "approve", "the skip uses a success verdict the step can say")
        XCTAssertNil(skip(WorkflowNode(id: "build-dashboard", kind: .agent, role: "builder", component: "dashboard"), nil))
        XCTAssertNil(skip(WorkflowNode(id: "code", kind: .agent, role: "code-reviewer"), nil), "steps for every component run")
        XCTAssertNil(skip(WorkflowNode(id: "checks", kind: .check, component: "backend"), nil), "only agent steps are skipped")
        item.components = ["server"]
        XCTAssertNil(skip(builder, nil), "components the project doesn't have don't skip anything")
    }

    // MARK: Merging into a moving main

    func testConflictsWithMainGoToTheResolver() throws {
        let (run, trace) = play(try workflow("feature"), verdicts: ["merge": ["conflict", "pass"]])
        XCTAssertEqual(run.status, .done)
        XCTAssertEqual(trace.filter { $0.hasPrefix("merge#") || $0.hasPrefix("resolve#") }, ["merge#1:conflict", "resolve#1:pass"])
        XCTAssertEqual(trace.filter { $0 == "merge:merge" }.count, 2, "the merge runs again once the conflicts are resolved")
        XCTAssertTrue(run.nodes["resolve"]?.feedback?.contains("conflict") ?? false, "the resolver gets the merge's report")
    }

    func testChecksFailingWithMainGoBackToTheBuilder() throws {
        let (run, trace) = play(try workflow("feature"), verdicts: ["merge": ["fail", "pass"]])
        XCTAssertEqual(run.status, .done)
        XCTAssertEqual(run.node("build").round, 2, "the builder fixes what main's changes broke")
        XCTAssertEqual(trace.filter { $0 == "merge:merge" }.count, 2)
    }

    func testFailingChecksGoBackWithTheReviews() throws {
        let (run, trace) = play(try workflow("feature"), verdicts: ["checks": ["fail", "pass"]])
        XCTAssertEqual(run.status, .done)
        XCTAssertEqual(run.node("build").round, 2)
        XCTAssertTrue(trace.contains("checks#2:pass"))
        XCTAssertFalse(trace.contains { $0.hasPrefix("approver#1") && run.node("build").round == 1 }, "no approval before the checks pass")
    }

    func testEveryMergeHasAResolver() throws {
        for workflow in BuiltInWorkflows.all where workflow.nodes.contains(where: { $0.kind == .git && $0.action == .merge }) {
            let merge = try XCTUnwrap(workflow.nodes.first { $0.kind == .git && $0.action == .merge })
            let conditions = Set(workflow.outgoing(merge.id).compactMap(\.when))
            XCTAssertTrue(conditions.contains("conflict"), "\(workflow.id) sends conflicts somewhere")
            XCTAssertTrue(conditions.contains("fail"), "\(workflow.id) sends failing checks somewhere")
        }
        XCTAssertEqual(try workflow("idea").node("factory")?.parallel, 3)
    }

    // MARK: Steps that stop

    /// The feature workflow up to its four parallel reviews, with the checks beside them passed.
    private func atReviews() throws -> (WorkflowMachine, RunState) {
        let machine = WorkflowMachine(workflow: try workflow("feature"), roles: BuiltInRoles.all)
        var run = RunState(id: "r", itemID: "i", workflowID: "feature", branch: "ab/x")
        _ = machine.start(&run)
        _ = machine.finish(StepRecord(node: "spec", round: 1, verdict: "pass"), in: &run)
        _ = machine.finish(StepRecord(node: "build", round: 1, verdict: "pass"), in: &run)
        _ = machine.finish(StepRecord(node: "checks", round: 1, verdict: "pass"), in: &run)
        return (machine, run)
    }

    func testAStoppedReviewerHoldsTheReviews() throws {
        var (machine, run) = try atReviews()
        XCTAssertEqual(machine.stop(at: "security", reason: "Security reviewer's console exited", in: &run), [.waitForPerson(node: "security")])
        XCTAssertEqual(run.node("security").status, .stopped)
        var effects: [RunEffect] = []
        for node in ["ux", "ui", "code"] { effects += machine.finish(StepRecord(node: node, round: 1, verdict: "pass"), in: &run) }
        XCTAssertTrue(effects.isEmpty, "the approver waits for the security review: \(effects)")
        XCTAssertEqual(run.waiting?.node, "security")

        // Continue counts the stopped step as passed, and the reviews go on once, with all four.
        XCTAssertEqual(machine.answer(.approved, note: nil, in: &run), [.startAgent(node: "approver", round: 1)])
        XCTAssertEqual(run.node("security").status, .done)
        XCTAssertNil(run.waiting)
        XCTAssertTrue(run.ledger.contains { $0.text.contains("security pass") && $0.text.contains("ux pass") })
    }

    func testRetryingAStoppedReviewerRunsItAgain() throws {
        var (machine, run) = try atReviews()
        _ = machine.stop(at: "security", reason: "timed out", in: &run)
        for node in ["ux", "ui", "code"] { _ = machine.finish(StepRecord(node: node, round: 1, verdict: "pass"), in: &run) }
        XCTAssertEqual(machine.answer(.sentBack, note: "Look at auth too", in: &run), [.startAgent(node: "security", round: 2)])
        XCTAssertEqual(run.node("security").feedback, "Look at auth too")
        XCTAssertEqual(machine.finish(StepRecord(node: "security", round: 2, verdict: "changes"), in: &run), [.startAgent(node: "build", round: 2)],
                       "the retried review's verdict routes like any other")
    }

    func testContinuingPastAStopIsRecorded() throws {
        var (machine, run) = try atReviews()
        run.nodes["security"]?.spent = 0.42
        _ = machine.stop(at: "security", reason: "Security reviewer's console exited", in: &run)
        for node in ["ux", "ui", "code"] { _ = machine.finish(StepRecord(node: node, round: 1, verdict: "pass"), in: &run) }
        _ = machine.answer(.approved, note: nil, in: &run)
        let record = try XCTUnwrap(run.latestRecord("security"), "the timeline shows that you carried on past it")
        XCTAssertEqual(record.verdict, "pass")
        XCTAssertEqual(record.round, 1)
        XCTAssertEqual(record.summary, "Continued by you: Security reviewer's console exited")
        XCTAssertEqual(record.spent, 0.42, "what the stopped round cost stays with the step")
        XCTAssertNil(record.startedAt, "the time spent waiting for you is counted once, as waiting")
    }

    func testContinuingPastAVerdictWithNoStepIsRecorded() throws {
        let (run, _) = play(try workflow("feature"), verdicts: ["build": ["escalate"]], answers: [(.approved, nil)])
        let records = run.records.filter { $0.node == "build" }
        XCTAssertEqual(records.map(\.verdict), ["escalate", "pass"], "what the builder said, then that you carried on")
        XCTAssertTrue(records.last?.summary.hasPrefix("Continued by you: Builder said escalate") == true, records.last?.summary ?? "")
    }

    func testContinuingPastAVerdictCountsItsCostOnce() throws {
        let machine = WorkflowMachine(workflow: try workflow("feature"), roles: BuiltInRoles.all)
        var run = RunState(id: "r", itemID: "i", workflowID: "feature", branch: "ab/x")
        _ = machine.start(&run)
        _ = machine.finish(StepRecord(node: "spec", round: 1, verdict: "pass"), in: &run)
        run.nodes["build"]?.spent = 0.3
        XCTAssertEqual(machine.finish(StepRecord(node: "build", round: 1, verdict: "escalate"), in: &run), [.waitForPerson(node: "build")])
        _ = machine.answer(.approved, note: nil, in: &run)
        let records = run.records.filter { $0.node == "build" }
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.compactMap(\.spent).reduce(0, +), 0.3, accuracy: 0.0001, "the round's cost is on its own record only")
    }

    func testContinuingPastAStoppedGateIsNotAnApproval() throws {
        // A gate with no step for "rejected": rejecting it stops the run there, and Continue carries on.
        let workflow = WorkflowDefinition(id: "w", name: "W", start: "gate", nodes: [
            WorkflowNode(id: "gate", kind: .human, ask: "Ship it?"),
            WorkflowNode(id: "merge", kind: .git, action: .merge),
            WorkflowNode(id: "done", kind: .end),
        ], edges: [WorkflowEdge(from: "gate", to: "merge", when: "approved"), WorkflowEdge(from: "merge", to: "done")])
        let machine = WorkflowMachine(workflow: workflow, roles: BuiltInRoles.all)
        var run = RunState(id: "r", itemID: "i", workflowID: "w", branch: "ab/x")
        _ = machine.start(&run)
        XCTAssertEqual(machine.answer(.rejected, note: nil, in: &run), [.waitForPerson(node: "gate")])
        XCTAssertFalse(run.approvedByPerson)
        XCTAssertEqual(machine.answer(.approved, note: nil, in: &run), [.runGit(node: "merge", action: .merge)])
        XCTAssertFalse(run.approvedByPerson, "carrying on past a rejection approves nothing, so protected paths still ask")

        var approved = RunState(id: "r2", itemID: "i", workflowID: "w", branch: "ab/y")
        _ = machine.start(&approved)
        _ = machine.answer(.approved, note: nil, in: &approved)
        XCTAssertTrue(approved.approvedByPerson, "approving the gate is")
    }

    func testQuestionsAreAskedOneAtATime() throws {
        var (machine, run) = try atReviews()
        XCTAssertEqual(machine.stop(at: "security", reason: "Security timed out", in: &run), [.waitForPerson(node: "security")])
        XCTAssertEqual(machine.stop(at: "ux", reason: "UX gave no verdict", detail: "its last words", in: &run), [],
                       "the second question waits for the first to be answered")
        XCTAssertEqual(run.waiting?.message, "Security timed out")
        _ = machine.finish(StepRecord(node: "ui", round: 1, verdict: "pass"), in: &run)
        _ = machine.finish(StepRecord(node: "code", round: 1, verdict: "pass"), in: &run)

        XCTAssertEqual(machine.answer(.approved, note: nil, in: &run), [.waitForPerson(node: "ux")], "then the next one is asked")
        XCTAssertEqual(run.waiting.map { WaitReason(node: $0.node, message: $0.message, isGate: $0.isGate, detail: $0.detail) },
                       WaitReason(node: "ux", message: "UX gave no verdict", isGate: false, detail: "its last words"))
        XCTAssertNotNil(run.waiting?.since, "the wait for the next question starts now")
        XCTAssertEqual(machine.answer(.approved, note: nil, in: &run), [.startAgent(node: "approver", round: 1)])
    }

    func testAGateReachedWhileWaitingIsAskedNext() throws {
        let workflow = WorkflowDefinition(id: "w", name: "W", start: "fork", nodes: [
            WorkflowNode(id: "fork", kind: .agent, role: "builder"),
            WorkflowNode(id: "a", kind: .agent, role: "builder"),
            WorkflowNode(id: "b", kind: .agent, role: "builder"),
            WorkflowNode(id: "gate", kind: .human, ask: "Ship it?"),
            WorkflowNode(id: "done", kind: .end),
        ], edges: [WorkflowEdge(from: "fork", to: "a"), WorkflowEdge(from: "fork", to: "b"),
                   WorkflowEdge(from: "a", to: "gate"), WorkflowEdge(from: "b", to: "done"),
                   WorkflowEdge(from: "gate", to: "done", when: "approved")])
        let machine = WorkflowMachine(workflow: workflow, roles: BuiltInRoles.all)
        var run = RunState(id: "r", itemID: "i", workflowID: "w", branch: "ab/x")
        _ = machine.start(&run)
        _ = machine.finish(StepRecord(node: "fork", round: 1, verdict: "pass"), in: &run)
        _ = machine.stop(at: "b", reason: "b timed out", in: &run)
        XCTAssertEqual(machine.finish(StepRecord(node: "a", round: 1, verdict: "pass"), in: &run), [])
        XCTAssertEqual(run.waiting?.node, "b", "the gate doesn't take over the question about b")
        XCTAssertEqual(machine.answer(.sentBack, note: nil, in: &run), [.startAgent(node: "b", round: 2), .waitForPerson(node: "gate")])
        XCTAssertEqual(run.waiting.map { WaitReason(node: $0.node, message: $0.message, isGate: $0.isGate, detail: $0.detail) },
                       WaitReason(node: "gate", message: "Ship it?", isGate: true, detail: nil))
    }

    func testCancellingClearsStoppedSteps() throws {
        var (machine, run) = try atReviews()
        _ = machine.stop(at: "security", reason: "timed out", in: &run)
        XCTAssertEqual(machine.answer(.rejected, note: nil, in: &run), [.finished(.cancelled)])
        XCTAssertFalse(run.nodes.values.contains { [.running, .queued, .stopped].contains($0.status) })
        XCTAssertEqual(machine.stop(at: "ux", reason: "late", in: &run), [], "a finished run doesn't start waiting again")
        XCTAssertEqual(run.status, .cancelled)
    }

    // MARK: Git and checks

    func testWorktreeCommitAndMerge() throws {
        setenv("GIT_AUTHOR_NAME", "Test", 1); setenv("GIT_AUTHOR_EMAIL", "test@example.com", 1)
        setenv("GIT_COMMITTER_NAME", "Test", 1); setenv("GIT_COMMITTER_EMAIL", "test@example.com", 1)
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ab-git-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        let repo = base + "/repo"
        try RunGit.initialize(repo, main: "main")
        XCTAssertEqual(RunGit.currentBranch(repo), "main")

        let worktree = try RunGit.worktree(repo: repo, branch: "ab/feature/x", base: "main", at: base + "/wt")
        XCTAssertEqual(try RunGit.worktree(repo: repo, branch: "ab/feature/x", base: "main", at: base + "/wt"), worktree, "reused")
        try "hello".write(toFile: worktree + "/feature.txt", atomically: true, encoding: .utf8)
        XCTAssertTrue(try RunGit.commitAll(in: worktree, message: "Add feature"))
        XCTAssertFalse(try RunGit.commitAll(in: worktree, message: "Nothing"), "nothing left to commit")
        XCTAssertEqual(RunGit.changedFiles(repo: repo, base: "main", branch: "ab/feature/x"), ["feature.txt"])

        // On another branch, main moves without touching your checkout.
        try "x".write(toFile: repo + "/tracked.txt", atomically: true, encoding: .utf8)
        try RunGit.commitAll(in: repo, message: "Tracked file")
        _ = RunGit.git(["checkout", "-b", "my-work"], in: repo)
        try RunGit.merge(branch: "ab/feature/x", into: "main", repo: repo, message: "Merge x")
        XCTAssertEqual(RunGit.git(["show", "main:feature.txt"], in: repo).output, "hello")
        XCTAssertEqual(RunGit.currentBranch(repo), "my-work", "your checkout is untouched")
    }

    func testInitializeFoldersRunsCantBranchIn() throws {
        setenv("GIT_AUTHOR_NAME", "Test", 1); setenv("GIT_AUTHOR_EMAIL", "test@example.com", 1)
        setenv("GIT_COMMITTER_NAME", "Test", 1); setenv("GIT_COMMITTER_EMAIL", "test@example.com", 1)
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ab-git-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }

        // A repository that was never committed to has no HEAD to branch from.
        let empty = base + "/empty"
        try FileManager.default.createDirectory(atPath: empty, withIntermediateDirectories: true)
        _ = RunGit.git(["init", "-b", "main"], in: empty)
        try "x".write(toFile: empty + "/app.txt", atomically: true, encoding: .utf8)
        XCTAssertNotNil(RunGit.repositoryRoot(of: empty))
        XCTAssertFalse(RunGit.hasCommits(empty))
        try RunGit.initialize(empty, main: "main")
        XCTAssertTrue(RunGit.hasCommits(empty))
        let worktree = try RunGit.worktree(repo: empty, branch: "ab/feature/x", base: "main", at: base + "/wt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktree + "/app.txt"), "what was in the folder is committed")

        // A folder that doesn't exist yet is in no repository, and is made by initializing it.
        let missing = base + "/missing/app"
        XCTAssertNil(RunGit.repositoryRoot(of: missing))
        XCTAssertNotNil(RunGit.repositoryRoot(of: empty + "/not-yet"), "a missing folder inside a repository is in it")
        try RunGit.initialize(missing, main: "main")
        XCTAssertTrue(RunGit.hasCommits(missing))
    }

    func testFoldersTooBroadForOneRepository() throws {
        let home = "/Users/someone"
        XCTAssertNotNil(RunGit.tooBroadForRepository("/", home: home))
        XCTAssertNotNil(RunGit.tooBroadForRepository(home, home: home))
        XCTAssertNotNil(RunGit.tooBroadForRepository("/Users", home: home))
        XCTAssertNotNil(RunGit.tooBroadForRepository(home + "/Desktop", home: home))
        XCTAssertNotNil(RunGit.tooBroadForRepository(home + "/Documents/", home: home))
        XCTAssertNil(RunGit.tooBroadForRepository(home + "/Desktop/Calculator", home: home))

        // A folder that holds other repositories is a folder of projects.
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ab-broad-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        for folder in ["projects/app/.git", "projects/clients/web/.git", "projects/notes", "calculator/ios"] {
            try FileManager.default.createDirectory(atPath: "\(base)/\(folder)", withIntermediateDirectories: true)
        }
        XCTAssertEqual(RunGit.repositories(under: base + "/projects"), ["app", "clients/web"])
        XCTAssertNotNil(RunGit.tooBroadForRepository(base + "/projects", home: home))
        XCTAssertNil(RunGit.tooBroadForRepository(base + "/calculator", home: home))
        XCTAssertThrowsError(try RunGit.initialize(base + "/projects", main: "main"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: base + "/projects/.git"), "nothing is made")
    }

    func testSyncMainFastForwardsFromOrigin() throws {
        setenv("GIT_AUTHOR_NAME", "Test", 1); setenv("GIT_AUTHOR_EMAIL", "test@example.com", 1)
        setenv("GIT_COMMITTER_NAME", "Test", 1); setenv("GIT_COMMITTER_EMAIL", "test@example.com", 1)
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ab-git-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        let origin = base + "/origin.git", repo = base + "/repo", other = base + "/other"
        try FileManager.default.createDirectory(atPath: origin, withIntermediateDirectories: true)
        XCTAssertTrue(RunGit.git(["init", "--bare", "-b", "main"], in: origin).succeeded)
        try RunGit.initialize(repo, main: "main")
        try "tracked\n".write(toFile: repo + "/notes.txt", atomically: true, encoding: .utf8)
        try RunGit.commitAll(in: repo, message: "Notes")
        XCTAssertTrue(RunGit.git(["remote", "add", "origin", origin], in: repo).succeeded)
        XCTAssertTrue(RunGit.git(["push", "-u", "origin", "main"], in: repo).succeeded)

        // Another clone stands in for GitHub merging a pull request into main.
        XCTAssertTrue(RunGit.git(["clone", origin, other], in: base).succeeded)
        func mergeOnOrigin(_ file: String) throws {
            try file.write(toFile: other + "/" + file, atomically: true, encoding: .utf8)
            try RunGit.commitAll(in: other, message: "Add \(file)")
            XCTAssertTrue(RunGit.git(["push", "origin", "main"], in: other).succeeded)
        }

        try mergeOnOrigin("first.txt")
        try "my edit\n".write(toFile: repo + "/notes.txt", atomically: true, encoding: .utf8)
        try RunGit.syncMain("main", repo: repo)
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo + "/first.txt"), "the checkout on main moves forward")
        XCTAssertEqual(try String(contentsOfFile: repo + "/notes.txt", encoding: .utf8), "my edit\n", "and keeps your uncommitted work")
        _ = RunGit.git(["checkout", "notes.txt"], in: repo)

        _ = RunGit.git(["checkout", "-b", "my-work"], in: repo)
        try mergeOnOrigin("second.txt")
        try RunGit.syncMain("main", repo: repo)
        XCTAssertEqual(RunGit.git(["show", "main:second.txt"], in: repo).output, "second.txt")
        XCTAssertEqual(RunGit.currentBranch(repo), "my-work", "your checkout is untouched")
        XCTAssertFalse(FileManager.default.fileExists(atPath: repo + "/second.txt"))

        // Commits origin doesn't have can't be fast-forwarded over: a person sorts that out.
        _ = RunGit.git(["checkout", "main"], in: repo)
        try "local".write(toFile: repo + "/local.txt", atomically: true, encoding: .utf8)
        try RunGit.commitAll(in: repo, message: "Local only")
        try mergeOnOrigin("third.txt")
        XCTAssertThrowsError(try RunGit.syncMain("main", repo: repo)) { error in
            XCTAssertTrue(error.localizedDescription.hasPrefix("Couldn't update main from origin"), error.localizedDescription)
        }
        _ = RunGit.git(["checkout", "-b", "elsewhere"], in: repo)
        XCTAssertThrowsError(try RunGit.syncMain("main", repo: repo), "the same where main isn't checked out")
        XCTAssertTrue(RunGit.git(["merge-base", "--is-ancestor", "main", "HEAD"], in: repo).succeeded, "and main stays where it was")
    }

    func testArtifactsOpenAfterTheWorktreeIsGone() throws {
        setenv("GIT_AUTHOR_NAME", "Test", 1); setenv("GIT_AUTHOR_EMAIL", "test@example.com", 1)
        setenv("GIT_COMMITTER_NAME", "Test", 1); setenv("GIT_COMMITTER_EMAIL", "test@example.com", 1)
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ab-git-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: base) }
        let repo = base + "/repo", worktree = base + "/wt", copies = URL(fileURLWithPath: base + "/run/artifacts")
        try FileManager.default.createDirectory(atPath: repo + "/docs", withIntermediateDirectories: true)
        try "old spec\n".write(toFile: repo + "/docs/spec.md", atomically: true, encoding: .utf8)
        try RunGit.initialize(repo, main: "main")
        _ = try RunGit.worktree(repo: repo, branch: "ab/spike/x", base: "main", at: worktree)
        try FileManager.default.createDirectory(atPath: worktree + "/docs/spikes", withIntermediateDirectories: true)
        try "findings\n".write(toFile: worktree + "/docs/spikes/x.md", atomically: true, encoding: .utf8)
        try "new spec\n".write(toFile: worktree + "/docs/spec.md", atomically: true, encoding: .utf8)
        try RunGit.commitAll(in: worktree, message: "Findings")
        let open = { (file: String) in
            RunGit.artifactPath(file, worktree: worktree, repository: repo, branch: "ab/spike/x", copies: copies)
        }

        XCTAssertEqual(open("docs/spikes/x.md"), worktree + "/docs/spikes/x.md", "in the worktree while it's there")
        RunGit.removeWorktree(worktree, repo: repo)
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree))
        let findings = try XCTUnwrap(open("docs/spikes/x.md"), "never merged: taken from the run's branch")
        XCTAssertEqual(try String(contentsOfFile: findings, encoding: .utf8), "findings\n")
        let spec = try XCTUnwrap(open("docs/spec.md"))
        XCTAssertEqual(try String(contentsOfFile: spec, encoding: .utf8), "new spec\n", "what the run wrote, not the checkout's older copy")

        _ = RunGit.git(["branch", "-D", "ab/spike/x"], in: repo)
        XCTAssertEqual(open("docs/spec.md"), repo + "/docs/spec.md", "with the branch gone too, the checkout's copy")
        XCTAssertNil(open("docs/missing.md"))
    }

    func testPullRequestStates() {
        XCTAssertEqual(PullRequestState(ghOutput: "MERGED\n"), .merged)
        XCTAssertEqual(PullRequestState(ghOutput: " open "), .open)
        XCTAssertEqual(PullRequestState(ghOutput: "CLOSED"), .closed)
        XCTAssertNil(PullRequestState(ghOutput: ""))
        XCTAssertNil(PullRequestState(ghOutput: "no pull requests found for branch"))
    }

    func testGlobs() {
        XCTAssertTrue(Glob.matches("src/payments/charge.ts", "**/payments/**"))
        XCTAssertTrue(Glob.matches("payments/x.ts", "**/payments/**"))
        XCTAssertTrue(Glob.matches("deploy/k8s/app.yml", "deploy/**"))
        XCTAssertFalse(Glob.matches("src/deploy.ts", "deploy/**"))
        XCTAssertTrue(Glob.matches("README.md", "*.md"))
        XCTAssertFalse(Glob.matches("docs/a.md", "*.md"))
    }

    func testChecksStopAtTheFirstFailure() {
        let directory = NSTemporaryDirectory()
        let passed = CheckRunner.run([(directory, "echo hello")], shell: "/bin/zsh", environment: ProcessInfo.processInfo.environment)
        XCTAssertTrue(passed.passed)
        XCTAssertTrue(passed.output.contains("hello"))
        let failed = CheckRunner.run([(directory, "echo one"), (directory, "echo boom >&2; exit 3"), (directory, "echo never")],
                                     shell: "/bin/zsh", environment: ProcessInfo.processInfo.environment)
        XCTAssertFalse(failed.passed)
        XCTAssertTrue(failed.output.contains("boom"))
        XCTAssertTrue(failed.output.contains("Exit status 3"))
        XCTAssertFalse(failed.output.contains("never"))
    }
}
