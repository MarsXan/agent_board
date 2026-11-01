import Foundation

struct PlanAssignment: Identifiable {
    let id = UUID()
    let agent: String
    let task: String
    /// The console the agent name matched, or nil if the plan named someone who isn't on the board.
    let tileID: UUID?
}

struct OrchestratorPlan {
    let request: String
    let summary: String
    let assignments: [PlanAssignment]
}

struct PlanFailure: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

/// Turns a request into one task per agent with a headless `claude -p` run. The plan is shown for
/// review; nothing reaches the consoles until the user sends it.
@MainActor
final class Orchestrator: ObservableObject {
    @Published private(set) var isPlanning = false
    @Published var plan: OrchestratorPlan?
    @Published private(set) var tasksSent = 0
    private var process: Process?

    func plan(request: String, board: BoardController) {
        guard !isPlanning else {
            board.showToast("The orchestrator is still planning the last request")
            return
        }
        if let refusal = board.checkDailySpending(for: "Planning") {
            board.showError(refusal)
            return
        }
        let agents = board.agentTiles.map { ($0.name, $0.id) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        // Read-only: the planner may look at the project, but not change it.
        process.arguments = ["claude", "-p", Self.prompt(for: request, board: board),
                             "--output-format", "json", "--effort", "low",
                             "--disallowedTools", "Bash Edit Write NotebookEdit"] + DesignerModel.leanArguments()
        process.environment = AgentLauncher.baseEnvironment()
        process.currentDirectoryURL = URL(fileURLWithPath: board.projectPath)
        self.process = process
        isPlanning = true

        DispatchQueue.global(qos: .userInitiated).async {
            let output = Self.run(process)
            let cost = (try? output.get()).flatMap { Spending.resultCost(String(decoding: $0, as: UTF8.self)) }
            let result = output.flatMap { Self.parse($0, request: request, agents: agents) }
            DispatchQueue.main.async {
                if let cost { board.spending.add(cost, for: "The orchestrator's plan") }
                if case .failure(let failure) = result { Log.warning("The orchestrator failed: \(failure.localizedDescription)") }
                guard self.process === process else { return }
                self.process = nil
                self.isPlanning = false
                switch result {
                case .success(let plan) where plan.assignments.isEmpty:
                    board.showToast("The orchestrator assigned nothing. \(plan.summary)")
                case .success(let plan):
                    self.plan = plan
                case .failure(let failure):
                    board.showToast("Orchestrator: \(failure.localizedDescription)")
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
            if self?.process === process { self?.cancel() }
        }
    }

    func cancel() {
        process?.terminate()
        process = nil
        isPlanning = false
    }

    func send(_ plan: OrchestratorPlan, board: BoardController) {
        var sent = 0
        for assignment in plan.assignments {
            guard let id = assignment.tileID, let tile = board.tiles.first(where: { $0.id == id }) else { continue }
            sent += board.deliver(assignment.task, to: [tile], announce: false)
        }
        tasksSent += sent
        self.plan = nil
        board.showToast("Sent \(sent) of \(plan.assignments.count) task\(plan.assignments.count == 1 ? "" : "s")")
    }

    private static func prompt(for request: String, board: BoardController) -> String {
        let agents = board.agentTiles.map { tile -> String in
            let team = board.team(tile.teamID)
            var line = "- \(tile.name) (\(tile.kind.title)"
            if let team { line += ", \(team.name) team" }
            line += ", \(tile.status.label.lowercased())"
            if tile.status == .working, !tile.task.isEmpty { line += ", busy with: \(tile.task.prefix(120))" }
            line += ")"
            let roles = [team?.role, tile.role].compactMap { $0 }.filter { !$0.isEmpty }
            if !roles.isEmpty { line += " Role: " + String(roles.joined(separator: " ").prefix(240)) }
            return line
        }
        return """
        You are the orchestrator of AgentBoard, where several AI coding agents work in parallel on the project in \(board.projectPath).

        Agents:
        \(agents.joined(separator: "\n"))

        Split the request below into tasks and give each task to one agent, using their teams and roles to choose. \
        Skip agents that aren't needed, and give each agent at most one task. Agents can't see this plan or each other's tasks, \
        so write each task as self-contained, concrete instructions in one paragraph. If two agents might touch the same files, \
        say which files each one owns. You may read the project's files to plan, but don't change anything.

        Reply with only a JSON object and nothing before or after it:
        {"summary": "<one sentence>", "assignments": [{"agent": "<agent name>", "task": "<instructions>"}]}

        Request: \(request)
        """
    }

    nonisolated private static func run(_ process: Process) -> Result<Data, PlanFailure> {
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return .failure(PlanFailure("couldn't start claude: \(error.localizedDescription)"))
        }
        // Drain stderr alongside stdout so neither pipe fills up and stalls claude.
        var errorData = Data()
        let drained = DispatchGroup()
        drained.enter()
        DispatchQueue.global().async {
            errorData = errors.fileHandleForReading.readDataToEndOfFile()
            drained.leave()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        drained.wait()
        process.waitUntilExit()
        if process.terminationReason == .uncaughtSignal { return .failure(PlanFailure("planning was cancelled")) }
        guard !data.isEmpty else {
            let message = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(PlanFailure(message.isEmpty ? "claude exited with status \(process.terminationStatus)" : message))
        }
        return .success(data)
    }

    nonisolated private static func parse(_ data: Data, request: String, agents: [(String, UUID)]) -> Result<OrchestratorPlan, PlanFailure> {
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            return .failure(PlanFailure("claude's output wasn't JSON"))
        }
        // One result object; some versions printed an array of messages ending with it.
        let wrapper = (object as? [String: Any]) ?? (object as? [[String: Any]])?.last { $0["type"] as? String == "result" }
        guard let wrapper else { return .failure(PlanFailure("claude's output had no result")) }
        let text = wrapper["result"] as? String ?? ""
        if wrapper["is_error"] as? Bool == true {
            return .failure(PlanFailure(text.isEmpty ? "claude reported an error" : text))
        }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let json = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any] else {
            return .failure(PlanFailure("the plan wasn't valid JSON"))
        }
        let assignments = (json["assignments"] as? [[String: Any]] ?? []).compactMap { item -> PlanAssignment? in
            guard let agent = item["agent"] as? String, let task = item["task"] as? String, !task.isEmpty else { return nil }
            let match = agents.first { mentionKey($0.0) == mentionKey(agent) }
            return PlanAssignment(agent: match?.0 ?? agent, task: task, tileID: match?.1)
        }
        return .success(OrchestratorPlan(request: request, summary: json["summary"] as? String ?? "", assignments: assignments))
    }
}
