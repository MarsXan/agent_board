import SwiftUI
import UniformTypeIdentifiers

/// The team: every agent the workflows can use, with its model, effort, permissions, tools and prompt.
struct AgentsView: View {
    @ObservedObject var workspace: ProjectWorkspace
    @ObservedObject var board: BoardController
    @State private var draft: AgentRole?
    @State private var originalName: String?
    @State private var showingProject = false
    @State private var query = ""

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                header
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], spacing: 12) {
                        ForEach(filtered) { role in
                            Button { open(role) } label: {
                                RoleCard(role: role, config: workspace.config, usedIn: usedIn(role.name).count,
                                         isSelected: originalName == role.name)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(role.title)
                        }
                    }
                }
            }
            .padding(20)
            if draft != nil {
                Divider()
                RoleEditor(role: Binding(get: { draft ?? AgentRole(name: "agent") }, set: { draft = $0 }),
                           workspace: workspace, usedIn: usedIn(originalName ?? ""), isNew: originalName == nil,
                           save: save, duplicate: duplicate, delete: delete, close: { draft = nil; originalName = nil })
                    .frame(width: 460)
            }
        }
        .sheet(isPresented: $showingProject) {
            ProjectSettingsSheet(workspace: workspace, board: board)
        }
        .onAppear(perform: openFocused)
        .onChange(of: board.focusRole) { _, _ in openFocused() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Agents").font(.system(size: 20, weight: .semibold))
                Text("\(workspace.roles.count) agents · defaults: \(workspace.config.defaults.model ?? "default"), \(workspace.config.defaults.effort ?? "default") effort, \(workspace.config.defaults.permission ?? "default") permissions")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            TextField("Search", text: $query).textFieldStyle(.roundedBorder).frame(width: 180)
            Button { showingProject = true } label: { Label("Project settings", systemImage: "gearshape") }
                .buttonStyle(ChipButtonStyle())
            Button(action: importAgents) { Label("Import…", systemImage: "square.and.arrow.down") }
                .buttonStyle(ChipButtonStyle())
                .help("Import Claude Code agent files, for example from ~/.claude/agents or mobile-coding-agents")
            if !packAgents.isEmpty {
                Button(action: importPackAgents) { Label("Pack agents (\(packAgents.count))", systemImage: "shippingbox") }
                    .buttonStyle(ChipButtonStyle())
                    .help("Add the agents your packs ship: " + packAgents.map(\.name).joined(separator: ", "))
            }
            Button {
                draft = AgentRole(name: "new-agent", description: "", prompt: "You …")
                originalName = nil
            } label: { Label("New agent", systemImage: "plus") }
                .buttonStyle(ChipButtonStyle())
        }
    }

    private var filtered: [AgentRole] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return workspace.roles.filter { needle.isEmpty || $0.name.contains(needle) || $0.description.lowercased().contains(needle) }
    }

    private func usedIn(_ name: String) -> [String] {
        workspace.workflows.filter { $0.nodes.contains { $0.role == name } }.map(\.name)
    }

    private func open(_ role: AgentRole?) {
        guard let role else { return }
        draft = role
        originalName = role.name
    }

    private func openFocused() {
        guard let name = board.focusRole else { return }
        open(workspace.role(name))
        board.focusRole = nil
    }

    private func save() {
        guard var role = draft else { return }
        role.name = Slug.make(role.name, limit: 40)
        if role.name != originalName, workspace.role(role.name) != nil {
            board.showToast("An agent called \(role.name) already exists")
            return
        }
        do {
            try workspace.save(role, replacing: originalName)
            // Steps that used the old name follow the rename.
            if let old = originalName, old != role.name {
                for var workflow in workspace.workflows where workflow.nodes.contains(where: { $0.role == old }) {
                    for index in workflow.nodes.indices where workflow.nodes[index].role == old { workflow.nodes[index].role = role.name }
                    try workspace.save(workflow)
                }
            }
            draft = role
            originalName = role.name
            board.showToast("Saved \(role.title)")
        } catch {
            board.showError("Couldn't save: \(error.localizedDescription)")
        }
    }

    private func duplicate() {
        guard var role = draft else { return }
        var name = role.name + "-copy"
        var number = 2
        while workspace.role(name) != nil {
            name = "\(role.name)-copy-\(number)"
            number += 1
        }
        role.name = name
        draft = role
        originalName = nil
    }

    private func delete() {
        guard let name = originalName else {
            draft = nil
            return
        }
        let workflows = usedIn(name)
        let message = workflows.isEmpty ? "This deletes .agentboard/agents/\(name).md."
            : "\(workflows.joined(separator: ", ")) use\(workflows.count == 1 ? "s" : "") this agent; those steps will need another one."
        Prompts.confirm(in: board.window, title: "Delete \(AgentRole(name: name).title)?", message: message, confirm: "Delete") { confirmed in
            guard confirmed else { return }
            do {
                try workspace.deleteRole(name)
            } catch {
                board.showError("Couldn't delete \(name): \(error.localizedDescription)")
            }
            draft = nil
            originalName = nil
        }
    }

    /// Agents the project's packs ship that aren't in the roster yet.
    private var packAgents: [AgentRole] {
        workspace.config.packs.flatMap(KnowledgePacks.agents).filter { workspace.role($0.name) == nil }
    }

    private func importPackAgents() {
        let agents = packAgents
        let saved = agents.filter { agent in Log.attempt("Couldn't add the agent \(agent.name)") { try workspace.save(agent) } != nil }
        if saved.count < agents.count {
            board.showError("Added \(saved.count) of \(agents.count) agents; see the log (Help › Show Log) for why the rest failed")
        } else {
            board.showToast("Added \(saved.map(\.name).joined(separator: ", "))")
        }
    }

    private func importAgents() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/.claude/agents")
        panel.message = "Choose Claude Code agent files, or folders of them"
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        var files: [URL] = []
        for url in panel.urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
                while let file = enumerator?.nextObject() as? URL {
                    if file.pathExtension == "md" { files.append(file) }
                }
            } else {
                files.append(url)
            }
        }
        var imported = 0
        var skipped: [String] = []
        for file in files {
            guard let text = Log.attempt("Couldn't read \(file.path)", { try String(contentsOf: file, encoding: .utf8) }),
                  var role = Log.attempt("Couldn't import \(file.path)", { try RoleCodec.decode(text, fileName: file.lastPathComponent) }) else {
                skipped.append(file.lastPathComponent)
                continue
            }
            if workspace.role(role.name) != nil { role.name += "-imported" }
            if Log.attempt("Couldn't save the imported agent \(role.name)", { try workspace.save(role) }) != nil { imported += 1 }
        }
        board.showToast("Imported \(imported) agent\(imported == 1 ? "" : "s")" + (skipped.isEmpty ? "" : "; skipped \(skipped.joined(separator: ", ")) (no front matter)"))
    }
}

struct RoleCard: View {
    let role: AgentRole
    let config: ProjectConfig
    let usedIn: Int
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(Color(nsColor: role.color.flatMap(WorkflowNodeCard.color(named:)) ?? Theme.working)).frame(width: 9, height: 9)
                Text(role.title).font(.system(size: 13, weight: .semibold))
                Spacer()
                if usedIn > 0 { Text("in \(usedIn) workflow\(usedIn == 1 ? "" : "s")").font(.system(size: 10)).foregroundStyle(.secondary) }
            }
            Text(role.description.isEmpty ? "No description" : role.description)
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2).frame(maxWidth: .infinity, minHeight: 28, alignment: .topLeading)
            HStack(spacing: 5) {
                Badge(text: role.model ?? "\(config.defaults.model ?? "default")*", color: Color(nsColor: Theme.accent))
                Badge(text: role.effort ?? "\(config.defaults.effort ?? "default")*")
                Badge(text: role.isReadOnly ? "read-only" : "edits", color: role.isReadOnly ? Color(nsColor: Theme.done) : Color(nsColor: Theme.working))
                if !role.packs.isEmpty { Badge(text: "\(role.packs.count) pack\(role.packs.count == 1 ? "" : "s")") }
            }
            Text(role.verdicts.joined(separator: " · ")).font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(isSelected ? 0.11 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isSelected ? Color(nsColor: Theme.accent) : Color.white.opacity(0.06)))
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }
}

struct RoleEditor: View {
    @Binding var role: AgentRole
    @ObservedObject var workspace: ProjectWorkspace
    let usedIn: [String]
    let isNew: Bool
    let save: () -> Void
    let duplicate: () -> Void
    let delete: () -> Void
    let close: () -> Void

    private static let readOnly = ["Read", "Grep", "Glob", "Bash"]
    private static let colors = ["blue", "purple", "pink", "red", "orange", "yellow", "green", "teal", "gray"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Text(isNew ? "New agent" : role.title).font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                labeled("Name (the file name)") { TextField("name", text: $role.name) }
                labeled("Description") {
                    TextField("When workflows should use it", text: $role.description, axis: .vertical).lineLimit(2...3)
                }
                SettingPicker(title: "Model", options: AgentSettings.models, value: $role.model, inherited: workspace.config.defaults.model)
                SettingPicker(title: "Effort", options: AgentSettings.efforts, value: $role.effort, inherited: workspace.config.defaults.effort)
                Picker("Permissions", selection: Binding(get: { role.permission ?? "" }, set: { role.permission = $0.isEmpty ? nil : $0 })) {
                    Text("Project default (\(workspace.config.defaults.permission ?? "default"))").tag("")
                    ForEach(AgentSettings.permissions, id: \.self) { mode in
                        Text(mode == "bypassPermissions" ? "bypassPermissions (no checks)" : mode).tag(mode)
                    }
                }
                labeled("Tools") {
                    Picker("Tools", selection: toolSet) {
                        Text("All of Claude Code's tools").tag("all")
                        Text("Read-only: Read, Grep, Glob, Bash").tag("read")
                        Text("Custom").tag("custom")
                    }
                    .labelsHidden()
                    if toolSet.wrappedValue == "custom" {
                        TextField("Read, Grep, Glob, Edit, Write, Bash", text: Binding(get: { (role.tools ?? []).joined(separator: ", ") }, set: { value in
                            role.tools = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        }))
                    }
                    Text("Claude Code enforces this list: a read-only agent can't edit files with its tools.")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                labeled("Knowledge packs") {
                    if workspace.config.packs.isEmpty {
                        Text("No packs yet. Add Claude Code plugin folders, such as mobile-coding-agents, in Project settings.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        FlexibleRow(items: workspace.config.packs.map(\.name)) { pack in
                            Toggle(pack, isOn: Binding(get: { role.packs.contains(pack) }, set: { on in
                                role.packs.removeAll { $0 == pack }
                                if on { role.packs.append(pack) }
                            }))
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11))
                        }
                    }
                }
                labeled("Verdicts it can give") {
                    TextField("pass, changes, escalate", text: Binding(get: { role.verdicts.joined(separator: ", ") }, set: { value in
                        role.verdicts = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
                    }))
                    Text("Workflow edges route on these. Success words are pass, approve, approved and confirmed.")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Picker("Color", selection: Binding(get: { role.color ?? "" }, set: { role.color = $0.isEmpty ? nil : $0 })) {
                    Text("Default").tag("")
                    ForEach(Self.colors, id: \.self) { Text($0.capitalized).tag($0) }
                }
                labeled("Instructions (its system prompt)") {
                    TextEditor(text: $role.prompt)
                        .font(.system(size: 12))
                        .frame(minHeight: 260)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.12)))
                }
                if !usedIn.isEmpty {
                    Text("Used in: \(usedIn.joined(separator: ", "))").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Delete", role: .destructive, action: delete)
                    Button("Duplicate", action: duplicate).disabled(isNew)
                    Spacer()
                    Button("Save", action: save).keyboardShortcut("s").disabled(role.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(18)
        }
    }

    private var toolSet: Binding<String> {
        Binding(get: {
            guard let tools = role.tools else { return "all" }
            return Set(tools) == Set(Self.readOnly) ? "read" : "custom"
        }, set: { value in
            switch value {
            case "all": role.tools = nil
            case "read": role.tools = Self.readOnly
            default: role.tools = role.tools ?? Self.readOnly
            }
        })
    }

    private func labeled<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            content()
        }
    }
}

/// `.agentboard/project.yml`: components and their checks, defaults for every agent, merges, packs.
struct ProjectSettingsSheet: View {
    @ObservedObject var workspace: ProjectWorkspace
    let board: BoardController
    @Environment(\.dismiss) private var dismiss
    @State private var config: ProjectConfig

    init(workspace: ProjectWorkspace, board: BoardController) {
        self.workspace = workspace
        self.board = board
        _config = State(initialValue: workspace.config)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Project settings").font(.title3.weight(.semibold))
                Spacer()
                Text(".agentboard/project.yml").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
            .padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    general
                    defaults
                    components
                    packs
                    leanAgents
                }
                .padding(18)
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        try workspace.save(config)
                        workspace.runs.autopilotChanged()
                        if try workspace.addMobileReleaseChecks() {
                            board.showToast("The release workflow now runs the mobile release check first")
                        }
                        dismiss()
                    } catch {
                        board.showError("Couldn't save: \(error.localizedDescription)")
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 720, height: 680)
    }

    private var general: some View {
        section("Project") {
            TextField("Name", text: $config.name)
            TextField("The idea, in a sentence or two", text: $config.idea, axis: .vertical).lineLimit(2...4)
            HStack {
                Picker("Merges", selection: $config.merge) {
                    Text("Pull request with a GitHub remote, else local").tag(MergePolicy.auto)
                    Text("Always a pull request").tag(MergePolicy.pullRequest)
                    Text("Always a local merge").tag(MergePolicy.localMerge)
                }
                TextField("Main branch", text: $config.main).frame(width: 120)
            }
            Stepper("Consoles running at once: \(config.concurrency)", value: $config.concurrency, in: 1...24)
            Toggle("Autopilot: gates approve themselves when every step before them passed", isOn: $config.autopilot)
                .help("An escalation, a loop out of rounds, failing checks or files that need your approval still ask you.")
            VStack(alignment: .leading, spacing: 4) {
                Text("Paths that always need your approval before a merge, one per line").font(.system(size: 11)).foregroundStyle(.secondary)
                TextEditor(text: Binding(get: { config.humanReviewPaths.joined(separator: "\n") }, set: { value in
                    config.humanReviewPaths = value.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                }))
                .font(.system(size: 11, design: .monospaced))
                .frame(height: 70)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.12)))
            }
        }
    }

    private var defaults: some View {
        section("Defaults for every agent") {
            SettingPicker(title: "Model", options: AgentSettings.models, value: $config.defaults.model, inherited: "Claude Code's")
            SettingPicker(title: "Effort", options: AgentSettings.efforts, value: $config.defaults.effort, inherited: "Claude Code's")
            Picker("Permissions", selection: Binding(get: { config.defaults.permission ?? "" }, set: { config.defaults.permission = $0.isEmpty ? nil : $0 })) {
                Text("Claude Code's default").tag("")
                ForEach(AgentSettings.permissions, id: \.self) { Text($0).tag($0) }
            }
            Text("Agents and steps override these. auto keeps agents moving without stopping for routine commands.")
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

    private var components: some View {
        section("Components") {
            ForEach($config.components) { $component in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        TextField("id", text: $component.id).frame(width: 120)
                        Picker("Kind", selection: $component.kind) {
                            ForEach(ProjectComponent.kinds, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 150)
                        TextField("path", text: $component.path)
                        Button(role: .destructive) { config.components.removeAll { $0.id == component.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                    TextField("Stack, like NestJS, Postgres", text: $component.stack)
                    TextField("Checks, like test: pnpm test; lint: pnpm lint", text: Binding(get: {
                        component.checks.map { "\($0.name): \($0.value)" }.joined(separator: "; ")
                    }, set: { value in
                        component.checks = value.split(separator: ";").compactMap { pair in
                            let parts = pair.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                            return parts.count == 2 && !parts[1].isEmpty ? NamedValue(name: parts[0], value: parts[1]) : nil
                        }
                    }))
                    .font(.system(size: 11, design: .monospaced))
                    if !config.packs.isEmpty {
                        FlexibleRow(items: config.packs.map(\.name)) { pack in
                            Toggle(pack, isOn: Binding(get: { component.packs.contains(pack) }, set: { on in
                                component.packs.removeAll { $0 == pack }
                                if on { component.packs.append(pack) }
                            }))
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11))
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04)))
            }
            HStack {
                Button("Add Component") {
                    config.components.append(ProjectComponent(id: "component-\(config.components.count + 1)", kind: "backend", path: "."))
                }
                Button("Detect") {
                    let found = ComponentDetector.detect(in: workspace.root)
                    let known = Set(config.components.map(\.id))
                    config.components += found.filter { !known.contains($0.id) }
                    board.showToast(found.isEmpty ? "Found no components" : "Found \(found.map(\.id).joined(separator: ", "))")
                }
                .help("Look for package.json, pubspec.yaml, Gradle, Xcode, Go, Cargo and Python projects")
            }
        }
    }

    /// Which of your account's plugins and MCP servers workflow agents keep.
    private var leanAgents: some View {
        let folder = ClaudeAccounts.configFolder(for: ClaudeAccounts.selected)
        let plugins = LeanAgents.enabledPlugins(inSettings: FileManager.default.contents(atPath: folder + "/settings.json"))
            .filter { ($0.value as? Bool) == true }.keys.map { String($0.split(separator: "@").first ?? "") }.sorted()
        let servers = (Array(LeanAgents.accountServers(inConfig: FileManager.default.contents(atPath: LeanAgents.accountConfigFile(configFolder: folder))).keys)
            + Array(LeanAgents.accountServers(inConfig: FileManager.default.contents(atPath: workspace.root.path + "/.mcp.json")).keys)).sorted()
        return section("Workflow agents") {
            Text("Agents in workflows start without your Claude account's plugins and MCP servers: they start faster and every request is smaller. Name the ones they need, separated by commas, or all.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            TextField("Plugins to keep", text: Binding(get: { config.agentPlugins.joined(separator: ", ") }, set: { value in
                config.agentPlugins = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }))
            Text(plugins.isEmpty ? "Your account has no plugins switched on." : "Your plugins: " + plugins.joined(separator: ", "))
                .font(.system(size: 10)).foregroundStyle(.tertiary)
            TextField("MCP servers to keep", text: Binding(get: { config.agentMCP.joined(separator: ", ") }, set: { value in
                config.agentMCP = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }))
            Text(servers.isEmpty ? "No MCP servers of your own or in this project's .mcp.json (plugins' servers go with their plugins)."
                                 : "MCP servers: " + servers.joined(separator: ", ") + " (plugins' servers go with their plugins)")
                .font(.system(size: 10)).foregroundStyle(.tertiary)
        }
    }

    private var packs: some View {
        section("Knowledge packs") {
            Text("Claude Code plugin folders. A step loads the packs of its agent and of the component it works in.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            ForEach($config.packs) { $pack in
                HStack {
                    TextField("name", text: $pack.name).frame(width: 150)
                    TextField("folder", text: $pack.value).font(.system(size: 11, design: .monospaced))
                    Button(role: .destructive) { config.packs.removeAll { $0.name == pack.name } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                }
            }
            HStack {
                Button("Add Pack…") {
                    guard let folder = chooseFolder("Choose a Claude Code plugin folder") else { return }
                    addPack(name: Slug.make(folder.lastPathComponent), path: folder.path)
                }
                Button(MobileToolkit.installedFolder == nil ? "Add mobile-coding-agents…" : "Add mobile-coding-agents") {
                    if let installed = MobileToolkit.installedFolder {
                        addToolkit(installed)
                    } else if let folder = chooseFolder("Choose your mobile-coding-agents checkout") {
                        addToolkit(folder)
                    }
                }
                .help("Adds the core pack and every platform pack in the toolkit"
                      + (MobileToolkit.installedFolder.map { " installed at \(($0.path as NSString).abbreviatingWithTildeInPath)" } ?? "")
                      + ", and gives each mobile component its own")
            }
        }
    }

    private func addPack(name: String, path: String) {
        let display = (path as NSString).abbreviatingWithTildeInPath
        if let index = config.packs.firstIndex(where: { $0.name == name }) {
            config.packs[index].value = display
        } else {
            config.packs.append(NamedValue(name: name, value: display))
        }
    }

    /// Every subfolder with a `.claude-plugin/plugin.json` becomes a pack named "mobile-<folder>", and mobile
    /// components get the core pack and their platform's.
    private func addToolkit(_ folder: URL) {
        let packs = MobileToolkit.packs(in: folder)
        MobileToolkit.add(packs, to: &config)
        board.showToast(packs.isEmpty ? "No plugin folders found there" : "Added \(packs.map(\.name).joined(separator: ", "))")
    }

    private func chooseFolder(_ message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold))
            content()
        }
    }
}
