import XCTest

final class WorkflowFilesTests: XCTestCase {
    private var roles: [AgentRole] { BuiltInRoles.all }

    func testBuiltInsParseAndValidate() throws {
        XCTAssertEqual(BuiltInRoles.all.count, BuiltInRoles.files.count, "every built-in role parses")
        XCTAssertEqual(BuiltInWorkflows.all.count, BuiltInWorkflows.files.count, "every built-in workflow parses")
        let ids = BuiltInWorkflows.all.map(\.id)
        for workflow in BuiltInWorkflows.all {
            let issues = WorkflowValidator.validate(workflow, roles: roles, workflows: ids)
            XCTAssertEqual(issues.filter { $0.severity == .error }.map(\.message), [], "\(workflow.id) has errors")
            XCTAssertEqual(issues.map(\.message), [], "\(workflow.id) has warnings")
        }
    }

    func testFeatureWorkflowMatchesTheDrawing() throws {
        let feature = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "feature" })
        let role = { (id: String) in feature.node(id)?.role }
        XCTAssertEqual(role("spec"), "spec-writer")
        XCTAssertEqual(role("build"), "builder")
        XCTAssertEqual(feature.node("build")?.session, .resume)
        XCTAssertEqual(BuiltInRoles.role("spec-writer")?.model, "opus")
        XCTAssertEqual(BuiltInRoles.role("builder")?.model, "opus")
        XCTAssertEqual(BuiltInRoles.role("security-reviewer")?.model, "opus")
        for reviewer in ["ux-reviewer", "ui-reviewer", "code-reviewer"] {
            XCTAssertEqual(BuiltInRoles.role(reviewer)?.model, "sonnet", reviewer)
        }
        XCTAssertEqual(BuiltInRoles.role("approver")?.model, "opus")

        // The four reviewers of the drawing, with the checks running alongside them.
        let parallel = ["checks", "security", "ux", "ui", "code"]
        XCTAssertEqual(Set(feature.outgoing("build").map(\.to)), Set(parallel))
        XCTAssertEqual(Set(feature.incoming("reviews").map(\.from)), Set(parallel))
        let back = try XCTUnwrap(feature.outgoing("reviews").first { $0.to == "build" })
        XCTAssertEqual(back.when, "any(changes|fail)")
        XCTAssertEqual(back.max, 2)
        XCTAssertEqual(back.exhausted, "needs-human")
        XCTAssertEqual(feature.outgoing("reviews").first { $0.to == "approver" }?.when, "all(pass)")
        XCTAssertEqual(feature.outgoing("approver").first { $0.to == "merge" }?.when, "approve")
        XCTAssertEqual(feature.outgoing("approver").first { $0.to == "needs-human" }?.when, "escalate")
        XCTAssertEqual(feature.outgoing("needs-human").first { $0.to == "merge" }?.when, "approved")
    }

    func testWorkflowsRoundTrip() throws {
        for workflow in BuiltInWorkflows.all {
            let text = WorkflowCodec.encode(workflow)
            let again = try WorkflowCodec.decode(text, fileName: "\(workflow.id).yml")
            XCTAssertEqual(again, workflow, "\(workflow.id) changes when saved:\n\(text)")
            XCTAssertEqual(WorkflowCodec.encode(again), text, "\(workflow.id) saves differently the second time")
        }
    }

    func testRolesRoundTrip() throws {
        for role in BuiltInRoles.all {
            let again = try RoleCodec.decode(RoleCodec.encode(role), fileName: "\(role.name).md")
            XCTAssertEqual(again, role, role.name)
        }
    }

    func testProjectRoundTrip() throws {
        var config = ProjectConfig(name: "Hokm: the game")
        config.idea = "Online Hokm with ranked rooms.\nSecond line, with a comma."
        config.components = [
            ProjectComponent(id: "backend", kind: "backend", path: "../hokm_backend", stack: "NestJS, Postgres",
                             checks: [NamedValue(name: "test", value: "pnpm test && pnpm e2e"), NamedValue(name: "build", value: "pnpm build")],
                             packs: ["mobile-core"]),
            ProjectComponent(id: "admin", kind: "dashboard", path: "../hokm-admin-dashboard"),
        ]
        config.defaults = AgentSettings(model: "opus", effort: "high", permission: "auto")
        config.merge = .localMerge
        config.concurrency = 3
        config.humanReviewPaths = ["**/payments/**", "deploy/**"]
        config.packs = [NamedValue(name: "mobile-core", value: "~/Developer/mobile-coding-agents/core")]
        let again = try ProjectCodec.decode(ProjectCodec.encode(config))
        XCTAssertEqual(again, config, ProjectCodec.encode(config))
    }

    func testItemRoundTrip() throws {
        var item = WorkItem(id: "20261027-ranked-rooms", kind: .feature, title: "Ranked rooms: v2 #1")
        item.priority = .high
        item.components = ["backend", "admin"]
        item.parent = "20261027-hokm"
        item.created = Date(timeIntervalSince1970: 1_800_000_000)
        item.body = "Players join a ranked queue.\n\n- REQ: matchmaking under 10 s\n---\nNot front matter."
        let again = try ItemCodec.decode(ItemCodec.encode(item), id: item.id)
        XCTAssertEqual(again, item)
    }

    func testScalarsSurviveQuoting() throws {
        let values = ["plain", "has: colon", "hash # here", "a, b", "true", "123", "-dash", "~", "~/path", "",
                      "حکم آنلاین", "quote \" and \\ slash", " leading", "{brace}", "[bracket]", "*star", "!bang", "line\nbreak"]
        var writer = YAMLWriter()
        for (index, value) in values.enumerated() { writer.field("k\(index)", value.isEmpty ? nil : value) }
        let node = try YAML.parse(writer.text, file: "test")
        for (index, value) in values.enumerated() where !value.isEmpty {
            XCTAssertEqual(node.text("k\(index)"), value, "value \(index) in:\n\(writer.text)")
        }
    }

    func testEdgeShorthand() throws {
        let workflow = try WorkflowCodec.decode("""
        id: t
        start: a
        nodes:
          a: { kind: agent, role: builder }
          b: { kind: agent, role: code-reviewer }
          c: { kind: agent, role: code-reviewer }
          j: { kind: join }
          done: { kind: end }
        edges:
          - a -> b, c
          - b, c -> j
          - { from: j, to: done, when: "all(pass)" }
        """, fileName: "t.yml")
        XCTAssertEqual(workflow.edges.map { "\($0.from)>\($0.to)" }, ["a>b", "a>c", "b>j", "c>j", "j>done"])
    }

    func testConditionsRoute() throws {
        let feature = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "feature" })
        let targets = { (arrivals: [String]) in
            EdgeCondition.firing(from: "reviews", arrivals: arrivals, in: feature).map(\.to)
        }
        XCTAssertEqual(targets(["pass", "pass", "pass", "pass", "pass"]), ["approver"])
        XCTAssertEqual(targets(["pass", "changes", "pass", "pass", "pass"]), ["build"])
        XCTAssertEqual(targets(["fail", "pass", "pass", "pass", "pass"]), ["build"], "failing checks go back too")
        XCTAssertEqual(targets(["escalate", "changes", "pass", "pass", "fail"]), ["needs-human"], "escalation outranks changes")
        XCTAssertEqual(EdgeCondition.firing(from: "build", arrivals: ["pass"], in: feature).map(\.to), ["checks", "security", "ux", "ui", "code"])
        XCTAssertEqual(EdgeCondition.firing(from: "build", arrivals: ["escalate"], in: feature).map(\.to), [], "no path: the engine asks you")
        XCTAssertEqual(EdgeCondition.firing(from: "security", arrivals: ["changes"], in: feature).map(\.to), ["reviews"], "every verdict reaches the join")
        XCTAssertTrue(EdgeCondition("needs-info|not-a-bug").matches(["not-a-bug"]))
        XCTAssertFalse(EdgeCondition("ok").matches(["changes"]))
    }

    func testWaitAnyIsFlagged() throws {
        let workflow = try WorkflowCodec.decode("""
        id: any
        start: a
        nodes:
          a: { kind: agent, role: builder }
          b: { kind: agent, role: code-reviewer }
          c: { kind: agent, role: security-reviewer }
          j: { kind: join, wait: any }
          done: { kind: end }
        edges:
          - a -> b, c
          - b, c -> j
          - { from: j, to: done, when: always }
        """, fileName: "any.yml")
        let issues = WorkflowValidator.validate(workflow, roles: roles)
        XCTAssertEqual(issues.filter { $0.severity == .error }.map(\.message), [], "a file that says it still runs")
        XCTAssertTrue(issues.contains { $0.severity == .warning && $0.node == "j" && $0.message.contains("wait: any") },
                      "\(issues.map(\.message))")
        XCTAssertFalse(WorkflowDesigner.schema.contains(#""enum":["all","any"]"#), "the designer isn't offered it")
    }

    func testValidatorFindsProblems() throws {
        let workflow = try WorkflowCodec.decode("""
        id: broken
        start: build
        nodes:
          build: { kind: agent, role: nobody }
          review: { kind: agent, role: code-reviewer }
          wait: { kind: join }
          island: { kind: agent, role: builder }
          stop: { kind: human }
        edges:
          - build -> review
          - review -> wait
          - { from: wait, to: build, when: any(oops) }
          - { from: wait, to: stop, when: all(pass) }
        """, fileName: "broken.yml")
        let messages = WorkflowValidator.validate(workflow, roles: roles).map(\.message)
        let expect = { (fragment: String) in
            XCTAssertTrue(messages.contains { $0.contains(fragment) }, "expected \"\(fragment)\" in \(messages)")
        }
        expect("No agent called \"nobody\"")
        expect("nothing to wait for")
        expect("No path reaches this step")
        expect("never reaches an end")
        expect("never says oops")
        expect("loop with no max")
    }

    func testSetUpFindsComponentsAndKeepsEdits() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ab-setup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let admin = root.appendingPathComponent("admin-dashboard")
        let api = root.appendingPathComponent("api")
        for folder in [admin, api] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try #"{"scripts": {"test": "vitest", "build": "vite build"}, "dependencies": {"react": "19"}}"#
            .write(to: admin.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "".write(to: admin.appendingPathComponent("pnpm-lock.yaml"), atomically: true, encoding: .utf8)
        try #"{"scripts": {"test": "jest", "lint": "eslint ."}, "dependencies": {"@nestjs/core": "11"}}"#
            .write(to: api.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)

        let files = ProjectFiles(root: root)
        let contents = try files.setUp(name: "Hokm")
        XCTAssertEqual(contents.problems, [])
        XCTAssertEqual(contents.roles.count, BuiltInRoles.files.count)
        XCTAssertEqual(contents.workflows.count, BuiltInWorkflows.files.count)
        let components = contents.config.components
        XCTAssertEqual(components.map(\.id), ["admin-dashboard", "api"])
        XCTAssertEqual(components.first?.kind, "dashboard")
        XCTAssertEqual(components.first?.checks.map(\.value), ["pnpm test", "pnpm build"])
        XCTAssertEqual(components.last?.kind, "backend")
        XCTAssertEqual(components.last?.stack, "NestJS")
        XCTAssertEqual(components.last?.checks.map(\.value), ["npm test", "npm run lint"])
        let ignore = root.appendingPathComponent(".agentboard/.gitignore")
        XCTAssertEqual(try String(contentsOf: ignore, encoding: .utf8), "# AgentBoard run state\nruns/\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".gitignore").path),
                       "the project's own .gitignore is left alone")

        var builder = try XCTUnwrap(contents.roles.first { $0.name == "builder" })
        builder.model = "sonnet"
        try files.save(builder)
        try files.setUp(name: "Hokm")
        XCTAssertEqual(try files.load().roles.first { $0.name == "builder" }?.model, "sonnet", "setting up again keeps edits")
        XCTAssertEqual(try String(contentsOf: ignore, encoding: .utf8), "# AgentBoard run state\nruns/\n", "setting up again keeps it")
    }

    func testSetUpKeepsAProjectThatAlreadyIgnoresRuns() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ab-setup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Set up by an earlier version, which added the entry to the project's .gitignore.
        let gitignore = "node_modules/\n# AgentBoard run state\n.agentboard/runs/\n"
        try gitignore.write(to: root.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try ProjectFiles(root: root).setUp(name: "Shop")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(".gitignore"), encoding: .utf8), gitignore)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".agentboard/.gitignore").path))
    }

    func testRunStateStaysOutOfGit() throws {
        setenv("GIT_AUTHOR_NAME", "Test", 1); setenv("GIT_AUTHOR_EMAIL", "test@example.com", 1)
        setenv("GIT_COMMITTER_NAME", "Test", 1); setenv("GIT_COMMITTER_EMAIL", "test@example.com", 1)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ab-setup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ProjectFiles(root: root)
        try files.setUp(name: "Shop")
        try RunGit.initialize(root.path, main: "main")
        let state = files.runsFolder.appendingPathComponent("r1/state.json")
        try FileManager.default.createDirectory(at: state.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{}".write(to: state, atomically: true, encoding: .utf8)
        XCTAssertEqual(RunGit.git(["status", "--porcelain"], in: root.path).output, "", "a run's files never show up as changes")
        XCTAssertTrue(RunGit.git(["ls-files", ".agentboard/.gitignore"], in: root.path).output.contains(".gitignore"),
                      "the first commit takes the ignore file along")
    }

    func testTitlesFromFreeText() {
        let idea = "Hokm, the four-player Persian trick-taking card game: a real-time game server with matchmaking, rooms and ranked play"
        XCTAssertEqual(WorkItem.title(from: idea), "Hokm, the four-player Persian trick-taking card game")
        XCTAssertEqual(WorkItem.title(from: "\n  Fix the login button  \nMore detail"), "Fix the login button")
        let long = String(repeating: "word ", count: 30)
        let title = WorkItem.title(from: long)
        XCTAssertTrue(title.count <= 80)
        XCTAssertTrue(title.hasSuffix("word…"), title)
        XCTAssertEqual(WorkItem.title(from: "Short: one"), "Short: one", "short text stays whole")
    }

    func testNewItemIDsAreUnique() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let first = ProjectFiles.newItemID(title: "Ranked rooms!", existing: [], date: date)
        XCTAssertTrue(first.hasSuffix("-ranked-rooms"))
        XCTAssertEqual(ProjectFiles.newItemID(title: "Ranked rooms!", existing: [first], date: date), first + "-2")
    }

    func testBacklogUnderItems() {
        let idea = WorkItem(id: "idea", kind: .idea, title: "Calculator")
        var keypad = WorkItem(id: "keypad", kind: .feature, title: "Keypad")
        keypad.parent = idea.id
        var layout = WorkItem(id: "layout", kind: .chore, title: "Key layout")
        layout.parent = keypad.id
        let bug = WorkItem(id: "bug", kind: .bug, title: "Rounding")
        let items = [layout, bug, keypad, idea]
        XCTAssertEqual(WorkItem.withBacklog([idea.id], in: items), [idea.id, keypad.id, layout.id])
        XCTAssertEqual(WorkItem.withBacklog([keypad.id, bug.id], in: items), [keypad.id, layout.id, bug.id])
        XCTAssertEqual(WorkItem.withBacklog([], in: items), [])
    }
}
