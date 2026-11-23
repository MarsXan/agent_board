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

    static func closedMessage(_ url: String) -> String {
        "The pull request \(url) was closed without merging. Retry Step opens a new one; Continue goes on without it."
    }

    static func unreadableMessage(_ url: String) -> String {
        "Can't read the state of \(url) with gh. Check that gh is installed and signed in, then press Retry Step; Continue goes on without it."
    }

    /// Whether Continue at a merge step that stopped with `message` carries on past it. At the others (files that
    /// need your approval, uncommitted work, main that couldn't be brought up to date) it runs the merge again,
    /// now approved.
    static func continueCarriesOn(_ message: String) -> Bool {
        message == nothingToMergeMessage || message.contains("was closed without merging. Retry Step opens a new one")
            || message.hasPrefix("Can't read the state of ")
    }

    /// What a merge pass does with one repository: look at its pull request, count it as landed when the commit it
    /// landed is still the branch's head, or land it.
    enum Action: Equatable {
        case poll(pullRequest: String)
        case landedEarlier
        case land
    }

    /// `pending` maps repositories to their open pull requests; `landed` maps repositories to the branch commit that
    /// reached main earlier in this merge step. A repository with new commits since goes through again.
    static func action(repo: String, head: String?, pending: [String: String], landed: [String: String]) -> Action {
        if let url = pending[repo] { return .poll(pullRequest: url) }
        if let head, landed[repo] == head { return .landedEarlier }
        return .land
    }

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
