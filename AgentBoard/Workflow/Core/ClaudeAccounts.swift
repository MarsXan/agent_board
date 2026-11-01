import Foundation

/// The Claude Code accounts on this Mac. Plain `claude` uses ~/.claude (or `CLAUDE_CONFIG_DIR` when AgentBoard was
/// started with it); other accounts are config folders that `CLAUDE_CONFIG_DIR` points at, such as ~/.claude-work,
/// usually through a shell alias: `alias claudeW="CLAUDE_CONFIG_DIR=~/.claude-work claude"`.
///
/// Each account has its own login, usage limits, settings, plugins, conversation history and trusted folders.
enum ClaudeAccounts {
    struct Account: Equatable, Identifiable {
        /// The config folder, or "" for the default account (~/.claude, no `CLAUDE_CONFIG_DIR`).
        var folder: String
        /// The alias that uses it, else the folder's name.
        var name: String
        /// Where its files are, for display.
        var path: String

        var id: String { folder }
        var label: String { "\(name) (\((path as NSString).abbreviatingWithTildeInPath))" }
    }

    /// The account consoles start in from now on: a config folder, or "" for the default account. Set from the
    /// board's settings; `claude -p` calls (the designer, the orchestrator) use it too.
    static var selected = ""

    /// The `CLAUDE_CONFIG_DIR` a process gets for an account. "" is the default account, which sets none; a folder
    /// is that account; nil, for consoles saved before accounts could be chosen, is whatever AgentBoard was started
    /// with, since that's the account those conversations are in.
    static func environmentValue(for account: String?, inherited: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        switch account {
        case nil: return inheritedFolder(inherited)
        case ""?: return nil
        case let folder?: return folder
        }
    }

    /// Where an account keeps its files (projects, plugins, settings).
    static func configFolder(for account: String?, home: String = NSHomeDirectory(),
                             inherited: [String: String] = ProcessInfo.processInfo.environment) -> String {
        environmentValue(for: account, inherited: inherited) ?? home + "/.claude"
    }

    /// The `CLAUDE_CONFIG_DIR` AgentBoard was started with, if any (opened from a shell or a Claude session that has it).
    static func inheritedFolder(_ inherited: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        inherited["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : expand($0, home: NSHomeDirectory()) }
    }

    /// The default account, then every other one found: folders a shell alias points `CLAUDE_CONFIG_DIR` at, the one
    /// AgentBoard was started with, and `~/.claude-*` folders that hold an account's own `.claude.json`.
    static func detect(home: String = NSHomeDirectory(), inherited: [String: String] = ProcessInfo.processInfo.environment) -> [Account] {
        let files = FileManager.default
        let aliases = shellAliases(home: home)
        let defaultPath = home + "/.claude"
        var accounts = [Account(folder: "", name: aliases[defaultPath] ?? "claude", path: defaultPath)]
        var seen: Set<String> = [defaultPath]

        var candidates = Array(aliases.keys) + [inheritedFolder(inherited)].compactMap { $0 }
        let children = (try? files.contentsOfDirectory(atPath: home)) ?? []
        candidates += children.filter { $0.hasPrefix(".claude-") || $0.hasPrefix(".claude_") }
            .map { home + "/" + $0 }
            .filter { files.fileExists(atPath: $0 + "/.claude.json") }
        for path in candidates.sorted() where seen.insert(path).inserted {
            var isFolder: ObjCBool = false
            guard files.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { continue }
            let name = aliases[path] ?? String((path as NSString).lastPathComponent.drop { $0 == "." })
            accounts.append(Account(folder: path, name: name, path: path))
        }
        return accounts
    }

    /// Folder → alias name, from the shell startup files in `home`.
    static func shellAliases(home: String) -> [String: String] {
        var found: [String: String] = [:]
        for file in [".zshrc", ".zprofile", ".zshenv", ".bashrc", ".bash_profile", ".profile"] {
            guard let text = try? String(contentsOfFile: home + "/" + file, encoding: .utf8) else { continue }
            for (folder, name) in aliases(in: text, home: home) where found[folder] == nil { found[folder] = name }
        }
        return found
    }

    /// `alias claudeP="CLAUDE_CONFIG_DIR=~/.claude-accountP claude"` → ["/Users/me/.claude-accountP": "claudeP"].
    static func aliases(in text: String, home: String) -> [String: String] {
        let pattern = #"^\s*alias\s+([A-Za-z0-9_.-]+)=['"]?\s*(?:env\s+)?CLAUDE_CONFIG_DIR=['"]?([^\s'"]+)['"]?\s+claude\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return [:] }
        var found: [String: String] = [:]
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let nameRange = Range(match.range(at: 1), in: text), let folderRange = Range(match.range(at: 2), in: text) else { continue }
            let folder = expand(String(text[folderRange]), home: home)
            if found[folder] == nil { found[folder] = String(text[nameRange]) }
        }
        return found
    }

    /// `~/x`, `$HOME/x` and `${HOME}/x` → `/Users/me/x`, without a trailing slash.
    static func expand(_ path: String, home: String) -> String {
        var path = path
        for prefix in ["~", "$HOME", "${HOME}"] where path == prefix || path.hasPrefix(prefix + "/") {
            path = home + path.dropFirst(prefix.count)
            break
        }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
