import Foundation

/// One row the command bar lists after a /: a command, or one of /factory's actions.
struct SlashCommand: Equatable {
    /// What picking it types, like "/feature" or "/factory approve".
    let text: String
    /// What goes after it, like "<text>" or "[name][: note]"; empty when it takes nothing.
    let argument: String
    /// What it does.
    let detail: String

    /// It runs without anything after it, so Return on the whole command runs it rather than completing it.
    var runsAlone: Bool { argument.isEmpty || argument.hasPrefix("[") }
}

enum SlashCommands {
    /// Every command the command bar runs: one per kind of item, then /idea and /factory.
    static let commands: [SlashCommand] =
        ItemKind.allCases.filter { $0 != .idea }.map { kind in
            SlashCommand(text: "/" + kind.rawValue, argument: "<text>", detail: "Adds a \(kind.rawValue) and starts its workflow")
        } + [
            SlashCommand(text: "/idea", argument: "[text]", detail: "Opens the designer, with the text when there is one"),
            SlashCommand(text: "/factory", argument: "[action]", detail: "Shows and answers runs: status, approve, reject, back, cancel"),
        ]

    static let factoryActions: [SlashCommand] = [
        SlashCommand(text: "/factory status", argument: "", detail: "What every run is doing"),
        SlashCommand(text: "/factory approve", argument: "[name][: note]", detail: "Approves a run that waits for you"),
        SlashCommand(text: "/factory reject", argument: "[name][: note]", detail: "Rejects a run that waits for you"),
        SlashCommand(text: "/factory back", argument: "[name][: note]", detail: "Sends a run that waits for you back, with the note"),
        SlashCommand(text: "/factory cancel", argument: "[name]", detail: "Stops a run and interrupts its consoles"),
    ]

    /// The commands the text leads to while it's still the command word, or /factory's action word: ones that
    /// start with it, then ones that contain it. Nothing once the text goes past them.
    static func matching(_ text: String) -> [SlashCommand] {
        if let word = capture(#"^/(\S*)$"#, in: text) {
            return filter(commands, by: word) { String($0.text.dropFirst()) }
        }
        if let word = capture(#"^/factory\s+(\S*)$"#, in: text) {
            return filter(factoryActions, by: word) { String($0.text.dropFirst("/factory ".count)) }
        }
        return []
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func filter(_ list: [SlashCommand], by word: String, name: (SlashCommand) -> String) -> [SlashCommand] {
        let word = word.lowercased()
        guard !word.isEmpty else { return list }
        let starting = list.filter { name($0).hasPrefix(word) }
        return starting + list.filter { !name($0).hasPrefix(word) && name($0).contains(word) }
    }
}
