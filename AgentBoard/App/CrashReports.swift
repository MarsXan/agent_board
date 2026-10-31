import Foundation

/// Crash reports macOS wrote for AgentBoard since it last started (~/Library/Logs/DiagnosticReports).
enum CrashReports {
    private static let lastLaunchKey = "lastLaunch"

    /// The reports newer than the previous launch, newest first; also records this launch.
    static func sinceLastLaunch() -> [URL] {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: lastLaunchKey) as? Date
        defaults.set(Date(), forKey: lastLaunchKey)
        guard let previous else { return [] }
        let folder = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/DiagnosticReports")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { url in
            guard url.lastPathComponent.hasPrefix("AgentBoard"), ["ips", "crash"].contains(url.pathExtension) else { return false }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return (modified ?? .distantPast) > previous
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
