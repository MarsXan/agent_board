import SwiftUI

/// The whole board as a tree: the orchestrator, its teams, and every console with its live status.
struct MissionMapView: View {
    @ObservedObject var board: BoardController
    @ObservedObject var orchestrator: Orchestrator
    @State private var filter: StatusBucket?
    @State private var query = ""
    @State private var selected: UUID?

    var body: some View {
        let _ = board.revision
        let teams = board.mapTeams()
        let agents = teams.flatMap(\.agents)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Mission Map").font(.system(size: 20, weight: .semibold))
                    Text(summary(teams: teams, agents: agents)).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                TextField("Find a console or team", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                Button { board.showMap = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(ChipButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .help("Close (Esc)")
                    .accessibilityLabel("Close map")
            }
            HStack(spacing: 6) {
                FilterChip(title: "All", count: agents.count, color: .white, isOn: filter == nil) { filter = nil }
                ForEach(StatusBucket.allCases) { bucket in
                    FilterChip(title: bucket.label, count: agents.filter { $0.status.bucket == bucket }.count,
                               color: Color(nsColor: bucket.color), isOn: filter == bucket) {
                        filter = filter == bucket ? nil : bucket
                    }
                }
            }
            if agents.isEmpty {
                Spacer()
                Text("No consoles yet. Spawn some, or pick a preset.").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                Spacer()
            } else {
                GeometryReader { geometry in
                    ScrollView(.vertical) {
                        MapGraph(teams: teams, width: geometry.size.width, orchestrator: orchestrator, agentCount: agents.count,
                                 isVisible: matches, selected: $selected, onJump: { board.reveal(tileID: $0) })
                    }
                }
            }
            footer(agents: agents, teams: teams)
        }
        .padding(22)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color(nsColor: Theme.canvas)))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.white.opacity(0.08)))
    }

    private func summary(teams: [BoardController.MapTeam], agents: [BoardController.MapAgent]) -> String {
        let teamCount = teams.filter { !$0.isUngrouped }.count
        let working = agents.filter { $0.status == .working }.count
        return "1 orchestrator · \(teamCount) team\(teamCount == 1 ? "" : "s") · \(agents.count) console\(agents.count == 1 ? "" : "s") · \(working) working"
    }

    private func matches(_ agent: BoardController.MapAgent, in team: BoardController.MapTeam) -> Bool {
        if let filter, agent.status.bucket != filter { return false }
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return true }
        return [agent.name, team.name, agent.task].contains { $0.lowercased().contains(needle) }
    }

    @ViewBuilder
    private func footer(agents: [BoardController.MapAgent], teams: [BoardController.MapTeam]) -> some View {
        if let agent = agents.first(where: { $0.id == selected }) {
            HStack(alignment: .top, spacing: 12) {
                Circle().fill(Color(nsColor: agent.status.color)).frame(width: 9, height: 9).padding(.top, 4)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(agent.name) · \(agent.kind.title) · \(agent.status.label)").font(.system(size: 12, weight: .semibold))
                    if !agent.task.isEmpty { Text("Task: \(agent.task)").font(.system(size: 11)).lineLimit(2) }
                    if !agent.activity.isEmpty { Text(agent.activity).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2) }
                    Text(agent.path).font(.system(size: 10)).foregroundStyle(.tertiary)
                }
                Spacer()
                Button("Message") {
                    board.showMap = false
                    board.prefillMessage(to: agent.name)
                }
                Button("Jump There") { board.reveal(tileID: agent.id) }
            }
            .buttonStyle(ChipButtonStyle())
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.05)))
        } else {
            HStack(spacing: 14) {
                ForEach(StatusBucket.allCases) { bucket in
                    HStack(spacing: 5) {
                        Circle().fill(Color(nsColor: bucket.color)).frame(width: 7, height: 7)
                        Text(bucket.label)
                    }
                }
                Spacer()
                Text("Click to inspect · Double-click to jump there")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
    }
}

private struct FilterChip: View {
    let title: String
    let count: Int
    let color: Color
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(title)
                Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .buttonStyle(ChipButtonStyle())
        .overlay(Capsule().strokeBorder(isOn ? color.opacity(0.8) : .clear, lineWidth: 1.5))
    }
}

/// Node positions: the orchestrator on the left, teams in the middle, consoles on the right.
private struct MapLayout {
    static let orchestratorWidth: CGFloat = 200
    static let teamWidth: CGFloat = 200
    static let agentWidth: CGFloat = 280

    let orchestrator: CGPoint
    let teams: [CGPoint]
    let agents: [[CGPoint]]
    let height: CGFloat

    init(teams: [BoardController.MapTeam], width: CGFloat, rowHeight: CGFloat, teamGap: CGFloat) {
        let orchestratorX = Self.orchestratorWidth / 2 + 4
        let agentX = width - Self.agentWidth / 2 - 4
        let teamX = ((orchestratorX + Self.orchestratorWidth / 2) + (agentX - Self.agentWidth / 2)) / 2
        var y = 12 + rowHeight / 2
        var teamPoints: [CGPoint] = []
        var agentPoints: [[CGPoint]] = []
        for team in teams {
            let points = team.agents.indices.map { index in CGPoint(x: agentX, y: y + CGFloat(index) * rowHeight) }
            y += CGFloat(max(team.agents.count, 1)) * rowHeight
            let middle = points.isEmpty ? y - rowHeight / 2 : (points.first!.y + points.last!.y) / 2
            teamPoints.append(CGPoint(x: teamX, y: middle))
            agentPoints.append(points)
            y += teamGap
        }
        orchestrator = CGPoint(x: orchestratorX, y: teamPoints.isEmpty ? 60 : (teamPoints.first!.y + teamPoints.last!.y) / 2)
        self.teams = teamPoints
        agents = agentPoints
        height = max(y, 140)
    }

    static func curve(from start: CGPoint, to end: CGPoint) -> Path {
        var path = Path()
        let reach = (end.x - start.x) / 2
        path.move(to: start)
        path.addCurve(to: end, control1: CGPoint(x: start.x + reach, y: start.y), control2: CGPoint(x: end.x - reach, y: end.y))
        return path
    }
}

private struct MapGraph: View {
    let teams: [BoardController.MapTeam]
    let width: CGFloat
    @ObservedObject var orchestrator: Orchestrator
    let agentCount: Int
    let isVisible: (BoardController.MapAgent, BoardController.MapTeam) -> Bool
    @Binding var selected: UUID?
    let onJump: (UUID) -> Void

    var body: some View {
        let width = max(self.width, 820)
        let layout = MapLayout(teams: teams, width: width, rowHeight: 54, teamGap: 20)
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for (teamIndex, team) in teams.enumerated() {
                    let teamPoint = layout.teams[teamIndex]
                    let fromOrchestrator = MapLayout.curve(
                        from: CGPoint(x: layout.orchestrator.x + MapLayout.orchestratorWidth / 2, y: layout.orchestrator.y),
                        to: CGPoint(x: teamPoint.x - MapLayout.teamWidth / 2, y: teamPoint.y))
                    context.stroke(fromOrchestrator, with: .color(Color(nsColor: team.color).opacity(0.55)),
                                   style: StrokeStyle(lineWidth: 1.5, dash: team.isUngrouped ? [4, 4] : []))
                    for (agentIndex, agent) in team.agents.enumerated() {
                        let agentPoint = layout.agents[teamIndex][agentIndex]
                        let toAgent = MapLayout.curve(from: CGPoint(x: teamPoint.x + MapLayout.teamWidth / 2, y: teamPoint.y),
                                                      to: CGPoint(x: agentPoint.x - MapLayout.agentWidth / 2, y: agentPoint.y))
                        context.stroke(toAgent, with: .color(Color(nsColor: agent.status.color).opacity(isVisible(agent, team) ? 0.7 : 0.15)),
                                       lineWidth: 1.5)
                    }
                }
            }
            OrchestratorNode(orchestrator: orchestrator, agentCount: agentCount, teamCount: teams.filter { !$0.isUngrouped }.count)
                .position(layout.orchestrator)
            ForEach(Array(teams.enumerated()), id: \.element.id) { index, team in
                TeamNode(team: team)
                    .position(layout.teams[index])
            }
            ForEach(Array(teams.enumerated()), id: \.element.id) { teamIndex, team in
                ForEach(Array(team.agents.enumerated()), id: \.element.id) { agentIndex, agent in
                    AgentNode(agent: agent, team: team, isSelected: selected == agent.id)
                        .opacity(isVisible(agent, team) ? 1 : 0.3)
                        .onTapGesture(count: 2) { onJump(agent.id) }
                        .onTapGesture { selected = agent.id }
                        .position(layout.agents[teamIndex][agentIndex])
                }
            }
        }
        .frame(width: width, height: layout.height, alignment: .topLeading)
    }
}

private struct OrchestratorNode: View {
    @ObservedObject var orchestrator: Orchestrator
    let agentCount: Int
    let teamCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundStyle(Color(nsColor: Theme.accent))
                Text("Orchestrator").font(.system(size: 13, weight: .semibold))
                Spacer()
                if orchestrator.isPlanning { ProgressView().controlSize(.mini) }
            }
            Text("\(agentCount) agent\(agentCount == 1 ? "" : "s") · \(teamCount) team\(teamCount == 1 ? "" : "s")")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Text(orchestrator.isPlanning ? "Planning…" : "\(orchestrator.tasksSent) task\(orchestrator.tasksSent == 1 ? "" : "s") sent")
                .font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .frame(width: MapLayout.orchestratorWidth, height: 72)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: Theme.accent).opacity(0.6)))
    }
}

private struct TeamNode: View {
    let team: BoardController.MapTeam

    var body: some View {
        let working = team.agents.filter { $0.status == .working }.count
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle().fill(Color(nsColor: team.color)).frame(width: 8, height: 8)
                Text(team.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer()
                Text("\(team.agents.count)").font(.system(size: 11)).foregroundStyle(.secondary)
                Image(systemName: "person.2").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Text(team.subtitle ?? (working > 0 ? "\(working) working" : "nobody working"))
                .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(width: MapLayout.teamWidth, height: 48)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: team.color).opacity(0.5),
                                                                  style: StrokeStyle(lineWidth: 1, dash: team.isUngrouped ? [4, 3] : [])))
    }
}

private struct AgentNode: View {
    let agent: BoardController.MapAgent
    let team: BoardController.MapTeam
    let isSelected: Bool

    var body: some View {
        let statusColor = Color(nsColor: agent.status.color)
        HStack(spacing: 9) {
            Circle().fill(statusColor).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(agent.name).font(.system(size: 12, weight: .semibold))
                    if !team.isUngrouped {
                        Text(team.name)
                            .font(.system(size: 9, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color(nsColor: team.color).opacity(0.25)))
                    }
                    if agent.kind != .claude {
                        Text(agent.kind.title).font(.system(size: 9)).foregroundStyle(.secondary)
                    }
                }
                Text(agent.task.isEmpty ? agent.status.label : "\(agent.status.label) · \(agent.task)")
                    .font(.system(size: 10))
                    .foregroundStyle(statusColor.opacity(0.9))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(width: MapLayout.agentWidth, height: 44)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(isSelected ? 0.14 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(statusColor.opacity(isSelected ? 0.9 : 0.35)))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .help(agent.task.isEmpty ? agent.path : agent.task)
    }
}
