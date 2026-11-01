import AppKit

/// Spending limits and leftover worktrees.
extension BoardController {
    // MARK: Spending

    /// A Claude console's status line reported its session's running total ("<session> <dollars>").
    func costReported(_ event: HookEvent) {
        let parts = event.detail.split(separator: " ")
        guard parts.count == 2, let total = Double(parts[1]) else { return }
        let spent = spending.report(session: String(parts[0]), total: total)
        guard spent > 0, let tile = tile(id: event.tileID), tile.runID != nil else { return }
        workspace?.runs.spent(spent, by: tile)
    }

    /// A Claude console's status line reported its account's plan usage.
    func limitsReported(_ event: HookEvent) {
        guard let usage = PlanUsage(report: event.detail) else { return }
        let account = ClaudeAccounts.configFolder(for: tile(id: event.tileID)?.claudeConfigDir)
        spending.reportUsage(usage, account: account)
    }

    /// The account run consoles start in, as plan usage is kept by.
    var currentAccountFolder: String { ClaudeAccounts.configFolder(for: claudeConfigDir) }

    /// Spending went past today's limit: runs pause before their next agent step, and you hear about it once.
    func dailyLimitReached() {
        let limit = spending.dailyAllowance.map(Spending.dollars) ?? "today's limit"
        workspace?.runs.holdForDailyLimit()
        showError("Claude has cost \(Spending.dollars(spending.today)) in AgentBoard today, reaching your \(limit) daily limit. Runs pause until you raise it (from a paused item, or the gear menu); consoles you started yourself keep working.")
        if !NSApp.isActive {
            Notifier.shared.post(title: "Daily spending limit reached", body: "Runs are paused at \(Spending.dollars(spending.today)).")
        }
    }

    /// Refuses one-off Claude calls (the designer, the orchestrator) once today's limit is reached.
    func checkDailySpending(for what: String) -> String? {
        guard spending.overDailyLimit else { return nil }
        return "\(what) would go past today's spending limit (\(spending.todaySummary)). Raise the daily limit in the gear menu first."
    }

    // MARK: Worktrees

    /// Cleans up ~/.agentboard/worktrees a little later, once, however many reasons there are to.
    func scheduleWorktreeSweep(after delay: TimeInterval = 3) {
        pendingSweep?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.sweepWorktrees() }
        pendingSweep = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Moves worktrees whose repository is gone to the Trash, and removes the worktrees of runs that are done or
    /// deleted (unless they have uncommitted changes). Worktrees open consoles work in stay.
    private func sweepWorktrees() {
        let inUse = tiles.map(\.cwd)
        DispatchQueue.global(qos: .utility).async {
            let plan = WorktreeSweep.plan(inUse: inUse)
            guard !plan.isEmpty else { return }
            for entry in plan { Log.info("Cleaning up worktree \(entry.path): \(entry.reason)") }
            let report = WorktreeSweep.perform(plan)
            for path in report.trashed { Log.info("Moved \(path) to the Trash") }
            for path in report.removed { Log.info("Removed \(path)") }
            for line in report.kept { Log.warning("Kept worktree \(line)") }
            guard !report.trashed.isEmpty else { return }
            let repositories = Set(report.trashed.map { (($0 as NSString).deletingLastPathComponent as NSString).lastPathComponent })
            let count = report.trashed.count
            DispatchQueue.main.async { [weak self] in
                self?.showToast("Moved \(count) leftover worktree\(count == 1 ? "" : "s") of \(repositories.sorted().joined(separator: ", ")) to the Trash: \(count == 1 ? "its" : "their") repository is gone")
            }
        }
    }
}
