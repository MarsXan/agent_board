import XCTest

final class WorkflowLayoutTests: XCTestCase {
    private func builtIn(_ id: String) throws -> WorkflowDefinition {
        try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == id })
    }

    private func assertNoOverlaps(_ positions: [String: CGPoint], file: StaticString = #filePath, line: UInt = #line) {
        let points = positions.sorted { $0.key < $1.key }
        for (index, a) in points.enumerated() {
            for b in points[(index + 1)...] where abs(a.value.x - b.value.x) < 200 && abs(a.value.y - b.value.y) < 60 {
                XCTFail("\(a.key) and \(b.key) overlap", file: file, line: line)
            }
        }
    }

    func testFeatureKeepsItsMainFlowInOneColumn() throws {
        let feature = try builtIn("feature")
        let at = WorkflowLayout.autoLayout(feature)
        let spine = ["spec", "build", "reviews", "approver", "merge", "done"]
        XCTAssertEqual(Set(spine.compactMap { at[$0]?.x }).count, 1, "the main flow is one column: \(spine.map { at[$0]! })")
        XCTAssertEqual(spine.compactMap { at[$0]?.y }, spine.compactMap { at[$0]?.y }.sorted(), "and runs down")
        let parallel = ["checks", "security", "ux", "ui", "code"]
        XCTAssertEqual(Set(parallel.compactMap { at[$0]?.y }).count, 1, "the checks and reviews share a row")
        XCTAssertEqual(parallel.compactMap { at[$0]?.x }.reduce(0, +) / 5, at["build"]!.x, accuracy: 1, "centered under the builder")

        let needsHuman = try XCTUnwrap(at["needs-human"]), stopped = try XCTUnwrap(at["stopped"])
        XCTAssertGreaterThan(needsHuman.x, at["merge"]!.x, "your gate sits to the side")
        XCTAssertGreaterThan(needsHuman.y, at["approver"]!.y, "below the steps that escalate to it")
        XCTAssertGreaterThan(stopped.x, at["done"]!.x)
        XCTAssertGreaterThanOrEqual(stopped.y, needsHuman.y)
        assertNoOverlaps(at)
    }

    func testIdeaRunsItsGatesDownTheMiddle() throws {
        let idea = try builtIn("idea")
        let at = WorkflowLayout.autoLayout(idea)
        let spine = ["prd", "prd-gate", "architecture", "reviews", "arch-gate", "plan", "scaffold", "checks", "skeleton-gate", "merge", "factory", "done"]
        XCTAssertEqual(Set(spine.compactMap { at[$0]?.x }).count, 1, "\(spine.map { ($0, at[$0]!) })")
        XCTAssertEqual(spine.compactMap { at[$0]?.y }, spine.compactMap { at[$0]?.y }.sorted())
        XCTAssertGreaterThan(at["stopped"]!.x, at["done"]!.x)
        assertNoOverlaps(at)
    }

    func testAStepReachedEarlyThroughASideBranchStaysOnTheMainFlow() throws {
        // Merge is reachable from the escalation gate long before the approver, which used to lift it out of the column.
        let workflow = try WorkflowCodec.decode("""
        id: early
        start: build
        nodes:
          build: { kind: agent, role: builder }
          gate: { kind: human }
          review: { kind: agent, role: code-reviewer }
          approver: { kind: agent, role: approver }
          merge: { kind: git, action: merge }
          done: { kind: end }
        edges:
          - { from: build, to: gate, when: escalate }
          - { from: build, to: review, when: pass }
          - { from: gate, to: merge, when: approved }
          - { from: review, to: approver, when: pass }
          - { from: review, to: build, when: changes, max: 2 }
          - { from: approver, to: merge, when: approve }
          - merge -> done
        """, fileName: "early.yml")
        let at = WorkflowLayout.autoLayout(workflow)
        XCTAssertEqual(Set(["build", "review", "approver", "merge", "done"].compactMap { at[$0]?.x }).count, 1)
        XCTAssertGreaterThan(at["merge"]!.y, at["approver"]!.y)
        XCTAssertGreaterThan(at["gate"]!.x, at["review"]!.x)
        XCTAssertEqual(WorkflowLayout.readingOrder(workflow), ["build", "review", "gate", "approver", "merge", "done"])
    }

    func testEveryBuiltInLaysOutWithoutOverlaps() throws {
        for workflow in BuiltInWorkflows.all {
            let at = WorkflowLayout.autoLayout(workflow)
            XCTAssertEqual(Set(at.keys), Set(workflow.nodes.map(\.id)), workflow.id)
            assertNoOverlaps(at)
        }
    }
}
