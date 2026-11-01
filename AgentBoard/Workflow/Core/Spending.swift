import Foundation

/// How much AgentBoard may spend on Claude before runs pause. Nil means no limit.
struct SpendingLimits: Codable, Equatable {
    /// What one run's agent steps may cost before the run pauses for you.
    var perRun: Double?
    /// What all of AgentBoard's Claude sessions may cost in a day before every run pauses.
    var perDay: Double?

    static let standard = SpendingLimits(perRun: 25, perDay: 100)
    static let runChoices: [Double] = [5, 10, 25, 50, 100, 250]
    static let dayChoices: [Double] = [25, 50, 100, 200, 500, 1_000]
}

/// Why a run stopped starting agent steps: it reached its own limit, or today's.
struct SpendingHold: Codable, Equatable {
    var message: String
    var daily: Bool
    /// For a hold on the plan's usage limit: when the limit resets and the run carries on by itself.
    var until: Date?
}

/// What AgentBoard's Claude sessions cost, as Claude Code estimates it: the `cost.total_cost_usd` its status line
/// reports for each console, and the `total_cost_usd` of `claude -p` results.
struct SpendLedger: Codable, Equatable {
    struct Session: Codable, Equatable {
        var total: Double
        var seen: Date
    }

    /// The local day `today` counts, as yyyy-MM-dd.
    var day: String
    var today: Double = 0
    /// Room a person added today on top of the daily limit.
    var raisedToday: Double = 0
    /// Session → the last running total Claude reported for it, so each report adds only what's new.
    var sessions: [String: Session] = [:]
    /// Day → what was spent, for the last 30 days.
    var history: [String: Double] = [:]

    init(date: Date = Date()) {
        day = Self.dayKey(date)
    }

    static func dayKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// A session reported its running total. Returns what it spent since its previous report.
    ///
    /// A session's first report only marks where it starts: Claude reports a total as soon as a console opens, and a
    /// resumed session may start from what it spent before. A smaller total than last time means Claude started
    /// counting again (a restarted console), so all of it is new.
    @discardableResult
    mutating func report(session: String, total: Double, at date: Date = Date()) -> Double {
        roll(to: date)
        let last = sessions[session]?.total
        sessions[session] = Session(total: total, seen: date)
        guard let last else { return 0 }
        let spent = total >= last ? total - last : total
        add(spent, at: date)
        return spent
    }

    /// Spending reported as one amount, such as a `claude -p` call.
    mutating func add(_ amount: Double, at date: Date = Date()) {
        roll(to: date)
        guard amount > 0, amount.isFinite else { return }
        today += amount
        history[day] = today
    }

    /// Lets today go one more daily limit further.
    mutating func raiseToday(by amount: Double, at date: Date = Date()) {
        roll(to: date)
        raisedToday += amount
    }

    func dailyAllowance(_ limits: SpendingLimits) -> Double? {
        limits.perDay.map { $0 + raisedToday }
    }

    func overDailyLimit(_ limits: SpendingLimits, at date: Date = Date()) -> Bool {
        guard Self.dayKey(date) == day, let allowance = dailyAllowance(limits) else { return false }
        return today >= allowance
    }

    /// Starts a new day's count once the date changes, and forgets what is more than 30 days old.
    mutating func roll(to date: Date) {
        let key = Self.dayKey(date)
        guard key != day else { return }
        day = key
        today = history[key] ?? 0
        raisedToday = 0
        let cutoff = Self.dayKey(date.addingTimeInterval(-30 * 86_400))
        history = history.filter { $0.key >= cutoff }
        sessions = sessions.filter { $0.value.seen > date.addingTimeInterval(-30 * 86_400) }
    }
}

enum Spending {
    /// "$4.20", or "$0.004" for amounts under a cent.
    static func dollars(_ amount: Double) -> String {
        if amount > 0, amount < 0.01 { return String(format: "$%.3f", amount) }
        return String(format: "$%.2f", amount)
    }

    /// `total_cost_usd` from `claude -p` output: one JSON result, an array of messages ending with it, or
    /// stream-json lines (the last result line).
    static func resultCost(_ text: String) -> Double? {
        func cost(_ object: Any?) -> Double? {
            if let dictionary = object as? [String: Any] {
                return (dictionary["total_cost_usd"] as? NSNumber)?.doubleValue
            }
            if let array = object as? [[String: Any]] {
                return array.last { $0["type"] as? String == "result" }.flatMap { cost($0) }
            }
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let whole = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)), let found = cost(whole) { return found }
        for line in trimmed.split(separator: "\n").reversed() where line.contains("\"total_cost_usd\"") {
            if let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)), let found = cost(object) { return found }
        }
        return nil
    }
}
