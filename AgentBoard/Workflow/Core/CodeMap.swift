import Foundation

/// A map of a checkout for agents, so each step doesn't spend its first minutes exploring: each component's folders
/// with how many files they hold, its key files, the project's docs, and where work happened lately. Built from
/// git's list of files, so it's quick, free, and matches the branch the step works on.
enum CodeMap {
    /// Files that are a component's way in, or describe it: entry points, manifests, routes, schemas.
    private static let keyNames: Set<String> = [
        "package.json", "pubspec.yaml", "Package.swift", "project.yml", "Podfile", "build.gradle", "build.gradle.kts",
        "settings.gradle.kts", "go.mod", "Cargo.toml", "pyproject.toml", "requirements.txt", "Gemfile", "composer.json",
        "pom.xml", "Dockerfile", "docker-compose.yml", "compose.yaml", "schema.prisma", "manage.py", "main.go", "main.rs",
        "main.py", "app.py", "main.dart", "App.tsx", "App.jsx", "App.vue", "main.ts", "main.tsx", "index.ts", "index.tsx",
        "index.js", "server.ts", "server.js", "app.ts", "app.js", "routes.ts", "router.ts", "AppDelegate.swift",
        "ContentView.swift", "MainActivity.kt", "Application.kt", "Program.cs", "next.config.js", "next.config.mjs",
        "vite.config.ts", "nest-cli.json", "tsconfig.json", "Makefile", "CMakeLists.txt",
    ]

    /// Docs agents should know about, matched against the start of a path.
    private static let docPrefixes = ["docs/prd", "docs/architecture", "docs/adr/", "docs/specs/", "docs/roadmap", "docs/spikes/",
                                      "README", "CLAUDE.md", "AGENTS.md", "CONTRIBUTING"]

    /// The full map, in Markdown. `components` are relative to `root` ("." for the root itself).
    static func make(root: String, components: [(id: String, kind: String, path: String)], main: String) -> String {
        let files = listFiles(root)
        var lines = ["# Code map", "",
                     "\(files.count) files on this branch. Folders show how many files they hold; key files are entry points, manifests and schemas.", ""]
        let parts = components.isEmpty ? [(id: "project", kind: "", path: ".")] : components
        for component in parts {
            let prefix = normalized(component.path)
            let mine = files.filter { prefix.isEmpty || $0.hasPrefix(prefix + "/") }
                .map { prefix.isEmpty ? $0 : String($0.dropFirst(prefix.count + 1)) }
            guard !mine.isEmpty else {
                lines += ["## \(component.id) (`\(prefix.isEmpty ? "." : prefix)`)", "", "No files yet.", ""]
                continue
            }
            lines.append("## \(component.id) (`\(prefix.isEmpty ? "." : prefix)`\(component.kind.isEmpty ? "" : ", \(component.kind)"), \(mine.count) files)")
            lines.append("")
            lines += folders(of: mine).map { "- " + $0 }
            let keys = mine.filter { keyNames.contains(($0 as NSString).lastPathComponent) }
                .sorted { ($0.split(separator: "/").count, $0) < ($1.split(separator: "/").count, $1) }
            if !keys.isEmpty {
                lines.append("")
                lines.append("Key files: " + keys.prefix(20).map { "`\(prefix.isEmpty ? $0 : prefix + "/" + $0)`" }.joined(separator: ", "))
            }
            lines.append("")
        }
        let docs = files.filter { path in docPrefixes.contains { path.hasPrefix($0) } }.sorted()
        if !docs.isEmpty {
            lines += ["## Docs", ""] + docs.prefix(40).map { "- `\($0)`" } + [""]
        }
        let recent = recentlyChanged(root, main: main)
        if !recent.isEmpty {
            lines += ["## Where work happened lately (on \(main))", ""]
                + recent.map { "- `\($0.folder)/` (\($0.commits) change\($0.commits == 1 ? "" : "s"))" } + [""]
        }
        lines += ["## Every folder", ""] + listing(of: files)
        return lines.joined(separator: "\n")
    }

    /// Each folder with the names of its files, up to `limit` lines in all.
    private static func listing(of files: [String], limit: Int = 1_500) -> [String] {
        var byFolder: [String: [String]] = [:]
        for file in files {
            let folder = (file as NSString).deletingLastPathComponent
            byFolder[folder.isEmpty ? "." : folder, default: []].append((file as NSString).lastPathComponent)
        }
        var lines: [String] = []
        for (folder, names) in byFolder.sorted(by: { $0.key < $1.key }) {
            guard lines.count < limit else {
                lines.append("… \(byFolder.count - lines.count) more folders")
                break
            }
            let shown = names.sorted().prefix(25).joined(separator: ", ")
            lines.append("- `\(folder == "." ? "." : folder + "/")`: \(shown)\(names.count > 25 ? ", and \(names.count - 25) more" : "")")
        }
        return lines
    }

    /// The map cut to its first `lines` lines, for the task itself.
    static func summary(of map: String, lines: Int = 60) -> String {
        let all = map.split(separator: "\n", omittingEmptySubsequences: false)
        guard all.count > lines else { return map }
        return all.prefix(lines).joined(separator: "\n") + "\n…"
    }

    // MARK: Pieces

    /// Tracked files and new ones not yet committed, without ignored ones or AgentBoard's own `.agentboard/`.
    private static func listFiles(_ root: String) -> [String] {
        let tracked = RunGit.git(["ls-files"], in: root).output
        let untracked = RunGit.git(["ls-files", "--others", "--exclude-standard"], in: root).output
        return Set((tracked + "\n" + untracked).split(separator: "\n").map(String.init)
            .filter { !$0.isEmpty && !$0.hasPrefix(".agentboard/") }).sorted()
    }

    /// "Sources/ (40): Models/ (12), Views/ (20), 8 more files", for the top folders and their subfolders.
    private static func folders(of files: [String]) -> [String] {
        var top: [String: [String]] = [:]
        var loose = 0
        for file in files {
            let parts = file.split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2 { top[parts[0], default: []].append(parts[1]) } else { loose += 1 }
        }
        var lines: [String] = []
        for (folder, inside) in top.sorted(by: { $0.key < $1.key }).prefix(30) {
            var sub: [String: Int] = [:]
            var direct = 0
            for file in inside {
                let parts = file.split(separator: "/", maxSplits: 1)
                if parts.count == 2 { sub[String(parts[0]), default: 0] += 1 } else { direct += 1 }
            }
            var line = "`\(folder)/` (\(inside.count))"
            let children = sub.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            if !children.isEmpty {
                line += ": " + children.prefix(8).map { "\($0.key)/ (\($0.value))" }.joined(separator: ", ")
                if children.count > 8 { line += ", \(children.count - 8) more folders" }
                if direct > 0 { line += ", \(direct) file\(direct == 1 ? "" : "s")" }
            }
            lines.append(line)
        }
        if top.count > 30 { lines.append("\(top.count - 30) more folders") }
        if loose > 0 { lines.append("\(loose) file\(loose == 1 ? "" : "s") at the top") }
        return lines
    }

    /// The folders most changed in main's recent commits.
    private static func recentlyChanged(_ root: String, main: String) -> [(folder: String, commits: Int)] {
        let log = RunGit.git(["log", "-n", "200", "--name-only", "--pretty=format:", main, "--"], in: root)
        guard log.succeeded else { return [] }
        var counts: [String: Int] = [:]
        for line in log.output.split(separator: "\n") where line.contains("/") && !line.hasPrefix(".agentboard/") {
            let parts = line.split(separator: "/")
            let folder = parts.prefix(min(2, parts.count - 1)).joined(separator: "/")
            counts[folder, default: 0] += 1
        }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(8).map { ($0.key, $0.value) }
    }

    private static func normalized(_ path: String) -> String {
        var path = path
        while path.hasPrefix("./") { path.removeFirst(2) }
        if path == "." { return "" }
        while path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
