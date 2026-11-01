import Foundation

/// A project's `.agentboard/` folder: reading, writing and first-time setup.
struct ProjectFiles {
    let root: URL

    var folder: URL { root.appendingPathComponent(".agentboard", isDirectory: true) }
    var configURL: URL { folder.appendingPathComponent("project.yml") }
    var agentsFolder: URL { folder.appendingPathComponent("agents", isDirectory: true) }
    var workflowsFolder: URL { folder.appendingPathComponent("workflows", isDirectory: true) }
    var itemsFolder: URL { folder.appendingPathComponent("items", isDirectory: true) }
    var runsFolder: URL { folder.appendingPathComponent("runs", isDirectory: true) }

    var exists: Bool { FileManager.default.fileExists(atPath: configURL.path) }

    struct Contents {
        var config: ProjectConfig
        var roles: [AgentRole]
        var workflows: [WorkflowDefinition]
        var items: [WorkItem]
        /// Files that couldn't be read, with the reason.
        var problems: [String]
    }

    func load() throws -> Contents {
        let config = try ProjectCodec.decode(String(contentsOf: configURL, encoding: .utf8))
        var problems: [String] = []
        func read<T>(_ folder: URL, _ extensions: Set<String>, _ decode: (String, URL) throws -> T) -> [T] {
            files(in: folder, extensions: extensions).compactMap { url in
                do {
                    return try decode(String(contentsOf: url, encoding: .utf8), url)
                } catch {
                    problems.append("\(url.lastPathComponent): \(error.localizedDescription)")
                    return nil
                }
            }
        }
        let roles = read(agentsFolder, ["md"]) { try RoleCodec.decode($0, fileName: $1.lastPathComponent) }
        let workflows = read(workflowsFolder, ["yml", "yaml"]) { try WorkflowCodec.decode($0, fileName: $1.lastPathComponent) }
        let items = read(itemsFolder, ["md"]) { try ItemCodec.decode($0, id: $1.deletingPathExtension().lastPathComponent) }
        return Contents(config: config, roles: roles, workflows: workflows, items: items, problems: problems)
    }

    func save(_ config: ProjectConfig) throws {
        try write(ProjectCodec.encode(config), to: configURL)
    }

    func save(_ role: AgentRole) throws {
        try write(RoleCodec.encode(role), to: agentsFolder.appendingPathComponent("\(role.name).md"))
    }

    func save(_ workflow: WorkflowDefinition) throws {
        try write(WorkflowCodec.encode(workflow), to: workflowsFolder.appendingPathComponent("\(workflow.id).yml"))
    }

    func save(_ item: WorkItem) throws {
        try write(ItemCodec.encode(item), to: itemsFolder.appendingPathComponent("\(item.id).md"))
    }

    func deleteRole(_ name: String) throws {
        try remove(agentsFolder.appendingPathComponent("\(name).md"))
    }

    func deleteWorkflow(_ id: String) throws {
        for ext in ["yml", "yaml"] { try remove(workflowsFolder.appendingPathComponent("\(id).\(ext)")) }
    }

    func deleteItem(_ id: String) throws {
        try remove(itemsFolder.appendingPathComponent("\(id).md"))
    }

    /// Today's date and the title's slug, unique among `existing`: "20261027-ranked-rooms".
    static func newItemID(title: String, existing: Set<String>, date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let base = "\(formatter.string(from: date))-\(Slug.make(title, limit: 32))"
        var id = base
        var number = 2
        while existing.contains(id) {
            id = "\(base)-\(number)"
            number += 1
        }
        return id
    }

    /// Writes project.yml with the components it finds, plus the built-in agents and workflows, keeping
    /// any file that's already there, and keeps run state out of git.
    @discardableResult
    func setUp(name: String) throws -> Contents {
        let fileManager = FileManager.default
        for folder in [agentsFolder, workflowsFolder, itemsFolder, runsFolder] {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        if !exists {
            var config = ProjectConfig(name: name)
            config.components = ComponentDetector.detect(in: root)
            if let toolkit = MobileToolkit.installedFolder, config.components.contains(where: { MobileToolkit.isMobile($0.kind) }) {
                MobileToolkit.add(MobileToolkit.packs(in: toolkit), to: &config)
            }
            try save(config)
        }
        for role in BuiltInRoles.files {
            try writeIfMissing(role.text, to: agentsFolder.appendingPathComponent("\(role.name).md"))
        }
        for workflow in BuiltInWorkflows.files {
            try writeIfMissing(workflow.text, to: workflowsFolder.appendingPathComponent("\(workflow.id).yml"))
        }
        try ignoreRuns()
        let release = workflowsFolder.appendingPathComponent("release.yml")
        if let config = try? ProjectCodec.decode(String(contentsOf: configURL, encoding: .utf8)),
           let text = try? String(contentsOf: release, encoding: .utf8) {
            try addMobileReleaseChecks(config, current: Log.attempt("Couldn't read \(release.path)") { try WorkflowCodec.decode(text, fileName: "release.yml") })
        }
        return try load()
    }

    /// Swaps a release workflow that's still the built-in one for the version with mobile release checks, when
    /// the project has mobile components and the toolkit's core pack. Returns the new workflow, or nil.
    @discardableResult
    func addMobileReleaseChecks(_ config: ProjectConfig, current: WorkflowDefinition?) throws -> WorkflowDefinition? {
        guard let current, let builtIn = BuiltInWorkflows.all.first(where: { $0.id == "release" }), current == builtIn,
              config.packs.contains(where: { $0.name == "mobile-core" }) else { return nil }
        let release = MobileToolkit.releaseWorkflow(builtIn, components: config.components)
        guard release != builtIn else { return nil }
        try save(release)
        return release
    }

    /// Adds `.agentboard/runs/` to the project's .gitignore.
    private func ignoreRuns() throws {
        let gitignore = root.appendingPathComponent(".gitignore")
        let entry = ".agentboard/runs/"
        let current = (try? String(contentsOf: gitignore, encoding: .utf8)) ?? ""
        guard !current.components(separatedBy: .newlines).contains(entry) else { return }
        let lead = current.isEmpty || current.hasSuffix("\n") ? current : current + "\n"
        try (lead + "# AgentBoard run state\n" + entry + "\n").write(to: gitignore, atomically: true, encoding: .utf8)
    }

    private func files(in folder: URL, extensions: Set<String>) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func writeIfMissing(_ text: String, to url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try write(text, to: url)
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (text.hasSuffix("\n") ? text : text + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func remove(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}

/// Finds a project's components and their check commands from the files at its root and one level down.
enum ComponentDetector {
    static func detect(in root: URL) -> [ProjectComponent] {
        var found: [ProjectComponent] = []
        if let component = component(at: root, id: "app", path: ".") { found.append(component) }
        // A cross-platform app's android, ios and other folders are its own, not components of their own.
        let platformFolders: Set<String> = ["flutter", "react-native"].contains(found.first?.kind ?? "")
            ? ["android", "ios", "macos", "linux", "windows", "web"] : []
        let children = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = child.lastPathComponent
            guard !name.hasPrefix("."), !["node_modules", "build", "dist", "Pods", "vendor", "docs"].contains(name),
                  !platformFolders.contains(name),
                  (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let component = component(at: child, id: Slug.make(name), path: name) else { continue }
            found.append(component)
        }
        // A root that only wraps components isn't a component itself.
        if found.count > 1, found.first?.path == ".", found.first?.checks.isEmpty == true { found.removeFirst() }
        return found
    }

    /// An Xcode app's check: its tests on an iPhone simulator of the newest installed iOS when it has a test target
    /// folder (`<App>Tests`), else a simulator build. The simulator is picked by ID, since a name like "iPhone 15
    /// Pro" may exist only on an older iOS. The scheme is taken to be the project's name, as Xcode and xcodegen name
    /// it; Project settings can change the command.
    static func xcodeChecks(container: String, folders: [String]) -> [NamedValue] {
        let quote = { (text: String) in "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let flag = container.hasSuffix(".xcworkspace") ? "-workspace" : "-project"
        let base = "xcodebuild \(flag) \(quote(container)) -scheme \(quote((container as NSString).deletingPathExtension)) -quiet"
        guard folders.contains(where: { $0.hasSuffix("Tests") }) else {
            return [NamedValue(name: "build", value: base + " -destination 'generic/platform=iOS Simulator' build")]
        }
        let simulator = #"$(xcrun simctl list devices available | awk '/^-- iOS /{ios=1; next} /^-- /{ios=0} ios && /iPhone/ && match($0, /\([0-9A-F-]{36}\)/) {id=substr($0, RSTART+1, 36)} END{print id}')"#
        return [NamedValue(name: "test", value: base + " -destination \"platform=iOS Simulator,id=\(simulator)\" test")]
    }

    static func component(at folder: URL, id: String, path: String) -> ProjectComponent? {
        let has = { (name: String) in FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) }
        let name = folder.lastPathComponent.lowercased()

        if has("package.json") {
            let manifest = (try? Data(contentsOf: folder.appendingPathComponent("package.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let scripts = manifest["scripts"] as? [String: Any] ?? [:]
            let dependencies = (manifest["dependencies"] as? [String: Any] ?? [:])
                .merging(manifest["devDependencies"] as? [String: Any] ?? [:]) { first, _ in first }
            let runner = has("pnpm-lock.yaml") ? "pnpm" : has("yarn.lock") ? "yarn" : has("bun.lockb") || has("bun.lock") ? "bun" : "npm run"
            let checks = ["test", "lint", "build"].filter { scripts[$0] != nil }
                .map { NamedValue(name: $0, value: runner == "npm run" && $0 == "test" ? "npm test" : "\(runner) \($0)") }
            let isBackend = ["@nestjs/core", "express", "fastify", "koa", "@hapi/hapi"].contains { dependencies[$0] != nil }
            let isUI = ["react", "vue", "svelte", "next", "@angular/core", "solid-js"].contains { dependencies[$0] != nil }
            let isDashboard = isUI && ["admin", "dashboard", "panel", "console"].contains { name.contains($0) }
            let kind = has("app.json") && dependencies["react-native"] != nil ? "react-native"
                : isBackend ? "backend" : isDashboard ? "dashboard" : isUI ? "web" : "backend"
            let stack = [("@nestjs/core", "NestJS"), ("express", "Express"), ("fastify", "Fastify"), ("next", "Next.js"),
                         ("react", "React"), ("vue", "Vue"), ("svelte", "Svelte"), ("vite", "Vite"), ("socket.io", "Socket.IO"),
                         ("prisma", "Prisma"), ("typeorm", "TypeORM"), ("react-native", "React Native")]
                .filter { dependencies[$0.0] != nil }.map(\.1)
            return ProjectComponent(id: id, kind: kind, path: path, stack: stack.joined(separator: ", "), checks: checks)
        }
        if has("pubspec.yaml") {
            return ProjectComponent(id: id, kind: "flutter", path: path, stack: "Flutter",
                                    checks: [NamedValue(name: "test", value: "flutter test"), NamedValue(name: "lint", value: "flutter analyze")])
        }
        if has("build.gradle.kts") || has("build.gradle") {
            let android = has("app/src/main/AndroidManifest.xml") || has("src/main/AndroidManifest.xml")
            return ProjectComponent(id: id, kind: android ? "mobile-android" : "backend", path: path, stack: android ? "Android, Gradle" : "Gradle",
                                    checks: [NamedValue(name: "test", value: "./gradlew test")] + (android ? [NamedValue(name: "lint", value: "./gradlew lint")] : []))
        }
        if has("Package.swift") {
            return ProjectComponent(id: id, kind: "backend", path: path, stack: "Swift package",
                                    checks: [NamedValue(name: "test", value: "swift test"), NamedValue(name: "build", value: "swift build")])
        }
        let contents = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        if let container = contents.first(where: { $0.hasSuffix(".xcworkspace") }) ?? contents.first(where: { $0.hasSuffix(".xcodeproj") }) {
            return ProjectComponent(id: id, kind: "mobile-ios", path: path, stack: "iOS",
                                    checks: xcodeChecks(container: container, folders: contents))
        }
        if has("Project.swift") {
            return ProjectComponent(id: id, kind: "mobile-ios", path: path, stack: "iOS")
        }
        if has("go.mod") {
            return ProjectComponent(id: id, kind: "backend", path: path, stack: "Go",
                                    checks: [NamedValue(name: "test", value: "go test ./..."), NamedValue(name: "build", value: "go build ./...")])
        }
        if has("Cargo.toml") {
            return ProjectComponent(id: id, kind: "backend", path: path, stack: "Rust",
                                    checks: [NamedValue(name: "test", value: "cargo test"), NamedValue(name: "build", value: "cargo build")])
        }
        if has("pyproject.toml") || has("requirements.txt") {
            return ProjectComponent(id: id, kind: "backend", path: path, stack: "Python", checks: [NamedValue(name: "test", value: "pytest")])
        }
        return nil
    }
}
