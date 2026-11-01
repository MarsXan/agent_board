import Foundation

/// The spending limits and today's spending, saved to `spending.json` beside the board.
@MainActor
final class SpendingTracker: ObservableObject {
    private struct Saved: Codable {
        var limits: SpendingLimits
        var ledger: SpendLedger
        /// Percent of a plan limit at which runs stop starting steps; 0 is off, missing is the standard 90.
        var planLimitPercent: Double?
        /// Account folder → its last reported plan usage.
        var usage: [String: PlanUsage]?
    }

    static let planLimitChoices: [Double] = [80, 90, 95]

    @Published var limits: SpendingLimits {
        didSet {
            guard limits != oldValue else { return }
            Log.info("Spending limits: \(describe(limits.perRun)) per run, \(describe(limits.perDay)) per day")
            if !overDailyLimit { warnedDay = nil }
            save()
            onLimitsChanged?()
        }
    }
    @Published private(set) var ledger: SpendLedger
    /// Percent of a plan usage limit (5-hour or 7-day) at which runs stop starting agent steps; nil is off.
    @Published var planLimit: Double? {
        didSet {
            guard planLimit != oldValue else { return }
            Log.info("Plan limit: \(planLimit.map { "\(Int($0))%" } ?? "off")")
            save()
            onUsageChanged?()
        }
    }
    /// Account folder → its last reported plan usage.
    @Published private(set) var usage: [String: PlanUsage] = [:]
    /// Called when plan usage or the plan limit changes, so runs can pause or carry on.
    var onUsageChanged: (() -> Void)?
    /// Called when spending crosses today's limit (once, until the limit is raised).
    var onDailyLimitReached: (() -> Void)?
    /// Called when a person changes the limits, so held runs that now fit can carry on.
    var onLimitsChanged: (() -> Void)?

    private let url: URL
    private var pendingSave: DispatchWorkItem?
    /// The day the daily limit was last announced.
    private var warnedDay: String?

    init(url: URL = BoardStore.spendingURL) {
        self.url = url
        if FileManager.default.fileExists(atPath: url.path),
           let saved = Log.attempt("Couldn't read spending from \(url.path)", {
               let decoder = JSONDecoder()
               decoder.dateDecodingStrategy = .iso8601
               return try decoder.decode(Saved.self, from: Data(contentsOf: url))
           }) {
            limits = saved.limits
            ledger = saved.ledger
            ledger.roll(to: Date())
            planLimit = saved.planLimitPercent.map { $0 > 0 ? $0 : nil } ?? 90
            usage = saved.usage ?? [:]
        } else {
            limits = .standard
            ledger = SpendLedger()
            planLimit = 90
        }
        if overDailyLimit { warnedDay = ledger.day }
    }

    var today: Double { ledger.day == SpendLedger.dayKey(Date()) ? ledger.today : 0 }
    var dailyAllowance: Double? { ledger.dailyAllowance(limits) }
    var overDailyLimit: Bool { ledger.overDailyLimit(limits) }

    /// "Spent today: $12.30 of $100"
    var todaySummary: String {
        var text = "Spent today: \(Spending.dollars(today))"
        if let allowance = dailyAllowance { text += " of \(Spending.dollars(allowance))" }
        return text
    }

    /// A Claude console's session reported its running total. Returns what it spent since its last report.
    @discardableResult
    func report(session: String, total: Double) -> Double {
        let spent = ledger.report(session: session, total: total)
        changed()
        return spent
    }

    /// A `claude -p` call (the designer, the orchestrator) cost this much.
    func add(_ amount: Double, for what: String) {
        guard amount > 0 else { return }
        ledger.add(amount)
        Log.info("\(what) cost \(Spending.dollars(amount)); \(todaySummary)")
        changed()
    }

    /// A console's status line reported its account's plan usage.
    func reportUsage(_ report: PlanUsage, account: String) {
        guard usage[account] != report else { return }
        let wasOver = planLimit.flatMap { usage[account]?.over($0) } != nil
        usage[account] = report
        let isOver = planLimit.flatMap { report.over($0) } != nil
        if isOver != wasOver { Log.info("Plan usage of \(account): \(report.summary())") }
        scheduleSave()
        onUsageChanged?()
    }

    /// Why runs in this account shouldn't start agent steps now, and when that ends; nil when they can.
    func planHold(account: String, at date: Date = Date()) -> (message: String, until: Date)? {
        guard let planLimit, let (name, window) = usage[account]?.over(planLimit, at: date) else { return nil }
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = Calendar.current.isDate(window.resetsAt, inSameDayAs: date) ? .none : .medium
        return ("Claude's \(name) limit is \(Int(window.percent.rounded()))% used, past your \(Int(planLimit))% line; it resets at \(formatter.string(from: window.resetsAt))",
                window.resetsAt)
    }

    /// "Plan: 5-hour 23% · 7-day 53%" for an account, when it reported any.
    func usageSummary(account: String) -> String? {
        guard let summary = usage[account]?.summary(), !summary.isEmpty else { return nil }
        return "Plan: " + summary
    }

    /// Lets today go one more daily limit further.
    func raiseToday() {
        guard let perDay = limits.perDay else { return }
        ledger.raiseToday(by: perDay)
        warnedDay = nil
        Log.info("Raised today's spending limit to \(Spending.dollars(dailyAllowance ?? 0))")
        changed()
        onLimitsChanged?()
    }

    private func changed() {
        if overDailyLimit, warnedDay != ledger.day {
            warnedDay = ledger.day
            Log.warning("Reached the daily spending limit: \(todaySummary)")
            onDailyLimitReached?()
        }
        scheduleSave()
    }

    private func describe(_ limit: Double?) -> String {
        limit.map(Spending.dollars) ?? "no limit"
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func save() {
        pendingSave?.cancel()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let saved = Saved(limits: limits, ledger: ledger, planLimitPercent: planLimit ?? 0, usage: usage)
        Log.attempt("Couldn't save spending to \(url.path)") {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(saved).write(to: url, options: .atomic)
        }
    }
}
