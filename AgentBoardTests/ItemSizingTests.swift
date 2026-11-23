import XCTest

/// The quick look that sizes an item before its first step.
final class ItemSizingTests: XCTestCase {
    private func workflow(_ id: String) throws -> WorkflowDefinition {
        try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == id })
    }

    private func project(_ ids: [String]) -> ProjectConfig {
        var project = ProjectConfig(name: "Shop")
        project.components = ids.map { ProjectComponent(id: $0, kind: $0 == "api" || $0 == "backend" ? "backend" : "web", path: $0) }
        return project
    }

    func testItIsNeededOnlyWithoutASizeAndWithSizedSteps() throws {
        var item = WorkItem(id: "i", kind: .feature, title: "Fix the footer typo")
        XCTAssertTrue(ItemSizing.isNeeded(item: item, workflow: try workflow("feature")))
        XCTAssertFalse(ItemSizing.isNeeded(item: item, workflow: try workflow("quick")), "no step there depends on the size")
        XCTAssertFalse(ItemSizing.isNeeded(item: item, workflow: try workflow("hotfix")))
        item.size = .small
        XCTAssertFalse(ItemSizing.isNeeded(item: item, workflow: try workflow("feature")), "a size someone set is kept")
    }

    func testThePromptSaysWhatToJudge() {
        var item = WorkItem(id: "i", kind: .feature, title: "Fix the footer typo")
        item.body = "It says Copyrigth."
        let prompt = ItemSizing.prompt(item: item, project: project(["web", "api"]))
        for fragment in ["Fix the footer typo", "It says Copyrigth.", "Don't change anything", "When unsure, choose the larger",
                         "`web`", "`api`", "components"] {
            XCTAssertTrue(prompt.contains(fragment), "missing \(fragment) in:\n\(prompt)")
        }
        item.components = ["web"]
        XCTAssertFalse(ItemSizing.prompt(item: item, project: project(["web", "api"])).contains("Set `components`"),
                       "an item that names its components isn't asked")
        item.components = []
        XCTAssertFalse(ItemSizing.prompt(item: item, project: project(["web"])).contains("Set `components`"),
                       "nor is one in a project with a single component")
    }

    func testTheArgumentsKeepItCheapAndReadOnly() {
        XCTAssertEqual(ItemSizing.arguments(prompt: "P"),
                       ["-p", "P", "--output-format", "json", "--json-schema", ItemSizing.schema, "--model", "haiku", "--effort", "low",
                        "--tools", "Read,Glob,Grep", "--max-budget-usd", "0.20", "--no-session-persistence"])
        XCTAssertNotNil(try? JSONSerialization.jsonObject(with: Data(ItemSizing.schema.utf8)), "the schema is JSON")
    }

    func testTheAnswerIsRead() {
        let answer = #"{"is_error": false, "structured_output": {"size": "Small", "components": ["Backend", "web", "nope", "web"], "reason": " A label. "}}"#
        XCTAssertEqual(ItemSizing.parse(answer, project: project(["backend", "web"])),
                       ItemSizing.Result(size: .medium, components: ["backend", "web"], reason: "A label."),
                       "read, and raised: small work doesn't span two components")
        XCTAssertEqual(ItemSizing.parse(answer, project: project(["backend"]))?.components, [],
                       "a project with one component has nothing to choose")
        XCTAssertNil(ItemSizing.parse(#"{"is_error": true, "structured_output": {"size": "small", "reason": "x"}}"#, project: project([])))
        XCTAssertNil(ItemSizing.parse(#"{"structured_output": {"size": "huge", "reason": "x"}}"#, project: project([])))
        XCTAssertNil(ItemSizing.parse(#"{"result": "small"}"#, project: project([])))
        XCTAssertNil(ItemSizing.parse("oops", project: project([])))
    }

    func testSmallWorkInSeveralComponentsIsMedium() {
        let answer = { (components: String) in
            #"{"structured_output": {"size": "small", "components": "# + components + #", "reason": "x"}}"#
        }
        XCTAssertEqual(ItemSizing.parse(answer(#"["web", "api"]"#), project: project(["web", "api"]))?.size, .medium,
                       "a few lines in one place can't be in two components")
        XCTAssertEqual(ItemSizing.parse(answer(#"["web"]"#), project: project(["web", "api"]))?.size, .small)
        XCTAssertEqual(ItemSizing.parse(answer(#"["web", "api"]"#), project: project(["web"]))?.size, .small,
                       "in a one-component project the names mean nothing")
    }

    func testThePromptKeepsRiskyWorkOffSmall() {
        let prompt = ItemSizing.prompt(item: WorkItem(id: "i", kind: .feature, title: "Remember me on login"), project: project([]))
        for fragment in ["at least `medium`", "sign-in", "permissions", "payments", "stored data", "public API", "how much review"] {
            XCTAssertTrue(prompt.contains(fragment), "missing \(fragment) in:\n\(prompt)")
        }
        XCTAssertFalse(prompt.contains("only the steps it needs"), "nothing in it leans towards small")
    }

    // MARK: Steps that wait for a look

    private func run(at node: String, id: String = "r1") -> RunState {
        var run = RunState(id: id, itemID: "i", workflowID: "feature", branch: "ab/x")
        run.nodes[node] = NodeRunState(status: .running, round: 1)
        return run
    }

    func testAStepStartedAgainWhileItsLookRunsStillStartsAfterIt() throws {
        let feature = try workflow("feature")
        let item = WorkItem(id: "i", kind: .feature, title: "Fix the footer typo")
        var waits = SizingWaits()
        var run = run(at: "spec")
        XCTAssertTrue(waits.needsLook(item: item, workflow: feature, run: run))
        XCTAssertTrue(waits.hold(&run, node: "spec", item: item), "the first step to wait starts the look")
        XCTAssertEqual(run.node("spec").status, .queued)

        // A spending hold is released meanwhile, and the step is started again: it runs, and comes back here.
        run.nodes["spec"]?.status = .running
        XCTAssertFalse(waits.hold(&run, node: "spec", item: item), "no second look")
        XCTAssertEqual(run.node("spec").status, .queued, "it waits again, so it starts when the look is back")
        XCTAssertEqual(run.ledger.filter { $0.text.hasPrefix("Sizing this feature") }.count, 1, "and that's said once")

        XCTAssertEqual(waits.release("i"), [SizingWaits.Waiter(run: "r1", node: "spec")])
        XCTAssertFalse(waits.needsLook(item: item, workflow: feature, run: run), "one look per item")
        XCTAssertEqual(waits.release("i"), [])
    }

    func testStepsOfSeveralRunsShareOneLook() throws {
        let item = WorkItem(id: "i", kind: .feature, title: "Fix the footer typo")
        var waits = SizingWaits()
        var first = run(at: "spec"), second = run(at: "spec", id: "r2")
        XCTAssertTrue(waits.hold(&first, node: "spec", item: item))
        XCTAssertFalse(waits.hold(&second, node: "spec", item: item))
        XCTAssertEqual(second.node("spec").status, .queued)
        XCTAssertEqual(waits.release("i").map(\.run), ["r1", "r2"])
    }

    func testOnlyARunsFirstAgentStepLooks() throws {
        let feature = try workflow("feature")
        let item = WorkItem(id: "i", kind: .feature, title: "Fix the footer typo")
        let waits = SizingWaits()
        var underWay = run(at: "build")
        underWay.nodes["spec"] = NodeRunState(status: .done, round: 1, verdict: "pass", tileID: UUID())
        XCTAssertFalse(waits.needsLook(item: item, workflow: feature, run: underWay),
                       "an agent already ran in this run and was asked the size: a look now could cut the reviews still to come")
        var sized = item
        sized.size = .medium
        XCTAssertFalse(waits.needsLook(item: sized, workflow: feature, run: run(at: "spec")))
    }

    /// Asks Claude for real: `TEST_RUNNER_AGENTBOARD_LIVE=1 xcodebuild test … -only-testing:AgentBoardTests/ItemSizingTests`.
    func testALiveLook() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AGENTBOARD_LIVE"] == "1", "set AGENTBOARD_LIVE=1 to ask Claude")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ab-sizing-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "# Notes\nA tiny notes CLI.\n".write(to: folder.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = [NSHomeDirectory() + "/.local/bin", "/opt/homebrew/bin", environment["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        func look(_ title: String) -> (size: ItemSize?, output: String) {
            let item = WorkItem(id: "i", kind: .feature, title: title)
            let output = ProcessRunner.run("/usr/bin/env", ["claude"] + ItemSizing.arguments(prompt: ItemSizing.prompt(item: item, project: project([]))),
                                           in: folder.path, environment: environment, timeout: ItemSizing.timeout)
            return (ItemSizing.parse(output.output, project: project([]))?.size, output.combined)
        }
        let typo = look("Fix a typo in the README's first line")
        XCTAssertEqual(typo.size, .small, typo.output)
        let signIn = look("Add sign-in with email and password, and password reset by email")
        XCTAssertNotNil(signIn.size, signIn.output)
        XCTAssertNotEqual(signIn.size, .small, "sign-in is never small: \(signIn.output)")
    }
}
