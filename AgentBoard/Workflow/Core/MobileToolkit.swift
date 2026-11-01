import Foundation

/// Knowledge packs are Claude Code plugin folders. A step loads its agent's packs and the packs of the
/// components it works on.
enum KnowledgePacks {
    /// The components a step works on: its own, else the ones the item touches, else all of them.
    static func components(of node: WorkflowNode, item: WorkItem, in project: ProjectConfig) -> [ProjectComponent] {
        if let component = project.component(node.component) { return [component] }
        let touched = item.components.compactMap(project.component)
        return touched.isEmpty ? project.components : touched
    }

    /// The folders a step loads, by pack name, for `--plugin-dir`.
    static func folders(role: AgentRole?, components: [ProjectComponent], in project: ProjectConfig) -> [NamedValue] {
        let names = (role?.packs ?? []) + components.flatMap(\.packs)
        var seen = Set<String>()
        return names.compactMap { name in
            guard seen.insert(name).inserted, let pack = project.packs.first(where: { $0.name == name }) else { return nil }
            return NamedValue(name: name, value: (pack.value as NSString).expandingTildeInPath)
        }
    }

    /// The packs' `bin` folders, to put on PATH, so a pack's command-line tools work without being installed.
    static func binFolders(_ folders: [String]) -> [String] {
        folders.map { ($0 as NSString).expandingTildeInPath + "/bin" }.filter { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }

    /// The Claude Code agents a pack ships (`agents/*.md`), as roles that load the pack. Their names get the
    /// pack's name in front, without "-core": mobile-core's reviewer becomes mobile-reviewer.
    static func agents(in pack: NamedValue) -> [AgentRole] {
        let folder = URL(fileURLWithPath: (pack.value as NSString).expandingTildeInPath).appendingPathComponent("agents")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let prefix = pack.name.hasSuffix("-core") ? String(pack.name.dropLast(5)) : pack.name
        return files.filter { $0.pathExtension == "md" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { file in
            guard let text = Log.attempt("Couldn't read the pack agent \(file.path)", { try String(contentsOf: file, encoding: .utf8) }),
                  var role = Log.attempt("Couldn't read the pack agent \(file.path)", { try RoleCodec.decode(text, fileName: file.lastPathComponent) })
            else { return nil }
            role.name = Slug.make(prefix + "-" + role.name)
            role.packs = [pack.name]
            // `--agents` doesn't preload skills, so the prompt names the ones the agent file lists.
            if let header = Frontmatter.split(text)?.header, let skills = (try? YAML.parse(header, file: file.lastPathComponent))?.list("skills"),
               !skills.isEmpty {
                role.prompt += "\n\nUse these skills from your packs: \(skills.joined(separator: ", "))."
            }
            return role
        }
    }

    /// `PATH` with the folders in front.
    static func path(_ base: String?, adding folders: [String]) -> String {
        (folders + [base ?? ""]).filter { !$0.isEmpty }.joined(separator: ":")
    }
}

/// mobile-coding-agents: Claude Code plugins for iOS, Android, Flutter, React Native and Kotlin Multiplatform,
/// plus the `mobile` CLI. Mobile components load its core pack and their platform's pack, and checks can use
/// `mobile verify` and `mobile risk`.
enum MobileToolkit {
    /// Where Claude Code keeps the toolkit when it's installed as a plugin marketplace: in the Claude account
    /// AgentBoard uses, else in the default one.
    static var installedFolder: URL? {
        let accounts = [ClaudeAccounts.configFolder(for: ClaudeAccounts.selected), NSHomeDirectory() + "/.claude"]
        return accounts.lazy
            .map { URL(fileURLWithPath: $0).appendingPathComponent("plugins/marketplaces/mobile-coding-agents") }
            .first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("core/.claude-plugin/plugin.json").path) }
    }

    /// The toolkit's packs in a checkout: every folder with `.claude-plugin/plugin.json`, named "mobile-<folder>".
    static func packs(in folder: URL) -> [NamedValue] {
        let children = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return children.sorted { $0.lastPathComponent < $1.lastPathComponent }
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent(".claude-plugin/plugin.json").path) }
            .map { NamedValue(name: "mobile-" + Slug.make($0.lastPathComponent), value: ($0.path as NSString).abbreviatingWithTildeInPath) }
    }

    /// Component kind → its platform pack and its `mobile verify --platform` name.
    private static let platforms: [String: (pack: String, platform: String)] = [
        "mobile-ios": ("mobile-ios", "ios"), "mobile-android": ("mobile-android", "android"),
        "flutter": ("mobile-flutter", "flutter"), "react-native": ("mobile-reactnative", "react-native"),
        "kmp": ("mobile-kotlinmultiplatform", "kotlin-multiplatform"),
    ]

    static func isMobile(_ kind: String) -> Bool { platforms[kind] != nil }

    /// The packs a component of this kind loads: the core pack and its platform's.
    static func packs(for kind: String) -> [String] {
        platforms[kind].map { ["mobile-core", $0.pack] } ?? []
    }

    /// Adds the toolkit's packs to the project (updating their folders) and gives mobile components theirs.
    static func add(_ packs: [NamedValue], to config: inout ProjectConfig) {
        for pack in packs {
            if let index = config.packs.firstIndex(where: { $0.name == pack.name }) {
                config.packs[index].value = pack.value
            } else {
                config.packs.append(pack)
            }
        }
        assignPacks(&config)
    }

    /// Gives each mobile component the toolkit packs the project has, keeping the packs it already lists.
    static func assignPacks(_ config: inout ProjectConfig) {
        let available = Set(config.packs.map(\.name))
        for index in config.components.indices {
            for pack in packs(for: config.components[index].kind)
            where available.contains(pack) && !config.components[index].packs.contains(pack) {
                config.components[index].packs.append(pack)
            }
        }
    }

    /// Ready-made commands for a check step on a mobile component, run in its folder.
    static func checkPresets(for kind: String) -> [NamedValue] {
        let platform = platforms[kind].map { " --platform \($0.platform)" } ?? ""
        return [NamedValue(name: "mobile verify, tests", value: "mobile verify --level test\(platform)"),
                NamedValue(name: "mobile verify, full", value: "mobile verify --level full\(platform)"),
                NamedValue(name: "mobile risk", value: "mobile risk --fail-on block")]
    }

    /// The `mobile detect --json` key for a component kind.
    static func detectKey(for kind: String) -> String? {
        ["mobile-ios": "ios", "mobile-android": "android", "flutter": "flutter", "react-native": "react-native",
         "kmp": "kotlin-multiplatform"][kind]
    }

    /// Stack facts from `mobile detect --json` for a component: SDK and OS versions, then the libraries it found
    /// for state, routing, persistence, testing and code generation.
    static func stackFacts(fromDetect report: [String: Any], kind: String) -> [String] {
        guard let key = detectKey(for: kind), let info = report[key] as? [String: Any] else { return [] }
        func text(_ value: Any?) -> String? {
            if let value = value as? String, !value.isEmpty { return value }
            return (value as? NSNumber)?.stringValue
        }
        var facts: [String] = []
        if let dart = text(info["dartSdk"]) { facts.append("Dart \(dart)") }
        if let flutter = text(info["flutterSdkVersion"]) ?? text(info["pinnedFlutter"]) ?? text(info["flutterSdk"]) {
            facts.append("Flutter \(flutter)")
        }
        if let swift = (info["swiftVersions"] as? [Any])?.compactMap(text).max() { facts.append("Swift \(swift)") }
        if let ios = text(info["iosDeploymentTarget"]) { facts.append("iOS \(ios)+") }
        if let targets = info["deploymentTargets"] as? [String: Any] {
            facts += targets.keys.sorted().compactMap { os in text(targets[os]).map { "\(os) \($0)+" } }
        }
        if let minimum = text(info["androidMinSdk"]) ?? text(info["minSdk"]) { facts.append("minSdk \(minimum)") }
        if let target = text(info["targetSdk"]) { facts.append("targetSdk \(target)") }
        for group in ["state", "routing", "persistence", "testing", "codegen"] {
            facts += (info[group] as? [Any] ?? []).compactMap(text)
        }
        var seen = Set<String>()
        return facts.filter { seen.insert($0).inserted }
    }

    static let releaseCheckPrompt = """
        Check that this component is ready to release, with the mobile toolkit's release readiness checklist: read \
        skills/release-check/SKILL.md in the mobile-core pack (its folder is listed under Knowledge packs) and follow \
        it, comparing with the previous release tag. Change nothing. Say pass for GO or GO with conditions, with each \
        condition as a finding, and escalate for NO-GO, with the blockers as findings.
        """

    /// The release workflow with a release check for each mobile component between the version and changelog
    /// step and the full checks. Unchanged when it doesn't have that shape or already has release checks.
    static func releaseWorkflow(_ base: WorkflowDefinition, components: [ProjectComponent]) -> WorkflowDefinition {
        let mobile = components.filter { isMobile($0.kind) }
        guard !mobile.isEmpty, base.node("prepare") != nil, base.node("checks") != nil, base.node("gate") != nil,
              let link = base.edges.firstIndex(where: { $0.from == "prepare" && $0.to == "checks" }),
              !base.nodes.contains(where: { $0.id.hasPrefix("release-check") }) else { return base }
        var workflow = base
        let ids = mobile.map { "release-check-\($0.id)" }
        for (component, id) in zip(mobile, ids) {
            workflow.nodes.append(WorkflowNode(id: id, kind: .agent, title: "Release check: \(component.id)",
                                               role: "release-manager", prompt: releaseCheckPrompt, component: component.id))
        }
        workflow.edges[link].to = ids[0]
        for (index, id) in ids.enumerated() {
            workflow.edges.append(WorkflowEdge(from: id, to: "gate", when: "escalate", label: "no-go"))
            workflow.edges.append(WorkflowEdge(from: id, to: index + 1 < ids.count ? ids[index + 1] : "checks", when: "pass"))
        }
        if workflow.description.isEmpty == false, !workflow.description.contains("release check") {
            workflow.description += " Mobile components get the toolkit's release check first."
        }
        for index in workflow.nodes.indices { workflow.nodes[index].x = nil; workflow.nodes[index].y = nil }
        return workflow
    }
}

/// Packs from Claude's official plugin marketplace, when it's installed: frontend-design, a skill for distinctive,
/// production-grade interfaces, for web, dashboard and desktop components.
enum OfficialPlugins {
    static let uiKinds: Set<String> = ["web", "dashboard", "desktop"]

    /// The marketplace's folder, in the Claude account AgentBoard uses, else in the default one.
    static var folder: URL? {
        let accounts = [ClaudeAccounts.configFolder(for: ClaudeAccounts.selected), NSHomeDirectory() + "/.claude"]
        return accounts.lazy
            .map { URL(fileURLWithPath: $0).appendingPathComponent("plugins/marketplaces/claude-plugins-official") }
            .first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("plugins").path) }
    }

    static var frontendDesign: NamedValue? {
        guard let plugin = folder?.appendingPathComponent("plugins/frontend-design"),
              FileManager.default.fileExists(atPath: plugin.appendingPathComponent("skills").path) else { return nil }
        return NamedValue(name: "frontend-design", value: (plugin.path as NSString).abbreviatingWithTildeInPath)
    }

    /// Adds frontend-design to a project with a user interface (web, dashboard, desktop), and gives those components it.
    static func add(_ pack: NamedValue?, to config: inout ProjectConfig) {
        guard let pack, config.components.contains(where: { uiKinds.contains($0.kind) }) else { return }
        if let index = config.packs.firstIndex(where: { $0.name == pack.name }) {
            config.packs[index].value = pack.value
        } else {
            config.packs.append(pack)
        }
        for index in config.components.indices where uiKinds.contains(config.components[index].kind) && !config.components[index].packs.contains(pack.name) {
            config.components[index].packs.append(pack.name)
        }
    }
}
