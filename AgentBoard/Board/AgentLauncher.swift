import Foundation
import SwiftTerm

/// Starts agents inside a tile's terminal the way the user's own shell would.
enum AgentLauncher {
    static let shell: String = {
        if let value = ProcessInfo.processInfo.environment["SHELL"], !value.isEmpty { return value }
        if let entry = getpwuid(getuid()), let value = entry.pointee.pw_shell { return String(cString: value) }
        return "/bin/zsh"
    }()

    /// Apps opened from Finder get a bare PATH, and `claude` usually lives in a folder that ~/.zshrc adds,
    /// so the PATH is read from an interactive login shell once at launch.
    private(set) static var path = fallbackPath

    private static var fallbackPath: String {
        let home = NSHomeDirectory()
        return ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
            .joined(separator: ":")
    }

    static func resolveUserPath(completion: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let resolved = readLoginShellPath()
            DispatchQueue.main.async {
                if let resolved { path = resolved }
                completion()
            }
        }
    }

    private static func readLoginShellPath() -> String? {
        let marker = "__AGENTBOARD_PATH__"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-i", "-c", "printf '\(marker)%s\(marker)' \"$PATH\""]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            Log.error("Couldn't run \(shell) to read your PATH; using a standard one", error)
            return nil
        }

        // Read on another queue so a slow or hanging shell profile can't stall launch for more than a few seconds.
        var data = Data()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            data = output.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        guard done.wait(timeout: .now() + 5) == .success else {
            process.terminate()
            Log.warning("Your shell took over 5 seconds to print its PATH; using a standard one")
            return nil
        }
        let parts = String(decoding: data, as: UTF8.self).components(separatedBy: marker)
        guard parts.count >= 3, !parts[1].isEmpty else { return nil }
        return parts[1]
    }

    /// Environment for anything AgentBoard starts. Built from scratch rather than inherited, so a board
    /// launched from inside another Claude Code session doesn't pass that session's variables on.
    static func baseEnvironment() -> [String: String] {
        var env: [String: String] = [:]
        for entry in Terminal.getEnvironmentVariables(termName: "xterm-256color", trueColor: true) {
            let parts = entry.split(separator: "=", maxSplits: 1)
            env[String(parts[0])] = parts.count > 1 ? String(parts[1]) : ""
        }
        let inherited = ProcessInfo.processInfo.environment
        for key in ["TMPDIR", "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING"] {
            if let value = inherited[key] { env[key] = value }
        }
        // The Claude account chosen in Settings, so `claude -p` calls use it too.
        env["CLAUDE_CONFIG_DIR"] = ClaudeAccounts.environmentValue(for: ClaudeAccounts.selected)
        env["SHELL"] = shell
        env["PATH"] = path
        return env
    }

    /// `console` identifies the tile and launch ("<tile id>/<generation>") in hook reports. `account` is the
    /// console's own Claude account (see `ClaudeAccounts.environmentValue`).
    static func environment(console: String, name: String, account: String?) -> [String] {
        var env = baseEnvironment()
        env["CLAUDE_CONFIG_DIR"] = ClaudeAccounts.environmentValue(for: account)
        // ab-screenshot-web, -ios and -android, for agents to look at what they build.
        env["PATH"] = ScreenshotTools.folder + ":" + (env["PATH"] ?? "")
        env["TERM_PROGRAM"] = "AgentBoard"
        env["AGENTBOARD_CONSOLE"] = console
        env["AGENTBOARD_TILE_NAME"] = name
        env["AGENTBOARD_EVENTS"] = HookBridge.shared.eventsPath
        env["AGENTBOARD_RESULTS"] = HookBridge.shared.resultsPath
        return env.map { "\($0.key)=\($0.value)" }
    }

    struct LaunchSpec {
        var kind: AgentKind
        var sessionID: UUID
        var systemPrompt: String? = nil
        var permissionMode: String? = nil
        var model: String? = nil
        var effort: String? = nil
        /// `--agents` JSON and the `--agent` to run as: the role becomes the session's own system prompt,
        /// and Claude Code enforces its tool list.
        var agentsJSON: String? = nil
        var agentName: String? = nil
        var pluginDirs: [String] = []
        /// Folders to put in front of PATH, such as the packs' `bin` folders.
        var pathAdditions: [String] = []
        /// Folders outside the working directory the session may read, such as the run's task files.
        var addDirs: [String] = []
        /// The console's Claude account: a config folder, "" for the default one, nil for a console saved before
        /// accounts could be chosen.
        var account: String? = nil
        /// A settings file in place of the shared one (a workflow agent's, with plugins switched off).
        var settings: String? = nil
        /// Only the MCP servers in `mcpConfig` (none without it), rather than every one the account has.
        var strictMCP = false
        var mcpConfig: String? = nil
    }

    /// Settings and flags that start a Claude session without the account's plugins and MCP servers, keeping the ones
    /// named in `keepPlugins` and `keepMCP` ("all" keeps everything). `project` is where a `.mcp.json` may be.
    static func lean(account: String?, keepPlugins: [String], keepMCP: [String], project: String?) -> (settings: String, strictMCP: Bool, mcpConfig: String?) {
        let folder = ClaudeAccounts.configFolder(for: account)
        let enabled = LeanAgents.enabledPlugins(inSettings: FileManager.default.contents(atPath: folder + "/settings.json"))
        let settings = HookBridge.shared.agentSettings(disabledPlugins: LeanAgents.disabledPlugins(enabled: enabled, keep: keepPlugins))
        let mine = LeanAgents.accountServers(inConfig: FileManager.default.contents(atPath: LeanAgents.accountConfigFile(configFolder: folder)))
        let shared = project.flatMap { LeanAgents.accountServers(inConfig: FileManager.default.contents(atPath: $0 + "/.mcp.json")) } ?? [:]
        guard let servers = LeanAgents.mcpServers(account: mine, project: shared, keep: keepMCP) else { return (settings, false, nil) }
        return (settings, true, servers.isEmpty ? nil : HookBridge.shared.mcpConfig(servers))
    }

    /// Runs the agent (a Claude console under its own session ID, resumed if it already has a transcript),
    /// reports when it exits, and leaves an interactive shell behind.
    static func launchScript(_ spec: LaunchSpec) -> String {
        let shellCommand = "exec \(quoted(shell)) -l -i"
        guard let command = spec.kind.command else { return shellCommand }

        var arguments = [command]
        if spec.kind == .claude {
            let id = spec.sessionID.uuidString.lowercased()
            arguments += [hasTranscript(sessionID: id, account: spec.account) ? "--resume" : "--session-id", id,
                          "--settings", spec.settings ?? HookBridge.shared.settingsPath]
            if spec.strictMCP { arguments.append("--strict-mcp-config") }
            if let config = spec.mcpConfig { arguments += ["--mcp-config", config] }
            if let agents = spec.agentsJSON, let agent = spec.agentName { arguments += ["--agents", agents, "--agent", agent] }
            if let model = spec.model { arguments += ["--model", model] }
            if let effort = spec.effort { arguments += ["--effort", effort] }
            for directory in spec.pluginDirs { arguments += ["--plugin-dir", directory] }
            for directory in spec.addDirs { arguments += ["--add-dir", directory] }
            if let prompt = spec.systemPrompt, !prompt.isEmpty { arguments += ["--append-system-prompt", prompt] }
            if let mode = spec.permissionMode { arguments += ["--permission-mode", mode] }
        }
        var run = arguments.map(quoted).joined(separator: " ")
        if !spec.pathAdditions.isEmpty {
            run = "PATH=\(quoted(spec.pathAdditions.joined(separator: ":")))\":$PATH\" " + run
        }
        let missing = "printf '\\033[33m\(command) was not found on PATH. Install it, then restart this console.\\033[0m\\n'"
        let reportExit = "\(quoted(HookBridge.shared.reporterPath)) exited </dev/null"
        return "if command -v \(command) >/dev/null 2>&1; then \(run); else \(missing); fi; \(reportExit); \(shellCommand)"
    }

    /// Whether the account already has this session's conversation, so the console resumes it.
    static func hasTranscript(sessionID: String, account: String?) -> Bool {
        let projects = URL(fileURLWithPath: ClaudeAccounts.configFolder(for: account)).appendingPathComponent("projects")
        let folders = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.contains {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("\(sessionID).jsonl").path)
        }
    }

    static func quoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
