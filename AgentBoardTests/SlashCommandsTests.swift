import XCTest

/// What the command bar lists after a /: the commands, then /factory's actions.
final class SlashCommandsTests: XCTestCase {
    func texts(_ text: String) -> [String] { SlashCommands.matching(text).map(\.text) }

    func testABareSlashListsEveryCommand() {
        XCTAssertEqual(texts("/"), ["/feature", "/bug", "/chore", "/release", "/hotfix", "/spike", "/idea", "/factory"])
    }

    func testEveryItemKindHasItsCommand() {
        for kind in ItemKind.allCases {
            XCTAssertTrue(texts("/").contains("/" + kind.rawValue), "/\(kind.rawValue)")
        }
    }

    func testCommandsThatStartWithItComeFirstThenCommandsThatContainIt() {
        XCTAssertEqual(texts("/f"), ["/feature", "/factory", "/hotfix"])
        XCTAssertEqual(texts("/BU"), ["/bug"], "case doesn't matter, as when running it")
        XCTAssertEqual(texts("/ix"), ["/hotfix"], "found inside the name")
        XCTAssertEqual(texts("/factory"), ["/factory"])
        XCTAssertTrue(texts("/zzz").isEmpty)
    }

    func testFactoryListsItsActionsOnceItsTyped() {
        XCTAssertEqual(texts("/factory "), ["/factory status", "/factory approve", "/factory reject", "/factory back", "/factory cancel"])
        XCTAssertEqual(texts("/Factory re"), ["/factory reject"])
        XCTAssertEqual(texts("/factory c"), ["/factory cancel", "/factory reject", "/factory back"])
    }

    func testNothingOnceTheCommandIsFinished() {
        XCTAssertTrue(texts("/feature ").isEmpty, "now it's the description")
        XCTAssertTrue(texts("/feature fix the footer").isEmpty)
        XCTAssertTrue(texts("/factory approve ").isEmpty)
        XCTAssertTrue(texts("/factory approve shop: ship it").isEmpty)
        XCTAssertTrue(texts("fix the /bug").isEmpty, "a / inside a request")
        XCTAssertTrue(texts("").isEmpty)
    }

    func testEachCommandSaysWhatItTakesAndDoes() throws {
        let feature = try XCTUnwrap(SlashCommands.matching("/feature").first)
        XCTAssertEqual(feature.argument, "<text>")
        XCTAssertFalse(feature.detail.isEmpty)
        let status = try XCTUnwrap(SlashCommands.matching("/factory st").first)
        XCTAssertEqual(status.argument, "", "status takes nothing")
        XCTAssertEqual(try XCTUnwrap(SlashCommands.matching("/factory b").first).argument, "[name][: note]")
    }

    func testCommandsThatNeedNothingMoreRunAlone() {
        let alone = Dictionary(uniqueKeysWithValues: (SlashCommands.commands + SlashCommands.factoryActions).map { ($0.text, $0.runsAlone) })
        XCTAssertEqual(alone["/feature"], false, "it needs the description")
        XCTAssertEqual(alone["/idea"], true, "the designer opens empty")
        XCTAssertEqual(alone["/factory"], true, "status, as running it shows")
        XCTAssertEqual(alone["/factory status"], true)
        XCTAssertEqual(alone["/factory approve"], true, "the one run waiting")
        XCTAssertEqual(alone["/factory cancel"], true)
    }
}
