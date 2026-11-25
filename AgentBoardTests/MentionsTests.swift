import XCTest

/// What the command bar lists after an @, and how picking one fills it in.
final class MentionsTests: XCTestCase {
    let board = [
        MentionTarget(name: "all", kind: .everyone, detail: "Every agent on the board · 3"),
        MentionTarget(name: "Frontend", kind: .team, detail: "Team · 2 consoles"),
        MentionTarget(name: "Backend", kind: .team, detail: "Team · 1 console"),
        MentionTarget(name: "Ada", kind: .console, detail: "Console · Working"),
        MentionTarget(name: "Bo", kind: .console, detail: "Console · Needs you"),
        MentionTarget(name: "Cleo", kind: .console, detail: "Shell · Idle"),
    ]

    func testTheTypedPartAfterTheLastAt() {
        XCTAssertEqual(Mentions.prefix(in: "@"), "")
        XCTAssertEqual(Mentions.prefix(in: "@fro"), "fro")
        XCTAssertEqual(Mentions.prefix(in: "@Ada @b"), "b", "a second mention")
        XCTAssertEqual(Mentions.prefix(in: "@Ada @"), "")
        XCTAssertNil(Mentions.prefix(in: "@Ada "), "the name is finished")
        XCTAssertNil(Mentions.prefix(in: "@Ada fix the header"), "now it's the message")
        XCTAssertNil(Mentions.prefix(in: "mail me@home"), "an @ inside the message")
        XCTAssertNil(Mentions.prefix(in: ""))
    }

    func testABareAtListsEverything() {
        XCTAssertEqual(Mentions.matching(board, prefix: "").map(\.name), ["all", "Frontend", "Backend", "Ada", "Bo", "Cleo"],
                       "no cap: every team and console")
    }

    func testNamesThatStartWithItComeFirstThenNamesThatContainIt() {
        XCTAssertEqual(Mentions.matching(board, prefix: "b").map(\.name), ["Backend", "Bo"])
        XCTAssertEqual(Mentions.matching(board, prefix: "end").map(\.name), ["Frontend", "Backend"], "found inside the name")
        XCTAssertEqual(Mentions.matching(board, prefix: "e").map(\.name), ["Frontend", "Backend", "Cleo"])
        XCTAssertEqual(Mentions.matching(board, prefix: "FRONT").map(\.name), ["Frontend"], "case doesn't matter")
        XCTAssertTrue(Mentions.matching(board, prefix: "zed").isEmpty)
    }

    func testOneRowPerName() {
        let clash = [
            MentionTarget(name: "Frontend", kind: .team, detail: "Team · 2 consoles"),
            MentionTarget(name: "Front-end", kind: .console, detail: "Console · Idle"),
            MentionTarget(name: "", kind: .console, detail: "Console · Idle"),
        ]
        XCTAssertEqual(Mentions.matching(clash, prefix: ""), [clash[0]],
                       "@Frontend reaches the team, as sending does; a nameless console can't be mentioned")
    }

    func testPickingFillsInTheNameAndASpace() {
        XCTAssertEqual(Mentions.complete("@", with: "Frontend"), "@Frontend ")
        XCTAssertEqual(Mentions.complete("@fr", with: "Frontend"), "@Frontend ")
        XCTAssertEqual(Mentions.complete("@Ada @b", with: "Bo"), "@Ada @Bo ")
    }

    func testMentionNamesHaveNoSpaces() {
        XCTAssertEqual(MentionTarget(name: "Team 2", kind: .team, detail: "").name, "Team2")
    }
}
