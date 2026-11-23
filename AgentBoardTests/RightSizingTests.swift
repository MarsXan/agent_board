import XCTest

/// A small idea gets a small process: no designer, one builder, Sonnet; a backlog keeps its order; agents decide
/// details instead of escalating them.
final class RightSizingTests: XCTestCase {
    func testTheSizeGuess() {
        XCTAssertEqual(IdeaScope.suggest(idea: "Simple calculator in iOS with 4 operations", parts: ["mobile-ios"]), .small)
        XCTAssertEqual(IdeaScope.suggest(idea: "A countdown timer CLI", parts: []), .small)
        XCTAssertEqual(IdeaScope.suggest(idea: "A habit tracker with reminders, streaks and charts", parts: ["mobile-ios"]), .medium)
        XCTAssertEqual(IdeaScope.suggest(idea: "A marketplace with a backend, an admin dashboard and payments", parts: []), .large)
        XCTAssertEqual(IdeaScope.suggest(idea: "A simple game", parts: ["backend", "web", "mobile-ios"]), .large, "three parts make a product")
        XCTAssertEqual(IdeaScope.suggest(idea: "A simple todo app with a backend", parts: []), .medium, "a backend isn't one sitting")
    }

    func testSmallItemsRunOnSonnet() {
        XCTAssertEqual(AgentSettings.model(step: nil, role: "opus", project: "sonnet", size: .small), "sonnet")
        XCTAssertEqual(AgentSettings.model(step: nil, role: "fable", project: nil, size: .small), "sonnet")
        XCTAssertEqual(AgentSettings.model(step: nil, role: "haiku", project: nil, size: .small), "haiku", "a lighter model stays")
        XCTAssertEqual(AgentSettings.model(step: nil, role: "opus", project: nil, size: .medium), "opus")
        XCTAssertEqual(AgentSettings.model(step: nil, role: "opus", project: nil, size: nil), "opus", "no size yet: as configured")
        XCTAssertEqual(AgentSettings.model(step: "opus", role: "sonnet", project: nil, size: .small), "opus", "a step that names its model keeps it")
    }

    func testABacklogWithoutDependenciesGoesOneAtATime() {
        func item(_ id: String) -> WorkItem { WorkItem(id: id, kind: .feature, title: id) }
        let children = [item("engine"), item("formatter"), item("view-model")]
        var plan = Backlog.plan(children: children, started: [], active: 0, parallel: 3, status: { _ in nil }, exists: { _ in true })
        XCTAssertEqual(plan.start, ["engine"], "nothing says what's independent, so the first in the plan starts alone")
        plan = Backlog.plan(children: children, started: ["engine"], active: 1, parallel: 3, status: { _ in .running }, exists: { _ in true })
        XCTAssertTrue(plan.start.isEmpty)
        XCTAssertFalse(plan.finished)
    }

    func testAQuickBuildChecksAndReviewsTogether() throws {
        let workflow = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "quick" })
        XCTAssertTrue(workflow.forKinds.isEmpty, "never the default for a kind: only items that name it")
        let errors = WorkflowValidator.validate(workflow, roles: BuiltInRoles.all).filter { $0.severity == .error }
        XCTAssertTrue(errors.isEmpty, errors.map(\.message).joined(separator: "; "))
        let machine = WorkflowMachine(workflow: workflow, roles: BuiltInRoles.all)
        var run = RunState(id: "r", itemID: "i", workflowID: "quick", branch: "b")
        XCTAssertEqual(machine.start(&run), [.startAgent(node: "build", round: 1)])
        XCTAssertEqual(machine.finish(StepRecord(node: "build", round: 1, verdict: "pass"), in: &run),
                       [.runCheck(node: "checks"), .startAgent(node: "code", round: 1)], "the checks and the review start together")
        XCTAssertEqual(machine.finish(StepRecord(node: "checks", round: 1, verdict: "fail", summary: "2 tests fail"), in: &run), [])
        XCTAssertEqual(machine.finish(StepRecord(node: "code", round: 1, verdict: "pass"), in: &run), [.startAgent(node: "build", round: 2)],
                       "failing checks go back to the builder")
        XCTAssertTrue(run.node("build").feedback?.contains("2 tests fail") == true, run.node("build").feedback ?? "no feedback")
        _ = machine.finish(StepRecord(node: "build", round: 2, verdict: "pass"), in: &run)
        _ = machine.finish(StepRecord(node: "checks", round: 2, verdict: "pass"), in: &run)
        XCTAssertEqual(machine.finish(StepRecord(node: "code", round: 2, verdict: "pass"), in: &run), [.runGit(node: "merge", action: .merge)])
        XCTAssertEqual(machine.finish(StepRecord(node: "merge", round: 1, verdict: "pass"), in: &run), [.finished(.done)])
        XCTAssertNotNil(workflow.node("build")?.prompt?.contains("no PRD"))
        XCTAssertTrue(IdeaScope.small.help.contains("side by side"), IdeaScope.small.help)

        var escalated = RunState(id: "r2", itemID: "i", workflowID: "quick", branch: "b2")
        _ = machine.start(&escalated)
        _ = machine.finish(StepRecord(node: "build", round: 1, verdict: "pass"), in: &escalated)
        _ = machine.finish(StepRecord(node: "checks", round: 1, verdict: "pass"), in: &escalated)
        XCTAssertEqual(machine.finish(StepRecord(node: "code", round: 1, verdict: "escalate"), in: &escalated),
                       [.waitForPerson(node: "needs-human")], "an escalation still asks you")
    }

    func testUnchangedQuickBuildsAreUpgraded() throws {
        let previous = try XCTUnwrap(BuiltInHistory.oldWorkflows.last { $0.id == "quick" })
        XCTAssertNil(previous.node("reviews"), "the version that checked, then reviewed")
        let current = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "quick" })
        XCTAssertEqual(BuiltInHistory.upgrades(workflows: [previous], roles: []).workflows, [current])
    }

    func testAgentsAreToldToDecideDetails() throws {
        let workflow = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "feature" })
        let spec = try XCTUnwrap(workflow.node("spec"))
        var item = WorkItem(id: "i", kind: .feature, title: "Keypad")
        item.size = .medium
        let context = StepPrompt.Context(project: ProjectConfig(name: "x"), item: item, workflow: workflow, node: spec,
                                         role: BuiltInRoles.role("spec-writer"), run: RunState(id: "r", itemID: "i", workflowID: "feature", branch: "b"),
                                         stepTitle: "Spec", workdir: "/tmp/w", earlier: [], backlog: [], packs: [])
        let task = StepPrompt.task(context)
        XCTAssertTrue(task.contains("Decide what you can yourself"))
        XCTAssertTrue(task.contains("that isn't a reason to escalate"))
    }

    func testTheDesignerScalesWithTheIdea() {
        var request = DesignRequest(projectName: "Habits", idea: "A habit tracker with reminders", parts: ["mobile-ios"])
        request.scope = "medium"
        let medium = WorkflowDesigner.prompt(request)
        XCTAssertTrue(medium.contains("3 to 6 items"))
        XCTAssertTrue(medium.contains("one-page spec"))
        XCTAssertTrue(medium.contains("keep the process light"))
        XCTAssertFalse(medium.contains("opus with high effort where mistakes are costly"), "a medium design doesn't put Opus everywhere")
        request.scope = "large"
        let large = WorkflowDesigner.prompt(request)
        XCTAssertTrue(large.contains("6 to 15 items"))
        XCTAssertTrue(large.contains("PRD, then architecture with reviews"))
    }
}
