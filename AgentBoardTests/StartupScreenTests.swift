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

    /// Today's wording: "No, exit" comes first and is selected.
    private let currentPrompt = """
     Accessing workspace:

     /private/tmp/project

     Quick safety check: Is this a project you created or one you trust? (Like your
     own code, a well-known open source project, or work from your team).

     Claude Code'll be able to read, edit, and execute files here.

     Security guide

     ❯ No, exit
       Yes, I trust this folder

     Enter to confirm · Esc to cancel
    """

    func testTheTrustPromptIsAnsweredWithYes() {
        XCTAssertEqual(TrustPrompt.nextKey(onScreen: currentPrompt), TrustPrompt.down, "move to Yes first")
        let onYes = currentPrompt.replacingOccurrences(of: "❯ No, exit", with: "  No, exit")
            .replacingOccurrences(of: "  Yes, I trust", with: "❯ Yes, I trust")
        XCTAssertEqual(TrustPrompt.nextKey(onScreen: onYes), TrustPrompt.confirm, "then pick it")

        let older = """
         Do you trust the files in this folder?

         /Users/me/project

         ❯ 1. Yes, proceed
           2. No, exit

         Enter to confirm · Esc to exit
        """
        XCTAssertEqual(TrustPrompt.nextKey(onScreen: older), TrustPrompt.confirm, "an older wording with Yes selected")
        XCTAssertEqual(TrustPrompt.nextKey(onScreen: older.replacingOccurrences(of: "❯ 1. Yes", with: "  1. Yes")
            .replacingOccurrences(of: "  2. No", with: "❯ 2. No")), TrustPrompt.up)
    }

    func testOnlyAWholePromptGetsKeys() {
        XCTAssertNil(TrustPrompt.nextKey(onScreen: "╭───╮\n│ ✻ Welcome to Claude Code! │\n> Try \"fix the tests\"\n? for shortcuts"),
                     "Claude has started")
        let unfinished = currentPrompt.components(separatedBy: "\n").prefix(8).joined(separator: "\n")
        XCTAssertNil(TrustPrompt.nextKey(onScreen: unfinished), "still drawing: no options or footer yet")
        XCTAssertNil(TrustPrompt.nextKey(onScreen: currentPrompt.replacingOccurrences(of: "❯ ", with: "  ")), "nothing selected")
    }

    func testWhoseFoldersAreTrusted() {
        let home = "/Users/me"
        let project = "/Users/me/code/shop"
        XCTAssertTrue(TrustPrompt.mayAnswer(isWorkflowStep: true, folders: ["/Users/me/.agentboard/worktrees/shop/run-1"], project: project, home: home),
                      "a workflow step works in a worktree AgentBoard made")
        XCTAssertTrue(TrustPrompt.mayAnswer(isWorkflowStep: false, folders: [project], project: project, home: home))
        XCTAssertTrue(TrustPrompt.mayAnswer(isWorkflowStep: false, folders: [project + "/backend"], project: project, home: home))
        XCTAssertTrue(TrustPrompt.mayAnswer(isWorkflowStep: false, folders: ["/Users/me/.agentboard/worktrees/shop/ada", project], project: project, home: home),
                      "a worktree of the project")
        XCTAssertFalse(TrustPrompt.mayAnswer(isWorkflowStep: false, folders: ["/Users/me/code/shop-2"], project: project, home: home),
                       "a folder that only starts with the project's name")
        XCTAssertFalse(TrustPrompt.mayAnswer(isWorkflowStep: false, folders: ["/Users/me/Downloads/thing"], project: project, home: home))
        XCTAssertFalse(TrustPrompt.mayAnswer(isWorkflowStep: false, folders: ["/Users/me/code/shop"], project: home, home: home),
                       "no project open: the board shows home, which isn't a project")
        XCTAssertFalse(TrustPrompt.mayAnswer(isWorkflowStep: false, folders: ["/Users/me/Desktop/x"], project: "/Users/me/Desktop", home: home))
        XCTAssertFalse(TrustPrompt.mayAnswer(isWorkflowStep: false, folders: ["/etc"], project: "/", home: home))
    }
}
