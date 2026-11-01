import XCTest

/// Backlog items that wait for each other, and merges into a main that other runs keep changing.
final class ParallelBacklogTests: XCTestCase {
    private func item(_ id: String, needs: [String] = [], priority: ItemPriority = .medium) -> WorkItem {
        var item = WorkItem(id: id, kind: .feature, title: id.capitalized, priority: priority)
        item.dependsOn = needs
        return item
    }

    // MARK: Dependencies

    func testDependenciesAreNamedByTitleOrNumber() {
        let proposed = [
            ProposedItem(kind: .feature, title: "Accounts", body: "", priority: .high, components: []),
            ProposedItem(kind: .feature, title: "Rooms", body: "", priority: .high, components: [], dependsOn: ["accounts "]),
            ProposedItem(kind: .feature, title: "Ranked queue", body: "", priority: .medium, components: [],
                         dependsOn: ["1", "Rooms", "Skeleton", "Ranked queue", "Rooms", "Nothing like this"]),
        ]
        var skeleton = WorkItem(id: "i-skeleton", kind: .chore, title: "Skeleton")
        skeleton.parent = "idea"
        let needs = Backlog.dependencies(of: proposed, ids: ["i-accounts", "i-rooms", "i-queue"], existing: [skeleton])
        XCTAssertEqual(needs, [[], ["i-accounts"], ["i-accounts", "i-rooms", "i-skeleton"]],
                       "numbers and titles both work; repeats, the item itself and unknown names are dropped")
    }

    func testItemsKeepWhatTheyDependOn() throws {
        var item = WorkItem(id: "20261101-rooms", kind: .feature, title: "Rooms")
        item.dependsOn = ["20261101-accounts", "20261101-skeleton"]
        let decoded = try ItemCodec.decode(ItemCodec.encode(item), id: item.id)
        XCTAssertEqual(decoded.dependsOn, item.dependsOn)
        XCTAssertTrue(ItemCodec.encode(item).contains("depends-on: [20261101-accounts, 20261101-skeleton]"))
    }

    func testPlannerItemsCarryTheirDependencies() {
        let message = #"""
        Done. {"verdict": "pass", "summary": "backlog", "items": [
          {"kind": "feature", "title": "Accounts", "priority": "high", "components": ["api"], "body": "x"},
          {"kind": "feature", "title": "Rooms", "priority": "high", "components": ["api"], "body": "y", "dependsOn": ["Accounts", 1]}]}
        """#
        XCTAssertEqual(VerdictParser.parse(message)?.items.map(\.dependsOn), [[], ["Accounts", "1"]])
    }

    // MARK: Scheduling

    func testReadyItemsStartUpToTheLimit() {
        let children = [item("a"), item("b"), item("c", needs: ["a"]), item("d"), item("e", needs: ["c", "gone"])]
        var status: [String: RunStatus] = [:]
        let exists = { (id: String) in id != "gone" }
        var plan = Backlog.plan(children: children, started: [], active: 0, parallel: 3, status: { status[$0] }, exists: exists)
        XCTAssertEqual(plan.start, ["a", "b", "d"], "c waits for a; e waits for c, not for an item that's gone")
        XCTAssertEqual(plan.waiting, ["c": ["a"], "e": ["c"]])
        XCTAssertFalse(plan.finished)

        status = ["a": .done, "b": .running, "d": .running]
        plan = Backlog.plan(children: children, started: ["a", "b", "d"], active: 2, parallel: 3, status: { status[$0] }, exists: exists)
        XCTAssertEqual(plan.start, ["c"], "a merged, so c starts in the free slot")
        status["c"] = .done
        status["b"] = .done
        status["d"] = .done
        plan = Backlog.plan(children: children, started: ["a", "b", "c", "d"], active: 0, parallel: 3, status: { status[$0] }, exists: exists)
        XCTAssertEqual(plan.start, ["e"])
        status["e"] = .done
        plan = Backlog.plan(children: children, started: ["a", "b", "c", "d", "e"], active: 0, parallel: 3, status: { status[$0] }, exists: exists)
        XCTAssertEqual(plan, Backlog.Plan(start: [], finished: true, waiting: [:]))
    }

    func testItemsBehindAFailedOneAreReportedOnceNothingRuns() {
        let children = [item("a"), item("b", needs: ["a"]), item("c", needs: ["b"]), item("x", needs: ["y"]), item("y", needs: ["x"])]
        let status: [String: RunStatus] = ["a": .failed]
        let plan = Backlog.plan(children: children, started: ["a"], active: 0, parallel: 2, status: { status[$0] }, exists: { _ in true })
        XCTAssertTrue(plan.start.isEmpty)
        XCTAssertTrue(plan.finished, "nothing runs and nothing can start, so the backlog step ends")
        XCTAssertEqual(Set(plan.waiting.keys), ["b", "c", "x", "y"], "behind the failed item, and a loop of two")
        // Built before (a retry): done items count as done.
        let retry = Backlog.plan(children: children, started: [], active: 0, parallel: 2, status: { $0 == "a" ? .done : nil }, exists: { _ in true })
        XCTAssertEqual(retry.start, ["b"])
    }

    // MARK: Bringing main in

    private func realTemporaryDirectory() -> String {
        guard let resolved = realpath(NSTemporaryDirectory(), nil) else { return NSTemporaryDirectory() }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func write(_ text: String, _ path: String) throws {
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    func testUpdatingFromMain() throws {
        setenv("GIT_AUTHOR_NAME", "Test", 1); setenv("GIT_AUTHOR_EMAIL", "test@example.com", 1)
        setenv("GIT_COMMITTER_NAME", "Test", 1); setenv("GIT_COMMITTER_EMAIL", "test@example.com", 1)
        let base = realTemporaryDirectory() + "/ab-update-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: base) }
        let repo = base + "/repo"
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try write("one\ntwo\nthree\n", repo + "/shared.txt")
        try RunGit.initialize(repo, main: "main")
        let worktree = try RunGit.worktree(repo: repo, branch: "ab/feature/rooms", base: "main", at: base + "/wt")

        // Nothing new on main: up to date, and the branch's own work is committed.
        try write("rooms\n", worktree + "/rooms.txt")
        XCTAssertEqual(try RunGit.update(worktree: worktree, base: "main", message: "Rooms"), .upToDate)
        XCTAssertTrue(RunGit.git(["status", "--porcelain"], in: worktree).output.isEmpty)

        // Another run merged a different file: it comes in cleanly.
        try write("accounts\n", repo + "/accounts.txt")
        try RunGit.commitAll(in: repo, message: "Accounts")
        XCTAssertEqual(try RunGit.update(worktree: worktree, base: "main", message: "Rooms"), .merged)
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktree + "/accounts.txt"))

        // Both changed the same line: the merge stops, and stays in progress for a resolver.
        try write("one\nTWO from main\nthree\n", repo + "/shared.txt")
        try RunGit.commitAll(in: repo, message: "Main's change")
        try write("one\nTWO from the branch\nthree\n", worktree + "/shared.txt")
        XCTAssertEqual(try RunGit.update(worktree: worktree, base: "main", message: "Rooms"), .conflicts(["shared.txt"]))
        XCTAssertTrue(RunGit.mergeInProgress(worktree))
        XCTAssertEqual(try RunGit.update(worktree: worktree, base: "main", message: "Rooms"), .conflicts(["shared.txt"]),
                       "asked again before it's resolved, it's still a conflict")

        // Marked resolved with the markers still in: still a conflict, never committed.
        _ = RunGit.git(["add", "shared.txt"], in: worktree)
        XCTAssertEqual(try RunGit.update(worktree: worktree, base: "main", message: "Rooms"), .conflicts(["shared.txt"]))

        // Resolved properly but not committed: the update finishes the merge.
        try write("one\nTWO from main and the branch\nthree\n", worktree + "/shared.txt")
        _ = RunGit.git(["add", "shared.txt"], in: worktree)
        XCTAssertEqual(try RunGit.update(worktree: worktree, base: "main", message: "Rooms"), .upToDate)
        XCTAssertFalse(RunGit.mergeInProgress(worktree))
        XCTAssertTrue(RunGit.git(["merge-base", "--is-ancestor", "main", "HEAD"], in: worktree).succeeded)

        // And it lands on main without conflicts.
        try RunGit.merge(branch: "ab/feature/rooms", into: "main", repo: repo, message: "Merge rooms")
        XCTAssertEqual(try String(contentsOfFile: repo + "/shared.txt", encoding: .utf8), "one\nTWO from main and the branch\nthree\n")
    }

    func testMergingKeepsYourUncommittedWork() throws {
        setenv("GIT_AUTHOR_NAME", "Test", 1); setenv("GIT_AUTHOR_EMAIL", "test@example.com", 1)
        setenv("GIT_COMMITTER_NAME", "Test", 1); setenv("GIT_COMMITTER_EMAIL", "test@example.com", 1)
        let base = realTemporaryDirectory() + "/ab-merge-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: base) }
        let repo = base + "/repo"
        try FileManager.default.createDirectory(atPath: repo + "/.agentboard/agents", withIntermediateDirectories: true)
        try write("app\n", repo + "/app.txt")
        try write("agent\n", repo + "/.agentboard/agents/ui-reviewer.md")
        try write("notes\n", repo + "/notes.txt")
        try RunGit.initialize(repo, main: "main")
        let first = try RunGit.worktree(repo: repo, branch: "ab/feature/a", base: "main", at: base + "/wt-a")
        try write("app\nfeature a\n", first + "/app.txt")
        try RunGit.commitAll(in: first, message: "Feature a")

        // AgentBoard updated one of its own files and you staged a note: the merge lands and keeps both.
        try write("agent, updated\n", repo + "/.agentboard/agents/ui-reviewer.md")
        try write("notes, staged\n", repo + "/notes.txt")
        _ = RunGit.git(["add", "notes.txt"], in: repo)
        try RunGit.merge(branch: "ab/feature/a", into: "main", repo: repo, message: "Merge a")
        XCTAssertEqual(try String(contentsOfFile: repo + "/app.txt", encoding: .utf8), "app\nfeature a\n", "your checkout has the merge")
        XCTAssertEqual(RunGit.git(["log", "-1", "--format=%s"], in: repo).output, "Merge a")
        XCTAssertEqual(RunGit.git(["diff", "--name-only"], in: repo).output, ".agentboard/agents/ui-reviewer.md", "still changed")
        XCTAssertEqual(RunGit.git(["diff", "--cached", "--name-only"], in: repo).output, "notes.txt", "still staged")

        // Your uncommitted edit is in a file the merge changes: nothing moves, and you're told which file.
        let second = try RunGit.worktree(repo: repo, branch: "ab/feature/b", base: "main", at: base + "/wt-b")
        try write("app\nfeature a\nfeature b\n", second + "/app.txt")
        try RunGit.commitAll(in: second, message: "Feature b")
        try write("app\nfeature a\nmy edit\n", repo + "/app.txt")
        let before = RunGit.head(repo)
        XCTAssertThrowsError(try RunGit.merge(branch: "ab/feature/b", into: "main", repo: repo, message: "Merge b")) { error in
            XCTAssertTrue(error.localizedDescription.contains("(app.txt)"), error.localizedDescription)
        }
        XCTAssertEqual(RunGit.head(repo), before, "main didn't move")
        XCTAssertEqual(try String(contentsOfFile: repo + "/app.txt", encoding: .utf8), "app\nfeature a\nmy edit\n", "your edit is intact")
        XCTAssertFalse(RunGit.mergeInProgress(repo))
        XCTAssertEqual(RunGit.git(["worktree", "list"], in: repo).output.split(separator: "\n").count, 3, "the temporary worktree is gone")

        XCTAssertEqual(RunGit.filesInTheWay("""
            error: The following untracked working tree files would be overwritten by merge:
            \tdocs/new.md
            Please move or remove them before you merge.
            Aborting
            """), ["docs/new.md"])
    }

    // MARK: Upgrading projects

    func testOnlyUneditedBuiltInsAreUpgraded() throws {
        let oldFeature = try XCTUnwrap(BuiltInHistory.oldWorkflows.first { $0.id == "feature" })
        var editedChore = try XCTUnwrap(BuiltInHistory.oldWorkflows.first { $0.id == "chore" })
        editedChore.nodes[0].title = "My own plan step"
        let current = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "feature" })
        let oldPlanner = try XCTUnwrap(BuiltInHistory.oldRoles.first { $0.name == "planner" })
        var placed = oldFeature
        placed.nodes[0].x = 300
        placed.nodes[0].y = 70

        let upgrades = BuiltInHistory.upgrades(workflows: [placed, editedChore, current], roles: [oldPlanner, BuiltInRoles.role("builder")!])
        XCTAssertEqual(upgrades.workflows.map(\.id), ["feature"], "an old built-in, even moved around in the editor; not an edited one")
        XCTAssertTrue(upgrades.roles.contains { $0.name == "planner" && $0.prompt.contains("dependsOn") })
        XCTAssertTrue(upgrades.roles.contains { $0.name == "merge-resolver" }, "the agent the new workflow needs comes with it")
        XCTAssertFalse(upgrades.roles.contains { $0.name == "builder" }, "unchanged agents are left alone")

        let none = BuiltInHistory.upgrades(workflows: BuiltInWorkflows.all, roles: BuiltInRoles.all)
        XCTAssertTrue(none.workflows.isEmpty && none.roles.isEmpty, "a project that's already current gets nothing")
    }
}
