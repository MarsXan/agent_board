import Foundation

/// The kinds of work an item can be. Each workflow lists the kinds it handles.
enum ItemKind: String, CaseIterable, Codable, Identifiable {
    case idea, feature, bug, chore, release, hotfix, spike

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .idea: "lightbulb"
        case .feature: "sparkles"
        case .bug: "ladybug"
        case .chore: "wrench.and.screwdriver"
        case .release: "shippingbox"
        case .hotfix: "flame"
        case .spike: "magnifyingglass"
        }
    }
}

enum ItemPriority: String, CaseIterable, Codable, Identifiable {
    case low, medium, high, urgent
    var id: String { rawValue }
}

/// How big an item is, which decides the steps it needs: a workflow step can run only for some sizes.
enum ItemSize: String, CaseIterable, Codable, Identifiable {
    /// A few lines in one place.
    case small
    /// A normal feature or fix.
    case medium
    /// Touches several parts, or needs design.
    case large

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// A named command or path, kept in file order.
struct NamedValue: Equatable, Codable, Identifiable {
    var name: String
    var value: String
    var id: String { name }
}

/// The model settings a role or step can set; nil means "inherit".
struct AgentSettings: Equatable, Codable {
    var model: String?
    var effort: String?
    var permission: String?

    static let models = ["fable", "opus", "sonnet", "haiku"]
    static let efforts = ["low", "medium", "high", "xhigh", "max"]
    static let permissions = ["manual", "acceptEdits", "auto", "plan", "dontAsk", "bypassPermissions"]

    /// The model a step runs on: its own, else its agent's, else the project's. A small item runs on Sonnet at most
    /// (Opus and Fable are for hard work), unless the step itself names its model.
    static func model(step: String?, role: String?, project: String?, size: ItemSize?) -> String? {
        if let step { return step }
        let inherited = role ?? project
        guard size == .small, let inherited, ["opus", "fable"].contains(where: inherited.lowercased().hasPrefix) else { return inherited }
        return "sonnet"
    }

    /// The effort a step runs at: its own, else its agent's, else the project's. A small item runs at medium at
    /// most, unless the step itself sets its effort.
    static func effort(step: String?, role: String?, project: String?, size: ItemSize?) -> String? {
        if let step { return step }
        let inherited = role ?? project
        guard size == .small, let inherited, let level = efforts.firstIndex(of: inherited),
              let medium = efforts.firstIndex(of: "medium"), level > medium else { return inherited }
        return "medium"
    }
}

/// One part of the product: an app, a backend, a dashboard, infrastructure.
struct ProjectComponent: Equatable, Codable, Identifiable {
    var id: String
    var kind: String
    /// Relative to the project folder; may point into another repository.
    var path: String
    var stack = ""
    var checks: [NamedValue] = []
    var packs: [String] = []

    static let kinds = ["mobile-ios", "mobile-android", "flutter", "react-native", "kmp", "backend", "web",
                        "dashboard", "desktop", "devops", "game-client", "game-server", "docs"]
}

enum MergePolicy: String, CaseIterable, Codable, Identifiable {
    /// A pull request when the repository has a GitHub remote, a local merge otherwise.
    case auto
    case pullRequest = "pull-request"
    case localMerge = "local-merge"

    var id: String { rawValue }
}

/// `.agentboard/project.yml`
struct ProjectConfig: Equatable, Codable {
    var name: String
    var idea = ""
    var components: [ProjectComponent] = []
    /// Consoles default to auto mode, so agents aren't stopped for approval of routine commands.
    var defaults = AgentSettings(model: "sonnet", effort: "medium", permission: "auto")
    var merge: MergePolicy = .auto
    var main = "main"
    var concurrency = 6
    /// Gates a run reaches after every step before them passed approve themselves. Anything that went wrong (an
    /// escalation, a loop out of rounds, failing checks, files that need your approval) still asks you.
    var autopilot = false
    /// A merge touching any of these always waits for a person.
    var humanReviewPaths: [String] = []
    /// Knowledge packs: Claude Code plugin folders, loaded with --plugin-dir.
    var packs: [NamedValue] = []
    /// Plugins and MCP servers of your Claude account that workflow agents keep (by name, or "all"). Agents start
    /// without the others, which makes them start faster and use less context.
    var agentPlugins: [String] = []
    var agentMCP: [String] = []

    func component(_ id: String?) -> ProjectComponent? {
        guard let id else { return nil }
        return components.first { $0.id == id }
    }
}

/// `.agentboard/agents/<name>.md`: a Claude Code agent file plus a few AgentBoard fields.
struct AgentRole: Equatable, Codable, Identifiable {
    var name: String
    var description = ""
    var model: String?
    var effort: String?
    /// nil keeps Claude Code's default tool set.
    var tools: [String]?
    var permission: String?
    var packs: [String] = []
    var verdicts = ["pass", "changes", "escalate"]
    var color: String?
    /// The role's system prompt (the file's body).
    var prompt = ""

    var id: String { name }

    /// "ui-reviewer" reads "UI reviewer".
    var title: String {
        let acronyms = ["ui": "UI", "ux": "UX", "api": "API", "qa": "QA", "ios": "iOS", "db": "DB", "ci": "CI", "prd": "PRD"]
        let words = name.split(separator: "-").map { acronyms[String($0)] ?? String($0) }
        guard let first = words.first else { return name }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + words.dropFirst()).joined(separator: " ")
    }

    var isReadOnly: Bool {
        guard let tools else { return false }
        return !tools.contains { ["Edit", "Write", "NotebookEdit", "MultiEdit"].contains($0) }
    }
}

enum NodeKind: String, CaseIterable, Codable, Identifiable {
    case agent, join, human, check, git, workflow, end
    var id: String { rawValue }

    var title: String {
        switch self {
        case .agent: "Agent"
        case .join: "Wait"
        case .human: "Needs you"
        case .check: "Checks"
        case .git: "Git"
        case .workflow: "Sub-workflow"
        case .end: "End"
        }
    }

    var symbol: String {
        switch self {
        case .agent: "person.crop.circle"
        case .join: "arrow.triangle.merge"
        case .human: "hand.raised"
        case .check: "checkmark.seal"
        case .git: "arrow.triangle.branch"
        case .workflow: "square.stack.3d.down.right"
        case .end: "flag.checkered"
        }
    }
}

enum SessionMode: String, CaseIterable, Codable { case fresh, resume }
enum JoinMode: String, CaseIterable, Codable { case all, any }
enum EndOutcome: String, CaseIterable, Codable { case done, cancelled }

enum GitAction: String, CaseIterable, Codable, Identifiable {
    /// Follows the project's merge policy.
    case merge
    case commit
    case pullRequest = "pull-request"
    case localMerge = "local-merge"
    case tag

    var id: String { rawValue }
}

struct WorkflowNode: Equatable, Codable, Identifiable {
    var id: String
    var kind: NodeKind
    var title: String?
    // agent
    var role: String?
    var prompt: String?
    var component: String?
    var session: SessionMode = .fresh
    var settings = AgentSettings()
    /// Minutes before the step escalates.
    var timeout: Int?
    // join
    var wait: JoinMode = .all
    // human
    var ask: String?
    // check: commands to run; empty runs the component's checks
    var run: [String] = []
    // git
    var action: GitAction?
    // workflow: a workflow ID, or "children" for the items this run created
    var workflow: String?
    var parallel: Int?
    // end
    var outcome: EndOutcome = .done
    /// The item sizes this step runs for; for other sizes it passes at once. Nil runs for every size, and for
    /// items whose size isn't known yet.
    var sizes: [ItemSize]?
    // editor layout
    var x: Double?
    var y: Double?

    /// The verdicts this node can end with, for validation and the editor.
    func verdicts(role: AgentRole?) -> [String] {
        switch kind {
        case .agent: role?.verdicts ?? ["pass", "changes", "escalate"]
        case .human: ["approved", "rejected", "sent-back"]
        case .git: ["pass", "fail", "conflict"]
        case .check, .workflow: ["pass", "fail"]
        case .join, .end: []
        }
    }
}

struct WorkflowEdge: Equatable, Codable, Identifiable {
    var id = UUID()
    var from: String
    var to: String
    /// A verdict condition; nil means `ok`, or `always` for an edge into a join.
    var when: String?
    /// How many times this edge may be taken in one run.
    var max: Int?
    /// Where to go once `max` is used up.
    var exhausted: String?
    var label: String?

    static func == (a: WorkflowEdge, b: WorkflowEdge) -> Bool {
        a.from == b.from && a.to == b.to && a.when == b.when && a.max == b.max
            && a.exhausted == b.exhausted && a.label == b.label
    }

    var isSimple: Bool { when == nil && max == nil && exhausted == nil && label == nil }
}

/// `.agentboard/workflows/<id>.yml`
struct WorkflowDefinition: Equatable, Codable, Identifiable {
    var id: String
    var name: String
    var description = ""
    var forKinds: [ItemKind] = []
    var start: String
    var nodes: [WorkflowNode]
    var edges: [WorkflowEdge]

    func node(_ id: String?) -> WorkflowNode? {
        guard let id else { return nil }
        return nodes.first { $0.id == id }
    }

    func outgoing(_ id: String) -> [WorkflowEdge] { edges.filter { $0.from == id } }
    func incoming(_ id: String) -> [WorkflowEdge] { edges.filter { $0.to == id } }
}

/// `.agentboard/items/<id>.md`. Status lives with runs, so items stay unchanged while work happens.
struct WorkItem: Equatable, Codable, Identifiable {
    var id: String
    var kind: ItemKind
    var title: String
    var priority: ItemPriority = .medium
    /// Nil until someone says: the person, the planner, or the item's first step.
    var size: ItemSize?
    var components: [String] = []
    var workflow: String?
    /// The item whose run created this one (an idea's backlog).
    var parent: String?
    /// Items that must be done (merged) before this one starts, by ID.
    var dependsOn: [String] = []
    var created = Date()
    var body = ""

    var slug: String { Slug.make(title) }

    /// `ids` and every item under them: an idea's backlog, and what those items' runs made in turn.
    static func withBacklog(_ ids: Set<String>, in items: [WorkItem]) -> Set<String> {
        var all = ids
        var added = ids
        while !added.isEmpty {
            added = Set(items.filter { item in !all.contains(item.id) && item.parent.map { added.contains($0) } == true }.map(\.id))
            all.formUnion(added)
        }
        return all
    }

    /// A title for free text: its first line, cut at a colon or a sentence's end, or else at a word, to fit `limit`.
    /// "Hokm, the card game: a game server with rooms…" → "Hokm, the card game"
    static func title(from text: String, limit: Int = 80) -> String {
        let line = text.components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?.trimmingCharacters(in: .whitespaces) ?? ""
        guard line.count > limit else { return line }
        for mark in [": ", ". ", "; ", " - ", " — "] {
            if let range = line.range(of: mark) {
                let length = line.distance(from: line.startIndex, to: range.lowerBound)
                if length >= 12, length <= limit { return String(line[..<range.lowerBound]) }
            }
        }
        let cut = line.prefix(limit - 1)
        let end = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return end.trimmingCharacters(in: CharacterSet(charactersIn: " ,;")) + "…"
    }
}

enum Slug {
    /// "Ranked rooms (v2)!" → "ranked-rooms-v2"
    static func make(_ text: String, limit: Int = 40) -> String {
        var slug = ""
        var lastWasDash = false
        for character in text.lowercased() {
            if character.isLetter || character.isNumber, character.isASCII {
                slug.append(character)
                lastWasDash = false
            } else if !lastWasDash, !slug.isEmpty {
                slug.append("-")
                lastWasDash = true
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        let trimmed = String(slug.prefix(limit))
        return trimmed.hasSuffix("-") ? String(trimmed.dropLast()) : (trimmed.isEmpty ? "item" : trimmed)
    }
}
