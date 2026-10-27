import AppKit

/// The box drawn behind a team's consoles. Dragging its header moves the whole team.
final class TeamFrameView: FlippedView {
    static let headerHeight: CGFloat = 30
    static let padding: CGFloat = 14

    let teamID: UUID
    weak var board: BoardController?
    private var color = Theme.accent
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private var drag: (mouse: NSPoint, origins: [(TileView, NSPoint)])?

    init(teamID: UUID) {
        self.teamID = teamID
        super.init(frame: .zero)
        titleLabel.font = .systemFont(ofSize: 11, weight: .bold)
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        addSubview(titleLabel)
        addSubview(detailLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(team: TeamRecord, members: [TileView]) {
        guard !members.isEmpty else { return }
        let box = members.map(\.frame).reduce(NSRect.null) { $0.union($1) }
        let padding = Self.padding
        frame = NSRect(x: box.minX - padding, y: box.minY - padding - Self.headerHeight,
                       width: box.width + padding * 2, height: box.height + padding * 2 + Self.headerHeight)
        color = Theme.teamColor(team.colorIndex)
        titleLabel.attributedStringValue = NSAttributedString(string: team.name.uppercased(), attributes: [
            .kern: 1.2, .foregroundColor: color, .font: NSFont.systemFont(ofSize: 11, weight: .bold),
        ])
        var parts = ["\(members.count) console\(members.count == 1 ? "" : "s")"]
        let working = members.filter { $0.status == .working }.count
        let waiting = members.filter { $0.status == .needsYou }.count
        if working > 0 { parts.append("\(working) working") }
        if waiting > 0 { parts.append("\(waiting) need\(waiting == 1 ? "s" : "") you") }
        detailLabel.stringValue = parts.joined(separator: " · ")
        toolTip = team.role.map { "Role: \($0)" }
        needsDisplay = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        titleLabel.sizeToFit()
        titleLabel.setFrameOrigin(NSPoint(x: 16, y: (Self.headerHeight - titleLabel.frame.height) / 2 + 1))
        detailLabel.sizeToFit()
        detailLabel.setFrameOrigin(NSPoint(x: titleLabel.frame.maxX + 10, y: (Self.headerHeight - detailLabel.frame.height) / 2 + 1))
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 14, yRadius: 14)
        color.withAlphaComponent(0.05).setFill()
        box.fill()
        NSGraphicsContext.saveGraphicsState()
        box.addClip()
        color.withAlphaComponent(0.10).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight).fill()
        NSGraphicsContext.restoreGraphicsState()
        color.withAlphaComponent(0.45).setStroke()
        box.lineWidth = 1.5
        box.stroke()
    }

    /// Only the header strip takes clicks; the rest of the box lets them through to the board.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) && local.y <= Self.headerHeight ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        guard let board, let canvas = superview else { return }
        if event.clickCount == 2 {
            board.editTeam(teamID)
            return
        }
        board.selectTeam(teamID)
        drag = (canvas.convert(event.locationInWindow, from: nil), board.members(of: teamID).map { ($0, $0.frame.origin) })
    }

    override func mouseDragged(with event: NSEvent) {
        guard let canvas = superview, let drag else { return }
        let point = canvas.convert(event.locationInWindow, from: nil)
        for (tile, origin) in drag.origins {
            tile.setFrameOrigin(NSPoint(x: (origin.x + point.x - drag.mouse.x).rounded(),
                                        y: (origin.y + point.y - drag.mouse.y).rounded()))
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return }
        drag = nil
        board?.teamDidMove(teamID)
    }

    override func menu(for event: NSEvent) -> NSMenu? { board?.teamMenu(teamID) }
}
