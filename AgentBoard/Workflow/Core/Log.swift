import Foundation
import os

/// AgentBoard's log: `~/Library/Logs/AgentBoard/agentboard.log` (kept under 2 MB, with one older file beside it),
/// and the unified log under the `com.marsxan.AgentBoard` subsystem, so Console.app shows it too.
/// Failures that the app works around still leave a line here to find later.
enum Log {
    enum Level: String {
        case info = "INFO", warning = "WARN", error = "ERROR"
    }

    /// Where lines go. `AGENTBOARD_LOG_FILE` points it elsewhere (test instances); tests set it directly.
    static var fileURL: URL? = {
        if let override = ProcessInfo.processInfo.environment["AGENTBOARD_LOG_FILE"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs/AgentBoard/agentboard.log")
    }()

    static var maxBytes = 2_000_000
    private static let queue = DispatchQueue(label: "com.marsxan.AgentBoard.log")
    private static let system = Logger(subsystem: "com.marsxan.AgentBoard", category: "app")
    private static let stamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func info(_ message: String, file: String = #fileID, line: Int = #line) {
        write(.info, message, file: file, line: line)
    }

    static func warning(_ message: String, file: String = #fileID, line: Int = #line) {
        write(.warning, message, file: file, line: line)
    }

    static func error(_ message: String, _ error: Error? = nil, file: String = #fileID, line: Int = #line) {
        write(.error, error.map { "\(message): \(describe($0))" } ?? message, file: file, line: line)
    }

    /// `try?` that leaves a trace: runs `body`, and on a throw logs `what` with the error and returns nil.
    @discardableResult
    static func attempt<T>(_ what: String, file: String = #fileID, line: Int = #line, _ body: () throws -> T) -> T? {
        do {
            return try body()
        } catch {
            Self.error(what, error, file: file, line: line)
            return nil
        }
    }

    /// Waits until every line so far is on disk (tests, and before the app quits).
    static func flush() {
        queue.sync {}
    }

    static func describe(_ error: Error) -> String {
        let localized = error.localizedDescription
        let raw = String(describing: error)
        return localized == raw || raw.count > 600 ? localized : "\(localized) (\(raw))"
    }

    private static func write(_ level: Level, _ message: String, file: String, line: Int) {
        let source = "\((file as NSString).lastPathComponent):\(line)"
        switch level {
        case .info: system.info("\(message, privacy: .public)")
        case .warning: system.warning("\(message, privacy: .public)")
        case .error: system.error("\(message, privacy: .public)")
        }
        guard let url = fileURL else { return }
        let text = "\(stamp.string(from: Date())) \(level.rawValue) [\(source)] \(message)\n"
        queue.async { append(text, to: url) }
    }

    private static func append(_ text: String, to url: URL) {
        let files = FileManager.default
        if let size = (try? files.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes {
            let older = url.deletingPathExtension().appendingPathExtension("1.log")
            try? files.removeItem(at: older)
            try? files.moveItem(at: url, to: older)
        }
        if !files.fileExists(atPath: url.path) {
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            files.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
    }
}
