import XCTest

/// Reviewers that look at the running app.
final class VisualReviewTests: XCTestCase {
    private func seeing(role: String, kinds: [String]) throws -> [String]? {
        let feature = try XCTUnwrap(BuiltInWorkflows.all.first { $0.id == "feature" })
        var project = ProjectConfig(name: "Shop")
        project.components = kinds.enumerated().map { ProjectComponent(id: "c\($0.offset)", kind: $0.element, path: "c\($0.offset)") }
        let context = StepPrompt.Context(project: project, item: WorkItem(id: "i", kind: .feature, title: "Cart"), workflow: feature,
                                         node: feature.node("ui")!, role: BuiltInRoles.role(role), run: RunState(id: "r", itemID: "i", workflowID: "feature", branch: "b"),
                                         stepTitle: "UI design", workdir: "/w", earlier: [], screenshotsFolder: "/runs/r/screenshots")
        return StepPrompt.seeingTheApp(context)
    }

    func testReviewersAreToldHowToSeeTheApp() throws {
        let both = try XCTUnwrap(try seeing(role: "ui-reviewer", kinds: ["web", "mobile-ios"])).joined(separator: "\n")
        XCTAssertTrue(both.contains("`/runs/r/screenshots/`"))
        XCTAssertTrue(both.contains("ab-screenshot-web <url> /runs/r/screenshots/<name>.png"))
        XCTAssertTrue(both.contains("ab-screenshot-ios /runs/r/screenshots/<name>.png"))
        XCTAssertFalse(both.contains("ab-screenshot-android"), "no Android component")

        let flutter = try XCTUnwrap(try seeing(role: "ux-reviewer", kinds: ["flutter"])).joined(separator: "\n")
        XCTAssertTrue(flutter.contains("xcrun simctl io booted screenshot"))
        XCTAssertTrue(try XCTUnwrap(try seeing(role: "ui-reviewer", kinds: ["mobile-android"])).joined().contains("ab-screenshot-android"))

        XCTAssertNil(try seeing(role: "code-reviewer", kinds: ["web"]), "agents that don't look at the app get nothing")
        XCTAssertNil(try seeing(role: "builder", kinds: ["mobile-ios"]))
    }

    func testOldReviewerPromptsAreUpgraded() throws {
        let old = BuiltInHistory.oldRoles.filter { ["ui-reviewer", "ux-reviewer"].contains($0.name) }
        XCTAssertEqual(old.count, 2)
        let upgraded = BuiltInHistory.upgrades(workflows: [], roles: old).roles
        XCTAssertEqual(Set(upgraded.map(\.name)), ["ui-reviewer", "ux-reviewer"])
        XCTAssertTrue(upgraded.allSatisfy { $0.prompt.contains("screenshot") })
    }
}
