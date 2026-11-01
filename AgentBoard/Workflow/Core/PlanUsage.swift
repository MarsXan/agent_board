import Foundation

/// How much of a Claude subscription's usage limits is used, as Claude Code's status line reports it
/// (`rate_limits.five_hour` and `rate_limits.seven_day`). Accounts that pay per use have no such limits.
struct PlanUsage: Codable, Equatable {
    struct Window: Codable, Equatable {
        var percent: Double
        var resetsAt: Date
    }

    var fiveHour: Window?
    var sevenDay: Window?

    init(fiveHour: Window? = nil, sevenDay: Window? = nil) {
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
    }

    /// From the status line's report: "<5-hour %> <5-hour reset, epoch seconds> <7-day %> <7-day reset>", with
    /// "-" for what's missing. Nil when it has neither window.
    init?(report: String) {
        let parts = report.split(separator: " ").map(String.init)
        guard parts.count == 4 else { return nil }
        func window(_ percent: String, _ reset: String) -> Window? {
            guard let percent = Double(percent), let reset = Double(reset) else { return nil }
            return Window(percent: percent, resetsAt: Date(timeIntervalSince1970: reset))
        }
        fiveHour = window(parts[0], parts[1])
        sevenDay = window(parts[2], parts[3])
        if fiveHour == nil, sevenDay == nil { return nil }
    }

    /// The window at or past `threshold` percent that hasn't reset yet (the one that resets last, when both are).
    func over(_ threshold: Double, at date: Date = Date()) -> (name: String, window: Window)? {
        [("5-hour", fiveHour), ("7-day", sevenDay)]
            .compactMap { name, window in window.map { (name, $0) } }
            .filter { $0.1.percent >= threshold && $0.1.resetsAt > date }
            .max { $0.1.resetsAt < $1.1.resetsAt }
    }

    /// "5-hour 23% · 7-day 53%", leaving out windows that have reset since.
    func summary(at date: Date = Date()) -> String {
        [("5-hour", fiveHour), ("7-day", sevenDay)].compactMap { name, window in
            guard let window, window.resetsAt > date else { return nil }
            return "\(name) \(Int(window.percent.rounded()))%"
        }.joined(separator: " · ")
    }
}

/// A turn that ended on an API error (Claude Code's StopFailure hook), and what to do about it.
enum APIFailure {
    enum Kind: Equatable {
        /// The plan's usage limit: wait for it to reset.
        case limit
        /// Overloaded, a server error, a timeout: try again shortly.
        case transient
        /// Login, billing, access or a request Claude can't make: a person has to act.
        case needsPerson
    }

    static func kind(of error: String) -> Kind {
        switch error {
        case "rate_limit": .limit
        case "overloaded", "server_error", "unknown": .transient
        default: .needsPerson
        }
    }

    /// When a limit message says it resets: "You've hit your limit · resets 5:30pm (Asia/Tehran)" → the next 5:30pm
    /// in Tehran after `date`. Also reads "resets 1pm", "resets 17:30" and "resets Nov 4, 5pm". Nil when it names no time.
    static func resetTime(in message: String, after date: Date) -> Date? {
        guard let resets = message.range(of: "resets ", options: .caseInsensitive) else { return nil }
        let rest = String(message[resets.upperBound...])
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        if let zone = rest.range(of: #"\(([A-Za-z_]+(?:/[A-Za-z_+\-0-9]+)*)\)"#, options: .regularExpression),
           let timeZone = TimeZone(identifier: String(rest[zone]).trimmingCharacters(in: CharacterSet(charactersIn: "()"))) {
            calendar.timeZone = timeZone
        }
        // A time with am/pm or a colon, so the day in "Nov 4, 5pm" isn't taken for the hour.
        let patterns = [#"\d{1,2}(?::\d{2})?\s*(?:am|pm)"#, #"\d{1,2}:\d{2}"#]
        guard let time = patterns.lazy.compactMap({ rest.range(of: $0, options: [.regularExpression, .caseInsensitive]) }).first
        else { return nil }
        let text = rest[time].lowercased()
        let digits = text.split { !$0.isNumber }.compactMap { Int($0) }
        guard var hour = digits.first else { return nil }
        let minute = digits.count > 1 ? digits[1] : 0
        if text.hasSuffix("pm"), hour < 12 { hour += 12 }
        if text.hasSuffix("am"), hour == 12 { hour = 0 }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }

        // A date before the time ("Nov 4, 5pm"): that day; otherwise the next time it's that time.
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        let before = rest[..<time.lowerBound].lowercased()
        if let month = months.firstIndex(where: { before.contains($0) }),
           let day = before.split(whereSeparator: { !$0.isNumber }).compactMap({ Int($0) }).first {
            var parts = calendar.dateComponents([.year], from: date)
            parts.month = month + 1
            parts.day = day
            parts.hour = hour
            parts.minute = minute
            guard let candidate = calendar.date(from: parts) else { return nil }
            return candidate > date ? candidate : calendar.date(byAdding: .year, value: 1, to: candidate)
        }
        return calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute), matchingPolicy: .nextTime)
    }
}
