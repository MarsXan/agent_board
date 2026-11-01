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
    /// The Claude account the console runs in: its config folder, or "" for the default account. A console keeps
    /// its account, since its conversation lives there. Nil for consoles saved before accounts could be chosen.
    var claudeConfigDir: String?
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
    /// The Claude account new consoles use: a config folder, or "" for the default account. Nil in boards saved
    /// before accounts could be chosen.
    var claudeConfigDir: String?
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

    /// What went wrong reading the saved board, to tell the person once the board is up.
    private(set) static var loadProblem: String?

    /// The saved board, or nil for a first launch. A board file that can't be read is copied aside first, since
    /// the next save would replace it with an empty board.
    static func load() -> BoardRecord? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        do {
            return try JSONDecoder().decode(BoardRecord.self, from: Data(contentsOf: fileURL))
        } catch {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let backup = fileURL.deletingPathExtension()
                .appendingPathExtension("unreadable-\(formatter.string(from: Date())).json")
            Log.attempt("Couldn't keep a copy of the unreadable board") {
                try FileManager.default.copyItem(at: fileURL, to: backup)
            }
            Log.error("Couldn't read the board at \(fileURL.path); kept a copy at \(backup.path)", error)
            loadProblem = "Couldn't read your saved board, so AgentBoard started with an empty one. The old file is at \((backup.path as NSString).abbreviatingWithTildeInPath)."
            return nil
        }
    }

    /// Spending limits and what was spent, beside the board (so a test board keeps its own).
    static var spendingURL: URL { fileURL.deletingLastPathComponent().appendingPathComponent("spending.json") }

    static func save(_ record: BoardRecord) {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(record).write(to: fileURL, options: .atomic)
        } catch {
            Log.error("Couldn't save the board to \(fileURL.path)", error)
        }
    }
}
