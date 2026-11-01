import XCTest

/// Autopilot approves the gates a run reaches when every step before them passed, and still asks when anything
/// went wrong.
final class AutopilotTests: XCTestCase {
    private func workflow() throws -> WorkflowDefinition {
        try WorkflowCodec.decode("""
        id: t
        name: T
        start: build
        nodes:
          build: { kind: agent, role: builder }
          review: { kind: agent, role: code-reviewer }
          gate: { kind: human, title: Approve }
          needs-human: { kind: human, title: Needs you }
          done: { kind: end }
        edges:
          - build -> review
          - { from: review, to: gate, when: pass }
          - { from: review, to: build, when: changes, max: 1, exhausted: needs-human }
          - { from: review, to: needs-human, when: escalate }
          - { from: gate, to: done, when: approved }
          - { from: needs-human, to: done, when: approved }
        """, fileName: "t.yml")
    }

    private func run(_ verdicts: [(String, String)], autopilot: Bool) throws -> (RunState, [RunEffect]) {
        let machine = WorkflowMachine(workflow: try workflow(), roles: BuiltInRoles.all, autopilot: autopilot)
        var run = RunState(id: "r", itemID: "i", workflowID: "t", branch: "b")
        var effects = machine.start(&run)
        for (node, verdict) in verdicts {
            effects = machine.finish(StepRecord(node: node, round: run.node(node).round, verdict: verdict), in: &run)
        }
        return (run, effects)
    }

    func testAGateReachedSmoothlyApprovesItself() throws {
        let (run, effects) = try run([("build", "pass"), ("review", "pass")], autopilot: true)
        XCTAssertEqual(run.status, .done, "nobody was asked")
        XCTAssertTrue(effects.contains(.approvedByAutopilot(node: "gate")), "and you hear about it")
        XCTAssertEqual(run.records.last { $0.node == "gate" }?.summary, "Approved by autopilot")
        XCTAssertEqual(run.records.last { $0.node == "gate" }?.verdict, "approved")
    }

    func testWithoutAutopilotTheGateAsks() throws {
        let (run, effects) = try run([("build", "pass"), ("review", "pass")], autopilot: false)
        XCTAssertEqual(run.status, .waiting)
        XCTAssertEqual(effects, [.waitForPerson(node: "gate")])
        XCTAssertEqual(run.node("gate").smooth, true, "so switching autopilot on can approve it")
    }

    func testWhatWentWrongStillAsks() throws {
        let (escalated, _) = try run([("build", "pass"), ("review", "escalate")], autopilot: true)
        XCTAssertEqual(escalated.status, .waiting, "an escalation asks you")
        XCTAssertEqual(escalated.waiting?.node, "needs-human")
        XCTAssertEqual(escalated.node("needs-human").smooth, false)

        let (exhausted, _) = try run([("build", "pass"), ("review", "changes"), ("build", "pass"), ("review", "changes")], autopilot: true)
        XCTAssertEqual(exhausted.status, .waiting, "a loop out of rounds asks you")
        XCTAssertEqual(exhausted.waiting?.node, "needs-human")
    }

    func testTheSettingIsSaved() throws {
        var config = ProjectConfig(name: "x")
        XCTAssertFalse(try ProjectCodec.decode(ProjectCodec.encode(config)).autopilot, "off unless you switch it on")
        config.autopilot = true
        XCTAssertTrue(try ProjectCodec.decode(ProjectCodec.encode(config)).autopilot)
        XCTAssertTrue(ProjectCodec.encode(config).contains("autopilot: true"))
    }
}
