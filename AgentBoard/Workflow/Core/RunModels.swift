import Foundation

enum RunStatus: String, Codable {
    case running, waiting, done, failed, cancelled

    var isFinished: Bool { self == .done || self == .failed || self == .cancelled }
}

enum NodeStatus: String, Codable {
    /// `stopped`: the step ended without a way forward (a timeout, no verdict, its console exited) and waits for
    /// a person. Unlike `done`, it holds up a wait step it feeds.
    case idle, queued, running, done, stopped
}

/// How a person answers a run that is waiting.
enum HumanAnswer: String, Codable, CaseIterable {
    /// At a gate: approve. At a stop: carry on as if the step succeeded.
    case approved
    /// At a gate: reject. At a stop: cancel the run.
    case rejected
    /// At a gate: send back with a note. At a stop: retry the step with the note.
    case sentBack = "sent-back"
}

struct Finding: Codable, Equatable {
    var severity: String?
    var file: String?
    var line: Int?
    var rule: String?
    var evidence: String?
    var suggestion: String?
    var confidence: Int?

    var oneLine: String {
        var place = file ?? ""
        if let line, !place.isEmpty { place += ":\(line)" }
        let parts = [severity.map { "[\($0)]" }, place.isEmpty ? nil : place, evidence, suggestion.map { "→ \($0)" }]
        return parts.compactMap { $0 }.joined(separator: " ")
    }
}

/// An item a step proposed, such as the planner's backlog.
struct ProposedItem: Codable, Equatable {
    var kind: ItemKind
    var title: String
    var body: String
    var priority: ItemPriority
    var components: [String]
    /// Earlier items this one needs merged first: their titles, or their 1-based numbers in the list.
    var dependsOn: [String] = []
    var size: ItemSize?
}

/// What one step produced.
struct StepRecord: Codable, Equatable, Identifiable {
    var id = UUID()
    var node: String
    var round: Int
    var verdict: String
    var summary = ""
    var findings: [Finding] = []
    var artifacts: [String] = []
    /// A check's or git action's output, or a person's note.
    var output: String?
    var startedAt: Date?
    var finishedAt = Date()
    /// What this round of the step cost (Claude's estimate), for agent steps.
    var spent: Double?
    /// A person pressed Continue at a step that had stopped, rather than the step (or a gate's answer) giving this.
    var continued: Bool?
}

struct NodeRunState: Codable, Equatable {
    var status: NodeStatus = .idle
    /// How many times the node has started in this run.
    var round = 0
    var verdict: String?
    /// The console an agent step uses; kept so `session: resume` can come back to it.
    var tileID: UUID?
    var feedback: String?
    var startedAt: Date?
    var nudged = false
    var childRuns: [String] = []
    /// Why the step stopped, kept so its question can be asked once an earlier one is answered.
    var stopReason: String?
    var stopDetail: String?
    /// Times this round was retried after a passing API error (an overloaded API).
    var apiRetries: Int?
    /// Times this round's console was started again after it exited, went missing or stopped taking messages.
    var restarts: Int?
    /// What the current round has cost so far.
    var spent: Double?
    /// A gate reached with every verdict before it passing, so autopilot may approve it.
    var smooth: Bool?
}

/// Why a run is waiting for a person.
struct WaitReason: Codable, Equatable {
    var node: String
    var message: String
    /// A human node in the workflow (approve, reject, send back) rather than a step that stopped.
    var isGate: Bool
    /// Findings or output that led here.
    var detail: String?
    /// When the run started waiting.
    var since: Date?
}

struct LedgerEntry: Codable, Equatable {
    var at = Date()
    var node: String?
    var text: String
}

/// One item going through one workflow. Saved to `.agentboard/runs/<id>/state.json`.
struct RunState: Codable, Equatable, Identifiable {
    var id: String
    var itemID: String
    var workflowID: String
    var status: RunStatus = .running
    var waiting: WaitReason?
    var branch: String
    /// Repository root → this run's worktree in it.
    var worktrees: [String: String] = [:]
    var nodes: [String: NodeRunState] = [:]
    var edgeCounts: [String: Int] = [:]
    /// Join → (source → verdict) for the round in progress.
    var arrivals: [String: [String: String]] = [:]
    var records: [StepRecord] = []
    var ledger: [LedgerEntry] = []
    var createdAt = Date()
    var updatedAt = Date()
    var pullRequestURL: String?
    /// Repository root → its pull request that hasn't merged yet; the merge step waits for them. Optional, so
    /// older state files load.
    var pullRequests: [String: String]?
    /// Merge step → repository → the run's commit that reached main in it, so a later pass of the same step (waiting
    /// for a pull request, or retried) doesn't land it again.
    var landedCommits: [String: [String: String]]?
    var parentRun: String?
    /// The board team that holds this run's consoles.
    var teamID: UUID?
    /// A person approved merging files under human-review-paths.
    var mergeApproved = false
    /// What this run's agent steps have cost so far, in dollars (Claude's estimate). Optional, like the
    /// fields below, so runs saved before spending was tracked still load.
    var spent: Double?
    /// The run's own spending limit once a person let it go past the standard one.
    var allowance: Double?
    /// Set while the run waits for a person to allow more spending; no agent step starts meanwhile.
    var hold: SpendingHold?
    /// Repository → the commit at which every check this run needs last passed, so a merge re-runs them only when
    /// the code has changed since (main was merged in, or someone committed after the checks).
    var checkedCommits: [String: String]?
    /// Install commands that succeeded in this run's worktrees, with the fingerprint of their lockfiles then, so they
    /// aren't run again until a lockfile changes.
    var installed: [String: String]?
    /// A person chose to carry on past the plan's usage limit; it isn't checked for this run until then.
    var planOverride: Date?
    /// Seconds the run spent waiting for a person, over all its questions.
    var waited: Double?

    /// Waiting at a step, or held for spending: either way it needs a person.
    var needsPerson: Bool { status == .waiting || (hold != nil && !status.isFinished) }

    /// A person approved this run, at a gate or at a merge that stopped, so files under human-review-paths may merge.
    /// Continue past a stopped step isn't an approval, even at a gate whose answer had no step after it.
    var approvedByPerson: Bool {
        mergeApproved || records.contains { $0.verdict == HumanAnswer.approved.rawValue && $0.continued != true }
    }

    func node(_ id: String) -> NodeRunState { nodes[id] ?? NodeRunState() }

    /// A step's console spent this much. It counts for the run, and for the step's open round; a report that comes
    /// after the round ended (the status line can trail the Stop hook) goes on that round's record.
    mutating func add(spent amount: Double, node nodeID: String?) {
        spent = (spent ?? 0) + amount
        guard let nodeID, var node = nodes[nodeID] else { return }
        if node.status == .running || node.status == .stopped {
            node.spent = (node.spent ?? 0) + amount
            nodes[nodeID] = node
        } else if let index = records.lastIndex(where: { $0.node == nodeID }) {
            records[index].spent = (records[index].spent ?? 0) + amount
        }
    }

    func latestRecord(_ node: String) -> StepRecord? { records.last { $0.node == node } }

    var activeNodes: [String] {
        nodes.filter { $0.value.status == .running || $0.value.status == .queued }.map(\.key).sorted()
    }

    mutating func log(_ text: String, node: String? = nil) {
        ledger.append(LedgerEntry(node: node, text: text))
        updatedAt = Date()
    }

    static func newID(for item: WorkItem, date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return "\(formatter.string(from: date))-\(Slug.make(item.title, limit: 24))"
    }

    static func branchName(for item: WorkItem, runID: String) -> String {
        // The run ID starts with yyyyMMdd-HHmmss; the time keeps branches for the same title apart.
        "ab/\(item.kind.rawValue)/\(Slug.make(item.title, limit: 32))-\(runID.prefix(15).suffix(6))"
    }
}

/// What the engine needs done next. The app performs these; tests and the dry run simulate them.
enum RunEffect: Equatable {
    case startAgent(node: String, round: Int)
    case runCheck(node: String)
    case runGit(node: String, action: GitAction)
    case startChildren(node: String)
    case waitForPerson(node: String)
    /// Autopilot approved this gate; the person hears about it without being stopped.
    case approvedByAutopilot(node: String)
    case finished(RunStatus)
}
