import Foundation

struct CommandOutput {
    var status: Int32
    var output: String
    var error: String

    var succeeded: Bool { status == 0 }
    var combined: String { [output, error].filter { !$0.isEmpty }.joined(separator: "\n") }
}

/// Runs a process with a timeout, reading stdout and stderr together so neither pipe can fill up.
enum ProcessRunner {
    static func run(_ executable: String, _ arguments: [String], in directory: String? = nil,
                    environment: [String: String]? = nil, timeout: TimeInterval = 120) -> CommandOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
        if let environment { process.environment = environment }
        return run(process, timeout: timeout)
    }

    /// Runs a process the caller set up (and may `terminate()` from elsewhere to cancel).
    static func run(_ process: Process, timeout: TimeInterval) -> CommandOutput {
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return CommandOutput(status: -1, output: "", error: error.localizedDescription) }

        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { outData = output.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter()
        DispatchQueue.global().async { errData = errors.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        if group.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = group.wait(timeout: .now() + 5)
            return CommandOutput(status: -2, output: String(decoding: outData, as: UTF8.self),
                                 error: "Timed out after \(Int(timeout)) seconds")
        }
        process.waitUntilExit()
        return CommandOutput(status: process.terminationStatus,
                             output: String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                             error: String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

struct GitFailure: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

/// A pull request's state, as `gh pr view --json state --jq .state` prints it.
enum PullRequestState: String {
    case open = "OPEN", merged = "MERGED", closed = "CLOSED"

    /// The state alone, in any case, with space around it. Nil for anything else.
    init?(ghOutput: String) {
        self.init(rawValue: ghOutput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
    }
}

/// Git for runs: a branch and worktree per repository, commits, merges, pull requests and tags.
enum RunGit {
    static func git(_ arguments: [String], in directory: String, environment: [String: String]? = nil,
                    timeout: TimeInterval = 120) -> CommandOutput {
        ProcessRunner.run("/usr/bin/git", arguments, in: directory, environment: environment, timeout: timeout)
    }

    /// The repository that holds `path`, looking from its nearest existing folder when it isn't there yet.
    static func repositoryRoot(of path: String) -> String? {
        var folder = path
        while !FileManager.default.fileExists(atPath: folder), folder != "/" {
            folder = (folder as NSString).deletingLastPathComponent
        }
        let result = git(["rev-parse", "--show-toplevel"], in: folder)
        return result.succeeded && !result.output.isEmpty ? result.output : nil
    }

    /// False for a repository that was `git init`ed but never committed to, which has nothing to branch from.
    static func hasCommits(_ repo: String) -> Bool {
        git(["rev-parse", "--verify", "--quiet", "HEAD"], in: repo).succeeded
    }

    static func currentBranch(_ repo: String) -> String? {
        let result = git(["symbolic-ref", "--quiet", "--short", "HEAD"], in: repo)
        return result.succeeded ? result.output : nil
    }

    static func branchExists(_ branch: String, in repo: String) -> Bool {
        git(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], in: repo).succeeded
    }

    /// `git init` (unless `path` is already in a repository) with a first commit, so runs have a main branch
    /// to start from. Staging a big folder takes a while, so call it off the main thread.
    static func initialize(_ path: String, main: String) throws {
        if let reason = tooBroadForRepository(path) { throw GitFailure(reason) }
        let isRepository = repositoryRoot(of: path) != nil
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let steps = (isRepository ? [] : [["init", "-b", main]]) + [["add", "-A"], ["commit", "--allow-empty", "-m", "Initial commit"]]
        for arguments in steps {
            let result = git(arguments, in: path, timeout: 600)
            guard result.succeeded else { throw GitFailure("git \(arguments.first!) failed in \(path): \(result.combined)") }
        }
    }

    /// Folders in your home that hold unrelated things, never a project of their own.
    private static let personalFolders: Set<String> = ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music",
                                                       "Pictures", "Public", "Applications"]

    /// Why committing everything in `path` as one project would be a mistake: it's the disk, your home folder or a
    /// folder like Desktop, or it holds other repositories. Nil when it looks like a project.
    static func tooBroadForRepository(_ path: String, home: String = NSHomeDirectory()) -> String? {
        if let reason = tooBroadForProject(path, home: home) { return reason }
        let folder = URL(fileURLWithPath: path).standardizedFileURL.path
        if let nested = repositories(under: folder).first {
            return "\(folder) holds other git repositories (\(nested)), so it looks like a folder of projects rather than one project."
        }
        return nil
    }

    /// Why `path` can't be one project at all: it's the disk, your home folder (or holds it), or a personal folder
    /// like Desktop. Nil otherwise.
    static func tooBroadForProject(_ path: String, home: String = NSHomeDirectory()) -> String? {
        let folder = URL(fileURLWithPath: path).standardizedFileURL.path
        let name = (folder as NSString).lastPathComponent
        if folder == "/" || folder == home || home.hasPrefix(folder + "/") {
            return "\(folder) holds your home folder, so it can't be a project's repository."
        }
        if (folder as NSString).deletingLastPathComponent == home, personalFolders.contains(name) {
            return "\(name) is one of your personal folders, with files from many projects, so it can't be one project's repository."
        }
        return nil
    }

    /// Repositories one or two levels below `folder`, by their folder name relative to it.
    static func repositories(under folder: String) -> [String] {
        let files = FileManager.default
        func folders(in path: String) -> [String] {
            ((try? files.contentsOfDirectory(atPath: path)) ?? []).filter { name in
                var isFolder: ObjCBool = false
                return !name.hasPrefix(".") && files.fileExists(atPath: path + "/" + name, isDirectory: &isFolder) && isFolder.boolValue
            }.sorted()
        }
        var found: [String] = []
        for child in folders(in: folder) {
            if files.fileExists(atPath: "\(folder)/\(child)/.git") {
                found.append(child)
                continue
            }
            found += folders(in: "\(folder)/\(child)").filter { files.fileExists(atPath: "\(folder)/\(child)/\($0)/.git") }.map { "\(child)/\($0)" }
        }
        return found
    }

    /// The run's worktree in `repo`: created on `branch` from `base`, or reused when it's already there.
    static func worktree(repo: String, branch: String, base: String, at path: String) throws -> String {
        if FileManager.default.fileExists(atPath: path), repositoryRoot(of: path) != nil { return path }
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let arguments = branchExists(branch, in: repo)
            ? ["worktree", "add", path, branch]
            : ["worktree", "add", "-b", branch, path, branchExists(base, in: repo) ? base : "HEAD"]
        let result = git(arguments, in: repo)
        guard result.succeeded else { throw GitFailure("Couldn't create the run's worktree: \(result.combined)") }
        return path
    }

    /// Commits everything in `directory`. Returns false when there was nothing to commit.
    @discardableResult
    static func commitAll(in directory: String, message: String) throws -> Bool {
        _ = git(["add", "-A"], in: directory)
        guard !git(["diff", "--cached", "--quiet"], in: directory).succeeded else { return false }
        let result = git(["commit", "-m", message], in: directory)
        guard result.succeeded else { throw GitFailure("git commit failed: \(result.combined)") }
        return true
    }

    static func changedFiles(repo: String, base: String, branch: String) -> [String] {
        git(["diff", "--name-only", "\(base)...\(branch)"], in: repo).output
            .split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    static func hasGitHubRemote(_ repo: String) -> Bool {
        git(["remote", "-v"], in: repo).output.contains("github.com")
    }

    /// Merges `branch` into `main` with a merge commit, without putting your work at risk. The merge is made in a
    /// temporary worktree, so a conflict never touches your checkout, and then `main` moves to it. Where `main` is
    /// checked out (usually your checkout) it moves as a fast-forward, which keeps uncommitted changes, AgentBoard's
    /// own included. Git refuses only when they're in files this merge changes, and then nothing changes.
    static func merge(branch: String, into main: String, repo: String, message: String) throws {
        guard let base = revision(main, in: repo) else { throw GitFailure("\(repo) has no \(main) branch to merge into") }
        let path = NSTemporaryDirectory() + "agentboard-merge-\(UUID().uuidString.prefix(8))"
        let added = git(["worktree", "add", "--detach", path, base], in: repo)
        guard added.succeeded else { throw GitFailure("Couldn't check out \(main) to merge: \(added.combined)") }
        defer { _ = git(["worktree", "remove", "--force", path], in: repo) }
        let merged = git(["merge", "--no-ff", "--no-edit", "-m", message, branch], in: path)
        guard merged.succeeded, let commit = head(path) else {
            _ = git(["merge", "--abort"], in: path)
            throw GitFailure("Merging \(branch) into \(main) hit conflicts: \(merged.combined)")
        }
        if let checkout = worktree(checkingOut: main, in: repo) {
            let moved = git(["merge", "--ff-only", commit], in: checkout)
            guard moved.succeeded else {
                let files = filesInTheWay(moved.combined)
                guard files.isEmpty else {
                    throw GitFailure("Uncommitted work in \(checkout) is in files this merge changes (\(files.joined(separator: ", "))); commit or stash it, then approve again")
                }
                throw GitFailure("Couldn't move \(main) in \(checkout) to the merge: \(moved.combined)")
            }
        } else {
            let moved = git(["update-ref", "refs/heads/\(main)", commit, base], in: repo)
            guard moved.succeeded else { throw GitFailure("\(main) moved while merging; approve again: \(moved.combined)") }
        }
    }

    /// The commit a branch or other name points to.
    static func revision(_ name: String, in repo: String) -> String? {
        let result = git(["rev-parse", "--verify", "--quiet", name + "^{commit}"], in: repo)
        return result.succeeded && !result.output.isEmpty ? result.output : nil
    }

    /// The worktree that has `branch` checked out, your checkout or a linked one; nil when none has.
    static func worktree(checkingOut branch: String, in repo: String) -> String? {
        var path: String?
        for line in git(["worktree", "list", "--porcelain"], in: repo).output.split(separator: "\n") {
            if line.hasPrefix("worktree ") {
                path = String(line.dropFirst("worktree ".count))
            } else if line == "branch refs/heads/\(branch)" {
                return path
            }
        }
        return nil
    }

    /// The files git lists when a merge would overwrite uncommitted changes or untracked files.
    static func filesInTheWay(_ output: String) -> [String] {
        var files: [String] = []
        var listing = false
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.contains("would be overwritten by") {
                listing = true
            } else if listing, line.first == "\t" || line.first == " " {
                let file = line.trimmingCharacters(in: .whitespaces)
                if !file.isEmpty { files.append(file) }
            } else {
                listing = false
            }
        }
        return files
    }

    /// Pushes the branch and opens a pull request with `gh`. Returns its URL.
    static func openPullRequest(branch: String, base: String, title: String, body: String, worktree: String,
                                environment: [String: String]) throws -> String {
        let pushed = git(["push", "-u", "origin", branch], in: worktree, environment: environment)
        guard pushed.succeeded else { throw GitFailure("git push failed: \(pushed.combined)") }
        let created = ProcessRunner.run("/usr/bin/env", ["gh", "pr", "create", "--base", base, "--head", branch, "--title", title, "--body", body],
                                        in: worktree, environment: environment)
        guard created.succeeded else { throw GitFailure("gh pr create failed: \(created.combined)") }
        return created.output.split(separator: "\n").last.map(String.init) ?? created.output
    }

    /// What gh says about a pull request. Nil when gh can't say (offline, signed out, not installed).
    static func pullRequestState(_ url: String, worktree: String, environment: [String: String]) -> PullRequestState? {
        let result = ProcessRunner.run("/usr/bin/env", ["gh", "pr", "view", url, "--json", "state", "--jq", ".state"],
                                       in: worktree, environment: environment)
        return result.succeeded ? PullRequestState(ghOutput: result.output) : nil
    }

    /// Brings the local `main` up to what origin has, after a pull request merged there, as a fast-forward only.
    /// Where `main` is checked out it moves like `merge` moves it, keeping uncommitted changes; elsewhere the branch
    /// moves on its own. Commits that only the local `main` has stop it, and nothing changes.
    static func syncMain(_ main: String, repo: String, environment: [String: String]? = nil) throws {
        let failure = { (detail: String) in GitFailure("Couldn't update \(main) from origin: \(detail)") }
        let fetched = git(["fetch", "origin", main], in: repo, environment: environment)
        guard fetched.succeeded else { throw failure(fetched.combined) }
        let remote = "origin/\(main)"
        guard let target = revision(remote, in: repo) else { throw failure("origin has no \(main)") }
        if let checkout = worktree(checkingOut: main, in: repo) {
            let moved = git(["merge", "--ff-only", target], in: checkout)
            guard moved.succeeded else { throw failure(moved.combined) }
            return
        }
        guard let current = revision(main, in: repo) else { throw failure("there's no local \(main)") }
        guard git(["merge-base", "--is-ancestor", current, target], in: repo).succeeded else {
            throw failure("\(main) has commits that origin doesn't")
        }
        let moved = git(["update-ref", "refs/heads/\(main)", target, current], in: repo)
        guard moved.succeeded else { throw failure(moved.combined) }
    }

    /// Where to open a file a run's step wrote (`file` relative to the repository, or absolute): in the run's
    /// worktree while it's there; once it's gone, a copy of what the run's branch holds, put in `copies`; with the
    /// branch gone too, the repository's own checkout. Nil when it's in none of them.
    static func artifactPath(_ file: String, worktree: String, repository: String, branch: String, copies: URL) -> String? {
        let files = FileManager.default
        if file.hasPrefix("/") { return files.fileExists(atPath: file) ? file : nil }
        if files.fileExists(atPath: worktree + "/" + file) { return worktree + "/" + file }
        if git(["cat-file", "-e", "\(branch):\(file)"], in: repository).succeeded {
            let copy = copies.appendingPathComponent(file)
            if copyBlob("\(branch):\(file)", repository: repository, to: copy) { return copy.path }
            Log.warning("Couldn't copy \(file) from \(branch)")
        }
        return files.fileExists(atPath: repository + "/" + file) ? repository + "/" + file : nil
    }

    /// Writes a blob's exact bytes (text or not) to `destination`.
    private static func copyBlob(_ object: String, repository: String, to destination: URL) -> Bool {
        let files = FileManager.default
        guard (try? files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)) != nil,
              files.createFile(atPath: destination.path, contents: nil),
              let output = try? FileHandle(forWritingTo: destination) else { return false }
        defer { try? output.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["cat-file", "blob", object]
        process.currentDirectoryURL = URL(fileURLWithPath: repository)
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    static func tag(_ name: String, at ref: String, repo: String, message: String) throws {
        let result = git(["tag", "-a", name, ref, "-m", message], in: repo)
        guard result.succeeded else { throw GitFailure("git tag failed: \(result.combined)") }
    }

    // MARK: Bringing main in

    enum UpdateResult: Equatable {
        /// The branch already has everything in the base.
        case upToDate
        /// The base had new commits, now merged into the branch.
        case merged
        /// The merge stopped on conflicts in these files. It stays in progress in the worktree, for an agent or a
        /// person to resolve and commit.
        case conflicts([String])
    }

    /// Brings `base` (main, or origin/main) into the run's branch in its worktree, so what gets checked and merged
    /// is what main will look like. Commits what's in the worktree first. A merge left from an earlier conflict is
    /// finished first if its conflicts were resolved, and reported again if they weren't.
    static func update(worktree: String, base: String, message: String) throws -> UpdateResult {
        if mergeInProgress(worktree) {
            let unmerged = unmergedFiles(worktree)
            guard unmerged.isEmpty else { return .conflicts(unmerged) }
            let marked = conflictMarkers(in: worktree, files: changedFiles(in: worktree, since: "HEAD"))
            guard marked.isEmpty else { return .conflicts(marked) }
            _ = git(["add", "-A"], in: worktree)
            let concluded = git(["commit", "--no-edit"], in: worktree)
            guard concluded.succeeded else { throw GitFailure("Couldn't finish the merge with \(base): \(concluded.combined)") }
        }
        try commitAll(in: worktree, message: message)
        if git(["merge-base", "--is-ancestor", base, "HEAD"], in: worktree).succeeded { return .upToDate }
        let merged = git(["merge", "--no-edit", "-m", "Merge \(base) into this branch", base], in: worktree)
        if merged.succeeded { return .merged }
        let unmerged = unmergedFiles(worktree)
        if !unmerged.isEmpty { return .conflicts(unmerged) }
        _ = git(["merge", "--abort"], in: worktree)
        throw GitFailure("Merging \(base) into the run's branch failed: \(merged.combined)")
    }

    static func mergeInProgress(_ worktree: String) -> Bool {
        git(["rev-parse", "-q", "--verify", "MERGE_HEAD"], in: worktree).succeeded
    }

    /// Files git still marks as conflicted.
    static func unmergedFiles(_ worktree: String) -> [String] {
        git(["diff", "--name-only", "--diff-filter=U"], in: worktree).output
            .split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// Files changed since `ref` (committed or not).
    static func changedFiles(in worktree: String, since ref: String) -> [String] {
        let tracked = git(["diff", "--name-only", ref], in: worktree).output
        let untracked = git(["ls-files", "--others", "--exclude-standard"], in: worktree).output
        return Set((tracked + "\n" + untracked).split(separator: "\n").map(String.init).filter { !$0.isEmpty }).sorted()
    }

    /// Of `files`, those that still hold a conflict marker (`<<<<<<< ` or `>>>>>>> ` at a line's start), as when
    /// someone marked a conflict resolved without resolving it.
    static func conflictMarkers(in worktree: String, files: [String]) -> [String] {
        files.filter { file in
            guard let text = try? String(contentsOfFile: worktree + "/" + file, encoding: .utf8) else { return false }
            return text.split(separator: "\n", omittingEmptySubsequences: false)
                .contains { $0.hasPrefix("<<<<<<< ") || $0.hasPrefix(">>>>>>> ") }
        }
    }

    static func head(_ directory: String) -> String? {
        let result = git(["rev-parse", "HEAD"], in: directory)
        return result.succeeded ? result.output : nil
    }

    /// The base a run's branch is brought up to date with: origin's main when the run opens pull requests (fetched
    /// first), else the local main that runs merge into.
    static func updateBase(main: String, repo: String, pullRequest: Bool, environment: [String: String]? = nil) -> String {
        guard pullRequest, git(["fetch", "origin", main], in: repo, environment: environment).succeeded else { return main }
        return "origin/\(main)"
    }

    static func removeWorktree(_ path: String, repo: String) {
        _ = git(["worktree", "remove", path], in: repo)
    }
}

/// Runs a check step's commands in order, stopping at the first failure.
enum CheckRunner {
    struct Result {
        var passed: Bool
        var output: String
        /// How many commands, from the first, passed.
        var completed = 0
    }

    static func run(_ commands: [(directory: String, command: String)], shell: String, environment: [String: String],
                    timeout: TimeInterval = 1_200) -> Result {
        guard !commands.isEmpty else { return Result(passed: true, output: "No checks are configured for this project.") }
        var log: [String] = []
        for (index, (directory, command)) in commands.enumerated() {
            let result = ProcessRunner.run(shell, ["-c", command], in: directory, environment: environment, timeout: timeout)
            let output = String(result.combined.suffix(3_000))
            log.append("$ \(command)  (in \(directory))\n\(output)")
            if !result.succeeded {
                log.append("Exit status \(result.status)")
                return Result(passed: false, output: log.joined(separator: "\n\n"), completed: index)
            }
        }
        return Result(passed: true, output: log.joined(separator: "\n\n"), completed: commands.count)
    }
}

/// `**/payments/**`-style patterns for human-review-paths.
enum Glob {
    static func matches(_ path: String, _ pattern: String) -> Bool {
        var regex = "^"
        var index = pattern.startIndex
        while index < pattern.endIndex {
            let character = pattern[index]
            let next = pattern.index(after: index)
            if character == "*", next < pattern.endIndex, pattern[next] == "*" {
                let afterStars = pattern.index(after: next)
                if afterStars < pattern.endIndex, pattern[afterStars] == "/" {
                    regex += "(?:.*/)?"
                    index = pattern.index(after: afterStars)
                } else {
                    regex += ".*"
                    index = afterStars
                }
                continue
            }
            switch character {
            case "*": regex += "[^/]*"
            case "?": regex += "[^/]"
            default: regex += NSRegularExpression.escapedPattern(for: String(character))
            }
            index = next
        }
        regex += "$"
        return path.range(of: regex, options: .regularExpression) != nil
    }
}
