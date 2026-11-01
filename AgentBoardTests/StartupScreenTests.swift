import XCTest

final class StartupScreenTests: XCTestCase {
    func testTheReasonComesFromTheScreen() {
        let trust = """
        Accessing workspace:

        /private/tmp/project

        Quick safety check: Is this a project you created or one you trust? (Like your
        own code, a well-known open source project, or work from your team).

        ❯ 1. No, exit
          2. Yes, I trust this folder

        Enter to confirm · Esc to cancel
        """
        XCTAssertEqual(StartupScreen.problem(onScreen: trust), "Claude asks whether to trust this folder: answer in the console")
        XCTAssertEqual(StartupScreen.problem(onScreen: "Select login method:\n❯ 1. Claude account with subscription"),
                       "Claude needs you to log in: answer in the console")
        XCTAssertEqual(StartupScreen.problem(onScreen: "Detected a custom API key in your environment"),
                       "Claude asks about an API key: answer in the console")
        XCTAssertEqual(StartupScreen.problem(onScreen: "claude was not found on PATH. Install it, then restart this console."),
                       "Claude isn't installed where this console looks: see the console")
        XCTAssertEqual(StartupScreen.problem(onScreen: ""), "Claude hasn't started after 45 seconds: look at the console")
    }
}
