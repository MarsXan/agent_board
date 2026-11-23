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
            OfficialPlugins.add(OfficialPlugins.frontendDesign, to: &config)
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

    /// Keeps run state out of git with `.agentboard/.gitignore`. The project's own .gitignore is never changed: an
    /// uncommitted change there stops any merge that touches it. Projects set up before list `.agentboard/runs/` in
    /// their own .gitignore, and keep it that way.
    private func ignoreRuns() throws {
        let ignore = folder.appendingPathComponent(".gitignore")
        let project = (try? String(contentsOf: root.appendingPathComponent(".gitignore"), encoding: .utf8)) ?? ""
        guard !FileManager.default.fileExists(atPath: ignore.path),
              !project.components(separatedBy: .newlines).contains(".agentboard/runs/") else { return }
        try "# AgentBoard run state\nruns/\n".write(to: ignore, atomically: true, encoding: .utf8)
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
        if var component = component(at: root, id: "app", path: ".") {
            if component.kind == "devops" { component.id = "infra" }
            found.append(component)
        }
        // A cross-platform app's android, ios and other folders are its own, not components of their own; so is a
        // Tauri app's src-tauri.
        var platformFolders: Set<String> = ["flutter", "react-native"].contains(found.first?.kind ?? "")
            ? ["android", "ios", "macos", "linux", "windows", "web"] : []
        if found.first?.stack.contains("Tauri") == true { platformFolders.insert("src-tauri") }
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
        let files = FileManager.default
        let has = { (name: String) in files.fileExists(atPath: folder.appendingPathComponent(name).path) }
        let read = { (name: String) in (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "" }
        let name = folder.lastPathComponent.lowercased()
        let contents = ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        func make(_ kind: String, _ stack: [String], _ checks: [(String, String)]) -> ProjectComponent {
            ProjectComponent(id: id, kind: kind, path: path, stack: stack.joined(separator: ", "),
                             checks: checks.map { NamedValue(name: $0.0, value: $0.1) })
        }

        if has("package.json") {
            let manifest = (try? Data(contentsOf: folder.appendingPathComponent("package.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let scripts = manifest["scripts"] as? [String: Any] ?? [:]
            let dependencies = (manifest["dependencies"] as? [String: Any] ?? [:])
                .merging(manifest["devDependencies"] as? [String: Any] ?? [:]) { first, _ in first }
            let runner = has("pnpm-lock.yaml") ? "pnpm" : has("yarn.lock") ? "yarn" : has("bun.lockb") || has("bun.lock") ? "bun" : "npm run"
            var checks = ["test", "lint", "build"].filter { scripts[$0] != nil }
                .map { ($0, runner == "npm run" && $0 == "test" ? "npm test" : "\(runner) \($0)") }
            let isTauri = has("src-tauri/tauri.conf.json") || has("src-tauri/Cargo.toml")
            let isElectron = dependencies["electron"] != nil
            let isBackend = ["@nestjs/core", "express", "fastify", "koa", "@hapi/hapi", "hono"].contains { dependencies[$0] != nil }
            let isUI = ["react", "vue", "svelte", "next", "@angular/core", "solid-js", "nuxt", "astro", "@sveltejs/kit"].contains { dependencies[$0] != nil }
            let isDashboard = isUI && ["admin", "dashboard", "panel", "console"].contains { name.contains($0) }
            let isNative = dependencies["react-native"] != nil && (has("app.json") || dependencies["expo"] != nil)
            let kind = isTauri || isElectron ? "desktop" : isNative ? "react-native" : isBackend ? "backend" : isDashboard ? "dashboard" : isUI ? "web" : "backend"
            if isTauri { checks.append(("tauri", "cargo test --manifest-path src-tauri/Cargo.toml")) }
            let stack = [("electron", "Electron"), ("@tauri-apps/api", "Tauri"), ("@nestjs/core", "NestJS"), ("express", "Express"),
                         ("fastify", "Fastify"), ("hono", "Hono"), ("next", "Next.js"), ("nuxt", "Nuxt"), ("@remix-run/react", "Remix"),
                         ("astro", "Astro"), ("@sveltejs/kit", "SvelteKit"), ("react", "React"), ("vue", "Vue"), ("svelte", "Svelte"),
                         ("@angular/core", "Angular"), ("vite", "Vite"), ("socket.io", "Socket.IO"), ("prisma", "Prisma"),
                         ("typeorm", "TypeORM"), ("expo", "Expo"), ("react-native", "React Native")]
                .filter { dependencies[$0.0] != nil }.map(\.1)
            return make(kind, (isTauri && !stack.contains("Tauri") ? ["Tauri"] : []) + stack, checks)
        }
        if has("deno.json") || has("deno.jsonc") {
            return make("backend", ["Deno"], [("test", "deno test"), ("lint", "deno lint")])
        }
        if has("pubspec.yaml") {
            return make("flutter", ["Flutter"], [("test", "flutter test"), ("lint", "flutter analyze")])
        }
        if has("build.gradle.kts") || has("build.gradle") || has("settings.gradle.kts") || has("settings.gradle") {
            let gradle = ["build.gradle.kts", "build.gradle", "shared/build.gradle.kts", "composeApp/build.gradle.kts", "app/build.gradle.kts"]
                .map(read).joined(separator: "\n")
            let wrapper = has("gradlew") ? "./gradlew" : "gradle"
            if gradle.contains("multiplatform") {
                return make("kmp", ["Kotlin Multiplatform"] + (gradle.contains("compose") ? ["Compose Multiplatform"] : []),
                            [("test", "\(wrapper) allTests")])
            }
            if has("app/src/main/AndroidManifest.xml") || has("src/main/AndroidManifest.xml") {
                return make("mobile-android", ["Android", "Gradle"], [("test", "\(wrapper) test"), ("lint", "\(wrapper) lint")])
            }
            let framework = gradle.contains("org.springframework.boot") ? ["Spring Boot"] : gradle.contains("io.ktor") ? ["Ktor"] : []
            let language = has("build.gradle.kts") && gradle.contains("kotlin") ? "Kotlin" : "Java"
            return make("backend", [language] + framework + ["Gradle"], [("test", "\(wrapper) test"), ("build", "\(wrapper) build -x test")])
        }
        if has("pom.xml") {
            let wrapper = has("mvnw") ? "./mvnw" : "mvn"
            let framework = read("pom.xml").contains("spring-boot") ? ["Spring Boot"] : []
            return make("backend", ["Java"] + framework + ["Maven"], [("test", "\(wrapper) -q test"), ("build", "\(wrapper) -q -DskipTests package")])
        }
        if has("Package.swift") {
            return make("backend", ["Swift package"], [("test", "swift test"), ("build", "swift build")])
        }
        if has("project.yml"), read("project.yml").contains("targets:") {
            // An XcodeGen project: the Xcode project is generated and often not committed, so a fresh worktree has
            // none until the check makes it.
            let spec = read("project.yml")
            let named = spec.split(separator: "\n").first { $0.hasPrefix("name:") }
                .map { $0.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }
            let container = (named.flatMap { $0.isEmpty ? nil : $0 } ?? folder.lastPathComponent) + ".xcodeproj"
            let mac = spec.contains("platform: macOS") && !spec.contains("platform: iOS")
            let checks = mac ? macChecks(container: container, folders: contents) : xcodeChecks(container: container, folders: contents)
            return ProjectComponent(id: id, kind: mac ? "desktop" : "mobile-ios", path: path, stack: mac ? "macOS, XcodeGen" : "iOS, XcodeGen",
                                    checks: checks.map { NamedValue(name: $0.name, value: "xcodegen generate --quiet && " + $0.value) })
        }
        if let container = contents.first(where: { $0.hasSuffix(".xcworkspace") }) ?? contents.first(where: { $0.hasSuffix(".xcodeproj") }) {
            // A Mac app is a desktop app, checked on the Mac rather than an iPhone simulator.
            let project = contents.first { $0.hasSuffix(".xcodeproj") }.map { read($0 + "/project.pbxproj") } ?? ""
            if project.contains("SDKROOT = macosx"), !project.contains("SDKROOT = iphoneos") {
                return ProjectComponent(id: id, kind: "desktop", path: path, stack: "macOS", checks: macChecks(container: container, folders: contents))
            }
            return ProjectComponent(id: id, kind: "mobile-ios", path: path, stack: "iOS", checks: xcodeChecks(container: container, folders: contents))
        }
        if has("Project.swift") {
            return make("mobile-ios", ["iOS"], [])
        }
        if let dotnet = contents.first(where: { $0.hasSuffix(".csproj") }) ?? contents.first(where: { $0.hasSuffix(".sln") }) {
            let project = contents.filter { $0.hasSuffix(".csproj") }.map(read).joined() + read(dotnet)
            let isDesktop = ["UseWPF", "UseWindowsForms", "UseMaui"].contains(where: project.contains)
            let isWeb = project.contains("Microsoft.NET.Sdk.Web")
            return make(isDesktop ? "desktop" : "backend", [".NET"] + (isWeb ? ["ASP.NET Core"] : []) + (project.contains("UseMaui") ? ["MAUI"] : []),
                        [("test", "dotnet test"), ("build", "dotnet build")])
        }
        if has("go.mod") {
            return make("backend", ["Go"], [("test", "go test ./..."), ("build", "go build ./...")])
        }
        if has("Cargo.toml") {
            return make("backend", ["Rust"], [("test", "cargo test"), ("build", "cargo build")])
        }
        if has("Gemfile") {
            let rails = has("config/application.rb") || read("Gemfile").contains("\"rails\"") || read("Gemfile").contains("'rails'")
            let test = has("spec") ? "bundle exec rspec" : rails ? "bin/rails test" : "bundle exec rake test"
            return make("backend", ["Ruby"] + (rails ? ["Rails"] : []),
                        [("test", test)] + (has(".rubocop.yml") ? [("lint", "bundle exec rubocop")] : []))
        }
        if has("composer.json") {
            let laravel = has("artisan")
            let phpunit = has("phpunit.xml") || has("phpunit.xml.dist")
            return make("backend", ["PHP"] + (laravel ? ["Laravel"] : []) + (has("symfony.lock") ? ["Symfony"] : []),
                        laravel ? [("test", "php artisan test")] : phpunit ? [("test", "vendor/bin/phpunit")] : [])
        }
        if has("mix.exs") {
            return make("backend", ["Elixir"] + (read("mix.exs").contains(":phoenix") ? ["Phoenix"] : []),
                        [("test", "mix test"), ("lint", "mix format --check-formatted")])
        }
        if has("pyproject.toml") || has("requirements.txt") || has("manage.py") {
            let deps = (read("pyproject.toml") + read("requirements.txt")).lowercased()
            let django = has("manage.py") || deps.contains("django")
            let framework = django ? ["Django"] : deps.contains("fastapi") ? ["FastAPI"] : deps.contains("flask") ? ["Flask"] : []
            let ruff = deps.contains("ruff") || has("ruff.toml") || has(".ruff.toml")
            return make("backend", ["Python"] + framework,
                        [("test", has("manage.py") ? "python manage.py test" : "pytest")] + (ruff ? [("lint", "ruff check .")] : []))
        }
        if has("CMakeLists.txt") {
            return make("backend", ["C/C++", "CMake"], [("build", "cmake -S . -B build && cmake --build build"),
                                                         ("test", "ctest --test-dir build --output-on-failure")])
        }
        if has("ProjectSettings/ProjectVersion.txt") {
            let version = read("ProjectSettings/ProjectVersion.txt").split(separator: "\n")
                .first { $0.hasPrefix("m_EditorVersion:") }.map { $0.dropFirst("m_EditorVersion:".count).trimmingCharacters(in: .whitespaces) }
            return make("game-client", ["Unity" + (version.map { " \($0)" } ?? "")], [])
        }
        if has("project.godot") {
            return make("game-client", ["Godot"], [])
        }
        // Infrastructure: Terraform, Helm, Docker Compose.
        if contents.contains(where: { $0.hasSuffix(".tf") }) {
            return make("devops", ["Terraform"], [("validate", "terraform init -backend=false -input=false >/dev/null && terraform validate"),
                                                  ("format", "terraform fmt -check")])
        }
        if has("Chart.yaml") {
            return make("devops", ["Helm"], [("lint", "helm lint .")])
        }
        if has("docker-compose.yml") || has("docker-compose.yaml") || has("compose.yaml") || has("compose.yml") {
            return make("devops", ["Docker Compose"], [("config", "docker compose config -q")])
        }
        return nil
    }

    /// A Mac app's check: its tests on this Mac when it has a test target folder, else a build.
    static func macChecks(container: String, folders: [String]) -> [NamedValue] {
        let quote = { (text: String) in "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let flag = container.hasSuffix(".xcworkspace") ? "-workspace" : "-project"
        let base = "xcodebuild \(flag) \(quote(container)) -scheme \(quote((container as NSString).deletingPathExtension)) -quiet -destination 'platform=macOS'"
        return folders.contains(where: { $0.hasSuffix("Tests") }) ? [NamedValue(name: "test", value: base + " test")]
            : [NamedValue(name: "build", value: base + " build")]
    }
}
