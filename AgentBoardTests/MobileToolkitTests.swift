import XCTest

final class MobileToolkitTests: XCTestCase {
    private let toolkitPacks = ["Android", "core", "Flutter", "iOS", "KotlinMultiplatform", "ReactNative"]
        .map { NamedValue(name: "mobile-" + Slug.make($0), value: "/toolkit/\($0)") }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ab-toolkit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func testMobileComponentsGetTheCorePackAndTheirPlatformsPack() {
        var config = ProjectConfig(name: "Hokm")
        config.components = [ProjectComponent(id: "app", kind: "flutter", path: "app"),
                              ProjectComponent(id: "ios", kind: "mobile-ios", path: "ios", packs: ["swiftui"]),
                              ProjectComponent(id: "shared", kind: "kmp", path: "shared"),
                              ProjectComponent(id: "rn", kind: "react-native", path: "rn"),
                              ProjectComponent(id: "server", kind: "backend", path: "server")]
        MobileToolkit.add(toolkitPacks, to: &config)
        XCTAssertEqual(config.packs.map(\.name), toolkitPacks.map(\.name))
        XCTAssertEqual(config.components.map(\.packs), [["mobile-core", "mobile-flutter"], ["swiftui", "mobile-core", "mobile-ios"],
                                                        ["mobile-core", "mobile-kotlinmultiplatform"], ["mobile-core", "mobile-reactnative"], []])

        MobileToolkit.add([NamedValue(name: "mobile-core", value: "/elsewhere/core")], to: &config)
        XCTAssertEqual(config.packs.first { $0.name == "mobile-core" }?.value, "/elsewhere/core", "adding again updates the folder")
        XCTAssertEqual(config.components[0].packs, ["mobile-core", "mobile-flutter"], "no duplicates")

        var partial = ProjectConfig(name: "Only core")
        partial.packs = [NamedValue(name: "mobile-core", value: "/toolkit/core")]
        partial.components = [ProjectComponent(id: "app", kind: "mobile-android", path: "app")]
        MobileToolkit.assignPacks(&partial)
        XCTAssertEqual(partial.components[0].packs, ["mobile-core"], "only packs the project has")
    }

    func testToolkitFolderListsItsPacks() throws {
        let folder = try temporaryFolder()
        for name in ["core", "Flutter", "docs"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try write("{}", to: folder.appendingPathComponent("core/.claude-plugin/plugin.json"))
        try write("{}", to: folder.appendingPathComponent("Flutter/.claude-plugin/plugin.json"))
        XCTAssertEqual(MobileToolkit.packs(in: folder).map(\.name), ["mobile-flutter", "mobile-core"], "in folder order; docs isn't a pack")
    }

    func testFlutterAppsPlatformFoldersArentComponents() throws {
        let root = try temporaryFolder()
        try write("name: hello_app\n", to: root.appendingPathComponent("pubspec.yaml"))
        try write("", to: root.appendingPathComponent("android/build.gradle.kts"))
        try write("", to: root.appendingPathComponent("android/app/src/main/AndroidManifest.xml"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("ios/Runner.xcodeproj"), withIntermediateDirectories: true)
        try write("{\"scripts\": {\"test\": \"jest\"}, \"dependencies\": {\"express\": \"4\"}}", to: root.appendingPathComponent("api/package.json"))
        let components = ComponentDetector.detect(in: root)
        XCTAssertEqual(components.map(\.id), ["app", "api"])
        XCTAssertEqual(components.map(\.kind), ["flutter", "backend"])
    }

    func testStackFactsFromMobileDetect() throws {
        let report = try XCTUnwrap(JSONSerialization.jsonObject(with: Data("""
        {"platforms": ["flutter"], "flutter": {"root": ".", "dartSdk": "^3.12.2", "flutterSdk": null, "state": ["flutter_riverpod"],
         "routing": ["go_router"], "persistence": [], "testing": ["mocktail"], "lints": ["flutter_lints"],
         "iosDeploymentTarget": "13.0", "androidMinSdk": 24},
         "android": {"minSdk": 26, "targetSdk": 35}}
        """.utf8)) as? [String: Any])
        XCTAssertEqual(MobileToolkit.stackFacts(fromDetect: report, kind: "flutter"),
                       ["Dart ^3.12.2", "iOS 13.0+", "minSdk 24", "flutter_riverpod", "go_router", "mocktail"])
        XCTAssertEqual(MobileToolkit.stackFacts(fromDetect: report, kind: "mobile-android"), ["minSdk 26", "targetSdk 35"])
        XCTAssertEqual(MobileToolkit.stackFacts(fromDetect: report, kind: "mobile-ios"), [], "nothing reported for iOS")
        XCTAssertEqual(MobileToolkit.stackFacts(fromDetect: report, kind: "backend"), [])
    }

    func testCheckPresetsNameThePlatform() {
        XCTAssertEqual(MobileToolkit.checkPresets(for: "flutter").map(\.value),
                       ["mobile verify --level test --platform flutter", "mobile verify --level full --platform flutter", "mobile risk --fail-on block"])
        XCTAssertEqual(MobileToolkit.checkPresets(for: "kmp").first?.value, "mobile verify --level test --platform kotlin-multiplatform")
        XCTAssertFalse(MobileToolkit.isMobile("backend"))
        XCTAssertEqual(MobileToolkit.packs(for: "backend"), [])
    }

    func testReleaseWorkflowChecksEachMobileComponentFirst() throws {
        let builtIn = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "release" })
        let components = [ProjectComponent(id: "ios", kind: "mobile-ios", path: "ios"),
                          ProjectComponent(id: "server", kind: "backend", path: "server"),
                          ProjectComponent(id: "android", kind: "mobile-android", path: "android")]
        let release = MobileToolkit.releaseWorkflow(builtIn, components: components)
        XCTAssertNotNil(release.outgoing("prepare").first { $0.to == "release-check-ios" })
        XCTAssertEqual(release.outgoing("prepare").first { $0.to == "release-check-ios" }?.when, builtIn.outgoing("prepare").first?.when)
        XCTAssertNil(release.outgoing("prepare").first { $0.to == "checks" })
        XCTAssertEqual(release.outgoing("release-check-ios").first { $0.when == "pass" }?.to, "release-check-android")
        XCTAssertEqual(release.outgoing("release-check-android").first { $0.when == "pass" }?.to, "checks")
        XCTAssertEqual(release.outgoing("release-check-android").first { $0.when == "escalate" }?.to, "gate")
        XCTAssertEqual(release.node("release-check-ios")?.component, "ios")
        XCTAssertEqual(release.node("release-check-ios")?.role, "release-manager")
        XCTAssertNil(release.node("release-check-server"))
        let issues = WorkflowValidator.validate(release, roles: BuiltInRoles.all).filter { $0.severity == .error }
        XCTAssertEqual(issues.map(\.message), [])

        XCTAssertEqual(MobileToolkit.releaseWorkflow(release, components: components), release, "adding twice changes nothing")
        XCTAssertEqual(MobileToolkit.releaseWorkflow(builtIn, components: [components[1]]), builtIn, "no mobile, no change")
    }

    func testSetUpAddsReleaseChecksOnlyToTheBuiltInReleaseWorkflow() throws {
        let files = ProjectFiles(root: try temporaryFolder())
        var config = ProjectConfig(name: "Shop")
        config.components = [ProjectComponent(id: "app", kind: "flutter", path: "app")]
        try files.save(config)
        let builtIn = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "release" })

        XCTAssertNil(try files.addMobileReleaseChecks(config, current: builtIn), "not without the toolkit's core pack")
        config.packs = [NamedValue(name: "mobile-core", value: "/toolkit/core")]
        var edited = builtIn
        edited.name = "Our release"
        XCTAssertNil(try files.addMobileReleaseChecks(config, current: edited), "an edited release workflow is left alone")
        let added = try XCTUnwrap(files.addMobileReleaseChecks(config, current: builtIn))
        XCTAssertNotNil(added.node("release-check-app"))
        XCTAssertEqual(try files.load().workflows.first { $0.id == "release" }, added, "it's saved")
    }

    func testPackFoldersBinsAndPath() throws {
        let folder = try temporaryFolder()
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("core/bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Flutter"), withIntermediateDirectories: true)
        var config = ProjectConfig(name: "App")
        config.packs = [NamedValue(name: "mobile-core", value: folder.appendingPathComponent("core").path),
                        NamedValue(name: "mobile-flutter", value: folder.appendingPathComponent("Flutter").path)]
        let component = ProjectComponent(id: "app", kind: "flutter", path: "app", packs: ["mobile-core", "mobile-flutter", "missing"])
        var role = AgentRole(name: "builder")
        role.packs = ["mobile-core"]

        let folders = KnowledgePacks.folders(role: role, components: [component], in: config)
        XCTAssertEqual(folders.map(\.name), ["mobile-core", "mobile-flutter"], "each pack once, unknown ones skipped")
        XCTAssertEqual(KnowledgePacks.binFolders(folders.map(\.value)), [folder.appendingPathComponent("core/bin").path])
        XCTAssertEqual(KnowledgePacks.path("/usr/bin:/bin", adding: ["/a/bin"]), "/a/bin:/usr/bin:/bin")
        XCTAssertEqual(KnowledgePacks.path(nil, adding: ["/a/bin"]), "/a/bin")
    }

    func testStepsWithoutAComponentWorkOnTheItemsComponents() {
        var config = ProjectConfig(name: "App")
        config.components = [ProjectComponent(id: "app", kind: "flutter", path: "app"),
                             ProjectComponent(id: "api", kind: "backend", path: "api")]
        var item = WorkItem(id: "i1", kind: .feature, title: "Login")
        let build = WorkflowNode(id: "build", kind: .agent, role: "builder")
        XCTAssertEqual(KnowledgePacks.components(of: build, item: item, in: config).map(\.id), ["app", "api"], "all when the item names none")
        item.components = ["app", "gone"]
        XCTAssertEqual(KnowledgePacks.components(of: build, item: item, in: config).map(\.id), ["app"])
        let scoped = WorkflowNode(id: "build-api", kind: .agent, role: "builder", component: "api")
        XCTAssertEqual(KnowledgePacks.components(of: scoped, item: item, in: config).map(\.id), ["api"], "a step's own component wins")
    }

    func testPackAgentsBecomeRolesThatLoadThePack() throws {
        let folder = try temporaryFolder()
        try write("""
        ---
        name: reviewer
        description: Independent reviewer for mobile changes.
        tools: Read, Grep, Glob, Bash
        model: sonnet
        skills:
          - mobile-core:review
        ---
        You review mobile changes.
        """, to: folder.appendingPathComponent("agents/reviewer.md"))
        try write("not an agent", to: folder.appendingPathComponent("agents/README.txt"))

        let agents = KnowledgePacks.agents(in: NamedValue(name: "mobile-core", value: folder.path))
        let reviewer = try XCTUnwrap(agents.first)
        XCTAssertEqual(agents.count, 1)
        XCTAssertEqual(reviewer.name, "mobile-reviewer")
        XCTAssertEqual(reviewer.packs, ["mobile-core"])
        XCTAssertEqual(reviewer.model, "sonnet")
        XCTAssertTrue(reviewer.isReadOnly)
        XCTAssertTrue(reviewer.prompt.hasPrefix("You review mobile changes."))
        XCTAssertTrue(reviewer.prompt.hasSuffix("Use these skills from your packs: mobile-core:review."))
        XCTAssertEqual(KnowledgePacks.agents(in: NamedValue(name: "mobile-flutter", value: folder.path)).first?.name, "mobile-flutter-reviewer")
    }

    func testTaskListsThePacks() throws {
        let release = MobileToolkit.releaseWorkflow(try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "release" }),
                                                    components: [ProjectComponent(id: "app", kind: "flutter", path: "app")])
        let context = StepPrompt.Context(project: ProjectConfig(name: "App"), item: WorkItem(id: "i1", kind: .release, title: "1.2"),
                                         workflow: release, node: try XCTUnwrap(release.node("release-check-app")),
                                         role: BuiltInRoles.role("release-manager"),
                                         run: RunState(id: "r1", itemID: "i1", workflowID: "release", branch: "ab/release/1-2"),
                                         stepTitle: "Release check: app", workdir: "/tmp/w", earlier: [],
                                         packs: [NamedValue(name: "mobile-core", value: "/toolkit/core")])
        let task = StepPrompt.task(context)
        XCTAssertTrue(task.contains("## Knowledge packs"))
        XCTAssertTrue(task.contains("- mobile-core: `/toolkit/core`"))
        XCTAssertTrue(task.contains("skills/release-check/SKILL.md"))
    }

    func testDesignerHearsAboutTheToolkitOnlyForMobileProjects() {
        var request = DesignRequest(projectName: "App", idea: "A Flutter app", parts: ["flutter", "backend"])
        XCTAssertFalse(WorkflowDesigner.prompt(request).contains("mobile-coding-agents toolkit is installed"))
        request.mobileToolkit = true
        XCTAssertTrue(WorkflowDesigner.prompt(request).contains("mobile-coding-agents toolkit is installed"))
        request.parts = ["backend", "devops"]
        XCTAssertFalse(WorkflowDesigner.prompt(request).contains("mobile-coding-agents toolkit is installed"))
    }
}
