import AppKit

/// A menu item that runs a closure; the item keeps the action alive through `representedObject`.
final class MenuAction: NSObject {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    @objc func run() { handler() }

    static func item(_ title: String, state: NSControl.StateValue = .off, _ handler: @escaping () -> Void) -> NSMenuItem {
        let action = MenuAction(handler)
        let item = NSMenuItem(title: title, action: #selector(run), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        item.state = state
        return item
    }
}

extension BoardController {
    struct TeamPreset {
        let name: String
        let role: String
        let size: Int
    }

    struct BoardPreset: Identifiable {
        let id: String
        let title: String
        let detail: String
        let teams: [TeamPreset]
    }

    static let presets: [BoardPreset] = [
        BoardPreset(id: "squad", title: "Feature squad", detail: "Frontend, Backend, Testers and Reviewers, 2 consoles each", teams: [
            TeamPreset(name: "Frontend", role: "You own the user interface: screens, components, styling and client-side state. Leave server code to the Backend team.", size: 2),
            TeamPreset(name: "Backend", role: "You own server-side code: APIs, data models, storage and business logic. Leave UI code to the Frontend team.", size: 2),
            TeamPreset(name: "Testers", role: "You write and run tests for what the other teams build, and report failures with clear steps to reproduce them. Change tests, not product code, unless asked.", size: 2),
            TeamPreset(name: "Reviewers", role: "You review recent changes (git diff and new commits) for bugs, security problems and missing tests, and report concrete findings with file and line. Don't rewrite other agents' work.", size: 2),
        ]),
        BoardPreset(id: "pair", title: "Builder and reviewer", detail: "One console builds, one reviews", teams: [
            TeamPreset(name: "Build", role: "You implement the features you're asked for.", size: 1),
            TeamPreset(name: "Review", role: "You review the builder's changes (git diff) for bugs and risks and report concrete findings. Don't rewrite their work.", size: 1),
        ]),
        BoardPreset(id: "builders", title: "Three builders", detail: "One team of three for parallel tasks", teams: [
            TeamPreset(name: "Builders", role: "You implement the task you're given. Other builders work on different tasks at the same time.", size: 3),
        ]),
    ]

    func team(_ id: UUID?) -> TeamRecord? {
        guard let id else { return nil }
        return teams.first { $0.id == id }
    }

    func members(of teamID: UUID) -> [TileView] {
        tiles.filter { $0.teamID == teamID }
    }

    /// Redraws a team's box around its members, creating the box if needed, and drops a team with no members left.
    func refreshTeamFrame(_ teamID: UUID?) {
        guard let teamID, let team = team(teamID) else { return }
        let members = members(of: teamID)
        guard !members.isEmpty else {
            teamFrames.removeValue(forKey: teamID)?.removeFromSuperview()
            teams.removeAll { $0.id == teamID }
            revision += 1
            scheduleSave()
            return
        }
        let frameView: TeamFrameView
        if let existing = teamFrames[teamID] {
            frameView = existing
        } else {
            frameView = TeamFrameView(teamID: teamID)
            frameView.board = self
            canvas.addSubview(frameView, positioned: .below, relativeTo: nil)
            teamFrames[teamID] = frameView
        }
        frameView.update(team: team, members: members)
        let color = Theme.teamColor(team.colorIndex)
        for tile in members where tile.teamColor != color { tile.teamColor = color }
    }

    private func nextTeamColor() -> Int {
        let used = Set(teams.map(\.colorIndex))
        return (0..<Theme.teamColorCount).first { !used.contains($0) } ?? teams.count
    }

    private func uniqueTeamName(_ name: String) -> String {
        let taken = Set(teams.map { mentionKey($0.name) })
        guard taken.contains(mentionKey(name)) else { return name }
        var number = 2
        while taken.contains(mentionKey("\(name) \(number)")) { number += 1 }
        return "\(name) \(number)"
    }

    @discardableResult
    func createTeam(name: String, role: String?, members: [TileView]) -> TeamRecord {
        let team = TeamRecord(id: UUID(), name: uniqueTeamName(name), role: role?.isEmpty == false ? role : nil, colorIndex: nextTeamColor())
        teams.append(team)
        let previousTeams = Set(members.compactMap(\.teamID))
        for tile in members { tile.teamID = team.id }
        for id in previousTeams { refreshTeamFrame(id) }
        refreshTeamFrame(team.id)
        revision += 1
        scheduleSave()
        return team
    }

    /// Makes a team from the selected consoles, asking for its name and role.
    func groupSelection() {
        let chosen = tiles.filter { selection.contains($0.id) }
        guard !chosen.isEmpty else {
            showToast("Select consoles first: click one, then shift-click the others")
            return
        }
        Prompts.team(in: window, title: "New team", confirm: "Create Team", name: "Team \(teams.count + 1)", role: "") { [weak self] result in
            guard let self, let result else { return }
            let box = chosen.map(\.frame).reduce(NSRect.null) { $0.union($1) }
            self.layoutGrid(chosen, origin: box.origin)
            let team = self.createTeam(name: result.name, role: result.role, members: chosen)
            if let frame = self.teamFrames[team.id] { self.zoomToFit(frame.frame) }
            self.offerRestart(of: chosen.filter { $0.kind == .claude }, reason: "so they know their team\(result.role.isEmpty ? "" : " and role")")
        }
    }

    /// Roles and team names reach Claude through its system prompt, which is only read at launch.
    private func offerRestart(of consoles: [TileView], reason: String) {
        let running = consoles.filter(\.isRunning)
        guard !running.isEmpty else { return }
        // Next turn, so the sheet that led here has finished closing.
        DispatchQueue.main.async { [weak self] in
            Prompts.confirm(in: self?.window, title: "Restart \(running.count) console\(running.count == 1 ? "" : "s") \(reason)?",
                            message: "Each Claude session resumes where it left off.", confirm: "Restart") { confirmed in
                if confirmed { running.forEach { $0.restart(newSession: false) } }
            }
        }
    }

    func selectTeam(_ teamID: UUID) {
        focus(nil)
        selection = Set(members(of: teamID).map(\.id))
        updateSelectionAppearance()
    }

    func editTeam(_ teamID: UUID) {
        guard let current = team(teamID) else { return }
        Prompts.team(in: window, title: "Edit team", confirm: "Save", name: current.name, role: current.role ?? "") { [weak self] result in
            guard let self, let result, let index = self.teams.firstIndex(where: { $0.id == teamID }) else { return }
            let roleChanged = (self.teams[index].role ?? "") != result.role
            let nameChanged = self.teams[index].name != result.name
            self.teams[index].name = result.name
            self.teams[index].role = result.role.isEmpty ? nil : result.role
            self.refreshTeamFrame(teamID)
            self.revision += 1
            self.scheduleSave()
            if roleChanged || nameChanged {
                self.offerRestart(of: self.members(of: teamID).filter { $0.kind == .claude }, reason: "to apply the change")
            }
        }
    }

    func addConsole(to teamID: UUID) {
        let box = members(of: teamID).map(\.frame).reduce(NSRect.null) { $0.union($1) }
        let tile = makeConsole(teamID: teamID, at: NSPoint(x: box.maxX + Self.gap, y: box.minY))
        focus(tile)
        scheduleSave()
    }

    func ungroup(_ teamID: UUID) {
        for tile in members(of: teamID) {
            tile.teamID = nil
            tile.teamColor = nil
        }
        refreshTeamFrame(teamID)
    }

    func closeTeam(_ teamID: UUID) {
        guard let team = team(teamID) else { return }
        close(members(of: teamID), title: "Close the \(team.name) team?")
    }

    func move(_ tile: TileView, toTeam teamID: UUID?) {
        let previous = tile.teamID
        tile.teamID = teamID
        if teamID == nil { tile.teamColor = nil }
        if let teamID {
            let box = members(of: teamID).filter { $0 !== tile }.map(\.frame).reduce(NSRect.null) { $0.union($1) }
            if !box.isNull { tile.setFrameOrigin(NSPoint(x: box.maxX + Self.gap, y: box.minY)) }
        }
        refreshTeamFrame(previous)
        refreshTeamFrame(teamID)
        revision += 1
        scheduleSave()
        if tile.kind == .claude { offerRestart(of: [tile], reason: "so it knows its new team") }
    }

    func teamDidMove(_ teamID: UUID) {
        scheduleSave()
    }

    /// Puts "@team " in the command bar and focuses it.
    func prefillMessage(to name: String) {
        commandText = "@\(name.replacingOccurrences(of: " ", with: "")) "
        commandFocusRequest += 1
    }

    func teamMenu(_ teamID: UUID) -> NSMenu {
        let menu = NSMenu()
        guard let team = team(teamID) else { return menu }
        menu.addItem(MenuAction.item("Message \(team.name)…") { [weak self] in self?.prefillMessage(to: team.name) })
        menu.addItem(MenuAction.item("Edit Team…") { [weak self] in self?.editTeam(teamID) })
        menu.addItem(MenuAction.item("Add Console") { [weak self] in self?.addConsole(to: teamID) })
        menu.addItem(MenuAction.item("Restart Team") { [weak self] in
            self?.members(of: teamID).forEach { $0.restart(newSession: false) }
        })
        menu.addItem(.separator())
        menu.addItem(MenuAction.item("Ungroup") { [weak self] in self?.ungroup(teamID) })
        menu.addItem(MenuAction.item("Close Team…") { [weak self] in self?.closeTeam(teamID) })
        return menu
    }

    func addTeamItems(for tile: TileView, to menu: NSMenu) {
        menu.addItem(.separator())
        menu.addItem(MenuAction.item("Message \(tile.name)…") { [weak self] in self?.prefillMessage(to: tile.name) })
        let submenu = NSMenu()
        for team in teams {
            submenu.addItem(MenuAction.item(team.name, state: tile.teamID == team.id ? .on : .off) { [weak self] in
                self?.move(tile, toTeam: team.id)
            })
        }
        if !teams.isEmpty { submenu.addItem(.separator()) }
        submenu.addItem(MenuAction.item("New Team…") { [weak self] in
            guard let self else { return }
            self.selection.insert(tile.id)
            self.groupSelection()
        })
        let teamItem = NSMenuItem(title: "Move to Team", action: nil, keyEquivalent: "")
        teamItem.submenu = submenu
        menu.addItem(teamItem)
        if tile.teamID != nil {
            menu.addItem(MenuAction.item("Remove from Team") { [weak self] in self?.move(tile, toTeam: nil) })
        }
    }

    // MARK: Layout

    /// Arranges tiles in a square-ish grid from `origin` and returns the area they cover.
    @discardableResult
    func layoutGrid(_ group: [TileView], origin: NSPoint) -> NSRect {
        guard !group.isEmpty else { return .null }
        let columns = Int(Double(group.count).squareRoot().rounded(.up))
        let cell = NSSize(width: group.map(\.frame.width).max()!, height: group.map(\.frame.height).max()!)
        var covered = NSRect.null
        for (index, tile) in group.enumerated() {
            tile.setFrameOrigin(NSPoint(x: origin.x + CGFloat(index % columns) * (cell.width + Self.gap),
                                        y: origin.y + CGFloat(index / columns) * (cell.height + Self.gap)))
            covered = covered.union(tile.frame)
        }
        return covered
    }

    /// Lays groups out as grids placed in rows, leaving room for team headers. `origin` is where the
    /// first team header starts.
    @discardableResult
    func layoutBlocks(_ groups: [[TileView]], origin: NSPoint) -> NSRect {
        let perRow = max(1, Int(Double(groups.count).squareRoot().rounded(.up)))
        let headroom = TeamFrameView.headerHeight + TeamFrameView.padding
        let spacing = TeamFrameView.padding * 2 + Self.gap * 2
        var cursor = NSPoint(x: origin.x + TeamFrameView.padding, y: origin.y + headroom)
        var rowBottom = cursor.y
        var covered = NSRect.null
        for (index, group) in groups.enumerated() {
            if index > 0 && index % perRow == 0 {
                cursor = NSPoint(x: origin.x + TeamFrameView.padding, y: rowBottom + spacing + headroom)
            }
            let area = layoutGrid(group, origin: cursor)
            covered = covered.union(area)
            cursor.x = area.maxX + spacing
            rowBottom = max(rowBottom, area.maxY)
        }
        return covered
    }

    /// Lays out every team as its own block, with loose consoles as one more block.
    func tidy() {
        guard !tiles.isEmpty else { return }
        let readingOrder: (TileView, TileView) -> Bool = { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
        var groups = teams.map { members(of: $0.id).sorted(by: readingOrder) }.filter { !$0.isEmpty }
        let loose = tiles.filter { $0.teamID == nil }.sorted(by: readingOrder)
        if !loose.isEmpty { groups.append(loose) }
        let occupied = (tiles.map(\.frame) + teamFrames.values.map(\.frame)).reduce(NSRect.null) { $0.union($1) }
        layoutBlocks(groups, origin: occupied.origin)
        zoomToFitAll()
        scheduleSave()
    }

    /// Spawns the preset's teams below whatever is already on the board.
    func spawnPreset(_ preset: BoardPreset) {
        guard restored else { return }
        let occupied = (tiles.map(\.frame) + teamFrames.values.map(\.frame)).reduce(NSRect.null) { $0.union($1) }
        let visible = scrollView.documentVisibleRect
        let origin = occupied.isNull
            ? NSPoint(x: visible.minX + Self.gap, y: visible.minY + Self.gap)
            : NSPoint(x: occupied.minX, y: occupied.maxY + Self.gap * 3)
        var groups: [[TileView]] = []
        for teamPreset in preset.teams {
            // The team exists before its consoles start, so they launch knowing their team and role.
            let team = TeamRecord(id: UUID(), name: uniqueTeamName(teamPreset.name), role: teamPreset.role, colorIndex: nextTeamColor())
            teams.append(team)
            groups.append((0..<teamPreset.size).map { _ in makeConsole(teamID: team.id, at: origin) })
        }
        let area = layoutBlocks(groups, origin: origin)
        for group in groups { refreshTeamFrame(group.first?.teamID) }
        zoomToFit(area.insetBy(dx: -TeamFrameView.padding, dy: -(TeamFrameView.headerHeight + TeamFrameView.padding)))
        focus(nil)
        revision += 1
        scheduleSave()
        showToast("\(preset.title): \(groups.joined().count) consoles in \(groups.count) team\(groups.count == 1 ? "" : "s")")
    }
}
