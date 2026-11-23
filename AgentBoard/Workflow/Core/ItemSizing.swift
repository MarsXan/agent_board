import Foundation

/// A quick look that sizes an item before its first agent step. Without a size every step runs until the first one
/// says how big the item is, so a one-line `/feature` started an Opus spec writer. A short Haiku call that may only
/// read the project answers first, and the steps a small item doesn't need are skipped from the start.
enum ItemSizing {
    struct Result: Equatable {
        var size: ItemSize
        /// The components the item touches, when the look was asked for them.
        var components: [String]
        var reason: String
    }

    static let timeout: TimeInterval = 120

    /// Whether to look: the item has no size yet, and its workflow has a step that runs only for some sizes.
    static func isNeeded(item: WorkItem, workflow: WorkflowDefinition) -> Bool {
        item.size == nil && workflow.nodes.contains { $0.sizes != nil }
    }

    static var schema: String {
        let sizes = ItemSize.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        return #"{"type":"object","required":["size","reason"],"properties":{"size":{"type":"string","enum":["#
            + sizes + #"]},"components":{"type":"array","items":{"type":"string"}},"reason":{"type":"string"}}}"#
    }

    static func prompt(item: WorkItem, project: ProjectConfig) -> String {
        var lines = [
            "You size one piece of work for AgentBoard; its size decides how much review it gets. Don't change anything: "
                + "no edits, no commits.",
            "",
            "\(item.kind.title): \(item.title)",
            "",
            item.body.isEmpty ? "(No description.)" : item.body,
            "",
        ]
        if project.components.isEmpty {
            lines.append("The project's components aren't known yet; judge from its files.")
        } else {
            lines.append("The project \(project.name) has these components: " + project.components.map { component in
                "`\(component.id)` (\(component.kind), `\(component.path)`\(component.stack.isEmpty ? "" : ", \(component.stack)"))"
            }.joined(separator: "; ") + ".")
        }
        lines += [
            "",
            "Sizes:",
            "- `small`: a few lines in one place.",
            "- `medium`: a normal feature or fix.",
            "- `large`: it touches several parts, or needs design.",
            "Anything that touches sign-in, permissions, payments, stored data or its schema, or a public API is at least "
                + "`medium`, however few lines it takes. A small item skips the spec, the security review and most other "
                + "reviews. When unsure, choose the larger.",
            "",
            "Look at the project's files only as much as you need to judge: a few searches or files at most.",
        ]
        if project.components.count > 1, item.components.isEmpty {
            lines.append("Set `components` to the ids of every component it will change ("
                         + project.components.map { "`\($0.id)`" }.joined(separator: ", ") + "); when unsure about one, include it.")
        }
        lines.append("Answer with `size` and a one-sentence `reason`.")
        return lines.joined(separator: "\n")
    }

    /// The `claude` arguments for the look. The app puts `claude` in front and its lean settings after.
    static func arguments(prompt: String) -> [String] {
        ["-p", prompt, "--output-format", "json", "--json-schema", schema, "--model", "haiku", "--effort", "low",
         "--tools", "Read,Glob,Grep", "--max-budget-usd", "0.20", "--no-session-persistence"]
    }

    /// The look's answer, from `claude -p --output-format json`. Nil when it failed or gave no usable size. Components
    /// the project doesn't have are dropped, and so is every component in a project with fewer than two. Small work
    /// that names two components is raised to medium: "a few lines in one place" can't span them.
    static func parse(_ output: String, project: ProjectConfig) -> Result? {
        guard let wrapper = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any],
              wrapper["is_error"] as? Bool != true,
              let answer = wrapper["structured_output"] as? [String: Any],
              var size = (answer["size"] as? String).flatMap({ ItemSize(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) })
        else { return nil }
        let known = project.components.count > 1 ? Set(project.components.map(\.id)) : []
        var seen = Set<String>()
        let components = (answer["components"] as? [Any] ?? []).compactMap { $0 as? String }.map { Slug.make($0) }
            .filter { known.contains($0) && seen.insert($0).inserted }
        if size == .small, components.count > 1 { size = .medium }
        let reason = (answer["reason"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(size: size, components: components, reason: reason)
    }
}

/// The steps waiting for sizing looks: one look per item, however many steps wait for it, and only for a run's
/// first agent step.
struct SizingWaits {
    struct Waiter: Equatable {
        var run: String
        var node: String
    }

    private(set) var waiting: [String: [Waiter]] = [:]
    /// Items looked at since launch; a look that failed isn't repeated until the next launch.
    private(set) var looked: Set<String> = []

    /// Whether this step waits for a look: its item needs one (`ItemSizing.isNeeded`), it hasn't had one, and no
    /// agent of this run has run yet. A later step was asked the size by the first, and a look then could cut the
    /// reviews of a run already under way.
    func needsLook(item: WorkItem, workflow: WorkflowDefinition, run: RunState) -> Bool {
        ItemSizing.isNeeded(item: item, workflow: workflow) && !looked.contains(item.id)
            && !run.nodes.contains { workflow.node($0.key)?.kind == .agent && $0.value.tileID != nil }
    }

    /// Holds a step for its item's look. It's queued, again if something started it meanwhile, so it starts when the
    /// look is back; a new waiter is logged. True when the look should start now: the item's first waiter.
    mutating func hold(_ run: inout RunState, node: String, item: WorkItem) -> Bool {
        run.nodes[node]?.status = .queued
        let waiter = Waiter(run: run.id, node: node)
        let earlier = waiting[item.id] ?? []
        guard !earlier.contains(waiter) else { return false }
        waiting[item.id] = earlier + [waiter]
        run.log("Sizing this \(item.kind.rawValue) with a quick look before its first step", node: node)
        return earlier.isEmpty
    }

    /// The look is back, or couldn't be had: the item counts as looked at, and the steps that waited are returned.
    mutating func release(_ itemID: String) -> [Waiter] {
        looked.insert(itemID)
        return waiting.removeValue(forKey: itemID) ?? []
    }
}
