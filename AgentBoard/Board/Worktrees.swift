import Foundation

/// Gives a console its own git worktree on a new branch, so parallel agents don't edit the same checkout.
enum Worktrees {
    struct Created {
        let path: String
        let branch: String
        let repository: String
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Worktrees live under ~/.agentboard/worktrees/<repo>/, on branches named agentboard/<console>-<id>.
    static func create(in folder: String, for name: String) -> Result<Created, Failure> {
        let top = git(["-C", folder, "rev-parse", "--show-toplevel"])
        guard top.status == 0, !top.output.isEmpty else {
            return .failure(Failure(errorDescription: "\((folder as NSString).lastPathComponent) is not a git repository"))
        }
        let suffix = UUID().uuidString.prefix(6).lowercased()
        let slug = String(name.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(24))
        let label = "\(slug.isEmpty ? "agent" : slug)-\(suffix)"
        let branch = "agentboard/\(label)"
        let path = NSHomeDirectory() + "/.agentboard/worktrees/\((top.output as NSString).lastPathComponent)/\(label)"
        let added = git(["-C", top.output, "worktree", "add", "-b", branch, path])
        guard added.status == 0 else {
            return .failure(Failure(errorDescription: added.error.isEmpty ? "git worktree add failed" : added.error))
        }
        return .success(Created(path: path, branch: branch, repository: top.output))
    }

    static func branch(at path: String) -> String? {
        let result = git(["-C", path, "rev-parse", "--abbrev-ref", "HEAD"])
        return result.status == 0 ? result.output : nil
    }

    private static func git(_ arguments: [String]) -> (status: Int32, output: String, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "", error.localizedDescription) }
        // git's output here is a line or two, well under the pipe buffer, so reading after exit is safe.
        process.waitUntilExit()
        let read = { (pipe: Pipe) in
            String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (process.terminationStatus, read(output), read(error))
    }
}
