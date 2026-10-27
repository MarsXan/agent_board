import Foundation

/// What a console runs.
enum AgentKind: String, Codable, CaseIterable, Identifiable {
    case claude, codex, gemini, shell

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini CLI"
        case .shell: "Shell"
        }
    }

    /// The CLI to run, or nil for a plain shell.
    var command: String? {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .gemini: "gemini"
        case .shell: nil
        }
    }
}

struct TileRecord: Codable {
    var id: UUID
    var name: String
    var cwd: String
    var sessionID: UUID
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    // Added after the first version, so optional to keep older boards loading.
    var kind: AgentKind?
    var teamID: UUID?
    var role: String?
    /// The repository this console's git worktree belongs to; `cwd` is then the worktree folder.
    var worktreeOf: String?
    /// Set for a console that runs a workflow step.
    var runID: String?
    var nodeID: String?
}

extension TileRecord {
    init(id: UUID = UUID(), name: String, cwd: String, sessionID: UUID = UUID(), frame: CGRect) {
        self.init(id: id, name: name, cwd: cwd, sessionID: sessionID,
                  x: frame.minX, y: frame.minY, width: frame.width, height: frame.height)
    }

    var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

struct TeamRecord: Codable, Identifiable {
    var id: UUID
    var name: String
    /// Added to the system prompt of every Claude console in the team.
    var role: String?
    var colorIndex: Int
}

struct BoardRecord: Codable {
    var version = 1
    var projectPath: String
    var magnification: Double
    var visibleCenterX: Double
    var visibleCenterY: Double
    /// Back to front.
    var tiles: [TileRecord]
    var teams: [TeamRecord]?
    var defaultKind: AgentKind?
    var permissionMode: String?
    var useWorktrees: Bool?
}

enum BoardStore {
    /// `AGENTBOARD_BOARD_FILE` points the app at another board, which keeps test runs away from the real one.
    static let fileURL: URL = {
        if let override = ProcessInfo.processInfo.environment["AGENTBOARD_BOARD_FILE"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return supportDirectory.appendingPathComponent("board.json")
    }()

    static let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("AgentBoard")

    static func load() -> BoardRecord? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(BoardRecord.self, from: data)
    }

    static func save(_ record: BoardRecord) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(record).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("AgentBoard: could not save board: \(error)")
        }
    }
}
