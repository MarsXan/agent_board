import SwiftUI

// Placeholder until the designer lands.
struct DesignerSheet: View {
    @ObservedObject var workspace: ProjectWorkspace
    let board: BoardController
    @Environment(\.dismiss) private var dismiss
    var body: some View { Button("Close") { dismiss() }.padding(40) }
}
