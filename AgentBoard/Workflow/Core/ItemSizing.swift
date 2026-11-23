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
            "You size one piece of work so that AgentBoard runs only the steps it needs. Don't change anything: no edits, "
                + "no commits.",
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
            "A small item skips the spec and most reviews. When unsure, choose the larger.",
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
    /// the project doesn't have are dropped, and so is every component in a project with fewer than two.
    static func parse(_ output: String, project: ProjectConfig) -> Result? {
        guard let wrapper = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any],
              wrapper["is_error"] as? Bool != true,
              let answer = wrapper["structured_output"] as? [String: Any],
              let size = (answer["size"] as? String).flatMap({ ItemSize(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) })
        else { return nil }
        let known = project.components.count > 1 ? Set(project.components.map(\.id)) : []
        var seen = Set<String>()
        let components = (answer["components"] as? [Any] ?? []).compactMap { $0 as? String }.map { Slug.make($0) }
            .filter { known.contains($0) && seen.insert($0).inserted }
        let reason = (answer["reason"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(size: size, components: components, reason: reason)
    }
}
