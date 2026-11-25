import Foundation

/// How names are compared in @mentions: case-insensitive, letters and digits only, so "@frontend"
/// matches "Frontend" and "@team2" matches "Team 2".
func mentionKey(_ name: String) -> String {
    name.lowercased().filter { $0.isLetter || $0.isNumber }
}

/// One row the command bar lists after an @: everyone, a team or a console.
struct MentionTarget: Equatable {
    enum Kind: Equatable { case everyone, team, console }

    /// What goes after the @, without spaces: "Team 2" is mentioned as "@Team2".
    let name: String
    let kind: Kind
    /// What it is, like "Team · 2 consoles" or "Console · Working".
    let detail: String

    init(name: String, kind: Kind, detail: String) {
        self.name = name.replacingOccurrences(of: " ", with: "")
        self.kind = kind
        self.detail = detail
    }
}

enum Mentions {
    /// The partial name after a trailing @ while the text is still only mentions, or nil once the message starts.
    static func prefix(in text: String) -> String? {
        guard text.range(of: #"^(@\S+\s+)*@\S*$"#, options: .regularExpression) != nil,
              let at = text.lastIndex(of: "@") else { return nil }
        return String(text[text.index(after: at)...])
    }

    /// The targets the prefix finds: names that start with it, then names that contain it. One row per name,
    /// and the first one wins, as when sending (a team before a console of the same name).
    static func matching(_ targets: [MentionTarget], prefix: String) -> [MentionTarget] {
        let key = mentionKey(prefix)
        var seen = Set<String>()
        let unique = targets.filter { target in
            let name = mentionKey(target.name)
            return !name.isEmpty && seen.insert(name).inserted
        }
        guard !key.isEmpty else { return unique }
        let starting = unique.filter { mentionKey($0.name).hasPrefix(key) }
        let containing = unique.filter { !mentionKey($0.name).hasPrefix(key) && mentionKey($0.name).contains(key) }
        return starting + containing
    }

    /// The text with the partial mention after its last @ replaced by the picked name and a space.
    static func complete(_ text: String, with name: String) -> String {
        guard let at = text.lastIndex(of: "@") else { return text }
        return String(text[..<at]) + "@" + name + " "
    }
}
