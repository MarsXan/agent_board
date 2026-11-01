import Foundation

struct WorkflowError: LocalizedError {
    let errorDescription: String?
    /// The project folder needs `git init` before runs can make branches.
    var needsGit = false

    init(_ message: String, needsGit: Bool = false) {
        errorDescription = message
        self.needsGit = needsGit
    }
}

/// The open project's `.agentboard/` contents, and the runs working through them.
@MainActor
final class ProjectWorkspace: ObservableObject {
    let root: URL
    let files: ProjectFiles
    @Published private(set) var config: ProjectConfig
    @Published private(set) var roles: [AgentRole]
    @Published private(set) var workflows: [WorkflowDefinition]
    @Published private(set) var items: [WorkItem]
    /// Files that couldn't be read.
    @Published private(set) var problems: [String]
    private(set) var runs: RunCoordinator!

    private init(root: URL, contents: ProjectFiles.Contents) {
        self.root = root
        files = ProjectFiles(root: root)
        config = contents.config
        roles = contents.roles
        workflows = contents.workflows
        items = contents.items
        problems = contents.problems
        runs = RunCoordinator(workspace: self)
    }

    /// Why the last `open` found an `.agentboard/` it couldn't read.
    private(set) static var openFailure: String?

    /// The workspace for a folder that has `.agentboard/`, or nil.
    static func open(_ path: String) -> ProjectWorkspace? {
        openFailure = nil
        let files = ProjectFiles(root: URL(fileURLWithPath: path))
        guard files.exists else { return nil }
        do {
            let workspace = ProjectWorkspace(root: files.root, contents: try files.load())
            if !workspace.problems.isEmpty {
                Log.warning("Some files in \(files.folder.path) couldn't be read: \(workspace.problems.joined(separator: "; "))")
            }
            return workspace
        } catch {
            Log.error("Couldn't read the workflows in \(files.folder.path)", error)
            openFailure = "Couldn't read the workflows in \((files.folder.path as NSString).abbreviatingWithTildeInPath): \(error.localizedDescription)"
            return nil
        }
    }

    static func setUp(_ path: String) throws -> ProjectWorkspace {
        let files = ProjectFiles(root: URL(fileURLWithPath: path))
        let isNew = !files.exists
        var contents = try files.setUp(name: files.root.lastPathComponent)
        if isNew, let detailed = detailMobileStacks(contents.config, root: files.root) {
            try files.save(detailed)
            contents.config = detailed
        }
        return ProjectWorkspace(root: files.root, contents: contents)
    }

    /// Adds what mobile-coding-agents' `mobile detect` finds (SDK and OS versions, libraries) to each mobile
    /// component's stack. Nil when the toolkit isn't installed or there's nothing to add.
    private static func detailMobileStacks(_ config: ProjectConfig, root: URL) -> ProjectConfig? {
        guard let toolkit = MobileToolkit.installedFolder, config.components.contains(where: { MobileToolkit.isMobile($0.kind) }) else {
            return nil
        }
        let mobile = toolkit.appendingPathComponent("core/bin/mobile").path
        var detailed = config
        for index in detailed.components.indices where MobileToolkit.isMobile(detailed.components[index].kind) {
            let folder = root.appendingPathComponent(detailed.components[index].path).standardizedFileURL.path
            let result = ProcessRunner.run(mobile, ["detect", "--json", "--root", folder], in: folder,
                                           environment: AgentLauncher.baseEnvironment(), timeout: 30)
            guard result.succeeded, let data = result.output.data(using: .utf8),
                  let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let facts = MobileToolkit.stackFacts(fromDetect: report, kind: detailed.components[index].kind)
            guard !facts.isEmpty else { continue }
            let stack = detailed.components[index].stack
            detailed.components[index].stack = ([stack].filter { !$0.isEmpty } + facts).joined(separator: ", ")
        }
        return detailed == config ? nil : detailed
    }

    func reload() {
        guard let contents = Log.attempt("Couldn't reload \(files.folder.path)", { try files.load() }) else { return }
        config = contents.config
        roles = contents.roles
        workflows = contents.workflows
        items = contents.items
        problems = contents.problems
    }

    // MARK: Lookups

    func role(_ name: String?) -> AgentRole? {
        guard let name else { return nil }
        return roles.first { $0.name == name }
    }

    func workflow(_ id: String?) -> WorkflowDefinition? {
        guard let id else { return nil }
        return workflows.first { $0.id == id }
    }

    /// The item's own workflow, or the first one that lists its kind.
    func workflow(for item: WorkItem) -> WorkflowDefinition? {
        workflow(item.workflow) ?? workflows.first { $0.forKinds.contains(item.kind) }
    }

    func item(_ id: String?) -> WorkItem? {
        guard let id else { return nil }
        return items.first { $0.id == id }
    }

    /// The project folder and each component's folder, which may be in other repositories or not exist yet.
    var folders: [String] {
        let paths = [root] + config.components.map { root.appendingPathComponent($0.path) }
        var seen = Set<String>()
        return paths.map { $0.standardizedFileURL.resolvingSymlinksInPath().path }.filter { seen.insert($0).inserted }
    }

    /// Folders runs can't branch in yet: ones in no repository, and repositories with no commits.
    var foldersNeedingGit: [String] {
        var seen = Set<String>()
        return folders.compactMap { folder -> String? in
            guard let repo = RunGit.repositoryRoot(of: folder) else { return folder }
            return RunGit.hasCommits(repo) ? nil : repo
        }.filter { seen.insert($0).inserted }
    }

    /// Makes each folder a repository with a first commit, off the main thread since staging can take a while.
    func initializeGit(_ folders: [String], completion: @escaping (Error?) -> Void) {
        let main = config.main
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: Error?
            for folder in folders where failure == nil {
                do { try RunGit.initialize(folder, main: main) } catch { failure = error }
            }
            DispatchQueue.main.async { completion(failure) }
        }
    }

    // MARK: Changes

    @discardableResult
    /// `created` keeps a backlog in its planned order: items written in the same second would otherwise tie, and
    /// fall back to the order of their ids.
    func addItem(kind: ItemKind, title: String, body: String = "", priority: ItemPriority = .medium, size: ItemSize? = nil,
                 components: [String] = [], parent: String? = nil, workflow: String? = nil, created: Date? = nil) throws -> WorkItem {
        var item = WorkItem(id: ProjectFiles.newItemID(title: title, existing: Set(items.map(\.id))), kind: kind, title: title)
        item.body = body
        item.priority = priority
        item.size = size
        item.components = components
        item.parent = parent
        item.workflow = workflow
        if let created { item.created = created }
        try files.save(item)
        items.append(item)
        return item
    }

    func save(_ item: WorkItem) throws {
        try files.save(item)
        if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = item } else { items.append(item) }
    }

    func withBacklog(_ ids: Set<String>) -> Set<String> {
        WorkItem.withBacklog(ids, in: items)
    }

    /// Deletes the items and their backlog items, and stops and forgets their runs.
    func deleteItems(_ ids: Set<String>) throws {
        var deleted = Set<String>()
        defer {
            // Items go first, so a backlog run that loses one moves on to the rest instead of starting it.
            items.removeAll { deleted.contains($0.id) }
            runs.forget(items: deleted)
        }
        for id in withBacklog(ids) {
            try files.deleteItem(id)
            deleted.insert(id)
        }
    }

    func save(_ role: AgentRole, replacing oldName: String? = nil) throws {
        if let oldName, oldName != role.name { try files.deleteRole(oldName) }
        try files.save(role)
        roles.removeAll { $0.name == role.name || $0.name == oldName }
        roles.append(role)
        roles.sort { $0.name < $1.name }
    }

    func deleteRole(_ name: String) throws {
        try files.deleteRole(name)
        roles.removeAll { $0.name == name }
    }

    func save(_ workflow: WorkflowDefinition, replacing oldID: String? = nil) throws {
        if let oldID, oldID != workflow.id { try files.deleteWorkflow(oldID) }
        try files.save(workflow)
        workflows.removeAll { $0.id == workflow.id || $0.id == oldID }
        workflows.append(workflow)
        workflows.sort { $0.id < $1.id }
    }

    func deleteWorkflow(_ id: String) throws {
        try files.deleteWorkflow(id)
        workflows.removeAll { $0.id == id }
    }

    func save(_ config: ProjectConfig) throws {
        try files.save(config)
        self.config = config
    }

    /// Adds release checks for mobile components to a release workflow that's still the built-in one.
    /// Returns true when it did.
    @discardableResult
    func addMobileReleaseChecks() throws -> Bool {
        guard let release = try files.addMobileReleaseChecks(config, current: workflow("release")) else { return false }
        workflows.removeAll { $0.id == release.id }
        workflows.append(release)
        workflows.sort { $0.id < $1.id }
        return true
    }

    /// Writes a design into the project: its components and defaults (keeping packs and the merge policy),
    /// its agents and workflows, and an idea item with the proposed backlog under it.
    @discardableResult
    func apply(_ proposal: DesignProposal, idea: String) throws -> WorkItem {
        var merged = config
        merged.name = proposal.config.name
        merged.idea = proposal.config.idea.isEmpty ? idea : proposal.config.idea
        let proposed = Set(proposal.config.components.map(\.id))
        merged.components = proposal.config.components + config.components.filter { !proposed.contains($0.id) }
        merged.defaults.model = proposal.config.defaults.model ?? merged.defaults.model
        merged.defaults.effort = proposal.config.defaults.effort ?? merged.defaults.effort
        merged.humanReviewPaths = Array(Set(config.humanReviewPaths + proposal.config.humanReviewPaths)).sorted()
        if let toolkit = MobileToolkit.installedFolder, merged.components.contains(where: { MobileToolkit.isMobile($0.kind) }),
           !merged.packs.contains(where: { $0.name == "mobile-core" }) {
            MobileToolkit.add(MobileToolkit.packs(in: toolkit), to: &merged)
        }
        MobileToolkit.assignPacks(&merged)
        OfficialPlugins.add(OfficialPlugins.frontendDesign, to: &merged)
        try save(merged)
        for role in proposal.roles { try save(role) }
        for workflow in proposal.workflows { try save(workflow) }
        let title = WorkItem.title(from: idea)
        let item = try addItem(kind: .idea, title: title.isEmpty ? merged.name : title, body: idea)
        let start = Date()
        let backlog = try proposal.backlog.enumerated().map { index, entry in
            try addItem(kind: entry.kind, title: entry.title, body: entry.body, priority: entry.priority, size: entry.size,
                        components: entry.components, parent: item.id, created: start.addingTimeInterval(Double(index + 1)))
        }
        let dependencies = Backlog.dependencies(of: proposal.backlog, ids: backlog.map(\.id), existing: [])
        for (var child, needs) in zip(backlog, dependencies) where !needs.isEmpty {
            child.dependsOn = needs
            try save(child)
        }
        return item
    }

    /// A small idea, built in one go with no designer: the Quick build workflow (added when the project lacks it,
    /// with its agents) and an idea item that runs it. The builder decides the details, and the first checks find the
    /// components it made.
    func startQuick(idea: String, parts: [String], stack: String) throws -> WorkItem {
        if workflow("quick") == nil, let quick = BuiltInWorkflows.all.first(where: { $0.id == "quick" }) {
            try save(quick)
        }
        for name in ["builder", "code-reviewer", "merge-resolver"] where role(name) == nil {
            if let builtIn = BuiltInRoles.role(name) { try save(builtIn) }
        }
        if config.idea.isEmpty {
            var updated = config
            updated.idea = idea
            try save(updated)
        }
        var body = idea
        if !parts.isEmpty { body += "\n\nIt needs: " + parts.joined(separator: ", ") + "." }
        if !stack.isEmpty { body += "\n\nStack: " + stack }
        let title = WorkItem.title(from: idea)
        return try addItem(kind: .idea, title: title.isEmpty ? config.name : title, body: body, size: .small, workflow: "quick")
    }

    /// What a run built, for a project that had no components (a small idea built from nothing): saved with their
    /// checks and the knowledge packs that go with them, as a design would have set them.
    func adoptComponents(_ found: [ProjectComponent]) throws {
        var updated = config
        updated.components = found
        if let toolkit = MobileToolkit.installedFolder, found.contains(where: { MobileToolkit.isMobile($0.kind) }),
           !updated.packs.contains(where: { $0.name == "mobile-core" }) {
            MobileToolkit.add(MobileToolkit.packs(in: toolkit), to: &updated)
        }
        MobileToolkit.assignPacks(&updated)
        OfficialPlugins.add(OfficialPlugins.frontendDesign, to: &updated)
        try save(updated)
    }

    /// Replaces built-in workflows and agents that were never edited with their current versions, and adds the
    /// built-in agents the workflows use that the project doesn't have. Returns the files it wrote.
    @discardableResult
    func upgradeBuiltIns() -> [String] {
        let upgrades = BuiltInHistory.upgrades(workflows: workflows, roles: roles)
        var written: [String] = []
        for workflow in upgrades.workflows {
            if Log.attempt("Couldn't update the built-in workflow \(workflow.id)", { try save(workflow) }) != nil {
                written.append("workflows/\(workflow.id).yml")
            }
        }
        for role in upgrades.roles {
            if Log.attempt("Couldn't write the built-in agent \(role.name)", { try save(role) }) != nil {
                written.append("agents/\(role.name).md")
            }
        }
        if !written.isEmpty { Log.info("Updated built-in files in \(files.folder.path): \(written.joined(separator: ", "))") }
        return written
    }
}
