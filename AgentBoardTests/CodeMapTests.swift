import XCTest

/// The map of a checkout each agent step starts from.
final class CodeMapTests: XCTestCase {
    private func realTemporaryDirectory() -> String {
        guard let resolved = realpath(NSTemporaryDirectory(), nil) else { return NSTemporaryDirectory() }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    func testTheMapShowsComponentsKeyFilesDocsAndEveryFolder() throws {
        setenv("GIT_AUTHOR_NAME", "Test", 1); setenv("GIT_AUTHOR_EMAIL", "test@example.com", 1)
        setenv("GIT_COMMITTER_NAME", "Test", 1); setenv("GIT_COMMITTER_EMAIL", "test@example.com", 1)
        let repo = realTemporaryDirectory() + "/ab-map-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: repo) }
        let files = ["api/package.json", "api/src/main.ts", "api/src/rooms/rooms.service.ts", "api/src/rooms/rooms.controller.ts",
                     "api/prisma/schema.prisma", "app/Shop/ShopApp.swift", "app/Shop/Views/CartView.swift", "app/ShopTests/CartTests.swift",
                     "docs/prd.md", "docs/architecture.md", "docs/adr/0001-postgres.md", "README.md", "notes.txt"]
        for file in files {
            try FileManager.default.createDirectory(atPath: (repo + "/" + file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try "x".write(toFile: repo + "/" + file, atomically: true, encoding: .utf8)
        }
        try RunGit.initialize(repo, main: "main")
        // A file the builder added and hasn't committed yet is on the map too.
        try "x".write(toFile: repo + "/api/src/rooms/rooms.module.ts", atomically: true, encoding: .utf8)

        let map = CodeMap.make(root: repo, components: [(id: "api", kind: "backend", path: "api"), (id: "app", kind: "mobile-ios", path: "app"),
                                                        (id: "web", kind: "web", path: "web")], main: "main")
        XCTAssertTrue(map.contains("14 files on this branch"), map)
        XCTAssertTrue(map.contains("## api (`api`, backend, 6 files)"))
        XCTAssertTrue(map.contains("`src/` (4): rooms/ (3), 1 file"))
        XCTAssertTrue(map.contains("Key files: `api/package.json`, `api/prisma/schema.prisma`, `api/src/main.ts`"))
        XCTAssertTrue(map.contains("## web (`web`)\n\nNo files yet."), "a component not built yet")
        XCTAssertTrue(map.contains("- `docs/adr/0001-postgres.md`") && map.contains("- `README.md`"))
        XCTAssertTrue(map.contains("- `api/src/rooms/`: rooms.controller.ts, rooms.module.ts, rooms.service.ts"))
        XCTAssertTrue(map.contains("Where work happened lately (on main)"))

        let summary = CodeMap.summary(of: map, lines: 10)
        XCTAssertEqual(summary.components(separatedBy: "\n").count, 11, "ten lines, then …")
        XCTAssertTrue(summary.hasSuffix("…"))
    }

    func testTheTaskCarriesTheMap() throws {
        let feature = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "feature" })
        let context = StepPrompt.Context(project: ProjectConfig(name: "x"), item: WorkItem(id: "i", kind: .feature, title: "Rooms"),
                                         workflow: feature, node: feature.node("build")!, role: BuiltInRoles.role("builder"),
                                         run: RunState(id: "r", itemID: "i", workflowID: "feature", branch: "b"), stepTitle: "Builder",
                                         workdir: "/w", earlier: [], codeMap: "# Code map\n\n3 files on this branch.\n\n## api (`api`)\n\n- `src/` (3)",
                                         codeMapFile: "/runs/r/codemap.md")
        let task = StepPrompt.task(context)
        XCTAssertTrue(task.contains("## Code map"))
        XCTAssertTrue(task.contains("(all of it: `/runs/r/codemap.md`)"))
        XCTAssertTrue(task.contains("### api (`api`)"), "its headings sit under the task's")
    }
}
