import Foundation

/// Where a run's time and money went: each step's rounds with how long they took and what they cost, the time spent
/// waiting for a person, and the rework (steps that ran more than once).
struct RunReport: Equatable {
    struct Step: Equatable {
        var node: String
        var title: String
        var kind: NodeKind
        var round: Int
        var verdict: String
        var seconds: Double
        var spent: Double
    }

    var steps: [Step]
    /// From start to the end, or to now for a run still going.
    var totalSeconds: Double
    var agentSeconds: Double
    /// Checks and git.
    var machineSeconds: Double
    var waitingSeconds: Double
    var spent: Double
    /// Extra rounds of agent steps, beyond each one's first.
    var reworkRounds: Int

    static func make(run: RunState, workflow: WorkflowDefinition?, title: (String) -> String, now: Date = Date()) -> RunReport {
        let steps: [Step] = run.records.map { record in
            let kind = workflow?.node(record.node)?.kind ?? .agent
            let seconds = record.startedAt.map { max(0, record.finishedAt.timeIntervalSince($0)) } ?? 0
            return Step(node: record.node, title: title(record.node), kind: kind, round: record.round, verdict: record.verdict,
                        seconds: kind == .human ? 0 : seconds, spent: record.spent ?? 0)
        }
        let end = run.status.isFinished ? run.updatedAt : now
        let rework = steps.filter { $0.kind == .agent && $0.round > 1 }.count
        return RunReport(steps: steps,
                         totalSeconds: max(0, end.timeIntervalSince(run.createdAt)),
                         agentSeconds: steps.filter { $0.kind == .agent }.reduce(0) { $0 + $1.seconds },
                         machineSeconds: steps.filter { $0.kind == .check || $0.kind == .git }.reduce(0) { $0 + $1.seconds },
                         waitingSeconds: (run.waited ?? 0) + (run.waiting?.since.map { max(0, now.timeIntervalSince($0)) } ?? 0),
                         spent: run.spent ?? 0,
                         reworkRounds: rework)
    }

    /// "1 h 4 min", "12 min", "40 s".
    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total) s" }
        let minutes = total / 60
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes / 60) h \(minutes % 60) min"
    }
}

/// Across a project's runs: how each workflow does, which steps cost and take the most, and where runs wait for you.
struct ProjectReport: Equatable {
    struct WorkflowLine: Equatable {
        var id: String
        var name: String
        var runs: Int
        var done: Int
        var failed: Int
        var medianSeconds: Double
        var medianSpent: Double
        /// Runs that sent work back at least once.
        var reworked: Int
    }

    struct StepLine: Equatable {
        var title: String
        var count: Int
        var seconds: Double
        var spent: Double
    }

    var workflows: [WorkflowLine]
    var costliest: [StepLine]
    var slowest: [StepLine]
    var spent: Double
    var waitingSeconds: Double

    static func make(runs: [RunState], workflows: [WorkflowDefinition], title: (RunState, String) -> String, now: Date = Date()) -> ProjectReport {
        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return 0 }
            return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        }
        var lines: [WorkflowLine] = []
        var steps: [String: StepLine] = [:]
        var waiting = 0.0
        for (id, group) in Dictionary(grouping: runs, by: \.workflowID).sorted(by: { $0.key < $1.key }) {
            let workflow = workflows.first { $0.id == id }
            let reports = group.map { run in RunReport.make(run: run, workflow: workflow, title: { title(run, $0) }, now: now) }
            // Typical time and cost come from runs that got done: a run cancelled early says little about either.
            let finished = zip(group, reports).filter { $0.0.status == .done }.map(\.1)
            lines.append(WorkflowLine(id: id, name: workflow?.name ?? id, runs: group.count,
                                      done: group.filter { $0.status == .done }.count,
                                      failed: group.filter { $0.status == .failed || $0.status == .cancelled }.count,
                                      medianSeconds: median(finished.map(\.totalSeconds)), medianSpent: median(finished.map(\.spent)),
                                      reworked: reports.filter { $0.reworkRounds > 0 }.count))
            for report in reports {
                waiting += report.waitingSeconds
                for step in report.steps where step.kind == .agent || step.kind == .check {
                    var line = steps[step.title] ?? StepLine(title: step.title, count: 0, seconds: 0, spent: 0)
                    line.count += 1
                    line.seconds += step.seconds
                    line.spent += step.spent
                    steps[step.title] = line
                }
            }
        }
        return ProjectReport(workflows: lines,
                             costliest: steps.values.filter { $0.spent > 0 }.sorted { $0.spent > $1.spent }.prefix(5).map { $0 },
                             slowest: steps.values.filter { $0.seconds > 0 }.sorted { $0.seconds > $1.seconds }.prefix(5).map { $0 },
                             spent: runs.reduce(0) { $0 + ($1.spent ?? 0) }, waitingSeconds: waiting)
    }
}
