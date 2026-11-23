import XCTest

/// How a merge step's pass ends: what it found, in the order a person needs to hear about it.
final class MergeOutcomeTests: XCTestCase {
    private func outcome(failure: String? = nil, needsApproval: [String] = [], conflicts: [String] = [],
                         checkFailure: String? = nil, pending: [String: String] = [:], landed: Int = 0,
                         merging: Bool = true) -> MergeOutcome {
        MergeOutcome.of(failure: failure, needsApproval: needsApproval, conflicts: conflicts, checkFailure: checkFailure,
                        pending: pending, landed: landed, merging: merging)
    }

    func testWhatGoesFirst() {
        let everything = (failure: "api: push failed", approval: ["api/auth/login.ts"], conflicts: ["api/app.ts"], checks: "1 test failed")
        XCTAssertEqual(outcome(failure: everything.failure, needsApproval: everything.approval, conflicts: everything.conflicts,
                               checkFailure: everything.checks, pending: ["/api": "https://github.com/o/r/pull/1"]),
                       .failed("api: push failed"))
        XCTAssertEqual(outcome(needsApproval: everything.approval, conflicts: everything.conflicts, checkFailure: everything.checks),
                       .needsApproval(["api/auth/login.ts"]))
        XCTAssertEqual(outcome(conflicts: everything.conflicts, checkFailure: everything.checks), .conflicts(["api/app.ts"]))
        XCTAssertEqual(outcome(checkFailure: everything.checks, pending: ["/api": "https://github.com/o/r/pull/1"]),
                       .checksFailed("1 test failed"))
    }

    func testAnOpenPullRequestIsWaitedFor() {
        XCTAssertEqual(outcome(pending: ["/web": "https://github.com/o/web/pull/9", "/api": "https://github.com/o/api/pull/4"], landed: 1),
                       .waiting(pullRequests: ["https://github.com/o/api/pull/4", "https://github.com/o/web/pull/9"]),
                       "even when another repository already landed")
    }

    func testAMergeThatLandsNothingAsks() {
        XCTAssertEqual(outcome(), .nothingToMerge)
        XCTAssertEqual(MergeOutcome.nothingToMergeMessage, "Nothing to merge: no step changed any files")
        XCTAssertEqual(outcome(landed: 1), .done)
        XCTAssertEqual(outcome(merging: false), .done, "a commit or tag step has nothing to land")
    }
}
