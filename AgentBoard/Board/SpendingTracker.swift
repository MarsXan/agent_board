import Foundation

/// The spending limits and today's spending, saved to `spending.json` beside the board.
@MainActor
final class SpendingTracker: ObservableObject {
    private struct Saved: Codable {
        var limits: SpendingLimits
        var ledger: SpendLedger
    }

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
        } else {
            limits = .standard
            ledger = SpendLedger()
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
        let saved = Saved(limits: limits, ledger: ledger)
        Log.attempt("Couldn't save spending to \(url.path)") {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(saved).write(to: url, options: .atomic)
        }
    }
}
