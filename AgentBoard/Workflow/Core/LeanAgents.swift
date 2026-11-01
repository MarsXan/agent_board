import Foundation

/// Workflow agents start without the plugins and MCP servers your Claude account loads for everything: those add
/// about 16k tokens of tool and skill descriptions to every request and seconds to every start (measured on an
/// account with seven plugins). Your settings, hooks and permissions still apply, and knowledge packs still load.
/// A project can keep some (or all) of them for its agents.
enum LeanAgents {
    /// `agent-plugins` / `agent-mcp` naming this keeps everything.
    static let keepAll = "all"

    /// The `enabledPlugins` overrides that switch off the account's plugins, except those named in `keep` (by plugin
    /// name or full `name@marketplace`) and language servers (`*-lsp`): code intelligence helps agents and costs
    /// little.
    static func disabledPlugins(enabled: [String: Any], keep: [String]) -> [String: Bool] {
        guard !keep.contains(keepAll) else { return [:] }
        var off: [String: Bool] = [:]
        for (key, value) in enabled where (value as? Bool) == true {
            let name = String(key.split(separator: "@").first ?? Substring(key))
            if !keep.contains(key), !keep.contains(name), !name.hasSuffix("-lsp") { off[key] = false }
        }
        return off
    }

    /// The MCP servers a project keeps for its agents, by name, from the account's servers and the project's
    /// `.mcp.json` (the project's win). Nil keeps every server (`all`).
    static func mcpServers(account: [String: Any], project: [String: Any], keep: [String]) -> [String: Any]? {
        guard !keep.contains(keepAll) else { return nil }
        let all = account.merging(project) { _, mine in mine }
        return all.filter { keep.contains($0.key) }
    }

    /// The plugins an account has switched on (from its settings.json), by full name.
    static func enabledPlugins(inSettings data: Data?) -> [String: Any] {
        guard let data, let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return settings["enabledPlugins"] as? [String: Any] ?? [:]
    }

    /// An account's own MCP servers (the `mcpServers` of its .claude.json).
    static func accountServers(inConfig data: Data?) -> [String: Any] {
        guard let data, let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return config["mcpServers"] as? [String: Any] ?? [:]
    }

    /// The account's `.claude.json`: in its config folder, or ~/.claude.json for the default account.
    static func accountConfigFile(configFolder: String, home: String = NSHomeDirectory()) -> String {
        configFolder == home + "/.claude" ? home + "/.claude.json" : configFolder + "/.claude.json"
    }
}
