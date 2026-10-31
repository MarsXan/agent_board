import Foundation

/// Git worktrees under ~/.agentboard/worktrees that nothing needs any more: ones whose repository is gone, and
/// ones of runs that finished or were deleted. Worktrees an open console works in are always left alone.
enum WorktreeSweep {
    /// Where AgentBoard makes worktrees: ~/.agentboard/worktrees, or `AGENTBOARD_WORKTREES` (test instances, so
    /// their cleanup can't touch the worktrees of the AgentBoard you're using).
    static var defaultRoot: String {
        let override = ProcessInfo.processInfo.environment["AGENTBOARD_WORKTREES"] ?? ""
        return override.isEmpty ? NSHomeDirectory() + "/.agentboard/worktrees" : override
    }

    enum Action: Equatable {
        /// The repository is gone, so git can't remove it and Claude treats it as a new, untrusted folder.
        /// It goes to the Trash rather than being deleted, in case it holds work you want back.
        case trash
        /// A run's worktree that's done with: `git worktree remove`, which refuses (and keeps it) when it has
        /// uncommitted changes. The branch stays.
        case remove(repository: String)
        /// An empty folder left behind.
        case deleteEmpty
    }

    struct Entry: Equatable {
        var path: String
        var action: Action
        var reason: String
    }

    struct Report: Equatable {
        var trashed: [String] = []
        var removed: [String] = []
        /// Worktrees git wouldn't remove, with why.
        var kept: [String] = []

        var isEmpty: Bool { trashed.isEmpty && removed.isEmpty && kept.isEmpty }
    }

    // MARK: Looking at one folder

    /// The git folder a linked worktree's `.git` file points to, or nil when `path` isn't a linked worktree.
    static func gitDirectory(ofWorktree path: String) -> String? {
        let dotGit = path + "/.git"
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit, isDirectory: &isFolder), !isFolder.boolValue,
              let text = try? String(contentsOfFile: dotGit, encoding: .utf8) else { return nil }
        guard let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
        var gitDir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        if !gitDir.hasPrefix("/") { gitDir = URL(fileURLWithPath: path).appendingPathComponent(gitDir).standardizedFileURL.path }
        return gitDir
    }

    /// The linked worktree that holds `path`: the nearest folder at or above it with a `.git` file.
    /// Nil when the nearest `.git` is a folder (a main checkout) or there is none.
    static func enclosingWorktree(of path: String) -> String? {
        var folder = trimmed(path)
        while !folder.isEmpty, folder != "/" {
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: folder + "/.git", isDirectory: &isFolder) {
                return isFolder.boolValue ? nil : folder
            }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// `path` without a trailing slash. (Foundation's standardizing would also turn /private/var into /var, which
    /// git doesn't, so paths would stop matching.)
    private static func trimmed(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// True when `path` is inside a git worktree whose repository no longer exists.
    static func isOrphaned(_ path: String) -> Bool {
        guard let worktree = enclosingWorktree(of: path), let gitDir = gitDirectory(ofWorktree: worktree) else { return false }
        return !FileManager.default.fileExists(atPath: gitDir)
    }

    /// The main checkout a worktree's git folder belongs to: `/repo/.git/worktrees/<name>` → `/repo`.
    static func repository(fromGitDirectory gitDir: String) -> String? {
        guard let range = gitDir.range(of: "/.git/worktrees/", options: .backwards) else { return nil }
        return String(gitDir[..<range.lowerBound])
    }

    /// Run worktrees are named after the run: `20261028-153706-restart-button`.
    static func looksLikeRunID(_ name: String) -> Bool {
        name.range(of: #"^\d{8}-\d{6}(-|$)"#, options: .regularExpression) != nil
    }

    /// A run's saved status, looked up in the `.agentboard/runs` of the project that holds `repository`
    /// (the repository itself, or a folder above it when components are repositories of their own).
    /// `.missing` when the project is known but the run isn't in it (it was deleted); nil when no project is found.
    enum RunRecord: Equatable {
        case status(String)
        case missing
    }

    static func runRecord(_ runID: String, repository: String, home: String = NSHomeDirectory()) -> RunRecord? {
        var folder = repository
        while !folder.isEmpty, folder != "/", folder != home {
            let agentboard = folder + "/.agentboard"
            if FileManager.default.fileExists(atPath: agentboard + "/project.yml") || FileManager.default.fileExists(atPath: agentboard + "/runs") {
                let state = agentboard + "/runs/\(runID)/state.json"
                guard let data = FileManager.default.contents(atPath: state) else { return .missing }
                let status = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["status"] as? String
                return .status(status ?? "unknown")
            }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }

    // MARK: Planning and carrying out

    /// What to do with each worktree under `root`. `inUse` are the folders open consoles work in.
    static func plan(root: String = defaultRoot, inUse: [String], home: String = NSHomeDirectory()) -> [Entry] {
        let files = FileManager.default
        let busy = inUse.map(trimmed)
        func used(_ path: String) -> Bool { busy.contains { $0 == path || $0.hasPrefix(path + "/") } }
        func folders(in path: String) -> [String] {
            ((try? files.contentsOfDirectory(atPath: path)) ?? []).filter { name in
                var isFolder: ObjCBool = false
                return !name.hasPrefix(".") && files.fileExists(atPath: path + "/" + name, isDirectory: &isFolder) && isFolder.boolValue
            }.sorted()
        }

        var entries: [Entry] = []
        for group in folders(in: root) {
            for name in folders(in: root + "/" + group) {
                let path = "\(root)/\(group)/\(name)"
                guard !used(path) else { continue }
                guard let gitDir = gitDirectory(ofWorktree: path) else {
                    if ((try? files.contentsOfDirectory(atPath: path)) ?? ["?"]).isEmpty {
                        entries.append(Entry(path: path, action: .deleteEmpty, reason: "an empty folder"))
                    }
                    continue
                }
                guard files.fileExists(atPath: gitDir) else {
                    let repository = repository(fromGitDirectory: gitDir) ?? gitDir
                    entries.append(Entry(path: path, action: .trash, reason: "its repository \(repository) is gone"))
                    continue
                }
                guard looksLikeRunID(name), let repository = repository(fromGitDirectory: gitDir) else { continue }
                switch runRecord(name, repository: repository, home: home) {
                case .status("done")?:
                    entries.append(Entry(path: path, action: .remove(repository: repository), reason: "its run is done"))
                case .missing?:
                    entries.append(Entry(path: path, action: .remove(repository: repository), reason: "its run was deleted"))
                default:
                    break
                }
            }
        }
        return entries
    }

    /// Carries out a plan. `trash` moves a folder to the Trash; tests pass one that deletes.
    static func perform(_ entries: [Entry], trash: (String) throws -> Void = moveToTrash) -> Report {
        var report = Report()
        var touchedGroups = Set<String>()
        for entry in entries {
            touchedGroups.insert((entry.path as NSString).deletingLastPathComponent)
            switch entry.action {
            case .trash:
                do {
                    try trash(entry.path)
                    report.trashed.append(entry.path)
                } catch {
                    report.kept.append("\(entry.path): couldn't move it to the Trash (\(error.localizedDescription))")
                }
            case .remove(let repository):
                let result = RunGit.git(["worktree", "remove", entry.path], in: repository)
                if result.succeeded {
                    report.removed.append(entry.path)
                } else {
                    report.kept.append("\(entry.path): \(result.combined.isEmpty ? "git worktree remove failed" : result.combined)")
                }
            case .deleteEmpty:
                if (try? FileManager.default.removeItem(atPath: entry.path)) != nil { report.removed.append(entry.path) }
            }
        }
        // Repository folders left empty go too.
        for group in touchedGroups where ((try? FileManager.default.contentsOfDirectory(atPath: group)) ?? ["?"]).isEmpty {
            try? FileManager.default.removeItem(atPath: group)
        }
        return report
    }

    static func moveToTrash(_ path: String) throws {
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
    }
}
