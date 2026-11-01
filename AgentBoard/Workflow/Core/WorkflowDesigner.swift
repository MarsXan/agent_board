import Foundation

/// What the person asked the designer for.
struct DesignRequest {
    var projectName: String
    var idea: String
    /// Component kinds the product needs, such as backend, dashboard, devops.
    var parts: [String]
    var stack = ""
    /// prototype | product | critical
    var quality = "product"
    /// economy | balanced | best
    var budget = "balanced"
    /// medium | large: how much process the idea gets (a small one is built without a design).
    var scope = "large"
    /// Components already in the project folder.
    var existing: [ProjectComponent] = []
    /// mobile-coding-agents is installed or already in the project's packs.
    var mobileToolkit = false
    /// Other folders the product already has code in, which the designer may read.
    var repositories: [String] = []
}

/// The designer's proposal, turned into AgentBoard files and checked.
struct DesignProposal {
    var config: ProjectConfig
    var roles: [AgentRole]
    var workflows: [WorkflowDefinition]
    var backlog: [ProposedItem]
    var notes: String
    /// What had to be fixed so every workflow validates.
    var repairs: [String] = []
}

/// Designs a project's components, team and workflows from an idea, with a headless `claude -p` run
/// whose output is held to `schema`.
enum WorkflowDesigner {
    static let requiredWorkflows = ["idea", "feature", "bug", "chore", "release", "hotfix"]

    static var schema: String {
        let models = AgentSettings.models.map { "\"\($0)\"" }.joined(separator: ",")
        let efforts = AgentSettings.efforts.map { "\"\($0)\"" }.joined(separator: ",")
        let kinds = ItemKind.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        let nodeKinds = NodeKind.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        let componentKinds = ProjectComponent.kinds.map { "\"\($0)\"" }.joined(separator: ",")
        let actions = GitAction.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        return """
        {"type":"object","required":["project","roles","workflows","backlog","notes"],"properties":{
        "project":{"type":"object","required":["name","components","defaults"],"properties":{
          "name":{"type":"string"},"idea":{"type":"string"},
          "components":{"type":"array","items":{"type":"object","required":["id","kind","path","stack","checks"],"properties":{
            "id":{"type":"string"},"kind":{"type":"string","enum":[\(componentKinds)]},"path":{"type":"string"},"stack":{"type":"string"},
            "checks":{"type":"object","additionalProperties":{"type":"string"}}}}},
          "defaults":{"type":"object","properties":{"model":{"type":"string","enum":[\(models)]},"effort":{"type":"string","enum":[\(efforts)]}}},
          "humanReviewPaths":{"type":"array","items":{"type":"string"}}}},
        "roles":{"type":"array","items":{"type":"object","required":["name","description","model","effort","readOnly","verdicts","prompt"],"properties":{
          "name":{"type":"string"},"description":{"type":"string"},"model":{"type":"string","enum":[\(models)]},
          "effort":{"type":"string","enum":[\(efforts)]},"readOnly":{"type":"boolean"},
          "verdicts":{"type":"array","items":{"type":"string"}},"prompt":{"type":"string"}}}},
        "workflows":{"type":"array","items":{"type":"object","required":["id","name","for","start","nodes","edges"],"properties":{
          "id":{"type":"string"},"name":{"type":"string"},"description":{"type":"string"},
          "for":{"type":"array","items":{"type":"string","enum":[\(kinds)]}},"start":{"type":"string"},
          "nodes":{"type":"array","items":{"type":"object","required":["id","kind"],"properties":{
            "id":{"type":"string"},"kind":{"type":"string","enum":[\(nodeKinds)]},"title":{"type":"string"},"role":{"type":"string"},
            "component":{"type":"string"},"session":{"type":"string","enum":["fresh","resume"]},"prompt":{"type":"string"},
            "ask":{"type":"string"},"run":{"type":"array","items":{"type":"string"}},"action":{"type":"string","enum":[\(actions)]},
            "workflow":{"type":"string"},"parallel":{"type":"integer"},"wait":{"type":"string","enum":["all","any"]},
            "sizes":{"type":"array","items":{"type":"string","enum":["small","medium","large"]}},
            "outcome":{"type":"string","enum":["done","cancelled"]}}}},
          "edges":{"type":"array","items":{"type":"object","required":["from","to"],"properties":{
            "from":{"type":"string"},"to":{"type":"string"},"when":{"type":"string"},"max":{"type":"integer"},
            "exhausted":{"type":"string"},"label":{"type":"string"}}}}}}},
        "backlog":{"type":"array","items":{"type":"object","required":["kind","title","body","priority","components"],"properties":{
          "kind":{"type":"string","enum":[\(kinds)]},"title":{"type":"string"},"body":{"type":"string"},
          "priority":{"type":"string","enum":["low","medium","high","urgent"]},"components":{"type":"array","items":{"type":"string"}},
          "dependsOn":{"type":"array","items":{"type":"string"}},"size":{"type":"string","enum":["small","medium","large"]}}}},
        "notes":{"type":"string"}}}
        """
    }

    static func prompt(_ request: DesignRequest) -> String {
        let quality: String = switch request.quality {
        case "prototype": "prototype: move fast; one code review, checks, and a person approves merges only at milestones"
        case "critical": "critical: strict reviews on every change (security, data migrations, and the reviewers each part needs), tests before code, and a person approves every merge"
        default: "product: a spec, tests with the code, parallel reviews for what the change touches, an approver, and a person for escalations and risky paths"
        }
        let medium = request.scope == "medium"
        let budget: String = switch request.budget {
        case "economy": "economy: haiku and sonnet with low or medium effort; opus only for the architect and the approver"
        case "balanced" where medium: "balanced for an app this size: sonnet with medium effort for builders, reviewers and the spec; opus with high effort only for the planner; haiku with low effort for docs"
        case "best": "best: opus for builders and reviewers too, with high effort, and xhigh for architecture, security and the approver"
        default: "balanced: opus with high effort where mistakes are costly (spec, architecture, security, approver, hard fixes); sonnet with medium effort for builders and routine reviews; haiku with low effort for triage and docs"
        }
        let existing = request.existing.isEmpty
            ? "The project folder has no code yet; put each component in its own sub-folder (a monorepo)."
            : "The project folder already has: " + request.existing.map { "\($0.id) (\($0.kind) at \($0.path), \($0.stack))" }.joined(separator: "; ")
                + ". Keep their ids and paths, and read their files if you need to."
        let repositories = request.repositories.isEmpty ? "" : """

            These existing repositories belong to the product too, and you can read them: \
            \(request.repositories.map { "`\($0)`" }.joined(separator: ", ")). Their components are listed above with \
            paths relative to the project folder; keep those paths.
            """
        let mayBeMobile = request.parts.isEmpty || request.parts.contains(where: MobileToolkit.isMobile)
            || request.existing.contains { MobileToolkit.isMobile($0.kind) }
        let toolkit = request.mobileToolkit && mayBeMobile ? """

            The mobile-coding-agents toolkit is installed: mobile components load its core pack and their platform's \
            pack, and its `mobile` CLI is on PATH. Use `mobile verify --level test --platform <ios|android|flutter|\
            react-native|kotlin-multiplatform>` as a mobile component's test check, and in the release workflow give \
            each mobile component a release-manager step, with that component, that follows the pack's release-check \
            skill (skills/release-check/SKILL.md in the mobile-core pack) before the full checks.
            """ : ""
        let roles = BuiltInRoles.all.map { role in
            "- \(role.name) (\(role.model ?? "default"), \(role.effort ?? "default")\(role.isReadOnly ? ", read-only" : "")): \(role.description) Verdicts: \(role.verdicts.joined(separator: ", "))."
        }.joined(separator: "\n")
        let references = ["feature", "idea"].compactMap { id in BuiltInWorkflows.files.first { $0.id == id }?.text }.joined(separator: "\n\n")

        return """
        You are AgentBoard's workflow designer, an expert engineering lead. Design how a team of AI coding agents \
        (Claude Code sessions) will take this project from an idea to production, and then keep changing it safely and fast.

        ## The project
        Name: \(request.projectName)
        Idea: \(request.idea)
        Parts it needs: \(request.parts.isEmpty ? "decide from the idea" : request.parts.joined(separator: ", "))
        Stack hints: \(request.stack.isEmpty ? "choose proven, mainstream technology that fits the idea" : request.stack)
        Quality bar: \(quality)
        Model budget: \(budget)
        \(existing)\(repositories)\(toolkit)

        ## How AgentBoard works
        - A workflow is a graph of nodes and edges. Node kinds:
          - agent: runs a role in its own Claude Code session; its final message ends with a JSON verdict from the role's verdicts. `session: resume` continues the same session when a loop comes back; use it for builders and fixers.
          - join: waits for incoming branches (wait: all). Its edges use any(x) or all(x).
          - human: waits for the person. Verdicts: approved, rejected, sent-back.
          - check: runs commands; an empty `run` runs each component's checks. Verdicts: pass, fail.
          - git: action merge (follows the project's policy), pull-request, local-merge, commit or tag. Verdicts: pass, fail.
          - workflow: `workflow: children` runs the backlog items a planner created, `parallel` at a time.
          - end: outcome done or cancelled.
        - Edges have from, to, when (a verdict; a|b; ok for any success verdict; always; any(x) or all(x) after a join), \
        max (how often the edge may be taken) and exhausted (where to go after that). No `when` means ok, or always into a join. \
        After a node finishes, the first condition in edge order that matches wins, and every edge with that same condition \
        fires in parallel; so put escalation edges before change edges.
        - An agent step with a `component` is skipped (it passes at once, without a session) when the item lists the \
        components it touches and that one isn't among them. So give per-component builders and scoped reviewers their \
        component, and give every backlog item the components it touches; steps for untouched parts then cost nothing.
        - Every loop needs a max on one of its edges, or must pass through a human node.
        - A git merge step first brings the latest main into the run's branch and re-runs the checks when that \
        changed the code. Its verdicts are pass, fail (checks failed on the merged result) and conflict (main \
        conflicts with the branch; the merge is left in progress). Send conflict to a merge-resolver agent step \
        that goes back to the merge (with a max), and fail back to the builder or fixer.
        - Backlog items run several at a time (the workflow node's `parallel`), each on its own branch.
        - Items have a size: small, medium or large. An agent step with `sizes` runs only for those sizes and passes at \
        once for others, so small items skip the spec, most reviewers and the approver. Small items also run at medium \
        effort at most. Give every backlog item a size.
        - Success verdicts are pass, approve, approved and confirmed.
        - Roles have a kebab-case name, a description, a model, an effort, readOnly (true for reviewers and approvers), \
        verdicts, and a prompt: the role's system prompt with its expertise for this stack, the files it writes, and what \
        each verdict means. A role named like a built-in may leave prompt empty to keep the built-in prompt.

        ## Built-in roles you can reuse or tailor
        \(roles)

        ## Reference workflows (YAML here; your output is JSON with nodes as a list)
        \(references)

        ## What to produce
        1. project: name, idea, components (id, kind, path relative to the project folder, stack, and checks with real \
        commands for that stack, such as test, lint and build), defaults, and humanReviewPaths (payments, auth, migrations \
        and infrastructure paths for this stack).
        2. roles: every role your workflows use. Specialize builders per component when stacks differ (for example a \
        backend-builder for NestJS and a dashboard-builder for React). Add reviewers only for parts the project has: no UX \
        or UI reviewers without a user interface; API-contract, migration and performance reviewers for a backend; \
        infrastructure review for devops; accessibility and release checks for mobile; for realtime or multiplayer games, a \
        game-logic reviewer for fairness, cheating and server authority.
        3. workflows with these ids: \(medium ? mediumIdea : largeIdea), feature, bug (a failing test before the fix), \
        chore, release and hotfix. Shape each one to this project and the quality bar. Builders and fixers resume their \
        session. Reviews run in parallel into a join. Bound every loop. Agent steps that work on one component set \
        `component`.\(medium ? " " + mediumProcess : "")
        4. backlog: \(medium ? "3 to 6" : "6 to 15") items for the first milestone, ordered so foundations come first, each \
        small enough for one pull request, with acceptance criteria in the body. In dependsOn, name the earlier items (by \
        title) that must be merged before an item can start; leave it empty for items that can be built alongside others, \
        and keep chains short.
        5. notes: three to six sentences on the key choices.
        """
    }

    private static let largeIdea = "idea (PRD, then architecture with reviews, a backlog, a skeleton that passes its "
        + "checks, a merge, then the backlog through the feature workflow)"
    private static let mediumIdea = "idea (a one-page spec of what to build, for whom, and its acceptance criteria, with "
        + "no PRD, ADRs or separate architecture reviews; then a backlog, a skeleton that passes its checks, a merge, and "
        + "the backlog through the feature workflow)"
    private static let mediumProcess = "This is a medium-sized app, so keep the process light: every item gets its builder, "
        + "the checks and one code review; a spec step and any further reviewers run only for medium and large items "
        + "(`sizes`), an approver only for large ones, and no human gates between the idea's steps."

    /// Turns the designer's JSON into files, then makes every workflow valid: missing roles come from the
    /// built-ins, a workflow that still fails is replaced by the built-in one, and missing workflows are added.
    static func proposal(from object: [String: Any], request: DesignRequest) -> DesignProposal {
        let project = object["project"] as? [String: Any] ?? [:]
        var config = ProjectConfig(name: (project["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? request.projectName)
        config.idea = (project["idea"] as? String) ?? request.idea
        config.components = (project["components"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let id = entry["id"] as? String, !id.isEmpty else { return nil }
            let checks = (entry["checks"] as? [String: Any] ?? [:]).compactMap { name, command in
                (command as? String).map { NamedValue(name: name, value: $0) }
            }.sorted { order($0.name) < order($1.name) }
            return ProjectComponent(id: Slug.make(id), kind: entry["kind"] as? String ?? "backend", path: entry["path"] as? String ?? id,
                                    stack: entry["stack"] as? String ?? "", checks: checks)
        }
        if let defaults = project["defaults"] as? [String: Any] {
            config.defaults.model = defaults["model"] as? String ?? config.defaults.model
            config.defaults.effort = defaults["effort"] as? String ?? config.defaults.effort
        }
        config.humanReviewPaths = (project["humanReviewPaths"] as? [String]) ?? []

        var repairs: [String] = []
        var roles: [AgentRole] = (object["roles"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let rawName = entry["name"] as? String, !rawName.isEmpty else { return nil }
            let name = Slug.make(rawName)
            var role = BuiltInRoles.role(name) ?? AgentRole(name: name)
            role.description = (entry["description"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? role.description
            role.model = entry["model"] as? String ?? role.model
            role.effort = entry["effort"] as? String ?? role.effort
            if let readOnly = entry["readOnly"] as? Bool { role.tools = readOnly ? ["Read", "Grep", "Glob", "Bash"] : nil }
            let verdicts = (entry["verdicts"] as? [String] ?? []).map { $0.lowercased() }.filter { !$0.isEmpty }
            if !verdicts.isEmpty { role.verdicts = verdicts }
            if let prompt = entry["prompt"] as? String, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { role.prompt = prompt }
            if role.prompt.isEmpty { role.prompt = "You are the \(role.title). \(role.description)" }
            return role
        }
        roles = Dictionary(roles.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first }).values.sorted { $0.name < $1.name }

        var workflows: [WorkflowDefinition] = []
        for entry in object["workflows"] as? [[String: Any]] ?? [] {
            guard var workflow = workflow(from: entry) else { continue }
            // A step naming a role the designer didn't define: use the built-in, or the closest general one.
            for index in workflow.nodes.indices where workflow.nodes[index].kind == .agent {
                guard let name = workflow.nodes[index].role, !roles.contains(where: { $0.name == name }) else { continue }
                if let builtIn = BuiltInRoles.role(name) {
                    roles.append(builtIn)
                } else {
                    let fallback = name.contains("review") ? "code-reviewer" : name.contains("approv") ? "approver" : "builder"
                    if !roles.contains(where: { $0.name == fallback }), let builtIn = BuiltInRoles.role(fallback) { roles.append(builtIn) }
                    workflow.nodes[index].role = fallback
                    repairs.append("\(workflow.name): step \(workflow.nodes[index].id) used an undefined agent \"\(name)\"; it uses \(fallback) now")
                }
            }
            let errors = WorkflowValidator.validate(workflow, roles: roles, workflows: []).filter { $0.severity == .error }
            if let first = errors.first {
                if let builtIn = BuiltInWorkflows.all.first(where: { $0.id == workflow.id }) {
                    repairs.append("\(workflow.name) didn't validate (\(first.message)); using the built-in \(builtIn.name) workflow instead")
                    workflows.append(builtIn)
                } else {
                    repairs.append("Dropped \(workflow.name): \(first.message)")
                }
                continue
            }
            workflows.append(workflow)
        }
        for id in requiredWorkflows where !workflows.contains(where: { $0.id == id }) {
            if let builtIn = BuiltInWorkflows.all.first(where: { $0.id == id }) {
                workflows.append(builtIn)
                repairs.append("Added the built-in \(builtIn.name) workflow, which the design didn't include")
            }
        }
        // Built-in workflows bring their own agents.
        for workflow in workflows {
            for name in Set(workflow.nodes.compactMap(\.role)) where !roles.contains(where: { $0.name == name }) {
                if let builtIn = BuiltInRoles.role(name) { roles.append(builtIn) }
            }
        }

        let backlog: [ProposedItem] = (object["backlog"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let title = entry["title"] as? String, !title.isEmpty else { return nil }
            return ProposedItem(kind: (entry["kind"] as? String).flatMap(ItemKind.init(rawValue:)) ?? .feature, title: title,
                                body: entry["body"] as? String ?? "",
                                priority: (entry["priority"] as? String).flatMap(ItemPriority.init(rawValue:)) ?? .medium,
                                components: entry["components"] as? [String] ?? [],
                                dependsOn: entry["dependsOn"] as? [String] ?? [],
                                size: (entry["size"] as? String).flatMap(ItemSize.init(rawValue:)))
        }
        return DesignProposal(config: config, roles: roles.sorted { $0.name < $1.name }, workflows: workflows, backlog: backlog,
                              notes: object["notes"] as? String ?? "", repairs: repairs)
    }

    /// Components found in other repositories, with paths relative to the project folder. A repository's own
    /// root component is named after the repository, so ids don't clash.
    static func components(inRepositories repositories: [URL], from root: URL) -> [ProjectComponent] {
        repositories.flatMap { repository in
            let relative = relativePath(from: root, to: repository)
            return ComponentDetector.detect(in: repository).map { component in
                var moved = component
                if component.path == "." {
                    moved.id = Slug.make(repository.lastPathComponent)
                    moved.path = relative
                } else {
                    moved.path = relative == "." ? component.path : relative + "/" + component.path
                }
                return moved
            }
        }
    }

    /// "../game-server" for a folder next to the project.
    static func relativePath(from base: URL, to target: URL) -> String {
        let from = base.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let to = target.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let common = zip(from, to).prefix { $0 == $1 }.count
        let parts = Array(repeating: "..", count: from.count - common) + to[common...]
        return parts.isEmpty ? "." : parts.joined(separator: "/")
    }

    private static func order(_ check: String) -> Int {
        ["install", "setup", "bootstrap", "test", "lint", "typecheck", "build"].firstIndex(of: check) ?? 9
    }

    private static func workflow(from entry: [String: Any]) -> WorkflowDefinition? {
        guard let rawID = entry["id"] as? String, !rawID.isEmpty else { return nil }
        let nodes: [WorkflowNode] = (entry["nodes"] as? [[String: Any]] ?? []).compactMap { item in
            guard let id = item["id"] as? String, let kind = (item["kind"] as? String).flatMap(NodeKind.init(rawValue:)) else { return nil }
            var node = WorkflowNode(id: id, kind: kind)
            node.title = (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            node.role = (item["role"] as? String).map { Slug.make($0) }
            node.component = (item["component"] as? String).flatMap { $0.isEmpty ? nil : Slug.make($0) }
            node.session = (item["session"] as? String).flatMap(SessionMode.init(rawValue:)) ?? .fresh
            node.prompt = (item["prompt"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            node.ask = (item["ask"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            node.run = item["run"] as? [String] ?? []
            node.action = (item["action"] as? String).flatMap(GitAction.init(rawValue:)) ?? (kind == .git ? .merge : nil)
            node.workflow = item["workflow"] as? String
            node.parallel = item["parallel"] as? Int
            node.wait = (item["wait"] as? String).flatMap(JoinMode.init(rawValue:)) ?? .all
            node.outcome = (item["outcome"] as? String).flatMap(EndOutcome.init(rawValue:)) ?? .done
            node.sizes = (item["sizes"] as? [String]).map { $0.compactMap(ItemSize.init(rawValue:)) }.flatMap { $0.isEmpty ? nil : $0 }
            return node
        }
        let edges: [WorkflowEdge] = (entry["edges"] as? [[String: Any]] ?? []).compactMap { item in
            guard let from = item["from"] as? String, let to = item["to"] as? String else { return nil }
            let when = (item["when"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let exhausted = (item["exhausted"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let label = (item["label"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return WorkflowEdge(from: from, to: to, when: when, max: item["max"] as? Int, exhausted: exhausted, label: label)
        }
        guard !nodes.isEmpty else { return nil }
        let id = Slug.make(rawID)
        return WorkflowDefinition(id: id, name: entry["name"] as? String ?? id, description: entry["description"] as? String ?? "",
                                  forKinds: (entry["for"] as? [String] ?? []).compactMap(ItemKind.init(rawValue:)),
                                  start: entry["start"] as? String ?? nodes[0].id, nodes: nodes, edges: edges)
    }
}

/// Reads a design run's `claude -p --output-format stream-json --include-partial-messages` output, one line
/// at a time, and says what's happening: the files read and searches made, then how much of the design is
/// written, and finally the result.
struct DesignProgress {
    enum Event: Equatable {
        case activity(String)
        /// The design's JSON so far, as Claude writes it.
        case writing(String)
        /// The final line, with the same fields as `--output-format json`.
        case result(String)
    }

    private var writingDesign = false
    private var design = ""

    mutating func read(_ line: String) -> [Event] {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return [] }
        switch type {
        case "stream_event":
            guard let event = object["event"] as? [String: Any] else { return [] }
            switch event["type"] as? String {
            case "content_block_start":
                let block = event["content_block"] as? [String: Any]
                writingDesign = block?["type"] as? String == "tool_use" && block?["name"] as? String == "StructuredOutput"
                return writingDesign ? [.activity("Writing the design")] : []
            case "content_block_delta":
                guard writingDesign, let part = (event["delta"] as? [String: Any])?["partial_json"] as? String,
                      !part.isEmpty else { return [] }
                design += part
                return [.writing(design)]
            case "content_block_stop":
                writingDesign = false
                return []
            default:
                return []
            }
        case "assistant":
            let content = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            return content.compactMap { block in
                switch block["type"] as? String {
                case "tool_use":
                    return Self.describe(tool: block["name"] as? String ?? "", input: block["input"] as? [String: Any] ?? [:])
                        .map(Event.activity)
                case "text":
                    let text = (block["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let line = text.components(separatedBy: .newlines).first ?? ""
                    return line.isEmpty ? nil : .activity(line.count > 140 ? String(line.prefix(139)) + "…" : line)
                default:
                    return nil
                }
            }
        case "result":
            return [.result(line)]
        default:
            return []
        }
    }

    static func describe(tool: String, input: [String: Any]) -> String? {
        switch tool {
        case "StructuredOutput": return nil
        case "Read": return "Read " + ((input["file_path"] as? String).map { ($0 as NSString).lastPathComponent } ?? "a file")
        case "Glob": return "Looked for " + (input["pattern"] as? String ?? "files")
        case "Grep": return "Searched for “" + (input["pattern"] as? String ?? "") + "”"
        default: return tool
        }
    }

    /// The part of the design being written, from its JSON so far: "the workflows (3)".
    static func section(of partial: String) -> String? {
        func last(_ key: String) -> String.Index? {
            partial.range(of: "\"\(key)\"\\s*:", options: [.regularExpression, .backwards])?.lowerBound
        }
        func count(_ key: String, after start: String.Index) -> Int {
            partial[start...].components(separatedBy: "\"\(key)\"").count - 1
        }
        let sections = ["project", "roles", "workflows", "backlog", "notes"].compactMap { key in last(key).map { (key, $0) } }
        guard let (key, start) = sections.max(by: { $0.1 < $1.1 }) else { return nil }
        switch key {
        case "project": return "the components"
        case "roles": return "the team (\(count("readOnly", after: start)) agents)"
        case "workflows": return "the workflows (\(count("start", after: start)))"
        case "backlog": return "the backlog (\(count("priority", after: start)) items)"
        default: return "the notes"
        }
    }
}
