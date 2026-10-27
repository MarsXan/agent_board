import AppKit

/// How names are compared in @mentions: case-insensitive, letters and digits only, so "@frontend"
/// matches "Frontend" and "@team2" matches "Team 2".
func mentionKey(_ name: String) -> String {
    name.lowercased().filter { $0.isLetter || $0.isNumber }
}

extension BoardController {
    struct MapAgent: Identifiable {
        let id: UUID
        let name: String
        let kind: AgentKind
        let status: AgentStatus
        let task: String
        let activity: String
        let path: String
    }

    struct MapTeam: Identifiable {
        let id: String
        let name: String
        let color: NSColor
        let isUngrouped: Bool
        let agents: [MapAgent]
        /// For a workflow run's team: where the run is.
        var subtitle: String?
    }

    var workingCount: Int { tiles.filter { $0.status == .working }.count }
    var needsYouCount: Int { tiles.filter { $0.status == .needsYou }.count }

    // MARK: Command bar

    /// Leading @mentions pick the consoles; the rest is typed into each of them. With no mention, the
    /// orchestrator plans the request across the board (or it goes straight to the only agent there is).
    func submitCommand() {
        let text = commandText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if voice.isListening { voice.stop() }
        if text.hasPrefix("/"), runSlashCommand(text) {
            commandText = ""
            return
        }
        let (mentions, message) = Self.splitMentions(text)

        guard !mentions.isEmpty else {
            let agents = agentTiles
            if agents.isEmpty {
                showToast("Add a console first")
            } else if agents.count == 1 {
                deliver(text, to: agents)
                commandText = ""
            } else {
                orchestrator.plan(request: text, board: self)
                commandText = ""
            }
            return
        }

        var targets: [TileView] = []
        var unknown: [String] = []
        for mention in mentions {
            let found = resolve(mention)
            if found.isEmpty { unknown.append("@" + mention) } else { targets += found }
        }
        guard unknown.isEmpty else {
            showToast("No console or team called \(unknown.joined(separator: ", "))")
            return
        }
        guard !message.isEmpty else {
            showToast("Write a message after the mention")
            return
        }
        deliver(message, to: targets)
        commandText = ""
    }

    static func splitMentions(_ text: String) -> (mentions: [String], message: String) {
        var words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        var mentions: [String] = []
        while let first = words.first, first.hasPrefix("@"), first.count > 1 {
            mentions.append(String(first.dropFirst()).trimmingCharacters(in: CharacterSet(charactersIn: ",.:;")))
            words.removeFirst()
        }
        return (mentions, words.joined(separator: " "))
    }

    /// "@all", a team, or a console.
    func resolve(_ mention: String) -> [TileView] {
        let key = mentionKey(mention)
        if key == "all" || key == "everyone" { return agentTiles }
        if let team = teams.first(where: { mentionKey($0.name) == key }) { return members(of: team.id) }
        return tiles.filter { mentionKey($0.name) == key }
    }

    func mentionSuggestions(prefix: String) -> [String] {
        let key = mentionKey(prefix)
        let names = ["all"] + teams.map(\.name) + tiles.map(\.name)
        return names.map { $0.replacingOccurrences(of: " ", with: "") }
            .filter { key.isEmpty || mentionKey($0).hasPrefix(key) }
    }

    /// Types the message into each console that's ready for it, and says which ones were skipped.
    @discardableResult
    func deliver(_ message: String, to targets: [TileView], announce: Bool = true) -> Int {
        var seen = Set<UUID>()
        var sent: [String] = []
        var skipped: [String] = []
        for tile in targets where seen.insert(tile.id).inserted {
            if tile.canReceiveMessages {
                tile.sendMessage(message)
                sent.append(tile.name)
            } else {
                skipped.append("\(tile.name) (\(tile.status.label.lowercased()))")
            }
        }
        if announce {
            var parts: [String] = []
            if !sent.isEmpty { parts.append("Sent to \(sent.joined(separator: ", "))") }
            if !skipped.isEmpty { parts.append("skipped \(skipped.joined(separator: ", "))") }
            showToast(parts.isEmpty ? "Nobody to send to" : parts.joined(separator: " · "))
        }
        return sent.count
    }

    func focusCommandBar() {
        commandFocusRequest += 1
    }

    // MARK: Pause and resume

    func pauseAll() {
        let working = tiles.filter { $0.kind == .claude && $0.status == .working }
        working.forEach { $0.pause() }
        showToast(working.isEmpty ? "No console is working right now" : "Paused \(working.map(\.name).joined(separator: ", "))")
    }

    func resumeAll() {
        let paused = tiles.filter { $0.status == .paused }
        paused.forEach { $0.resume() }
        showToast(paused.isEmpty ? "No console is paused" : "Resumed \(paused.map(\.name).joined(separator: ", "))")
    }

    // MARK: Keys

    /// Holding Space in an empty command bar dictates. Esc or ⌃C in a working Claude console is noted,
    /// because Claude reports no hook when it's interrupted.
    func handleKey(_ event: NSEvent) -> NSEvent? {
        let noModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if event.keyCode == 49, noModifiers, commandBarFocused, commandText.isEmpty || voice.isListening {
            if event.type == .keyDown {
                if !event.isARepeat { voice.start() }
                return nil
            }
            if event.type == .keyUp {
                voice.stop()
                return nil
            }
        }
        if event.type == .keyDown, event.keyCode == 53 || (event.keyCode == 8 && event.modifierFlags.contains(.control)),
           let responder = window?.firstResponder as? NSView,
           let tile = tiles.first(where: { responder === $0.terminal || responder.isDescendant(of: $0.terminal) }) {
            tile.noteUserInterrupt()
        }
        return event
    }

    // MARK: Mission map

    func mapTeams() -> [MapTeam] {
        func agent(_ tile: TileView) -> MapAgent {
            MapAgent(id: tile.id, name: tile.name, kind: tile.kind, status: tile.status,
                     task: tile.task, activity: tile.activity, path: tile.displayPath)
        }
        var result: [MapTeam] = teams.compactMap { team in
            let members = members(of: team.id)
            guard !members.isEmpty else { return nil }
            var mapTeam = MapTeam(id: team.id.uuidString, name: team.name, color: Theme.teamColor(team.colorIndex),
                                  isUngrouped: false, agents: members.map(agent))
            if let run = workspace?.runs.runs.last(where: { $0.teamID == team.id }) {
                mapTeam.subtitle = run.waiting.map { "Needs you: \($0.message)" } ?? "Run \(run.status.rawValue)"
            }
            return mapTeam
        }
        let loose = tiles.filter { $0.teamID == nil }
        if !loose.isEmpty {
            result.append(MapTeam(id: "ungrouped", name: "Ungrouped", color: Theme.idle, isUngrouped: true, agents: loose.map(agent)))
        }
        return result
    }
}
