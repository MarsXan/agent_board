import Foundation

struct HookEvent {
    let tileID: UUID
    /// Which launch of the tile sent it, so a restarted console ignores its previous process.
    let generation: Int
    let name: String
    let detail: String
}

/// Carries Claude Code hook events from the consoles back to the app. Claude consoles start with
/// `--settings settings.json`, whose hooks run `report.sh`; it appends one line per event to a log
/// that this process watches.
final class HookBridge {
    static let shared = HookBridge()

    let reporterPath: String
    /// Claude's status line in AgentBoard's consoles, which reports what each session has cost.
    let statusPath: String
    let settingsPath: String
    let eventsPath: String
    /// Each console's last Stop payload, which holds Claude's final message for workflow verdicts.
    let resultsPath: String
    var onEvent: ((HookEvent) -> Void)?

    /// The hooks and status line every Claude console gets.
    private var baseSettings: [String: Any] = [:]
    private var handle: FileHandle?
    private var source: DispatchSourceFileSystemObject?
    private var poll: DispatchSourceTimer?
    private var pending = Data()

    /// (Claude Code hook, event name the app sees, payload field to pass along, needs a tool matcher)
    private static let hooks: [(hook: String, event: String, field: String?, matcher: Bool)] = [
        ("SessionStart", "session_start", "session_id", false),
        ("UserPromptSubmit", "prompt", "prompt", false),
        ("PreToolUse", "tool", "tool_name", true),
        ("PostToolUse", "tool_done", nil, true),
        ("Notification", "notification", "message", false),
        ("Stop", "stop", "last_assistant_message", false),
        // Runs instead of Stop when a turn ends on an API error (a usage limit, an overloaded API, an expired login).
        ("StopFailure", "stop_failure", "error", false),
        ("SessionEnd", "session_end", "reason", false),
    ]

    // Prints nothing: stdout from SessionStart and UserPromptSubmit hooks is added to Claude's context.
    private static let reporterScript = """
    #!/bin/sh
    # Written by AgentBoard. Hooks in AgentBoard's Claude consoles run:  report.sh <event> [json field]
    # It appends "<console>\\t<event>\\t<field value>" to the app's event log.
    payload=$(cat)
    [ -n "$AGENTBOARD_EVENTS" ] && [ -n "$AGENTBOARD_CONSOLE" ] || exit 0
    # Keep the whole Stop payload: workflow steps read their verdict from Claude's final message. A StopFailure's
    # holds the error text instead ("You've hit your limit · resets 5:30pm").
    if { [ "$1" = "stop" ] || [ "$1" = "stop_failure" ]; } && [ -n "$AGENTBOARD_RESULTS" ]; then
      printf '%s' "$payload" > "$AGENTBOARD_RESULTS/$(printf '%s' "$AGENTBOARD_CONSOLE" | tr '/' '_').json" 2>/dev/null
    fi
    detail=""
    if [ -n "$2" ]; then
      detail=$(printf '%s' "$payload" | /usr/bin/plutil -extract "$2" raw -o - - 2>/dev/null | tr '\\t\\r\\n' '   ' | cut -c1-400)
    fi
    printf '%s\\t%s\\t%s\\n' "$AGENTBOARD_CONSOLE" "$1" "$detail" >> "$AGENTBOARD_EVENTS" 2>/dev/null
    exit 0

    """

    // Runs whenever Claude redraws its status line (at most a few times a second while it works). Reports a
    // changed total to the event log, then shows the status line you set up for Claude Code, so yours still shows.
    private static let statusScript = """
    #!/bin/sh
    # Written by AgentBoard. The status line of AgentBoard's Claude consoles: it reports what the session has
    # cost so far (Claude's own estimate) for AgentBoard's spending limits, then runs your own status line.
    payload=$(cat)
    field() { printf '%s' "$payload" | /usr/bin/plutil -extract "$1" raw -o - - 2>/dev/null; }
    if [ -n "$AGENTBOARD_EVENTS" ] && [ -n "$AGENTBOARD_CONSOLE" ] && [ -n "$AGENTBOARD_RESULTS" ]; then
      cost=$(field cost.total_cost_usd)
      session=$(field session_id)
      if [ -n "$cost" ] && [ -n "$session" ]; then
        last="$AGENTBOARD_RESULTS/$(printf '%s' "$AGENTBOARD_CONSOLE" | tr '/' '_').cost"
        if [ "$(cat "$last" 2>/dev/null)" != "$session $cost" ]; then
          printf '%s' "$session $cost" > "$last" 2>/dev/null
          printf '%s\\tcost\\t%s %s\\n' "$AGENTBOARD_CONSOLE" "$session" "$cost" >> "$AGENTBOARD_EVENTS" 2>/dev/null
        fi
      fi
      # The plan's usage limits, on subscriptions: "<5-hour %> <resets at> <7-day %> <resets at>".
      five=$(field rate_limits.five_hour.used_percentage)
      week=$(field rate_limits.seven_day.used_percentage)
      if [ -n "$five$week" ]; then
        limits="${five:--} $(field rate_limits.five_hour.resets_at | grep . || echo -) ${week:--} $(field rate_limits.seven_day.resets_at | grep . || echo -)"
        known="$AGENTBOARD_RESULTS/$(printf '%s' "$AGENTBOARD_CONSOLE" | tr '/' '_').limits"
        if [ "$(cat "$known" 2>/dev/null)" != "$limits" ]; then
          printf '%s' "$limits" > "$known" 2>/dev/null
          printf '%s\\tlimits\\t%s\\n' "$AGENTBOARD_CONSOLE" "$limits" >> "$AGENTBOARD_EVENTS" 2>/dev/null
        fi
      fi
    fi
    # Your status line: the project's local settings, the project's, then yours; the first that has one.
    project=$(field workspace.project_dir)
    config="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
    for settings in "$project/.claude/settings.local.json" "$project/.claude/settings.json" "$config/settings.json"; do
      [ -f "$settings" ] || continue
      command=$(/usr/bin/plutil -extract statusLine.command raw -o - "$settings" 2>/dev/null)
      [ -n "$command" ] || continue
      printf '%s' "$payload" | /bin/sh -c "$command"
      exit 0
    done
    exit 0

    """

    private init() {
        let support = BoardStore.supportDirectory
        reporterPath = support.appendingPathComponent("hooks/report.sh").path
        statusPath = support.appendingPathComponent("hooks/status.sh").path
        settingsPath = support.appendingPathComponent("hooks/settings.json").path
        eventsPath = support.appendingPathComponent("run/events-\(getpid()).log").path
        resultsPath = support.appendingPathComponent("run/results").path
    }

    /// The final message of a console's last turn, from the Stop payload the reporter saved.
    func lastMessage(console: String) -> String? {
        let file = resultsPath + "/" + console.replacingOccurrences(of: "/", with: "_") + ".json"
        guard let data = FileManager.default.contents(atPath: file),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return payload["last_assistant_message"] as? String
    }

    func start() {
        do {
            try install()
        } catch {
            Log.error("Couldn't install the hooks that report what consoles do", error)
        }
        watch()
    }

    func stop() {
        source?.cancel()
        poll?.cancel()
        try? FileManager.default.removeItem(atPath: eventsPath)
    }

    private func install() throws {
        let fileManager = FileManager.default
        let hooksDirectory = (reporterPath as NSString).deletingLastPathComponent
        let runDirectory = (eventsPath as NSString).deletingLastPathComponent
        try fileManager.createDirectory(atPath: hooksDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(atPath: runDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(atPath: resultsPath, withIntermediateDirectories: true)
        // Results older than a week belong to consoles that are long gone.
        for file in (try? fileManager.contentsOfDirectory(atPath: resultsPath)) ?? [] {
            let path = resultsPath + "/" + file
            if let modified = (try? fileManager.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
               modified < Date().addingTimeInterval(-7 * 86_400) {
                try? fileManager.removeItem(atPath: path)
            }
        }
        // Logs from earlier runs whose app process is gone.
        for file in (try? fileManager.contentsOfDirectory(atPath: runDirectory)) ?? [] {
            guard file.hasPrefix("events-"), let pid = Int32(file.dropFirst(7).dropLast(4)), kill(pid, 0) != 0 else { continue }
            try? fileManager.removeItem(atPath: runDirectory + "/" + file)
        }

        for (script, path) in [(Self.reporterScript, reporterPath), (Self.statusScript, statusPath)] {
            try script.write(toFile: path, atomically: true, encoding: .utf8)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        }

        var hooks: [String: Any] = [:]
        for hook in Self.hooks {
            var command = "\(AgentLauncher.quoted(reporterPath)) \(hook.event)"
            if let field = hook.field { command += " \(field)" }
            var entry: [String: Any] = ["hooks": [["type": "command", "command": command]]]
            if hook.matcher { entry["matcher"] = "*" }
            hooks[hook.hook] = [entry]
        }
        // Settings given with --settings come before your own, so this status line replaces yours in AgentBoard's
        // consoles; status.sh runs yours, with your padding.
        let statusLine: [String: Any] = ["type": "command", "command": AgentLauncher.quoted(statusPath), "padding": Self.yourStatusLinePadding() ?? 0]
        baseSettings = ["hooks": hooks, "statusLine": statusLine]
        let settings = try JSONSerialization.data(withJSONObject: baseSettings, options: [.prettyPrinted, .sortedKeys])
        try settings.write(to: URL(fileURLWithPath: settingsPath), options: .atomic)
        fileManager.createFile(atPath: eventsPath, contents: nil)
    }

    /// A settings file for a workflow agent: the hooks and status line, plus `enabledPlugins` overrides that switch
    /// off the account's plugins it doesn't need. Files are named by their contents, so each is written once.
    func agentSettings(disabledPlugins: [String: Bool]) -> String {
        guard !disabledPlugins.isEmpty, !baseSettings.isEmpty else { return settingsPath }
        var settings = baseSettings
        settings["enabledPlugins"] = disabledPlugins
        return write(settings, named: "agent")
    }

    /// An `--mcp-config` file with just these servers.
    func mcpConfig(_ servers: [String: Any]) -> String {
        write(["mcpServers": servers], named: "mcp")
    }

    private func write(_ object: [String: Any], named prefix: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else { return settingsPath }
        var hash = FNV1a()
        hash.add(data)
        let path = (settingsPath as NSString).deletingLastPathComponent + "/\(prefix)-\(String(hash.value, radix: 16)).json"
        if !FileManager.default.fileExists(atPath: path) {
            Log.attempt("Couldn't write \(path)") { try data.write(to: URL(fileURLWithPath: path), options: .atomic) }
        }
        return path
    }

    /// The padding of the status line in your Claude Code settings.
    private static func yourStatusLinePadding() -> Int? {
        let config = ClaudeAccounts.configFolder(for: ClaudeAccounts.selected)
        guard let data = FileManager.default.contents(atPath: config + "/settings.json"),
              let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let statusLine = settings["statusLine"] as? [String: Any] else { return nil }
        return (statusLine["padding"] as? NSNumber)?.intValue
    }

    private func watch() {
        guard let handle = FileHandle(forReadingAtPath: eventsPath) else {
            Log.error("Couldn't watch \(eventsPath), so consoles won't report what they do")
            return
        }
        self.handle = handle
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: handle.fileDescriptor,
                                                               eventMask: [.extend, .write], queue: .main)
        source.setEventHandler { [weak self] in self?.readNewLines() }
        source.resume()
        self.source = source
        // A slow poll as well, in case a write slips past the file source.
        let poll = DispatchSource.makeTimerSource(queue: .main)
        poll.schedule(deadline: .now() + 1, repeating: 1)
        poll.setEventHandler { [weak self] in self?.readNewLines() }
        poll.resume()
        self.poll = poll
    }

    private func readNewLines() {
        guard let handle, let data = try? handle.readToEnd(), !data.isEmpty else { return }
        pending.append(data)
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
            pending.removeSubrange(pending.startIndex...newline)
            if let event = Self.parse(line) { onEvent?(event) }
        }
    }

    static func parse(_ line: String) -> HookEvent? {
        let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
        guard fields.count >= 2 else { return nil }
        let console = fields[0].split(separator: "/")
        guard console.count == 2, let id = UUID(uuidString: String(console[0])), let generation = Int(console[1]) else { return nil }
        let detail = fields.count > 2 ? String(fields[2]).trimmingCharacters(in: .whitespaces) : ""
        return HookEvent(tileID: id, generation: generation, name: String(fields[1]), detail: detail)
    }
}
