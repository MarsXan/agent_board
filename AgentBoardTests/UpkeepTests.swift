import XCTest

/// Spending limits, leftover worktrees and the log.
final class UpkeepTests: XCTestCase {
    private let noon = ISO8601DateFormatter().date(from: "2026-10-31T12:00:00Z")!

    // MARK: Spending

    func testSessionReportsAddOnlyWhatIsNew() {
        var ledger = SpendLedger(date: noon)
        XCTAssertEqual(ledger.report(session: "a", total: 0, at: noon), 0, "a new console reports where it starts")
        XCTAssertEqual(ledger.report(session: "a", total: 0.40, at: noon), 0.40, accuracy: 1e-9)
        XCTAssertEqual(ledger.report(session: "a", total: 1.00, at: noon), 0.60, accuracy: 1e-9)
        XCTAssertEqual(ledger.report(session: "a", total: 1.00, at: noon), 0, "the same total again adds nothing")
        XCTAssertEqual(ledger.today, 1.00, accuracy: 1e-9)

        // A resumed session can start from what it spent before it was tracked: that's not today's spending.
        XCTAssertEqual(ledger.report(session: "b", total: 5.00, at: noon), 0)
        XCTAssertEqual(ledger.report(session: "b", total: 5.25, at: noon), 0.25, accuracy: 1e-9)

        // A restarted console that counts from zero again: all of its new total is new.
        XCTAssertEqual(ledger.report(session: "a", total: 0.10, at: noon), 0.10, accuracy: 1e-9)
        XCTAssertEqual(ledger.today, 1.35, accuracy: 1e-9)

        ledger.add(2.00, at: noon)
        XCTAssertEqual(ledger.today, 3.35, accuracy: 1e-9)
        ledger.add(-1, at: noon)
        ledger.add(.nan, at: noon)
        XCTAssertEqual(ledger.today, 3.35, accuracy: 1e-9, "nonsense amounts are ignored")
    }

    func testDailyLimitAndANewDay() {
        let limits = SpendingLimits(perRun: 10, perDay: 20)
        var ledger = SpendLedger(date: noon)
        ledger.add(19.99, at: noon)
        XCTAssertFalse(ledger.overDailyLimit(limits, at: noon))
        ledger.add(0.02, at: noon)
        XCTAssertTrue(ledger.overDailyLimit(limits, at: noon))
        XCTAssertFalse(ledger.overDailyLimit(SpendingLimits(perRun: 10, perDay: nil), at: noon), "no daily limit")

        ledger.raiseToday(by: 20, at: noon)
        XCTAssertEqual(ledger.dailyAllowance(limits), 40)
        XCTAssertFalse(ledger.overDailyLimit(limits, at: noon))

        let tomorrow = noon.addingTimeInterval(86_400)
        XCTAssertFalse(ledger.overDailyLimit(limits, at: tomorrow), "yesterday's spending doesn't count")
        _ = ledger.report(session: "a", total: 0, at: tomorrow)
        XCTAssertEqual(ledger.today, 0)
        XCTAssertEqual(ledger.raisedToday, 0, "a raise lasts one day")
        XCTAssertEqual(ledger.history[SpendLedger.dayKey(noon)] ?? 0, 20.01, accuracy: 1e-9)

        // Old days and sessions are forgotten.
        ledger.roll(to: noon.addingTimeInterval(40 * 86_400))
        XCTAssertNil(ledger.history[SpendLedger.dayKey(noon)])
        XCTAssertTrue(ledger.sessions.isEmpty)
    }

    func testLedgerSurvivesSaving() throws {
        var ledger = SpendLedger(date: noon)
        _ = ledger.report(session: "a", total: 1, at: noon)
        ledger.add(3, at: noon)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(SpendLedger.self, from: encoder.encode(ledger)), ledger)
    }

    func testRunsSavedBeforeSpendingStillLoad() throws {
        let run = RunState(id: "r", itemID: "i", workflowID: "feature", branch: "ab/x")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(run)) as! [String: Any]
        XCTAssertNil(json["spent"])
        json["spent"] = nil
        let decoded = try JSONDecoder().decode(RunState.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.spent)
        XCTAssertNil(decoded.hold)
        XCTAssertFalse(decoded.needsPerson)

        var held = decoded
        held.hold = SpendingHold(message: "over", daily: false)
        XCTAssertTrue(held.needsPerson)
        held.status = .cancelled
        XCTAssertFalse(held.needsPerson, "a finished run needs nobody")
    }

    func testResultCostFromClaudeOutput() {
        XCTAssertEqual(Spending.resultCost(#"{"type":"result","total_cost_usd":1.73,"result":"ok"}"#), 1.73)
        XCTAssertEqual(Spending.resultCost(#"[{"type":"system"},{"type":"result","total_cost_usd":0.5}]"#), 0.5)
        let stream = """
        {"type":"system","subtype":"init"}
        {"type":"stream_event","event":{"type":"message_start"}}
        {"type":"result","subtype":"success","total_cost_usd":2.03,"duration_ms":420000}
        """
        XCTAssertEqual(Spending.resultCost(stream), 2.03)
        XCTAssertNil(Spending.resultCost("claude: command not found"))
        XCTAssertEqual(Spending.dollars(4.2), "$4.20")
        XCTAssertEqual(Spending.dollars(0.004), "$0.004")
        XCTAssertEqual(Spending.dollars(0), "$0.00")
    }

    // MARK: Worktrees

    /// The temporary folder as git reports paths in it: /private/var/…, not /var/… (Foundation's symlink
    /// resolving drops /private, so this asks the system).
    private func realTemporaryDirectory() -> String {
        guard let resolved = realpath(NSTemporaryDirectory(), nil) else { return NSTemporaryDirectory() }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func setUpGit() {
        setenv("GIT_AUTHOR_NAME", "Test", 1); setenv("GIT_AUTHOR_EMAIL", "test@example.com", 1)
        setenv("GIT_COMMITTER_NAME", "Test", 1); setenv("GIT_COMMITTER_EMAIL", "test@example.com", 1)
    }

    /// A project repository with `.agentboard/runs`, and a worktrees folder like ~/.agentboard/worktrees.
    private func makeProject() throws -> (base: String, repo: String, root: String) {
        setUpGit()
        let base = realTemporaryDirectory() + "/ab-sweep-\(UUID().uuidString)"
        let repo = base + "/Game"
        try RunGit.initialize(repo, main: "main")
        try FileManager.default.createDirectory(atPath: repo + "/.agentboard/runs", withIntermediateDirectories: true)
        return (base, repo, base + "/worktrees")
    }

    private func addRun(_ id: String, status: String?, in project: (base: String, repo: String, root: String)) throws -> String {
        let path = "\(project.root)/Game/\(id)"
        _ = try RunGit.worktree(repo: project.repo, branch: "ab/feature/\(id.suffix(6))", base: "main", at: path)
        if let status {
            let folder = "\(project.repo)/.agentboard/runs/\(id)"
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try #"{"status":"\#(status)"}"#.write(toFile: folder + "/state.json", atomically: true, encoding: .utf8)
        }
        return path
    }

    func testOrphanedWorktreesAreFound() throws {
        let project = try makeProject()
        defer { try? FileManager.default.removeItem(atPath: project.base) }
        let worktree = try addRun("20261028-153706-restart-button", status: "running", in: project)
        try FileManager.default.createDirectory(atPath: worktree + "/ios/App", withIntermediateDirectories: true)

        XCTAssertEqual(WorktreeSweep.enclosingWorktree(of: worktree + "/ios/App"), worktree)
        XCTAssertNil(WorktreeSweep.enclosingWorktree(of: project.repo), "the main checkout isn't a linked worktree")
        XCTAssertEqual(WorktreeSweep.repository(fromGitDirectory: WorktreeSweep.gitDirectory(ofWorktree: worktree) ?? ""), project.repo)
        XCTAssertFalse(WorktreeSweep.isOrphaned(worktree + "/ios/App"))
        XCTAssertFalse(WorktreeSweep.isOrphaned(project.repo))
        XCTAssertFalse(WorktreeSweep.isOrphaned(project.base), "a folder outside git")

        // The project is deleted: its worktrees point nowhere.
        try FileManager.default.removeItem(atPath: project.repo)
        XCTAssertTrue(WorktreeSweep.isOrphaned(worktree + "/ios/App"))
        let plan = WorktreeSweep.plan(root: project.root, inUse: [])
        XCTAssertEqual(plan.map(\.action), [.trash])

        // An open console in it keeps it.
        XCTAssertTrue(WorktreeSweep.plan(root: project.root, inUse: [worktree + "/ios/App"]).isEmpty)

        var trashed: [String] = []
        let report = WorktreeSweep.perform(plan) { path in
            trashed.append(path)
            try FileManager.default.removeItem(atPath: path)
        }
        XCTAssertEqual(report.trashed, [worktree])
        XCTAssertEqual(trashed, [worktree])
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.root + "/Game"), "the emptied repository folder goes too")
    }

    func testFinishedAndDeletedRunsLoseTheirWorktrees() throws {
        let project = try makeProject()
        defer { try? FileManager.default.removeItem(atPath: project.base) }
        let done = try addRun("20261031-100000-done", status: "done", in: project)
        let running = try addRun("20261031-110000-running", status: "running", in: project)
        let failed = try addRun("20261031-120000-failed", status: "failed", in: project)
        let deleted = try addRun("20261031-130000-deleted", status: nil, in: project)
        let dirty = try addRun("20261031-140000-dirty", status: nil, in: project)
        try "work in progress".write(toFile: dirty + "/notes.txt", atomically: true, encoding: .utf8)
        // A console's worktree (not a run's) and an empty leftover folder.
        let console = project.root + "/Game/ada-1a2b3c"
        _ = RunGit.git(["worktree", "add", "-b", "agentboard/ada-1a2b3c", console], in: project.repo)
        try FileManager.default.createDirectory(atPath: project.root + "/Game/empty", withIntermediateDirectories: true)

        let plan = WorktreeSweep.plan(root: project.root, inUse: [], home: project.base)
        let planned = Dictionary(uniqueKeysWithValues: plan.map { ($0.path, $0.action) })
        XCTAssertEqual(planned[done], .remove(repository: project.repo))
        XCTAssertEqual(planned[deleted], .remove(repository: project.repo))
        XCTAssertEqual(planned[dirty], .remove(repository: project.repo))
        XCTAssertEqual(planned[project.root + "/Game/empty"], .deleteEmpty)
        XCTAssertNil(planned[running], "a run in progress keeps its worktree")
        XCTAssertNil(planned[failed], "a failed run can be retried")
        XCTAssertNil(planned[console], "a console's own worktree stays")

        let report = WorktreeSweep.perform(plan) { _ in XCTFail("nothing here is orphaned") }
        XCTAssertEqual(Set(report.removed), [done, deleted, project.root + "/Game/empty"])
        XCTAssertEqual(report.kept.count, 1)
        XCTAssertTrue(report.kept[0].hasPrefix(dirty), "git keeps a worktree with uncommitted changes")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dirty + "/notes.txt"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: done))
        XCTAssertTrue(RunGit.branchExists("ab/feature/0-done", in: project.repo), "the branch stays")
    }

    func testRunRecordLooksUpThroughComponentRepositories() throws {
        let base = realTemporaryDirectory() + "/ab-record-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: base) }
        // The project folder holds the runs; the component is a repository of its own inside it.
        try FileManager.default.createDirectory(atPath: base + "/Shop/.agentboard/runs/r1", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: base + "/Shop/api", withIntermediateDirectories: true)
        try #"{"status":"done"}"#.write(toFile: base + "/Shop/.agentboard/runs/r1/state.json", atomically: true, encoding: .utf8)
        XCTAssertEqual(WorktreeSweep.runRecord("r1", repository: base + "/Shop/api", home: base), .status("done"))
        XCTAssertEqual(WorktreeSweep.runRecord("r2", repository: base + "/Shop/api", home: base), .missing)
        XCTAssertNil(WorktreeSweep.runRecord("r1", repository: base + "/Elsewhere", home: base), "no project, no verdict")
        XCTAssertTrue(WorktreeSweep.looksLikeRunID("20261028-153706-restart-button"))
        XCTAssertFalse(WorktreeSweep.looksLikeRunID("ada-1a2b3c"))
    }

    // MARK: Claude accounts

    func testAccountAliasesAreRead() {
        let home = "/Users/me"
        let text = """
        export PATH=$HOME/bin:$PATH
        alias claude1="CLAUDE_CONFIG_DIR=~/.claude-account1 claude"
        alias claudeP='CLAUDE_CONFIG_DIR=$HOME/.claude-accountP claude --model opus'
          alias work="env CLAUDE_CONFIG_DIR=/Volumes/Work/claude/ claude"
        alias ll="ls -la"
        # alias old="CLAUDE_CONFIG_DIR=~/.claude-old claude"
        """
        XCTAssertEqual(ClaudeAccounts.aliases(in: text, home: home), [
            "/Users/me/.claude-account1": "claude1", "/Users/me/.claude-accountP": "claudeP", "/Volumes/Work/claude": "work",
        ])
        XCTAssertEqual(ClaudeAccounts.expand("${HOME}/.claude-x/", home: home), "/Users/me/.claude-x")
    }

    func testAccountsAreFound() throws {
        let home = realTemporaryDirectory() + "/ab-home-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: home) }
        let files = FileManager.default
        for folder in [".claude/projects", ".claude-account1", ".claude-accountP", ".claude-config-backup-1", ".claude-work"] {
            try files.createDirectory(atPath: "\(home)/\(folder)", withIntermediateDirectories: true)
        }
        // Accounts used through CLAUDE_CONFIG_DIR keep their own .claude.json; a backup doesn't.
        for folder in [".claude-account1", ".claude-accountP"] { files.createFile(atPath: "\(home)/\(folder)/.claude.json", contents: Data("{}".utf8)) }
        try "alias claudeP=\"CLAUDE_CONFIG_DIR=~/.claude-accountP claude\"\nalias w=\"CLAUDE_CONFIG_DIR=~/.claude-work claude\"\n"
            .write(toFile: home + "/.zshrc", atomically: true, encoding: .utf8)

        let accounts = ClaudeAccounts.detect(home: home, inherited: [:])
        XCTAssertEqual(accounts.map(\.name), ["claude", "claude-account1", "claudeP", "w"])
        XCTAssertEqual(accounts[0].folder, "", "the default account sets no CLAUDE_CONFIG_DIR")
        XCTAssertEqual(accounts[0].path, home + "/.claude")
        XCTAssertEqual(accounts[2].folder, home + "/.claude-accountP")

        // Started from somewhere that set CLAUDE_CONFIG_DIR, the default account is still ~/.claude, and the
        // inherited folder is listed as an account of its own.
        let other = home + "/elsewhere"
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        let started = ClaudeAccounts.detect(home: home, inherited: ["CLAUDE_CONFIG_DIR": other])
        XCTAssertEqual(started.first?.path, home + "/.claude")
        XCTAssertTrue(started.contains { $0.folder == other })

        // "" is the default account, a folder is that account, and nil (consoles saved before accounts could be
        // chosen) is whatever AgentBoard was started with.
        XCTAssertNil(ClaudeAccounts.environmentValue(for: "", inherited: ["CLAUDE_CONFIG_DIR": "/x"]))
        XCTAssertEqual(ClaudeAccounts.environmentValue(for: "/y", inherited: ["CLAUDE_CONFIG_DIR": "/x"]), "/y")
        XCTAssertEqual(ClaudeAccounts.environmentValue(for: nil, inherited: ["CLAUDE_CONFIG_DIR": "/x"]), "/x")
        XCTAssertNil(ClaudeAccounts.environmentValue(for: nil, inherited: [:]))
        XCTAssertEqual(ClaudeAccounts.configFolder(for: "", home: home, inherited: ["CLAUDE_CONFIG_DIR": "/x"]), home + "/.claude")
    }

    // MARK: Checks for Xcode apps

    func testXcodeAppsGetChecks() throws {
        let root = realTemporaryDirectory() + "/ab-xcode-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: root) }
        for folder in ["TicTacToe/TicTacToe.xcodeproj", "TicTacToe/TicTacToe", "TicTacToe/TicTacToeTests", "Bare/Bare.xcodeproj",
                       "Pods/App.xcodeproj", "Pods/App.xcworkspace"] {
            try FileManager.default.createDirectory(atPath: "\(root)/\(folder)", withIntermediateDirectories: true)
        }
        let tested = try XCTUnwrap(ComponentDetector.component(at: URL(fileURLWithPath: root + "/TicTacToe"), id: "app", path: "."))
        XCTAssertEqual(tested.kind, "mobile-ios")
        XCTAssertEqual(tested.checks.map(\.name), ["test"])
        XCTAssertEqual(tested.checks[0].value, #"xcodebuild -project 'TicTacToe.xcodeproj' -scheme 'TicTacToe' -quiet -destination "platform=iOS Simulator,id=$(xcrun simctl list devices available | awk '/^-- iOS /{ios=1; next} /^-- /{ios=0} ios && /iPhone/ && match($0, /\([0-9A-F-]{36}\)/) {id=substr($0, RSTART+1, 36)} END{print id}')" test"#,
                       "the command that ran a real project's tests on the simulator")
        XCTAssertTrue(tested.checks[0].value.hasSuffix(" test"))

        let bare = try XCTUnwrap(ComponentDetector.component(at: URL(fileURLWithPath: root + "/Bare"), id: "app", path: "."))
        XCTAssertEqual(bare.checks, [NamedValue(name: "build", value: "xcodebuild -project 'Bare.xcodeproj' -scheme 'Bare' -quiet -destination 'generic/platform=iOS Simulator' build")])
        let pods = try XCTUnwrap(ComponentDetector.component(at: URL(fileURLWithPath: root + "/Pods"), id: "app", path: "."))
        XCTAssertTrue(pods.checks[0].value.hasPrefix("xcodebuild -workspace 'App.xcworkspace' -scheme 'App'"), "a workspace wins over its project")
    }

    // MARK: Log

    func testLogWritesAndRotates() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ab-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = (Log.fileURL, Log.maxBytes)
        defer { (Log.fileURL, Log.maxBytes) = saved }
        Log.fileURL = folder.appendingPathComponent("agentboard.log")
        Log.maxBytes = 400

        struct Broken: LocalizedError { var errorDescription: String? { "disk on fire" } }
        Log.info("Opened a project")
        XCTAssertNil(Log.attempt("Couldn't save the board") { () throws -> Int in throw Broken() })
        XCTAssertEqual(Log.attempt("Never fails") { 7 }, 7)
        Log.flush()
        let text = try String(contentsOf: Log.fileURL!, encoding: .utf8)
        XCTAssertTrue(text.contains("INFO [UpkeepTests.swift:"), text)
        XCTAssertTrue(text.contains("ERROR [UpkeepTests.swift:"), text)
        XCTAssertTrue(text.contains("Couldn't save the board: disk on fire"), text)
        XCTAssertFalse(text.contains("Never fails"))

        for index in 0..<20 { Log.warning("Line \(index) with enough words to fill the small log quickly") }
        Log.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("agentboard.1.log").path), "the old log is kept beside it")
        let size = try FileManager.default.attributesOfItem(atPath: Log.fileURL!.path)[.size] as? Int ?? 0
        XCTAssertLessThan(size, 400 + 200)
    }
}
