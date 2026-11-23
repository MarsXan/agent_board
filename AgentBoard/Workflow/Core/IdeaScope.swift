import Foundation

/// How big an idea is, which decides how much process it gets. A small one is built in one go, with no designer; a
/// medium one gets a short spec and a few backlog items; a large one the whole design (a PRD, architecture with
/// reviews, a full backlog through the feature workflow).
enum IdeaScope: String, CaseIterable, Identifiable {
    case small, medium, large

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var help: String {
        switch self {
        case .small: "One screen or tool, like a calculator, a timer or a script. One agent builds it with tests, then the checks and a code review side by side, and a merge. No designer, no documents."
        case .medium: "An app with a few features. A one-page spec, three to six backlog items and a light review for each."
        case .large: "A product with several parts. A PRD, architecture with reviews, a full backlog and every reviewer that applies."
        }
    }

    /// A first guess from what the person wrote and picked; the sheet shows it, and they change it if it's wrong.
    static func suggest(idea: String, parts: Set<String>) -> IdeaScope {
        let words = Set(idea.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let largeSignals = ["backend", "server", "dashboard", "admin", "payments", "payment", "subscriptions", "multiplayer",
                            "marketplace", "platform", "saas", "accounts", "realtime", "microservices", "api", "database"]
        let smallSignals = ["simple", "small", "basic", "tiny", "minimal", "quick", "single", "calculator", "timer",
                            "stopwatch", "counter", "todo", "landing", "script", "cli", "converter", "clock", "widget", "demo"]
        let largeCount = largeSignals.filter(words.contains).count
        if parts.count >= 3 || largeCount >= 2 { return .large }
        let short = idea.count <= 400
        return parts.count <= 1 && short && largeCount == 0 && smallSignals.contains(where: words.contains) ? .small : .medium
    }
}
