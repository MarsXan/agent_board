import Darwin
import Foundation

/// Run worktrees start as plain checkouts, without the dependencies a project installs (node_modules, Pods…), so
/// every run used to install and build from scratch. This primes them from the main checkout, and lets install
/// commands be skipped while their lockfiles haven't changed.
enum WarmWorktree {
    /// Folders a package manager fills, relative to a component's folder.
    static let dependencyFolders = ["node_modules", "Pods", ".dart_tool", ".build", ".gradle", "vendor/bundle"]

    /// Copies the dependency folders of each component in the main checkout `source` into the same places in
    /// `worktree`, as APFS clones: they take no time or disk space until a file changes. Folders the worktree
    /// already has are left alone; on a disk that can't clone, nothing is copied. Also finds the node_modules of
    /// JavaScript workspaces a level or two down. Returns the folders it primed, relative to the checkout.
    @discardableResult
    static func prime(_ worktree: String, from source: String, componentPaths: [String]) -> [String] {
        let files = FileManager.default
        var primed: [String] = []
        var candidates: [String] = []
        for component in Set(componentPaths.map(normalized) + [""]).sorted() {
            let base = component.isEmpty ? "" : component + "/"
            candidates += dependencyFolders.map { base + $0 }
            candidates += nestedNodeModules(in: source, under: component).map { base + $0 }
        }
        for relative in Set(candidates).sorted() {
            let from = source + "/" + relative
            let to = worktree + "/" + relative
            var isFolder: ObjCBool = false
            guard files.fileExists(atPath: from, isDirectory: &isFolder), isFolder.boolValue, !files.fileExists(atPath: to) else { continue }
            try? files.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if clonefile(from, to, 0) == 0 { primed.append(relative) }
        }
        return primed
    }

    /// node_modules folders of workspace packages (`packages/ui/node_modules`, `apps/web/node_modules`), two
    /// levels below `component`, not looking inside other node_modules.
    private static func nestedNodeModules(in source: String, under component: String) -> [String] {
        let files = FileManager.default
        let root = component.isEmpty ? source : source + "/" + component
        func folders(_ path: String) -> [String] {
            ((try? files.contentsOfDirectory(atPath: path)) ?? []).filter { name in
                var isFolder: ObjCBool = false
                return !name.hasPrefix(".") && !["node_modules", "build", "dist", "Pods"].contains(name)
                    && files.fileExists(atPath: path + "/" + name, isDirectory: &isFolder) && isFolder.boolValue
            }
        }
        var found: [String] = []
        for first in folders(root).prefix(50) {
            if files.fileExists(atPath: "\(root)/\(first)/node_modules") { found.append("\(first)/node_modules") }
            for second in folders("\(root)/\(first)").prefix(50) where files.fileExists(atPath: "\(root)/\(first)/\(second)/node_modules") {
                found.append("\(first)/\(second)/node_modules")
            }
        }
        return found
    }

    private static func normalized(_ path: String) -> String {
        var path = path
        while path.hasPrefix("./") { path.removeFirst(2) }
        if path == "." { return "" }
        while path.hasSuffix("/") { path.removeLast() }
        return path
    }

    // MARK: Install commands

    private static let installPatterns = [
        #"\bnpm (ci|install|i)\b"#, #"\bpnpm (install|i)\b"#, #"\byarn( install)?\s*$"#, #"\byarn install\b"#, #"\bbun install\b"#,
        #"\bpod install\b"#, #"\b(flutter|dart) pub get\b"#, #"\bbundle install\b"#, #"\bpip3? install\b"#, #"\bpoetry install\b"#,
        #"\buv sync\b"#, #"\bgo mod download\b"#, #"\bswift package resolve\b"#, #"\bcomposer install\b"#, #"\bmix deps\.get\b"#,
        #"\bdotnet restore\b"#,
    ]

    /// A check that installs dependencies rather than testing anything: named like one, or running a package
    /// manager's install.
    static func isInstall(name: String, command: String) -> Bool {
        if ["install", "setup", "bootstrap", "deps", "dependencies", "pods", "restore"].contains(name.lowercased()) { return true }
        return installPatterns.contains { command.range(of: $0, options: .regularExpression) != nil }
    }

    /// Files whose contents decide what an install command installs.
    static let lockfiles = ["package.json", "package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "pnpm-workspace.yaml",
                            "yarn.lock", "bun.lockb", "bun.lock", "Podfile", "Podfile.lock", "pubspec.yaml", "pubspec.lock",
                            "Gemfile", "Gemfile.lock", "requirements.txt", "poetry.lock", "uv.lock", "pyproject.toml",
                            "go.mod", "go.sum", "Package.swift", "Package.resolved", "composer.json", "composer.lock",
                            "mix.exs", "mix.lock", "Cargo.toml", "Cargo.lock"]

    /// A fingerprint of the lockfiles in `directory`: the same as long as none of them changed.
    static func lockFingerprint(in directory: String) -> String {
        var hasher = FNV1a()
        for name in lockfiles {
            guard let data = FileManager.default.contents(atPath: directory + "/" + name) else { continue }
            hasher.add(Data(name.utf8))
            hasher.add(data)
        }
        return String(hasher.value, radix: 16)
    }

    /// The key a run keeps an install's fingerprint under.
    static func key(directory: String, command: String) -> String { directory + "\n" + command }

    /// A check run with the installs left out whose lockfiles haven't changed since they last succeeded here.
    struct CheckPlan {
        var commands: [(directory: String, command: String)] = []
        /// What was left out, to say so in the output.
        var skipped: [String] = []
        /// Installs among `commands`, by position, to remember once they pass.
        var installs: [(index: Int, directory: String, command: String)] = []
    }

    static func plan(_ checks: [(directory: String, name: String, command: String)], installed: [String: String]) -> CheckPlan {
        var plan = CheckPlan()
        for check in checks {
            if isInstall(name: check.name, command: check.command) {
                if let done = installed[key(directory: check.directory, command: check.command)], done == lockFingerprint(in: check.directory) {
                    plan.skipped.append("Skipped `\(check.command)` (in \(check.directory)): its lockfiles haven't changed since it last ran here")
                    continue
                }
                plan.installs.append((plan.commands.count, check.directory, check.command))
            }
            plan.commands.append((check.directory, check.command))
        }
        return plan
    }

    /// After a check run: the fingerprints of the installs that passed (the first `completed` commands passed).
    static func passedInstalls(_ plan: CheckPlan, completed: Int) -> [String: String] {
        var passed: [String: String] = [:]
        for install in plan.installs where install.index < completed {
            passed[key(directory: install.directory, command: install.command)] = lockFingerprint(in: install.directory)
        }
        return passed
    }
}

/// A small, stable hash (64-bit FNV-1a), enough to notice that a file changed.
struct FNV1a {
    private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func add(_ data: Data) {
        for byte in data {
            value ^= UInt64(byte)
            value = value &* 0x0000_0100_0000_01b3
        }
    }
}
