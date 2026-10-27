import SwiftUI

// Placeholders until the workflow editor, the agents view and the designer land.
struct WorkflowsView: View {
    @ObservedObject var workspace: ProjectWorkspace
    let board: BoardController
    var body: some View { Text("Workflows").foregroundStyle(.secondary) }
}

struct AgentsView: View {
    @ObservedObject var workspace: ProjectWorkspace
    let board: BoardController
    var body: some View { Text("Agents").foregroundStyle(.secondary) }
}

struct DesignerSheet: View {
    @ObservedObject var workspace: ProjectWorkspace
    let board: BoardController
    @Environment(\.dismiss) private var dismiss
    var body: some View { Button("Close") { dismiss() }.padding(40) }
}
