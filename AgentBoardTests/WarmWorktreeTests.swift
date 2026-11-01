import XCTest

/// Worktrees that start with your dependencies, and installs that don't run twice for nothing.
final class WarmWorktreeTests: XCTestCase {
    private func realTemporaryDirectory() -> String {
        guard let resolved = realpath(NSTemporaryDirectory(), nil) else { return NSTemporaryDirectory() }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func make(_ path: String, _ text: String = "x") throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    func testWorktreesArePrimedFromTheCheckout() throws {
        let base = realTemporaryDirectory() + "/ab-warm-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: base) }
        let source = base + "/checkout", worktree = base + "/worktree"
        try make(source + "/node_modules/react/index.js", "react")
        try make(source + "/web/node_modules/vite/index.js")
        try make(source + "/packages/ui/node_modules/lit/index.js")
        try make(source + "/ios/Pods/Alamofire/Source.swift")
        try make(source + "/node_modules/.bin/vite")
        try make(worktree + "/README.md")
        try make(worktree + "/ios/Pods/Manifest.lock", "the worktree's own")

        let primed = WarmWorktree.prime(worktree, from: source, componentPaths: [".", "web", "./ios"])
        XCTAssertEqual(Set(primed), ["node_modules", "web/node_modules", "packages/ui/node_modules"],
                       "the root's, a component's and a workspace package's; the worktree's own Pods are left alone")
        XCTAssertEqual(try String(contentsOfFile: worktree + "/node_modules/react/index.js", encoding: .utf8), "react")
        XCTAssertTrue(FileManager.default.fileExists(atPath: worktree + "/packages/ui/node_modules/lit/index.js"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: worktree + "/ios/Pods/Alamofire"), "an existing folder isn't touched")

        // A clone is its own copy: changing it leaves your checkout alone.
        try "changed".write(toFile: worktree + "/node_modules/react/index.js", atomically: true, encoding: .utf8)
        XCTAssertEqual(try String(contentsOfFile: source + "/node_modules/react/index.js", encoding: .utf8), "react")
        XCTAssertTrue(WarmWorktree.prime(worktree, from: source, componentPaths: ["."]).isEmpty, "priming again does nothing")
    }

    func testInstallsAreRecognized() {
        for (name, command) in [("install", "make deps"), ("test", "npm ci"), ("deps", "./scripts/x"), ("x", "pnpm install --frozen-lockfile"),
                                ("x", "cd ios && pod install"), ("x", "flutter pub get"), ("x", "bundle install"), ("x", "uv sync"), ("x", "yarn")] {
            XCTAssertTrue(WarmWorktree.isInstall(name: name, command: command), "\(name): \(command)")
        }
        for command in ["npm test", "npm run build", "yarn test", "pytest", "flutter test", "xcodebuild test", "npm run lint"] {
            XCTAssertFalse(WarmWorktree.isInstall(name: "test", command: command), command)
        }
    }

    func testInstallsRunAgainOnlyWhenTheirLockfilesChange() throws {
        let folder = realTemporaryDirectory() + "/ab-lock-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try make(folder + "/package.json", #"{"name": "shop"}"#)
        try make(folder + "/package-lock.json", "v1")
        let checks = [(directory: folder, name: "install", command: "npm ci"), (directory: folder, name: "test", command: "npm test")]

        var plan = WarmWorktree.plan(checks, installed: [:])
        XCTAssertEqual(plan.commands.map(\.command), ["npm ci", "npm test"], "the first time, the install runs")
        XCTAssertEqual(WarmWorktree.passedInstalls(plan, completed: 0), [:], "an install that failed isn't remembered")
        let installed = WarmWorktree.passedInstalls(plan, completed: 1)
        XCTAssertEqual(installed.count, 1, "it passed even though the tests after it failed")

        plan = WarmWorktree.plan(checks, installed: installed)
        XCTAssertEqual(plan.commands.map(\.command), ["npm test"], "nothing changed: no install")
        XCTAssertEqual(plan.skipped.count, 1)

        try "v2".write(toFile: folder + "/package-lock.json", atomically: true, encoding: .utf8)
        plan = WarmWorktree.plan(checks, installed: installed)
        XCTAssertEqual(plan.commands.map(\.command), ["npm ci", "npm test"], "a lockfile changed: install again")
    }

    func testCheckRunnerCountsWhatPassed() {
        let directory = NSTemporaryDirectory()
        let env = ProcessInfo.processInfo.environment
        XCTAssertEqual(CheckRunner.run([(directory, "true"), (directory, "false"), (directory, "true")], shell: "/bin/zsh", environment: env).completed, 1)
        XCTAssertEqual(CheckRunner.run([(directory, "true"), (directory, "true")], shell: "/bin/zsh", environment: env).completed, 2)
    }
}
