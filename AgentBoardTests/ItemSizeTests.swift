import XCTest

/// Workflows that do as much as the item needs.
final class ItemSizeTests: XCTestCase {
    /// Plays a built-in workflow the way the app does: steps that aren't needed for the item pass at once.
    /// Returns the agent steps that ran.
    private func agentsThatRun(_ workflowID: String, size: ItemSize?) throws -> [String] {
        let workflow = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == workflowID })
        let roles = BuiltInRoles.all
        let machine = WorkflowMachine(workflow: workflow, roles: roles)
        var item = WorkItem(id: "i", kind: .feature, title: "Rename a button")
        item.size = size
        var run = RunState(id: "r", itemID: "i", workflowID: workflowID, branch: "ab/x")
        var pending = machine.start(&run)
        var ran: [String] = []
        var steps = 0
        while !pending.isEmpty, steps < 100 {
            steps += 1
            switch pending.removeFirst() {
            case .startAgent(let id, let round):
                let node = try XCTUnwrap(workflow.node(id))
                let role = roles.first { $0.name == node.role }
                if let skipped = StepSkip.record(for: node, round: round, item: item, role: role, project: ProjectConfig(name: "x")) {
                    pending += machine.finish(skipped, in: &run)
                } else {
                    ran.append(id)
                    let verdict = node.verdicts(role: role).first { EdgeCondition.successVerdicts.contains($0) } ?? "pass"
                    pending += machine.finish(StepRecord(node: id, round: round, verdict: verdict), in: &run)
                }
            case .runCheck(let id), .runGit(let id, _), .startChildren(let id):
                pending += machine.finish(StepRecord(node: id, round: run.node(id).round, verdict: id == "triage" ? "confirmed" : "pass"), in: &run)
            case .waitForPerson:
                pending += machine.answer(.approved, note: nil, in: &run)
            case .approvedByAutopilot, .finished:
                break
            }
        }
        XCTAssertEqual(run.status, .done, "\(workflowID), \(size?.rawValue ?? "no size")")
        return ran
    }

    func testFeaturesGetTheStepsTheirSizeNeeds() throws {
        XCTAssertEqual(try agentsThatRun("feature", size: .small), ["build", "code"])
        XCTAssertEqual(try agentsThatRun("feature", size: .medium), ["spec", "build", "security", "ux", "ui", "code"])
        XCTAssertEqual(try agentsThatRun("feature", size: .large), ["spec", "build", "security", "ux", "ui", "code", "approver"])
        XCTAssertEqual(try agentsThatRun("feature", size: nil), try agentsThatRun("feature", size: .large), "no size yet: everything")
    }

    func testBugsAndChoresToo() throws {
        XCTAssertEqual(try agentsThatRun("bug", size: .small), ["fix", "code"], "the fixer writes the failing test itself")
        XCTAssertEqual(try agentsThatRun("bug", size: .medium), ["triage", "reproduce", "fix", "code", "regression"])
        XCTAssertEqual(try agentsThatRun("chore", size: .small), ["build", "code"])
        XCTAssertEqual(try agentsThatRun("chore", size: .large), ["plan", "build", "code"])
    }

    func testSmallBugsGoStraightToTheFixer() throws {
        let bug = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "bug" })
        XCTAssertEqual(bug.node("triage")?.sizes, [.medium, .large])
        XCTAssertEqual(bug.node("reproduce")?.sizes, [.medium, .large])
        let fixer = try XCTUnwrap(BuiltInRoles.role("fixer"))
        XCTAssertTrue(fixer.prompt.contains("first write a test that fails for the reported reason"), fixer.prompt)
    }

    func testUnchangedBugWorkflowsAndFixersAreUpgraded() throws {
        let bugs = BuiltInHistory.oldWorkflows.filter { $0.id == "bug" }
        XCTAssertEqual(bugs.count, 3, "0.6, 0.7, and with item sizes")
        let sized = try XCTUnwrap(bugs.last)
        XCTAssertEqual(sized.node("regression")?.sizes, [.medium, .large])
        XCTAssertNil(sized.node("triage")?.sizes, "the version before small bugs went straight to the fixer")
        let current = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "bug" })
        XCTAssertEqual(BuiltInHistory.upgrades(workflows: [sized], roles: []).workflows, [current])

        let fixer = try XCTUnwrap(BuiltInHistory.oldRoles.last { $0.name == "fixer" })
        XCTAssertEqual(BuiltInHistory.upgrades(workflows: [], roles: [fixer]).roles.first { $0.name == "fixer" }, BuiltInRoles.role("fixer"))
    }

    func testSizesAreSaved() throws {
        var item = WorkItem(id: "20261101-x", kind: .feature, title: "X")
        item.size = .small
        XCTAssertEqual(try ItemCodec.decode(ItemCodec.encode(item), id: item.id).size, .small)
        item.size = nil
        XCTAssertNil(try ItemCodec.decode(ItemCodec.encode(item), id: item.id).size)

        let feature = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "feature" })
        XCTAssertEqual(feature.node("approver")?.sizes, [.large])
        let reread = try WorkflowCodec.decode(WorkflowCodec.encode(feature), fileName: "feature.yml")
        XCTAssertEqual(reread, feature)
        XCTAssertNil(reread.node("build")?.sizes, "the builder runs for every size")
    }

    func testTheFirstStepIsAskedForASizeOnlyWhenThereIsNone() throws {
        let feature = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "feature" })
        var item = WorkItem(id: "i", kind: .feature, title: "Rooms")
        let run = RunState(id: "r", itemID: "i", workflowID: "feature", branch: "ab/x")
        func task() -> String {
            StepPrompt.task(StepPrompt.Context(project: ProjectConfig(name: "x"), item: item, workflow: feature, node: feature.node("spec")!,
                                               role: BuiltInRoles.role("spec-writer"), run: run, stepTitle: "Spec", workdir: "/w", earlier: []))
        }
        XCTAssertTrue(task().contains("has no size yet"))
        XCTAssertTrue(task().contains(#""size": "small|medium|large""#))
        item.size = .medium
        XCTAssertFalse(task().contains("size"), "a sized item isn't asked")

        XCTAssertEqual(VerdictParser.parse(#"{"verdict": "pass", "summary": "ok", "size": "Small"}"#)?.size, .small)
        XCTAssertEqual(VerdictParser.parse(#"{"verdict": "pass", "items": [{"title": "A", "size": "large"}]}"#)?.items.first?.size, .large)
    }

    func testSmallItemsThinkLess() {
        XCTAssertEqual(AgentSettings.effort(step: nil, role: "high", project: "medium", size: .small), "medium")
        XCTAssertEqual(AgentSettings.effort(step: nil, role: "max", project: nil, size: .small), "medium")
        XCTAssertEqual(AgentSettings.effort(step: nil, role: "low", project: nil, size: .small), "low", "never raised")
        XCTAssertEqual(AgentSettings.effort(step: "xhigh", role: "high", project: nil, size: .small), "xhigh", "a step that sets it keeps it")
        XCTAssertEqual(AgentSettings.effort(step: nil, role: "high", project: nil, size: .medium), "high")
        XCTAssertEqual(AgentSettings.effort(step: nil, role: nil, project: "high", size: nil), "high")
    }

    func testProjectsFrom07AreUpgradedToo() throws {
        let previous = BuiltInHistory.oldWorkflows.filter { $0.id == "feature" }
        XCTAssertEqual(previous.count, 2, "0.6 and 0.7")
        for old in previous {
            XCTAssertEqual(BuiltInHistory.upgrades(workflows: [old], roles: []).workflows.first?.node("spec")?.sizes, [.medium, .large])
        }
    }
}
