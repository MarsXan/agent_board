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
                       ItemSizing.Result(size: .small, components: ["backend", "web"], reason: "A label."))
        XCTAssertEqual(ItemSizing.parse(answer, project: project(["backend"]))?.components, [],
                       "a project with one component has nothing to choose")
        XCTAssertNil(ItemSizing.parse(#"{"is_error": true, "structured_output": {"size": "small", "reason": "x"}}"#, project: project([])))
        XCTAssertNil(ItemSizing.parse(#"{"structured_output": {"size": "huge", "reason": "x"}}"#, project: project([])))
        XCTAssertNil(ItemSizing.parse(#"{"result": "small"}"#, project: project([])))
        XCTAssertNil(ItemSizing.parse("oops", project: project([])))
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
        let item = WorkItem(id: "i", kind: .feature, title: "Fix a typo in the README's first line")
        let output = ProcessRunner.run("/usr/bin/env", ["claude"] + ItemSizing.arguments(prompt: ItemSizing.prompt(item: item, project: project([]))),
                                       in: folder.path, environment: environment, timeout: ItemSizing.timeout)
        XCTAssertEqual(ItemSizing.parse(output.output, project: project([]))?.size, .small, output.combined)
    }
}
