import XCTest

/// Where runs' time and money go.
final class RunReportTests: XCTestCase {
    func testTheEngineRecordsTimesCostsAndWaiting() throws {
        let workflow = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "chore" })
        let machine = WorkflowMachine(workflow: workflow, roles: BuiltInRoles.all)
        var run = RunState(id: "r", itemID: "i", workflowID: "chore", branch: "b")
        _ = machine.start(&run)
        run.nodes["plan"]?.spent = 0.42
        _ = machine.finish(StepRecord(node: "plan", round: 1, verdict: "pass"), in: &run)
        XCTAssertEqual(run.records.last?.spent, 0.42, "the step's cost goes on its record")
        XCTAssertNotNil(run.records.last?.startedAt, "and when it started")
        XCTAssertNil(run.node("build").spent, "a new round starts at nothing")

        _ = machine.stop(at: "build", reason: "timed out", in: &run)
        XCTAssertNotNil(run.waiting?.since)
        run.waiting?.since = Date().addingTimeInterval(-120)
        _ = machine.answer(.sentBack, note: nil, in: &run)
        XCTAssertEqual(run.waited ?? 0, 120, accuracy: 2, "two minutes waiting for you")
    }

    func testCostsGoToTheirRound() throws {
        let workflow = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "chore" })
        let machine = WorkflowMachine(workflow: workflow, roles: BuiltInRoles.all)
        var run = RunState(id: "r", itemID: "i", workflowID: "chore", branch: "b")
        _ = machine.start(&run)
        run.add(spent: 0.3, node: "plan")
        XCTAssertEqual(run.node("plan").spent, 0.3, "the open round's cost")
        _ = machine.finish(StepRecord(node: "plan", round: 1, verdict: "pass"), in: &run)
        run.add(spent: 0.1, node: "plan")
        XCTAssertEqual(run.records.last?.spent ?? 0, 0.4, accuracy: 0.0001, "a report after the Stop hook goes on the round that ended")
        run.add(spent: 0.2, node: "build")
        XCTAssertEqual(run.node("build").spent, 0.2)
        _ = machine.stop(at: "build", reason: "timed out", in: &run)
        run.add(spent: 0.05, node: "build")
        XCTAssertEqual(run.node("build").spent ?? 0, 0.25, accuracy: 0.0001, "a stopped round is still open")
        run.add(spent: 1, node: nil)
        XCTAssertEqual(run.spent ?? 0, 1.65, accuracy: 0.0001, "everything counts for the run")
    }

    func testARunsReport() throws {
        let workflow = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "chore" })
        let start = Date(timeIntervalSince1970: 1_000_000)
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        var run = RunState(id: "r", itemID: "i", workflowID: "chore", status: .done, branch: "b")
        run.createdAt = start
        run.updatedAt = at(30)
        run.spent = 1.5
        run.waited = 300
        run.records = [
            StepRecord(node: "build", round: 1, verdict: "pass", startedAt: at(0), finishedAt: at(10), spent: 1.0),
            StepRecord(node: "checks", round: 1, verdict: "fail", startedAt: at(10), finishedAt: at(12)),
            StepRecord(node: "build", round: 2, verdict: "pass", startedAt: at(12), finishedAt: at(16), spent: 0.5),
            StepRecord(node: "needs-human", round: 1, verdict: "approved", startedAt: at(16), finishedAt: at(21)),
            StepRecord(node: "merge", round: 1, verdict: "pass", startedAt: at(21), finishedAt: at(22)),
        ]
        let report = RunReport.make(run: run, workflow: workflow, title: { $0 })
        XCTAssertEqual(report.totalSeconds, 30 * 60)
        XCTAssertEqual(report.agentSeconds, 14 * 60)
        XCTAssertEqual(report.machineSeconds, 3 * 60, "checks and the merge")
        XCTAssertEqual(report.waitingSeconds, 300)
        XCTAssertEqual(report.reworkRounds, 1, "the builder's second round")
        XCTAssertEqual(report.steps.first { $0.node == "needs-human" }?.seconds, 0, "a gate's time is waiting, not work")
        XCTAssertEqual(RunReport.duration(40), "40 s")
        XCTAssertEqual(RunReport.duration(12 * 60 + 5), "12 min")
        XCTAssertEqual(RunReport.duration(64 * 60), "1 h 4 min")
    }

    func testAProjectsReport() throws {
        let workflows = BuiltInWorkflows.all
        func run(_ id: String, _ workflow: String, _ status: RunStatus, minutes: Double, spent: Double, rounds: Int) -> RunState {
            var run = RunState(id: id, itemID: id, workflowID: workflow, status: status, branch: "b")
            run.createdAt = Date(timeIntervalSince1970: 0)
            run.updatedAt = run.createdAt.addingTimeInterval(minutes * 60)
            run.spent = spent
            run.records = (1...rounds).map { round in
                StepRecord(node: "build", round: round, verdict: "pass", startedAt: run.createdAt, finishedAt: run.createdAt.addingTimeInterval(60), spent: spent / Double(rounds))
            }
            return run
        }
        let runs = [run("a", "feature", .done, minutes: 20, spent: 4, rounds: 1), run("b", "feature", .done, minutes: 40, spent: 8, rounds: 2),
                    run("c", "feature", .cancelled, minutes: 10, spent: 1, rounds: 1), run("d", "chore", .running, minutes: 5, spent: 0.5, rounds: 1)]
        let report = ProjectReport.make(runs: runs, workflows: workflows, title: { _, node in node == "build" ? "Builder" : node })
        let feature = try XCTUnwrap(report.workflows.first { $0.id == "feature" })
        XCTAssertEqual(feature.runs, 3)
        XCTAssertEqual(feature.done, 2)
        XCTAssertEqual(feature.failed, 1)
        XCTAssertEqual(feature.medianSeconds, 30 * 60, "the median of the runs that got done: 20 and 40 minutes, not the cancelled one")
        XCTAssertEqual(feature.medianSpent, 6)
        XCTAssertEqual(feature.reworked, 1)
        XCTAssertEqual(report.costliest.first?.title, "Builder")
        XCTAssertEqual(report.costliest.first?.count, 5)
        XCTAssertEqual(report.spent, 13.5)
    }
}
