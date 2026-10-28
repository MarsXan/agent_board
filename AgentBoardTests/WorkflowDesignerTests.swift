import XCTest

final class WorkflowDesignerTests: XCTestCase {
    private let request = DesignRequest(projectName: "Hokm", idea: "A four-player card game", parts: ["backend", "dashboard"])

    /// build → review → merge → done, as the designer would send it.
    private func workflow(_ id: String, reviewer: String = "code-reviewer", name: String? = nil) -> [String: Any] {
        ["id": id, "name": name ?? id, "for": ["feature"], "start": "build",
         "nodes": [["id": "build", "kind": "agent", "role": "builder", "session": "resume"],
                   ["id": "review", "kind": "agent", "role": reviewer],
                   ["id": "merge", "kind": "git"],
                   ["id": "done", "kind": "end"]],
         "edges": [["from": "build", "to": "review"], ["from": "review", "to": "merge"], ["from": "merge", "to": "done"]]]
    }

    private func proposal(workflows: [[String: Any]] = [], roles: [[String: Any]] = [], backlog: [[String: Any]] = [],
                          project: [String: Any] = [:]) -> DesignProposal {
        WorkflowDesigner.proposal(from: ["project": project, "roles": roles, "workflows": workflows, "backlog": backlog, "notes": "Notes"],
                                  request: request)
    }

    private func assertAllValid(_ proposal: DesignProposal, file: StaticString = #filePath, line: UInt = #line) {
        for workflow in proposal.workflows {
            let errors = WorkflowValidator.validate(workflow, roles: proposal.roles, workflows: proposal.workflows.map(\.id))
                .filter { $0.severity == .error }.map(\.message)
            XCTAssertEqual(errors, [], "\(workflow.id) doesn't validate", file: file, line: line)
        }
    }

    private func repairs(_ proposal: DesignProposal, mentioning fragment: String) -> [String] {
        proposal.repairs.filter { $0.contains(fragment) }
    }

    // MARK: Agents

    func testUndefinedAgentWithABuiltInIsAdded() throws {
        let result = proposal(workflows: [workflow("review-only", reviewer: "security-reviewer")])
        XCTAssertNotNil(result.roles.first { $0.name == "security-reviewer" })
        XCTAssertEqual(result.workflows.first { $0.id == "review-only" }?.node("review")?.role, "security-reviewer")
        XCTAssertEqual(repairs(result, mentioning: "security-reviewer"), [])
        assertAllValid(result)
    }

    func testUndefinedAgentFallsBackToTheClosestGeneralOne() throws {
        let cases = ["payments-reviewer": "code-reviewer", "chief-approver": "approver", "game-logic-designer": "builder"]
        let result = proposal(workflows: cases.keys.sorted().map { workflow("uses-\($0)", reviewer: $0) })
        for (missing, fallback) in cases {
            let step = result.workflows.first { $0.id == "uses-\(missing)" }?.node("review")
            XCTAssertEqual(step?.role, fallback, missing)
            XCTAssertEqual(repairs(result, mentioning: "\"\(missing)\"").count, 1, "one repair names \(missing)")
            XCTAssertNil(result.roles.first { $0.name == missing })
        }
        for fallback in Set(cases.values) {
            XCTAssertEqual(result.roles.filter { $0.name == fallback }.count, 1, "\(fallback) is added once")
        }
        assertAllValid(result)
    }

    // MARK: Workflows

    func testInvalidWorkflowIsReplacedByTheBuiltIn() throws {
        var looping = workflow("feature", name: "Looping feature")
        looping["edges"] = [["from": "build", "to": "review"],
                            ["from": "review", "to": "build", "when": "changes"],
                            ["from": "review", "to": "merge", "when": "pass"],
                            ["from": "merge", "to": "done"]]
        var dangling = workflow("bug", name: "Dangling bug")
        dangling["edges"] = [["from": "build", "to": "ghost"]]
        let result = proposal(workflows: [looping, dangling])

        let builtInFeature = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "feature" })
        XCTAssertEqual(result.workflows.first { $0.id == "feature" }, builtInFeature)
        XCTAssertEqual(repairs(result, mentioning: "Looping feature didn't validate").count, 1)
        XCTAssertEqual(repairs(result, mentioning: "loop with no max").count, 1)
        XCTAssertEqual(result.workflows.first { $0.id == "bug" }?.name, BuiltInWorkflows.all.first { $0.id == "bug" }?.name)
        XCTAssertEqual(repairs(result, mentioning: "\"ghost\"").count, 1)
        assertAllValid(result)
    }

    func testInvalidWorkflowWithoutABuiltInIsDropped() throws {
        let endless: [String: Any] = ["id": "localization", "name": "Localization", "start": "translate",
                                      "nodes": [["id": "translate", "kind": "agent", "role": "builder"]], "edges": []]
        let result = proposal(workflows: [endless])
        XCTAssertNil(result.workflows.first { $0.id == "localization" })
        XCTAssertEqual(repairs(result, mentioning: "Dropped Localization").count, 1)
        XCTAssertEqual(repairs(result, mentioning: "never reaches an end").count, 1)
    }

    func testMissingRequiredWorkflowsAreAdded() throws {
        let result = proposal(workflows: [workflow("feature", name: "Custom feature")])
        XCTAssertEqual(result.workflows.first { $0.id == "feature" }?.name, "Custom feature", "a valid design is kept")
        XCTAssertEqual(Set(result.workflows.map(\.id)), Set(WorkflowDesigner.requiredWorkflows))
        XCTAssertNil(result.workflows.first { $0.id == "spike" }, "spike isn't required")
        XCTAssertEqual(repairs(result, mentioning: "Added the built-in").count, WorkflowDesigner.requiredWorkflows.count - 1)
        for name in ["product-strategist", "planner", "release-manager", "fixer"] {
            XCTAssertNotNil(result.roles.first { $0.name == name }, "\(name) comes with the built-in workflows")
        }
        assertAllValid(result)
    }

    func testWorkflowFieldsAreRead() throws {
        var entry = workflow("Release Train", name: "Release train")
        entry["for"] = ["release", "epic"]
        entry["nodes"] = [["id": "build", "kind": "agent", "role": "Builder", "component": "Game Server", "session": "resume", "prompt": ""],
                          ["id": "review", "kind": "agent", "role": "code-reviewer"],
                          ["id": "merge", "kind": "git"],
                          ["id": "done", "kind": "end"]]
        let result = proposal(workflows: [entry])
        let train = try XCTUnwrap(result.workflows.first { $0.id == "release-train" })
        XCTAssertEqual(train.forKinds, [.release])
        let build = try XCTUnwrap(train.node("build"))
        XCTAssertEqual(build.role, "builder")
        XCTAssertEqual(build.component, "game-server")
        XCTAssertEqual(build.session, .resume)
        XCTAssertNil(build.prompt)
        XCTAssertEqual(train.node("merge")?.action, .merge, "a git step merges unless it says otherwise")
    }

    // MARK: Roles, project and backlog

    func testRolesAreNormalized() throws {
        let result = proposal(roles: [
            ["name": "Game Server Builder", "description": "Builds the server", "model": "sonnet", "effort": "medium",
             "readOnly": false, "verdicts": ["PASS", "Escalate", ""], "prompt": " "],
            ["name": "builder", "description": "First", "prompt": ""],
            ["name": "builder", "description": "Second", "prompt": "Ignored"],
            ["name": "fairness-reviewer", "description": "Checks the dealing", "readOnly": true, "prompt": "Review fairness."],
        ])
        let custom = try XCTUnwrap(result.roles.first { $0.name == "game-server-builder" })
        XCTAssertEqual(custom.verdicts, ["pass", "escalate"])
        XCTAssertEqual(custom.model, "sonnet")
        XCTAssertNil(custom.tools)
        XCTAssertEqual(custom.prompt, "You are the Game server builder. Builds the server")

        let builder = try XCTUnwrap(result.roles.first { $0.name == "builder" })
        XCTAssertEqual(result.roles.filter { $0.name == "builder" }.count, 1)
        XCTAssertEqual(builder.description, "First", "the first of two roles with one name wins")
        XCTAssertEqual(builder.prompt, BuiltInRoles.role("builder")?.prompt, "an empty prompt keeps the built-in one")
        XCTAssertEqual(builder.model, BuiltInRoles.role("builder")?.model)

        let reviewer = try XCTUnwrap(result.roles.first { $0.name == "fairness-reviewer" })
        XCTAssertEqual(reviewer.tools, ["Read", "Grep", "Glob", "Bash"])
        XCTAssertTrue(reviewer.isReadOnly)
        XCTAssertEqual(reviewer.prompt, "Review fairness.")
    }

    func testProjectIsRead() throws {
        let result = proposal(project: [
            "name": "",
            "components": [["id": "Game Server", "kind": "game-server", "path": "server", "stack": "Go",
                            "checks": ["build": "go build ./...", "vet": "go vet ./...", "test": "go test ./...", "lint": "golangci-lint run",
                                       "install": "go mod download"]],
                           ["id": "admin"],
                           ["kind": "web"]],
            "defaults": ["model": "opus", "effort": "high"],
            "humanReviewPaths": ["server/payments/**"],
        ])
        let config = result.config
        XCTAssertEqual(config.name, "Hokm", "an empty name falls back to the request's")
        XCTAssertEqual(config.idea, request.idea)
        XCTAssertEqual(config.components.map(\.id), ["game-server", "admin"], "a component without an id is skipped")
        XCTAssertEqual(config.components[0].checks.map(\.name), ["install", "test", "lint", "build", "vet"], "installing comes first")
        XCTAssertEqual(config.components[0].path, "server")
        XCTAssertEqual(config.components[1].kind, "backend")
        XCTAssertEqual(config.components[1].path, "admin")
        XCTAssertEqual(config.defaults.model, "opus")
        XCTAssertEqual(config.defaults.effort, "high")
        XCTAssertEqual(config.humanReviewPaths, ["server/payments/**"])
        XCTAssertEqual(result.notes, "Notes")
    }

    func testBacklogIsRead() throws {
        let result = proposal(backlog: [
            ["title": "", "kind": "feature"],
            ["title": "Rooms and matchmaking", "kind": "epic", "priority": "asap", "components": ["game-server"], "body": "Players join rooms."],
            ["title": "Login fails on Safari", "kind": "bug", "priority": "high"],
        ])
        XCTAssertEqual(result.backlog.map(\.title), ["Rooms and matchmaking", "Login fails on Safari"])
        XCTAssertEqual(result.backlog[0].kind, .feature)
        XCTAssertEqual(result.backlog[0].priority, .medium)
        XCTAssertEqual(result.backlog[0].components, ["game-server"])
        XCTAssertEqual(result.backlog[0].body, "Players join rooms.")
        XCTAssertEqual(result.backlog[1].kind, .bug)
        XCTAssertEqual(result.backlog[1].priority, .high)
    }

    // MARK: Schema and prompts

    func testSchemaIsJSON() throws {
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(WorkflowDesigner.schema.utf8)) as? [String: Any])
        let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
        XCTAssertEqual(Set(properties.keys), ["project", "roles", "workflows", "backlog", "notes"])
    }

    func testPromptCarriesTheRequest() throws {
        var request = request
        request.stack = "Go, Postgres, React admin"
        request.quality = "critical"
        request.budget = "economy"
        request.existing = [ProjectComponent(id: "server", kind: "game-server", path: "server", stack: "Go")]
        let prompt = WorkflowDesigner.prompt(request)
        for fragment in ["Hokm", "A four-player card game", "backend, dashboard", "Go, Postgres, React admin",
                         "critical:", "economy:", "server (game-server at server, Go)", "id: feature", "id: idea"] {
            XCTAssertTrue(prompt.contains(fragment), "missing \(fragment)")
        }
        XCTAssertTrue(WorkflowDesigner.prompt(DesignRequest(projectName: "New", idea: "x", parts: [])).contains("decide from the idea"))
    }

    func testTaskListsTheBacklogOnlyWhenThereIsOne() throws {
        let idea = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "idea" })
        let run = RunState(id: "r1", itemID: "i1", workflowID: "idea", branch: "ab/idea/hokm")
        var context = StepPrompt.Context(project: ProjectConfig(name: "Hokm"), item: WorkItem(id: "i1", kind: .idea, title: "Hokm"),
                                         workflow: idea, node: try XCTUnwrap(idea.node("plan")), role: BuiltInRoles.role("planner"),
                                         run: run, stepTitle: "Milestones and backlog", workdir: "/tmp/w", earlier: [])
        XCTAssertFalse(StepPrompt.task(context).contains("Backlog so far"))
        context.backlog = ["feature: Rooms and matchmaking", "bug: Login fails on Safari"]
        let task = StepPrompt.task(context)
        XCTAssertTrue(task.contains("## Backlog so far"))
        XCTAssertTrue(task.contains("- feature: Rooms and matchmaking\n- bug: Login fails on Safari"))
        XCTAssertTrue(task.contains("\"items\": []"), "the planner is asked for items")
    }

    // MARK: Progress and repositories

    func testProgressFollowsTheStream() {
        var progress = DesignProgress()
        let lines = [
            #"{"type":"system","subtype":"init"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"/p/backend/package.json"}}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Glob","input":{"pattern":"**/*.ts"}},{"type":"text","text":"The backend is NestJS.\nMore."}]}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"tool_use","name":"Grep"}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"input_json_delta","partial_json":"{\"pattern\""}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"tool_use","name":"StructuredOutput"}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"input_json_delta","partial_json":"{\"project\": {"}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"input_json_delta","partial_json":"}, \"roles\": [{\"name\""}}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"StructuredOutput","input":{}}]}}"#,
            #"{"type":"result","subtype":"success","structured_output":{}}"#,
            "not json",
        ]
        let events = lines.flatMap { progress.read($0) }
        XCTAssertEqual(events, [
            .activity("Read package.json"),
            .activity("Looked for **/*.ts"),
            .activity("The backend is NestJS."),
            .activity("Writing the design"),
            .writing(#"{"project": {"#),
            .writing(#"{"project": {}, "roles": [{"name""#),
            .result(#"{"type":"result","subtype":"success","structured_output":{}}"#),
        ], "the Grep tool's own input isn't the design")
    }

    func testSectionBeingWritten() {
        XCTAssertNil(DesignProgress.section(of: "{"))
        XCTAssertEqual(DesignProgress.section(of: #"{"project": {"name": "x"#), "the components")
        XCTAssertEqual(DesignProgress.section(of: #"{"project": {}, "roles": [{"readOnly": true}, {"readOnly": false}, {"na"#),
                       "the team (2 agents)")
        XCTAssertEqual(DesignProgress.section(of: #"{"roles": [], "workflows": [{"id": "idea", "start": "prd"}, {"id": "feature", "start":"#),
                       "the workflows (2)")
        XCTAssertEqual(DesignProgress.section(of: #"{"workflows": [{"start": "a"}], "backlog": [{"priority": "high"}]"#),
                       "the backlog (1 items)")
    }

    func testRepositoriesJoinWithPathsFromTheProject() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ab-repos-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let project = base.appendingPathComponent("hokm")
        let server = base.appendingPathComponent("hokm-server")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: server.appendingPathComponent("admin"), withIntermediateDirectories: true)
        try #"{"scripts": {"test": "jest"}, "dependencies": {"@nestjs/core": "11"}}"#.write(to: server.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try #"{"scripts": {"build": "vite build"}, "dependencies": {"react": "19"}}"#.write(to: server.appendingPathComponent("admin/package.json"), atomically: true, encoding: .utf8)

        XCTAssertEqual(WorkflowDesigner.relativePath(from: project, to: server), "../hokm-server")
        XCTAssertEqual(WorkflowDesigner.relativePath(from: project, to: project.appendingPathComponent("apps/api")), "apps/api")
        XCTAssertEqual(WorkflowDesigner.relativePath(from: project, to: project), ".")

        let components = WorkflowDesigner.components(inRepositories: [server], from: project)
        XCTAssertEqual(components.map(\.id), ["hokm-server", "admin"])
        XCTAssertEqual(components.map(\.path), ["../hokm-server", "../hokm-server/admin"])
        XCTAssertEqual(components.map(\.kind), ["backend", "dashboard"])

        var request = request
        request.repositories = [server.path]
        request.existing = components
        let prompt = WorkflowDesigner.prompt(request)
        XCTAssertTrue(prompt.contains("`\(server.path)`"))
        XCTAssertTrue(prompt.contains("hokm-server (backend at ../hokm-server"))
        XCTAssertFalse(WorkflowDesigner.prompt(self.request).contains("existing repositories belong"))
    }
}
