import Foundation

/// How a merge step's pass over its repositories ends. The first that applies wins: something failed, files need
/// your approval, the latest main conflicts, the checks failed on what would land, a pull request hasn't merged
/// yet, nothing landed, or it's done.
enum MergeOutcome: Equatable {
    case failed(String)
    case needsApproval([String])
    case conflicts([String])
    case checksFailed(String)
    /// Pull requests still open on GitHub. The step waits for them, since the next step (or the next item of a
    /// backlog) builds on main.
    case waiting(pullRequests: [String])
    /// A merge that landed nothing: most likely no step did its work, so a person looks before the run says done.
    case nothingToMerge
    case done

    static let nothingToMergeMessage = "Nothing to merge: no step changed any files"

    /// `pending` maps a repository to its pull request that hasn't merged; `landed` counts the repositories whose
    /// changes reached main in this pass. `merging` is false for commit and tag steps, which land nothing.
    static func of(failure: String?, needsApproval: [String], conflicts: [String], checkFailure: String?,
                   pending: [String: String], landed: Int, merging: Bool) -> MergeOutcome {
        if let failure { return .failed(failure) }
        if !needsApproval.isEmpty { return .needsApproval(needsApproval) }
        if !conflicts.isEmpty { return .conflicts(conflicts) }
        if let checkFailure { return .checksFailed(checkFailure) }
        if !pending.isEmpty { return .waiting(pullRequests: pending.values.sorted()) }
        if merging, landed == 0 { return .nothingToMerge }
        return .done
    }
}
