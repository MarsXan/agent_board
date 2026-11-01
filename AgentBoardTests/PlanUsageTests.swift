import XCTest

/// Claude plan usage limits, and turns that end on an API error.
final class PlanUsageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_450_000)

    func testUsageReportsAreRead() throws {
        let usage = try XCTUnwrap(PlanUsage(report: "23 1793457000 53.5 1793520000"))
        XCTAssertEqual(usage.fiveHour, PlanUsage.Window(percent: 23, resetsAt: Date(timeIntervalSince1970: 1_793_457_000)))
        XCTAssertEqual(usage.sevenDay?.percent, 53.5)
        XCTAssertEqual(PlanUsage(report: "- - 80 1793520000")?.fiveHour, nil, "a window that isn't reported")
        XCTAssertNil(PlanUsage(report: "- - - -"), "accounts without plan limits report nothing")
        XCTAssertNil(PlanUsage(report: "garbage"))
        XCTAssertEqual(usage.summary(at: now), "5-hour 23% · 7-day 54%")
    }

    func testTheLimitIsCheckedAgainstWindowsThatHaventReset() throws {
        let soon = now.addingTimeInterval(3_600), later = now.addingTimeInterval(86_400)
        var usage = PlanUsage(fiveHour: .init(percent: 92, resetsAt: soon), sevenDay: .init(percent: 40, resetsAt: later))
        XCTAssertEqual(usage.over(90, at: now)?.name, "5-hour")
        XCTAssertNil(usage.over(95, at: now))
        XCTAssertNil(usage.over(90, at: soon.addingTimeInterval(1)), "once it resets, old usage no longer counts")
        usage.sevenDay?.percent = 97
        XCTAssertEqual(usage.over(90, at: now)?.name, "7-day", "both are over: the one that lasts longer")
        XCTAssertEqual(usage.summary(at: soon.addingTimeInterval(1)), "7-day 97%")
    }

    func testAPIErrorsAreSorted() {
        XCTAssertEqual(APIFailure.kind(of: "rate_limit"), .limit)
        for error in ["overloaded", "server_error", "unknown"] { XCTAssertEqual(APIFailure.kind(of: error), .transient, error) }
        for error in ["authentication_failed", "billing_error", "oauth_org_not_allowed", "invalid_request", "max_output_tokens"] {
            XCTAssertEqual(APIFailure.kind(of: error), .needsPerson, error)
        }
    }

    func testResetTimesAreReadFromTheLimitMessage() throws {
        var tehran = Calendar(identifier: .gregorian)
        tehran.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tehran"))
        // 2026-11-01 15:00 in Tehran.
        let afternoon = try XCTUnwrap(tehran.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 15)))

        let reset = try XCTUnwrap(APIFailure.resetTime(in: "You've hit your limit · resets 5:30pm (Asia/Tehran)", after: afternoon))
        XCTAssertEqual(tehran.dateComponents([.day, .hour, .minute], from: reset), DateComponents(day: 1, hour: 17, minute: 30))
        let morning = try XCTUnwrap(APIFailure.resetTime(in: "You've hit your limit · resets 9am (Asia/Tehran)", after: afternoon))
        XCTAssertEqual(tehran.dateComponents([.day, .hour], from: morning), DateComponents(day: 2, hour: 9), "a time already past is tomorrow")
        let noon = try XCTUnwrap(APIFailure.resetTime(in: "resets 12pm (Asia/Tehran)", after: afternoon))
        XCTAssertEqual(tehran.component(.hour, from: noon), 12)

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let dated = try XCTUnwrap(APIFailure.resetTime(in: "You've hit your weekly limit · resets Nov 4, 5pm (UTC)", after: afternoon))
        XCTAssertEqual(utc.dateComponents([.month, .day, .hour], from: dated), DateComponents(month: 11, day: 4, hour: 17))
        let clock = try XCTUnwrap(APIFailure.resetTime(in: "resets 17:45 (UTC)", after: afternoon))
        XCTAssertEqual(utc.dateComponents([.hour, .minute], from: clock), DateComponents(hour: 17, minute: 45))

        XCTAssertNil(APIFailure.resetTime(in: "You've hit your org's monthly usage limit", after: afternoon), "no time given")
        XCTAssertNil(APIFailure.resetTime(in: "API Error: Rate limit reached", after: afternoon))
    }
}
