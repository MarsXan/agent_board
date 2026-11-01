import Foundation

/// Why a Claude console hasn't started, from what its screen shows. Claude reports nothing (no hooks run) while it
/// waits at a trust or login prompt, so a console stuck there would otherwise look like it's still starting.
enum StartupScreen {
    static let waitBeforeWarning: TimeInterval = 45

    static func problem(onScreen screen: String) -> String {
        let text = screen.lowercased()
        if ["trust this folder", "do you trust", "quick safety check", "trust the files"].contains(where: text.contains) {
            return "Claude asks whether to trust this folder: answer in the console"
        }
        if ["select login method", "not logged in", "please run /login", "log in to", "login expired"].contains(where: text.contains) {
            return "Claude needs you to log in: answer in the console"
        }
        if text.contains("api key") {
            return "Claude asks about an API key: answer in the console"
        }
        if text.contains("command not found") || text.contains("was not found on path") {
            return "Claude isn't installed where this console looks: see the console"
        }
        return "Claude hasn't started after \(Int(waitBeforeWarning)) seconds: look at the console"
    }
}
