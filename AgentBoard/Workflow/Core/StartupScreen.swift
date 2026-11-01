import Foundation

/// Why a Claude console hasn't started, from what its screen shows. Claude reports nothing (no hooks run) while it
/// waits at a trust or login prompt, so a console stuck there would otherwise look like it's still starting.
enum StartupScreen {
    static let waitBeforeWarning: TimeInterval = 45

    /// Phrases of Claude's "trust this folder" prompt, current and older wordings.
    static let trustPhrases = ["trust this folder", "do you trust", "quick safety check", "trust the files"]

    static func isTrustPrompt(_ text: String) -> Bool {
        let text = text.lowercased()
        return trustPhrases.contains(where: text.contains)
    }

    static func problem(onScreen screen: String) -> String {
        let text = screen.lowercased()
        if isTrustPrompt(text) {
            return "Claude asks whether to trust this folder: answer in the console"
        }
        if ["select login method", "not logged in", "please run /login", "log in to", "login expired"].contains(where: text.contains) {
            return "Claude needs you to log in: answer in the console"
        }
        if text.contains("api key") {
            return "Claude asks about an API key: answer in the console"
        }
        if text.contains("command not found") || text.contains("was not found on path") {
            return "Claude isn't installed where this console looks: see the console"
        }
        return "Claude hasn't started after \(Int(waitBeforeWarning)) seconds: look at the console"
    }
}

/// Claude's "trust this folder" prompt, which AgentBoard answers for the open project's own folders: you chose
/// them by opening the project, and its workflows run their code anyway. Claude remembers the answer for the whole
/// repository (worktrees included) in that Claude account, so it's asked once per project and account.
enum TrustPrompt {
    static let down = "\u{1b}[B"
    static let up = "\u{1b}[A"
    static let confirm = "\r"

    /// Marks a selected option starts with.
    private static let pointers: Set<Character> = ["❯", "›", ">", "▸"]

    /// The key that moves toward "Yes, I trust this folder" (an arrow), or picks it (Return) once it's selected.
    /// Nil unless the screen shows the whole prompt, from its question to "Enter to confirm", with an option
    /// selected: Return is only ever pressed on Yes.
    static func nextKey(onScreen screen: String) -> String? {
        let lines = screen.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: StartupScreen.isTrustPrompt),
              let end = lines[start...].firstIndex(where: { $0.lowercased().contains("enter to confirm") }) else { return nil }
        var yes: Int?
        var selected: Int?
        for index in start..<end {
            var text = Substring(lines[index]).drop { $0.isWhitespace }
            let isSelected = text.first.map(pointers.contains) ?? false
            if isSelected { text = text.dropFirst().drop { $0.isWhitespace } }
            // "2. Yes, I trust this folder" in wordings that number the options.
            if let dot = text.firstIndex(of: "."), dot > text.startIndex, text[..<dot].allSatisfy(\.isNumber) {
                text = text[text.index(after: dot)...].drop { $0.isWhitespace }
            }
            guard !text.isEmpty else { continue }
            if isSelected, selected == nil { selected = index }
            if yes == nil, text.lowercased().hasPrefix("yes") { yes = index }
        }
        guard let yes, let selected else { return nil }
        return selected == yes ? confirm : (selected < yes ? down : up)
    }

    /// Whether AgentBoard answers the prompt for a console: a workflow step's (it works in a worktree AgentBoard
    /// made from the project), or one working in the open project's folder, inside it, or in a worktree of it.
    /// Never when the "project" is the disk, your home folder or a personal folder like Desktop: the board falls
    /// back to your home folder when no project is open.
    static func mayAnswer(isWorkflowStep: Bool, folders: [String], project: String, home: String = NSHomeDirectory()) -> Bool {
        if isWorkflowStep { return true }
        guard RunGit.tooBroadForProject(project, home: home) == nil else { return false }
        func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
        let root = resolved(project)
        return folders.contains { folder in
            let path = resolved(folder)
            return path == root || path.hasPrefix(root + "/")
        }
    }
}
