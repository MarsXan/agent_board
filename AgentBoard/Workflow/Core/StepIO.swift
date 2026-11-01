import Foundation

/// Reads the verdict JSON an agent ends its final message with.
enum VerdictParser {
    struct Result: Equatable {
        var verdict: String
        var summary: String
        var findings: [Finding]
        var artifacts: [String]
        var items: [ProposedItem]
        /// The components the item changes, when the step was asked for them.
        var components: [String] = []
        /// How big the item is, when the step was asked.
        var size: ItemSize?
    }

    /// The last JSON object in the message that has a `verdict`, fenced or not, with prose around it.
    static func parse(_ message: String, allowed: [String]? = nil) -> Result? {
        for candidate in candidates(in: message) {
            guard let data = candidate.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let raw = object["verdict"] as? String else { continue }
            let verdict = raw.trimmingCharacters(in: .whitespaces).lowercased()
            if let allowed, !allowed.contains(verdict) { continue }
            return Result(verdict: verdict,
                          summary: (object["summary"] as? String) ?? "",
                          findings: (object["findings"] as? [[String: Any]] ?? []).map(finding),
                          artifacts: (object["artifacts"] as? [Any] ?? []).compactMap { $0 as? String },
                          items: (object["items"] as? [[String: Any]] ?? []).compactMap(item),
                          components: (object["components"] as? [Any] ?? []).compactMap { $0 as? String },
                          size: (object["size"] as? String).flatMap { ItemSize(rawValue: $0.lowercased()) })
        }
        return nil
    }

    /// Fenced ```json blocks from last to first, then every `{` from the end up to the last `}`.
    private static func candidates(in message: String) -> [String] {
        var found: [String] = []
        let fences = message.components(separatedBy: "```")
        if fences.count >= 3 {
            for index in stride(from: fences.count - 2, through: 1, by: -2) {
                var block = fences[index]
                if block.hasPrefix("json") { block = String(block.dropFirst(4)) }
                found.append(block.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        guard let end = message.lastIndex(of: "}") else { return found }
        var index = end
        var attempts = 0
        while attempts < 400 {
            guard let open = message[..<index].lastIndex(of: "{") else { break }
            found.append(String(message[open...end]))
            index = open
            attempts += 1
        }
        return found
    }

    private static func finding(_ object: [String: Any]) -> Finding {
        func text(_ key: String) -> String? {
            if let value = object[key] as? String { return value }
            return (object[key] as? NSNumber)?.stringValue
        }
        func number(_ key: String) -> Int? {
            (object[key] as? NSNumber)?.intValue ?? (object[key] as? String).flatMap { Int($0) }
        }
        return Finding(severity: text("severity"), file: text("file"), line: number("line"), rule: text("rule"),
                       evidence: text("evidence") ?? text("issue") ?? text("message"),
                       suggestion: text("suggestion") ?? text("fix"), confidence: number("confidence"))
    }

    private static func item(_ object: [String: Any]) -> ProposedItem? {
        guard let title = object["title"] as? String, !title.isEmpty else { return nil }
        let kind = (object["kind"] as? String).flatMap { ItemKind(rawValue: $0.lowercased()) } ?? .feature
        let priority = (object["priority"] as? String).flatMap { ItemPriority(rawValue: $0.lowercased()) } ?? .medium
        let components = (object["components"] as? [Any] ?? []).compactMap { $0 as? String }
        // Titles of earlier items, or their numbers in the list.
        let dependsOn = (object["dependsOn"] as? [Any] ?? object["depends_on"] as? [Any] ?? []).compactMap { entry -> String? in
            if let title = entry as? String { return title }
            return (entry as? NSNumber)?.stringValue
        }
        return ProposedItem(kind: kind, title: title, body: object["body"] as? String ?? "", priority: priority, components: components,
                            dependsOn: dependsOn, size: (object["size"] as? String).flatMap { ItemSize(rawValue: $0.lowercased()) })
    }
}

/// Agent steps that don't need a console for this item.
enum StepSkip {
    /// The record for a step that works on one component, when the item names the components it touches and
    /// that one isn't among them. Components the project doesn't know are ignored, so a stale list never
    /// skips everything.
    static func record(for node: WorkflowNode, round: Int, item: WorkItem, role: AgentRole?,
                       project: ProjectConfig) -> StepRecord? {
        guard node.kind == .agent else { return nil }
        let verdict = node.verdicts(role: role).first { EdgeCondition.successVerdicts.contains($0) } ?? "pass"
        // A step for other sizes: a small item needs no spec or approver.
        if let size = item.size, let sizes = node.sizes, !sizes.contains(size) {
            return StepRecord(node: node.id, round: round, verdict: verdict,
                              summary: "Skipped: this step is for \(sizes.map(\.rawValue).joined(separator: " and ")) items, and this one is \(size.rawValue)")
        }
        guard let component = node.component else { return nil }
        let touched = item.components.filter { project.component($0) != nil }
        guard !touched.isEmpty, !touched.contains(component) else { return nil }
        return StepRecord(node: node.id, round: round, verdict: verdict,
                          summary: "Skipped: this \(item.kind.rawValue) only touches \(touched.joined(separator: ", "))")
    }
}

/// Writes the task an agent step reads, and the short messages typed into its console.
enum StepPrompt {
    struct Context {
        var project: ProjectConfig
        var item: WorkItem
        var workflow: WorkflowDefinition
        var node: WorkflowNode
        var role: AgentRole?
        var run: RunState
        var stepTitle: String
        var workdir: String
        /// Earlier steps, as "title (verdict): summary".
        var earlier: [String]
        /// Backlog items this item already has, as "kind: title".
        var backlog: [String] = []
        /// Knowledge packs this step loads: name and folder.
        var packs: [NamedValue] = []
        /// The start of the code map, and the file with all of it.
        var codeMap: String?
        var codeMapFile: String?
        /// Where a step that looks at the app keeps its screenshots.
        var screenshotsFolder: String?
    }

    static func task(_ context: Context) -> String {
        let state = context.run.node(context.node.id)
        let verdicts = context.node.verdicts(role: context.role)
        var lines: [String] = []
        lines.append("# \(context.stepTitle)\(state.round > 1 ? " · round \(state.round)" : "")")
        lines.append("")
        lines.append("AgentBoard workflow \"\(context.workflow.name)\", run \(context.run.id).")
        lines.append("")
        lines.append("## \(context.item.kind.title): \(context.item.title)")
        lines.append("")
        lines.append(context.item.body.isEmpty ? "(No description.)" : context.item.body)
        lines.append("")
        lines.append("## Where you work")
        lines.append("")
        lines.append("- Folder: `\(context.workdir)`")
        lines.append("- Branch: `\(context.run.branch)`, made from `\(context.project.main)`. Stay on it, and commit your changes there.")
        lines.append("- What this run changed so far: `git diff \(context.project.main)...HEAD` (plus anything not yet committed).")
        lines.append("- Spec for this item, when there is one: `docs/specs/\(context.item.slug).md`")
        let components = context.project.components
        if !components.isEmpty {
            lines.append("- Components: " + components.map { component in
                var text = "\(component.id) (\(component.kind), `\(component.path)`"
                if !component.stack.isEmpty { text += ", \(component.stack)" }
                if !component.checks.isEmpty { text += "; checks: " + component.checks.map { "`\($0.value)`" }.joined(separator: ", ") }
                return text + ")"
            }.joined(separator: "; "))
        }
        if let map = context.codeMap, !map.isEmpty {
            lines.append("")
            lines.append("## Code map")
            lines.append("")
            lines.append("How the project is laid out on this branch\(context.codeMapFile.map { " (all of it: `\($0)`)" } ?? ""). "
                         + "Start from it rather than exploring the whole tree.")
            lines.append("")
            lines.append(map.replacingOccurrences(of: "# Code map\n\n", with: "").replacingOccurrences(of: "\n## ", with: "\n### "))
        }
        if !context.packs.isEmpty {
            lines.append("")
            lines.append("## Knowledge packs")
            lines.append("")
            lines.append("Loaded as plugins for this session; their skills, agents and `bin/` tools are yours to use.")
            lines += context.packs.map { "- \($0.name): `\($0.value)`" }
        }
        if !context.earlier.isEmpty {
            lines.append("")
            lines.append("## Earlier steps")
            lines.append("")
            lines += context.earlier.map { "- \($0)" }
        }
        if !context.backlog.isEmpty {
            lines.append("")
            lines.append("## Backlog so far")
            lines.append("")
            lines.append("These items already exist. Refine the plan around them and propose only what's missing.")
            lines += context.backlog.map { "- \($0)" }
        }
        if let seeing = seeingTheApp(context) {
            lines.append("")
            lines.append("## Seeing the app")
            lines.append("")
            lines += seeing
        }
        if let feedback = state.feedback, !feedback.isEmpty {
            lines.append("")
            lines.append("## Feedback to address")
            lines.append("")
            lines.append(feedback)
        }
        lines.append("")
        lines.append("## Your task")
        lines.append("")
        lines.append(context.node.prompt.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            ?? "Do your part for this item, as your instructions describe.")
        lines.append("")
        lines.append("## When you finish")
        lines.append("")
        lines.append("Finish this step in this turn. Don't leave work running in the background or wait for other agents: they start after you.")
        lines.append("End your reply with this JSON, after any explanation:")
        lines.append("")
        lines.append("```json")
        var example = "{\"verdict\": \"\(verdicts.joined(separator: "|"))\", \"summary\": \"one or two sentences\", "
        example += "\"findings\": [{\"severity\": \"high|medium|low\", \"file\": \"path\", \"line\": 1, \"evidence\": \"what is wrong\", \"suggestion\": \"what to change\"}], "
        example += "\"artifacts\": [\"files you wrote\"]"
        if context.role?.name == "planner" { example += ", \"items\": []" }
        let asksForComponents = needsComponents(context)
        if asksForComponents { example += ", \"components\": [\"component ids\"]" }
        let asksForSize = context.item.size == nil
        if asksForSize { example += ", \"size\": \"small|medium|large\"" }
        lines.append(example + "}")
        lines.append("```")
        lines.append("")
        lines.append("Use exactly one verdict: \(verdicts.map { "`\($0)`" }.joined(separator: ", ")). Leave findings empty when there are none.")
        if verdicts.contains("escalate") {
            lines.append("Decide what you can yourself. When the item, a spec or earlier documents disagree on a detail, or leave a choice "
                         + "open, make the sensible call, follow it, and say what you chose in your summary: that isn't a reason to "
                         + "escalate. Escalate only when you can't go on: an earlier item this one builds on isn't there yet, an "
                         + "account, key or access is missing, or requirements contradict each other in a way that changes what the "
                         + "product is.")
        }
        if asksForSize {
            lines.append("This \(context.item.kind.rawValue) has no size yet. Set `size`: `small` for a few lines in one place, `medium` for "
                         + "a normal feature or fix, `large` when it touches several parts or needs design. Later steps that aren't needed "
                         + "for its size are skipped, so when unsure, choose the larger.")
        }
        if asksForComponents {
            lines.append("This \(context.item.kind.rawValue) doesn't say which components it changes yet. Set `components` to the ids of "
                         + "every component it will change (\(context.project.components.map { "`\($0.id)`" }.joined(separator: ", "))); "
                         + "when unsure about one, include it. Later steps for components left out are skipped.")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// How a step that looks at the app (its agent's instructions mention screenshots) can: the screenshot tools for
    /// the components it works on, and where to keep the pictures. Nil for other steps.
    static func seeingTheApp(_ context: Context) -> [String]? {
        guard context.role?.prompt.lowercased().contains("screenshot") ?? false else { return nil }
        let folder = context.screenshotsFolder ?? "screenshots"
        let components = KnowledgePacks.components(of: context.node, item: context.item, in: context.project)
        let kinds = Set(components.map(\.kind))
        var lines = ["Save pictures in `\(folder)/`, read each one with the Read tool, list them in `artifacts`, and name the "
                     + "screenshot behind each finding. Take them on this branch's code, in its worktree."]
        if !kinds.isDisjoint(with: ["web", "dashboard"]) || kinds.isEmpty {
            lines.append("- Web: start the dev server in the background, wait until it answers, then "
                         + "`ab-screenshot-web <url> \(folder)/<name>.png [width] [height]` (try 1280 800 and 390 844 for a phone); stop the server afterwards.")
        }
        if kinds.contains("mobile-ios") || kinds.isEmpty {
            lines.append("- iOS: in the app's folder, `ab-screenshot-ios \(folder)/<name>.png` builds it, runs it on a simulator and "
                         + "captures it; add `-dark` for dark mode, `-url <deep link>` to open a screen, `-scheme`/`-workspace` when the "
                         + "names differ. When you're done, `ab-screenshot-ios -done` shuts the simulator down (only if it started it).")
        }
        if !kinds.isDisjoint(with: ["mobile-android", "kmp"]) {
            lines.append("- Android: install the app (`./gradlew installDebug`) on a running emulator, then "
                         + "`ab-screenshot-android \(folder)/<name>.png <package>/<.Activity>`.")
        }
        if !kinds.isDisjoint(with: ["flutter", "react-native"]) {
            lines.append("- Flutter or React Native: run it on the iOS simulator (`flutter run -d <simulator>`, `npx react-native run-ios`) "
                         + "and capture it with `xcrun simctl io booted screenshot \(folder)/<name>.png`.")
        }
        lines.append("If the app can't run here, say so in your summary and review the code alone.")
        return lines
    }

    /// Whether the step should name the components the item changes: the item names none yet, the project
    /// has several, and the step itself isn't tied to one.
    static func needsComponents(_ context: Context) -> Bool {
        context.item.components.isEmpty && context.project.components.count > 1 && context.node.component == nil
    }

    static func message(taskFile: String) -> String {
        "Read your task in \(taskFile) and do it."
    }

    static func nudge(taskFile: String, verdicts: [String]) -> String {
        "You ended without the verdict JSON. Finish the task in \(taskFile) now, and end your reply with the JSON block it describes (verdict: \(verdicts.joined(separator: " or ")))."
    }

    static func resume(taskFile: String, because reason: String = "AgentBoard restarted while you were working") -> String {
        "\(reason). Re-read your task in \(taskFile), finish it, and end your reply with the JSON block it describes."
    }

    /// Who the agent is in this run; added to the role's own system prompt.
    static func identity(stepTitle: String, item: WorkItem, workflow: WorkflowDefinition) -> String {
        "You are the \(stepTitle) step of an AgentBoard workflow (\(workflow.name)) for the \(item.kind.rawValue) \"\(item.title)\". "
            + "Other agents work on the same branch before and after you. Each task message names a file with your full task; read it first."
    }
}
