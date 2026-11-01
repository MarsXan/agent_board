import Foundation
import Yams

enum ProjectCodec {
    static func decode(_ text: String) throws -> ProjectConfig {
        let node = try YAML.parse(text, file: "project.yml")
        guard node.mapping != nil else { throw FileFormatError("project.yml must be a mapping") }
        var config = ProjectConfig(name: node.text("name") ?? "Project")
        config.idea = node.text("idea") ?? ""
        for component in node.value("components")?.sequence ?? [] {
            guard let id = component.text("id") else { continue }
            config.components.append(ProjectComponent(
                id: id, kind: component.text("kind") ?? "backend", path: component.text("path") ?? ".",
                stack: component.text("stack") ?? "", checks: component.pairs("checks"), packs: component.list("packs") ?? []))
        }
        if let defaults = node.value("defaults") {
            config.defaults = AgentSettings(model: defaults.text("model"), effort: defaults.text("effort"),
                                            permission: defaults.text("permission"))
        }
        config.merge = node.text("merge").flatMap(MergePolicy.init(rawValue:)) ?? .auto
        config.main = node.text("main") ?? "main"
        config.concurrency = node.integer("concurrency") ?? 6
        config.autopilot = ["true", "yes", "on"].contains(node.text("autopilot")?.lowercased() ?? "")
        config.humanReviewPaths = node.list("human-review-paths") ?? []
        config.packs = node.pairs("packs")
        config.agentPlugins = node.list("agent-plugins") ?? []
        config.agentMCP = node.list("agent-mcp") ?? []
        return config
    }

    static func encode(_ config: ProjectConfig) -> String {
        var out = YAMLWriter()
        out.comment("AgentBoard project: components, defaults for every agent, and how runs merge.")
        out.field("name", config.name)
        out.field("idea", config.idea)
        if !config.components.isEmpty {
            out.raw("components:")
            for component in config.components {
                out.raw("- id: \(YAML.scalar(component.id))", indent: 1)
                out.field("kind", component.kind, indent: 2)
                out.field("path", component.path, indent: 2)
                out.field("stack", component.stack, indent: 2)
                if !component.checks.isEmpty {
                    out.raw("checks:", indent: 2)
                    for check in component.checks { out.field(check.name, check.value, indent: 3) }
                }
                out.list("packs", component.packs, indent: 2)
            }
        }
        out.raw("defaults: " + YAMLWriter.flow(settingsPairs(config.defaults)))
        out.field("merge", config.merge.rawValue)
        out.field("main", config.main)
        out.field("concurrency", config.concurrency)
        if config.autopilot { out.raw("autopilot: true") }
        out.list("human-review-paths", config.humanReviewPaths)
        if !config.packs.isEmpty {
            out.raw("packs:")
            for pack in config.packs { out.field(pack.name, pack.value, indent: 1) }
        }
        out.list("agent-plugins", config.agentPlugins)
        out.list("agent-mcp", config.agentMCP)
        return out.text
    }

    static func settingsPairs(_ settings: AgentSettings) -> [(String, String)] {
        [("model", settings.model), ("effort", settings.effort), ("permission", settings.permission)]
            .compactMap { key, value in value.map { (key, YAML.scalar($0)) } }
    }
}

enum RoleCodec {
    static func decode(_ text: String, fileName: String) throws -> AgentRole {
        guard let (header, body) = Frontmatter.split(text) else {
            throw FileFormatError("\(fileName) has no front matter")
        }
        let node = try YAML.parse(header, file: fileName)
        let stem = (fileName as NSString).deletingPathExtension
        var role = AgentRole(name: node.text("name") ?? stem)
        role.description = node.text("description") ?? ""
        role.model = node.text("model").flatMap { $0 == "inherit" ? nil : $0 }
        role.effort = node.text("effort")
        role.tools = node.list("tools")
        role.permission = node.text("permission")
        role.packs = node.list("packs") ?? []
        role.verdicts = node.list("verdicts") ?? role.verdicts
        role.color = node.text("color")
        role.prompt = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return role
    }

    static func encode(_ role: AgentRole) -> String {
        var out = YAMLWriter()
        out.field("name", role.name)
        out.field("description", role.description)
        out.field("model", role.model)
        out.field("effort", role.effort)
        if let tools = role.tools, !tools.isEmpty {
            // Claude Code writes tools as a comma-separated string.
            let plain = tools.allSatisfy { $0.range(of: #"^[A-Za-z0-9_]+$"#, options: .regularExpression) != nil }
            out.raw("tools: " + (plain ? tools.joined(separator: ", ") : YAML.scalar(tools.joined(separator: ", "))))
        }
        out.field("permission", role.permission)
        out.list("packs", role.packs)
        out.list("verdicts", role.verdicts)
        out.field("color", role.color)
        return Frontmatter.join(header: out.text, body: role.prompt)
    }
}

enum WorkflowCodec {
    static func decode(_ text: String, fileName: String) throws -> WorkflowDefinition {
        let node = try YAML.parse(text, file: fileName)
        let stem = (fileName as NSString).deletingPathExtension
        let id = node.text("id") ?? stem
        guard let nodeMap = node.value("nodes")?.mapping else { throw FileFormatError("\(fileName) has no nodes") }

        var nodes: [WorkflowNode] = []
        for (key, value) in nodeMap {
            guard let nodeID = key.string, !nodeID.isEmpty else { continue }
            guard let kind = value.text("kind").flatMap(NodeKind.init(rawValue:)) ?? (value.text("role") != nil ? .agent : nil) else {
                throw FileFormatError("\(fileName): node \(nodeID) needs a kind (\(NodeKind.allCases.map(\.rawValue).joined(separator: ", ")))")
            }
            var item = WorkflowNode(id: nodeID, kind: kind)
            item.title = value.text("title")
            item.role = value.text("role")
            item.prompt = value.text("prompt")
            item.component = value.text("component")
            item.session = value.text("session").flatMap(SessionMode.init(rawValue:)) ?? .fresh
            item.settings = AgentSettings(model: value.text("model"), effort: value.text("effort"), permission: value.text("permission"))
            item.timeout = value.integer("timeout")
            item.wait = value.text("wait").flatMap(JoinMode.init(rawValue:)) ?? .all
            item.ask = value.text("ask")
            // Commands keep their commas, so a single string is one command.
            if let run = value.value("run") {
                item.run = run.sequence?.compactMap { $0.string } ?? [run.string ?? ""].filter { !$0.isEmpty }
            }
            item.action = value.text("action").flatMap(GitAction.init(rawValue:))
            item.workflow = value.text("workflow")
            item.parallel = value.integer("parallel")
            item.outcome = value.text("outcome").flatMap(EndOutcome.init(rawValue:)) ?? .done
            item.sizes = value.list("sizes").map { $0.compactMap(ItemSize.init(rawValue:)) }
            if let at = value.value("at")?.sequence, at.count == 2 {
                item.x = at[at.startIndex].string.flatMap(Double.init)
                item.y = at[at.index(after: at.startIndex)].string.flatMap(Double.init)
            }
            nodes.append(item)
        }

        var edges: [WorkflowEdge] = []
        for entry in node.value("edges")?.sequence ?? [] {
            if entry.mapping == nil, let line = entry.string {
                guard let parts = shorthand(line) else { throw FileFormatError("\(fileName): can't read edge \"\(line)\"") }
                for from in parts.from { for to in parts.to { edges.append(WorkflowEdge(from: from, to: to)) } }
            } else {
                let froms = entry.value("from").map(Node.listValues) ?? []
                let tos = entry.value("to").map(Node.listValues) ?? []
                guard !froms.isEmpty, !tos.isEmpty else { throw FileFormatError("\(fileName): an edge needs from and to") }
                for from in froms {
                    for to in tos {
                        edges.append(WorkflowEdge(from: from, to: to, when: entry.text("when"), max: entry.integer("max"),
                                                  exhausted: entry.text("exhausted"), label: entry.text("label")))
                    }
                }
            }
        }

        return WorkflowDefinition(
            id: id, name: node.text("name") ?? id, description: node.text("description") ?? "",
            forKinds: (node.list("for") ?? []).compactMap(ItemKind.init(rawValue:)),
            start: node.text("start") ?? nodes.first?.id ?? "", nodes: nodes, edges: edges)
    }

    /// "a -> b, c" or "a, b -> c"
    static func shorthand(_ line: String) -> (from: [String], to: [String])? {
        let sides = line.components(separatedBy: "->")
        guard sides.count == 2 else { return nil }
        let split = { (side: String) in
            side.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let from = split(sides[0]), to = split(sides[1])
        return from.isEmpty || to.isEmpty ? nil : (from, to)
    }

    static func encode(_ workflow: WorkflowDefinition) -> String {
        var out = YAMLWriter()
        out.field("id", workflow.id)
        out.field("name", workflow.name)
        out.field("description", workflow.description)
        out.list("for", workflow.forKinds.map(\.rawValue))
        out.field("start", workflow.start)
        out.raw("nodes:")
        for node in workflow.nodes { encode(node, into: &out) }
        out.raw("edges:")
        var index = 0
        let edges = workflow.edges
        while index < edges.count {
            let edge = edges[index]
            guard edge.isSimple else {
                out.raw("- " + YAMLWriter.flow(edgePairs(edge)), indent: 1)
                index += 1
                continue
            }
            // Group runs of plain edges: "a -> b, c" or "a, b -> c".
            var sameFrom = [edge]
            while index + sameFrom.count < edges.count, edges[index + sameFrom.count].isSimple,
                  edges[index + sameFrom.count].from == edge.from {
                sameFrom.append(edges[index + sameFrom.count])
            }
            if sameFrom.count > 1 {
                out.raw("- \(edge.from) -> " + sameFrom.map(\.to).joined(separator: ", "), indent: 1)
                index += sameFrom.count
                continue
            }
            var sameTo = [edge]
            while index + sameTo.count < edges.count, edges[index + sameTo.count].isSimple,
                  edges[index + sameTo.count].to == edge.to {
                sameTo.append(edges[index + sameTo.count])
            }
            out.raw("- " + sameTo.map(\.from).joined(separator: ", ") + " -> \(edge.to)", indent: 1)
            index += sameTo.count
        }
        return out.text
    }

    private static func encode(_ node: WorkflowNode, into out: inout YAMLWriter) {
        var pairs: [(String, String)] = [("kind", node.kind.rawValue)]
        func add(_ key: String, _ value: String?) {
            if let value, !value.isEmpty { pairs.append((key, YAML.scalar(value))) }
        }
        add("title", node.title)
        add("role", node.role)
        add("component", node.component)
        if node.session == .resume { pairs.append(("session", "resume")) }
        pairs += ProjectCodec.settingsPairs(node.settings)
        if let timeout = node.timeout { pairs.append(("timeout", String(timeout))) }
        if node.kind == .join { pairs.append(("wait", node.wait.rawValue)) }
        add("ask", node.ask)
        if !node.run.isEmpty { pairs.append(("run", YAML.list(node.run))) }
        add("action", node.action?.rawValue)
        add("workflow", node.workflow)
        if let parallel = node.parallel { pairs.append(("parallel", String(parallel))) }
        if node.kind == .end, node.outcome != .done { pairs.append(("outcome", node.outcome.rawValue)) }
        if let sizes = node.sizes { pairs.append(("sizes", YAML.list(sizes.map(\.rawValue)))) }
        if let x = node.x, let y = node.y { pairs.append(("at", "[\(YAML.number(x)), \(YAML.number(y))]")) }

        let prompt = node.prompt.flatMap { $0.isEmpty ? nil : $0 }
        let flow = YAMLWriter.flow(pairs)
        if prompt == nil, flow.count + node.id.count < 120 {
            out.raw("\(node.id): \(flow)", indent: 1)
            return
        }
        out.raw("\(node.id):", indent: 1)
        for (key, value) in pairs { out.raw("\(key): \(value)", indent: 2) }
        if let prompt { out.block("prompt", prompt, indent: 2) }
    }

    private static func edgePairs(_ edge: WorkflowEdge) -> [(String, String)] {
        var pairs = [("from", YAML.scalar(edge.from)), ("to", YAML.scalar(edge.to))]
        if let when = edge.when { pairs.append(("when", YAML.scalar(when))) }
        if let max = edge.max { pairs.append(("max", String(max))) }
        if let exhausted = edge.exhausted { pairs.append(("exhausted", YAML.scalar(exhausted))) }
        if let label = edge.label { pairs.append(("label", YAML.scalar(label))) }
        return pairs
    }
}

enum ItemCodec {
    private static let dates: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func decode(_ text: String, id: String) throws -> WorkItem {
        guard let (header, body) = Frontmatter.split(text) else { throw FileFormatError("\(id).md has no front matter") }
        let node = try YAML.parse(header, file: "\(id).md")
        guard let kind = node.text("kind").flatMap(ItemKind.init(rawValue:)) else {
            throw FileFormatError("\(id).md needs a kind (\(ItemKind.allCases.map(\.rawValue).joined(separator: ", ")))")
        }
        var item = WorkItem(id: id, kind: kind, title: node.text("title") ?? id)
        item.priority = node.text("priority").flatMap(ItemPriority.init(rawValue:)) ?? .medium
        item.size = node.text("size").flatMap(ItemSize.init(rawValue:))
        item.components = node.list("components") ?? []
        item.workflow = node.text("workflow")
        item.parent = node.text("parent")
        item.dependsOn = node.list("depends-on") ?? []
        item.created = node.text("created").flatMap { dates.date(from: $0) } ?? Date()
        item.body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return item
    }

    static func encode(_ item: WorkItem) -> String {
        var out = YAMLWriter()
        out.field("kind", item.kind.rawValue)
        out.field("title", item.title)
        out.field("priority", item.priority.rawValue)
        out.field("size", item.size?.rawValue)
        out.list("components", item.components)
        out.field("workflow", item.workflow)
        out.field("parent", item.parent)
        out.list("depends-on", item.dependsOn)
        out.field("created", dates.string(from: item.created))
        return Frontmatter.join(header: out.text, body: item.body)
    }
}
