import SwiftUI

enum AppMode: String, CaseIterable, Identifiable {
    case board, items, workflows, agents

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .board: "rectangle.3.group"
        case .items: "square.stack"
        case .workflows: "point.3.connected.trianglepath.dotted"
        case .agents: "person.2"
        }
    }
}

/// Board · Items · Workflows · Agents, at the top of the window.
struct ModeSwitcher: View {
    @ObservedObject var board: BoardController

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppMode.allCases) { mode in
                Button { board.mode = mode } label: {
                    HStack(spacing: 6) {
                        Image(systemName: mode.symbol)
                        Text(mode.title)
                        if mode == .items, waiting > 0 {
                            Text("\(waiting)")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color(nsColor: Theme.needsYou)))
                                .foregroundStyle(.black)
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.white.opacity(board.mode == mode ? 0.14 : 0)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("\(mode.title) (⌘\((AppMode.allCases.firstIndex(of: mode) ?? 0) + 1))")
            }
        }
        .padding(4)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08)))
    }

    private var waiting: Int {
        _ = board.revision
        return board.workspace?.runs.needsYouRuns.count ?? 0
    }
}

/// The full-window panel for the modes other than the board.
struct ModePanel: View {
    @ObservedObject var board: BoardController

    var body: some View {
        Group {
            if let workspace = board.workspace {
                switch board.mode {
                case .items: ItemsView(workspace: workspace, runs: workspace.runs, board: board)
                case .workflows: WorkflowsView(workspace: workspace, board: board)
                case .agents: AgentsView(workspace: workspace, board: board)
                case .board: EmptyView()
                }
            } else {
                SetupPrompt(board: board)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color(nsColor: Theme.canvas)))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.white.opacity(0.08)))
    }
}

/// Shown in Items, Workflows and Agents until the project has `.agentboard/`.
struct SetupPrompt: View {
    @ObservedObject var board: BoardController

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(.secondary)
            Text("Set up workflows in \(board.projectName)")
                .font(.title2.weight(.semibold))
            Text("AgentBoard adds an .agentboard folder with a library of agents and eight workflows (feature, bug, idea, quick build, chore, release, hotfix, spike) and finds your project's test, lint and build commands. Everything stays editable, and you can commit it with your code.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 520)
            HStack {
                Button("Choose Another Folder…", action: board.chooseProject)
                Button("Set Up Workflows") { board.withWorkspace { _ in } }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 6)
            Text(board.projectDisplayPath).font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .padding(40)
    }
}

/// A small colored label, used for statuses, verdicts and kinds.
struct Badge: View {
    let text: String
    var color: Color = .secondary

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.18)))
            .foregroundStyle(color)
    }
}

extension RunState {
    /// Color for the run's state on cards and badges.
    var tint: Color {
        if hold != nil, !status.isFinished { return Color(nsColor: Theme.needsYou) }
        return switch status {
        case .running: Color(nsColor: Theme.working)
        case .waiting: Color(nsColor: Theme.needsYou)
        case .done: Color(nsColor: Theme.done)
        case .failed: .red
        case .cancelled: Color(nsColor: Theme.exited)
        }
    }
}

/// Color for a step verdict.
func verdictColor(_ verdict: String) -> Color {
    switch verdict {
    case "pass", "approve", "approved", "confirmed", "done": Color(nsColor: Theme.done)
    case "changes", "sent-back", "needs-info": Color(nsColor: Theme.needsYou)
    case "escalate", "fail", "rejected", "not-a-bug": .red
    default: .secondary
    }
}
