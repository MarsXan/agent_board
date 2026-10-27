import AppKit

/// Closing consoles in bulk: the selection, a team, whatever has finished or exited, or the whole board.
extension BoardController {
    var selectedTiles: [TileView] { tiles.filter { selection.contains($0.id) } }
    var exitedTiles: [TileView] { tiles.filter { $0.status == .exited } }
    /// Agents at their prompt with nothing left to do.
    var finishedTiles: [TileView] { tiles.filter { $0.status == .idle || $0.status == .done } }

    func closeSelected() {
        close(selectedTiles, title: "Close the selected consoles?", nothing: "No consoles are selected")
    }

    func closeExited() {
        close(exitedTiles, title: "Close exited consoles?", nothing: "No consoles have exited", ask: false)
    }

    func closeFinished() {
        close(finishedTiles, title: "Close idle and done consoles?", nothing: "No consoles are idle or done")
    }

    func clearBoard() {
        close(tiles, title: "Clear the board?", nothing: "The board is already empty") { [weak self] in
            self?.orchestrator.plan = nil
        }
    }

    func ungroupAll() {
        guard !teams.isEmpty else { return showToast("There are no teams") }
        let count = teams.count
        for team in teams { ungroup(team.id) }
        showToast("Ungrouped \(count) team\(count == 1 ? "" : "s")")
    }

    /// Closes consoles after one confirmation (skipped when `ask` is false or nothing is running) that
    /// says what is lost and what stays.
    func close(_ consoles: [TileView], title: String, nothing: String = "Nothing to close", ask: Bool = true,
               then: (() -> Void)? = nil) {
        guard !consoles.isEmpty else { return showToast(nothing) }
        let names = Self.list(consoles.map(\.name))
        let finish = { [weak self] in
            consoles.forEach { self?.remove($0) }
            then?()
            self?.showToast("Closed \(names)")
        }
        guard ask, consoles.contains(where: \.isRunning) else { return finish() }

        var message = "This stops \(names)."
        if consoles.contains(where: { $0.kind == .claude }) {
            message += " Their Claude conversations stay in Claude's history, so “claude --resume” can reopen them."
        }
        let worktrees = consoles.filter { $0.worktreeOf != nil }.count
        if worktrees > 0 {
            message += " \(worktrees) git worktree\(worktrees == 1 ? " stays" : "s stay") in ~/.agentboard/worktrees."
        }
        Prompts.confirm(in: window, title: title, message: message,
                        confirm: consoles.count == 1 ? "Close" : "Close \(consoles.count)") { confirmed in
            if confirmed { finish() }
        }
    }

    /// "Ada", "Ada and Bea", "Ada, Bea and Cy", "Ada, Bea, Cy and 4 more".
    private static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return "nothing"
        case 1: return names[0]
        case 2...4: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        default: return names.prefix(3).joined(separator: ", ") + " and \(names.count - 3) more"
        }
    }
}
