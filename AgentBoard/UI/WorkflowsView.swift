import SwiftUI

/// The workflow editor: a list of workflows, the graph (or its YAML), and an inspector.
struct WorkflowsView: View {
    @ObservedObject var workspace: ProjectWorkspace
    @ObservedObject var board: BoardController
    @StateObject private var editor = WorkflowEditorModel()
    @State private var selectedID: String?
    @State private var showYAML = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 220)
            Divider()
            VStack(spacing: 0) {
                toolbar
                Divider()
                if editor.workflow == nil {
                    Text("Pick a workflow, or make a new one").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if showYAML {
                    WorkflowYAMLView(editor: editor)
                } else {
                    WorkflowCanvas(editor: editor, workspace: workspace)
                }
            }
            Divider()
            WorkflowInspector(editor: editor, workspace: workspace, board: board).frame(width: 330)
        }
        .onAppear {
            if let focus = board.focusWorkflow {
                selectedID = focus
                board.focusWorkflow = nil
            }
            if selectedID == nil { selectedID = workspace.workflows.first { $0.id == "feature" }?.id ?? workspace.workflows.first?.id }
            open(selectedID)
        }
        .onChange(of: board.focusWorkflow) { _, id in
            guard let id else { return }
            board.focusWorkflow = nil
            select(id)
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Workflows").font(.system(size: 15, weight: .semibold)).padding(14)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(workspace.workflows) { workflow in
                        Button { select(workflow.id) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(workflow.name).font(.system(size: 12, weight: .medium))
                                    if editor.dirty, editor.originalID == workflow.id { Circle().fill(Color(nsColor: Theme.accent)).frame(width: 6, height: 6) }
                                }
                                Text(workflow.forKinds.isEmpty ? "\(workflow.nodes.count) steps" : "For " + workflow.forKinds.map(\.rawValue).joined(separator: ", "))
                                    .font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(selectedID == workflow.id ? 0.1 : 0)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
            }
            Divider()
            HStack {
                Menu {
                    Button("Blank") { create(blank()) }
                    Menu("From a built-in") {
                        ForEach(BuiltInWorkflows.all) { template in
                            Button(template.name) { create(template) }
                        }
                    }
                    if let current = editor.workflow {
                        Button("Duplicate \(current.name)") { create(current) }
                    }
                } label: {
                    Label("New", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer()
                Button(role: .destructive) { deleteCurrent() } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .disabled(selectedID == nil)
                    .help("Delete this workflow")
            }
            .padding(10)
        }
    }

    private func select(_ id: String) {
        guard id != selectedID else { return }
        guard editor.dirty, let name = editor.workflow?.name else {
            selectedID = id
            open(id)
            return
        }
        Prompts.confirm(in: board.window, title: "Save your changes to \(name)?", message: "Otherwise they're discarded.", confirm: "Save") { save in
            if save { self.save() }
            selectedID = id
            open(id)
        }
    }

    private func open(_ id: String?) {
        editor.load(workspace.workflow(id), roles: workspace.roles, workflowIDs: workspace.workflows.map(\.id))
    }

    private func blank() -> WorkflowDefinition {
        WorkflowDefinition(id: "workflow", name: "New workflow", start: "build", nodes: [
            WorkflowNode(id: "build", kind: .agent, role: "builder", x: 300, y: 80),
            WorkflowNode(id: "done", kind: .end, x: 300, y: 220),
        ], edges: [WorkflowEdge(from: "build", to: "done")])
    }

    private func create(_ template: WorkflowDefinition) {
        var workflow = template
        var id = template.id == "workflow" ? "workflow" : template.id + "-copy"
        var number = 2
        while workspace.workflow(id) != nil {
            id = "\(template.id)-\(number)"
            number += 1
        }
        workflow.id = id
        if workspace.workflow(template.id) != nil || template.id != id { workflow.name = template.name == "New workflow" ? template.name : template.name + " (copy)" }
        workflow.forKinds = []
        do {
            try workspace.save(workflow)
            selectedID = id
            open(id)
        } catch {
            board.showError("Couldn't create the workflow: \(error.localizedDescription)")
        }
    }

    private func deleteCurrent() {
        guard let id = selectedID, let workflow = workspace.workflow(id) else { return }
        Prompts.confirm(in: board.window, title: "Delete \(workflow.name)?", message: "This deletes .agentboard/workflows/\(id).yml. Runs already started keep going.",
                        confirm: "Delete") { confirmed in
            guard confirmed else { return }
            do {
                try workspace.deleteWorkflow(id)
            } catch {
                board.showError("Couldn't delete \(workflow.name): \(error.localizedDescription)")
            }
            selectedID = workspace.workflows.first?.id
            open(selectedID)
        }
    }

    private func save() {
        guard let workflow = editor.workflow else { return }
        do {
            try workspace.save(workflow, replacing: editor.originalID)
            editor.markSaved()
            selectedID = workflow.id
            board.showToast("Saved \(workflow.name)")
        } catch {
            board.showError("Couldn't save: \(error.localizedDescription)")
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text(editor.workflow?.name ?? "").font(.system(size: 14, weight: .semibold))
            if editor.dirty { Text("edited").font(.system(size: 10)).foregroundStyle(.secondary) }
            Spacer()
            Picker("View", selection: $showYAML) {
                Text("Graph").tag(false)
                Text("YAML").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 140)
            Menu {
                ForEach(NodeKind.allCases) { kind in
                    Button { editor.addNode(kind) } label: { Label(kind.title, systemImage: kind.symbol) }
                }
            } label: {
                Label("Add step", systemImage: "plus")
            }
            .menuStyle(.button)
            .buttonStyle(ChipButtonStyle())
            .fixedSize()
            .disabled(editor.workflow == nil || showYAML)
            Button { editor.autoLayout() } label: { Label("Tidy", systemImage: "rectangle.grid.1x2") }
                .buttonStyle(ChipButtonStyle())
                .disabled(editor.workflow == nil || showYAML)
            Button {
                if editor.dryRun == nil { editor.startDryRun() } else { editor.stopDryRun() }
            } label: {
                Label(editor.dryRun == nil ? "Dry run" : "Stop dry run", systemImage: editor.dryRun == nil ? "play.circle" : "stop.circle")
            }
            .buttonStyle(ChipButtonStyle())
            .disabled(editor.workflow == nil)
            .help("Step through the workflow picking each verdict yourself; no agents run")
            validity
            Button("Revert") { open(editor.originalID) }
                .disabled(!editor.dirty)
            Button("Save") { save() }
                .keyboardShortcut("s")
                .disabled(!editor.dirty)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var validity: some View {
        let errors = editor.issues.filter { $0.severity == .error }.count
        let warnings = editor.issues.count - errors
        return Group {
            if errors > 0 {
                Badge(text: "\(errors) error\(errors == 1 ? "" : "s")", color: .red)
            } else if warnings > 0 {
                Badge(text: "\(warnings) warning\(warnings == 1 ? "" : "s")", color: Color(nsColor: Theme.needsYou))
            } else if editor.workflow != nil {
                Badge(text: "valid", color: Color(nsColor: Theme.done))
            }
        }
    }
}

// MARK: - Canvas

struct WorkflowCanvas: View {
    @ObservedObject var editor: WorkflowEditorModel
    @ObservedObject var workspace: ProjectWorkspace
    @State private var dragStart: [String: CGPoint] = [:]
    @State private var connecting: (from: String, point: CGPoint)?
    /// The graph's zoom, and where its top-left corner sits in the view.
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var panStart: CGSize?
    @State private var viewport: CGSize = .zero
    /// The workflow the view was last fitted to, so each one opens centered.
    @State private var fitted: String?

    private let size = WorkflowEditorModel.nodeSize
    private static let zoomRange: ClosedRange<CGFloat> = 0.25...2

    var body: some View {
        if let workflow = editor.workflow {
            let extent = canvasSize(workflow)
            GeometryReader { geometry in
                graph(workflow)
                    .frame(width: extent.width, height: extent.height, alignment: .topLeading)
                    .coordinateSpace(name: "workflow-canvas")
                    .scaleEffect(scale, anchor: .topLeading)
                    .offset(offset)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                    .background { background }
                    .background(CanvasEvents(onScroll: pan(by:), onZoom: zoom(by:around:)))
                    .clipped()
                    .overlay(alignment: .bottomTrailing) { zoomControls(workflow) }
                    .onAppear { resized(to: geometry.size, workflow) }
                    .onChange(of: geometry.size) { _, size in resized(to: size, workflow) }
                    .onChange(of: editor.originalID) { _, _ in fit(workflow) }
            }
            .focusable()
            .focusEffectDisabled()
            .onDeleteCommand { editor.deleteSelection() }
        }
    }

    private func graph(_ workflow: WorkflowDefinition) -> some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in draw(workflow, in: &context) }
                .allowsHitTesting(false)
            ForEach(workflow.nodes) { node in
                nodeView(node, workflow: workflow)
            }
            // Labels go on top, so a step never hides an edge's condition.
            let layouts = edgeLayouts(workflow)
            let spots = labelSpots(layouts)
            ForEach(layouts, id: \.edge.id) { layout in
                edgeLabel(layout).position(spots[layout.edge.id] ?? layout.mid)
            }
        }
    }

    /// Behind the graph: clicking clears the selection and dragging moves the whole graph.
    private var background: some View {
        Color(nsColor: Theme.canvas)
            .contentShape(Rectangle())
            .onTapGesture { editor.selection = nil }
            .gesture(DragGesture(minimumDistance: 3)
                .onChanged { value in
                    let start = panStart ?? offset
                    if panStart == nil { panStart = offset }
                    offset = CGSize(width: start.width + value.translation.width, height: start.height + value.translation.height)
                }
                .onEnded { _ in panStart = nil })
    }

    private func zoomControls(_ workflow: WorkflowDefinition) -> some View {
        HStack(spacing: 4) {
            Button { zoom(by: 1 / 1.25, around: center) } label: { Image(systemName: "minus") }
                .help("Zoom out")
                .accessibilityLabel("Zoom out")
            Button { zoom(by: 1 / scale, around: center) } label: {
                Text("\(Int((scale * 100).rounded()))%").monospacedDigit().frame(minWidth: 36)
            }
            .help("Actual size")
            Button { zoom(by: 1.25, around: center) } label: { Image(systemName: "plus") }
                .help("Zoom in")
                .accessibilityLabel("Zoom in")
            Button { withAnimation(.easeOut(duration: 0.2)) { fit(workflow) } } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .help("Fit the workflow")
            .accessibilityLabel("Fit the workflow")
        }
        .buttonStyle(ChipButtonStyle())
        .padding(6)
        .background(.regularMaterial, in: Capsule())
        .padding(14)
    }

    // MARK: Panning and zooming

    private var center: CGPoint { CGPoint(x: viewport.width / 2, y: viewport.height / 2) }

    private func pan(by delta: CGSize) {
        offset = CGSize(width: offset.width + delta.width, height: offset.height + delta.height)
    }

    /// Zooms keeping the graph point under `anchor` (in the view) where it is.
    private func zoom(by factor: CGFloat, around anchor: CGPoint) {
        let next = min(max(scale * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        let point = CGPoint(x: (anchor.x - offset.width) / scale, y: (anchor.y - offset.height) / scale)
        offset = CGSize(width: anchor.x - point.x * next, height: anchor.y - point.y * next)
        scale = next
    }

    private func resized(to size: CGSize, _ workflow: WorkflowDefinition) {
        viewport = size
        if fitted != editor.originalID { fit(workflow) }
    }

    /// Shows the whole workflow centered, at actual size when it fits. A tall one starts at its top.
    private func fit(_ workflow: WorkflowDefinition) {
        guard viewport.width > 0, viewport.height > 0, !workflow.nodes.isEmpty else { return }
        fitted = editor.originalID
        let bounds = workflow.nodes.map(frame(of:)).reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -40, dy: -40)
        let next = min(1, viewport.width / bounds.width, viewport.height / bounds.height)
        scale = max(Self.zoomRange.lowerBound, next)
        let y = bounds.height * scale > viewport.height ? 16 : (viewport.height - bounds.height * scale) / 2
        offset = CGSize(width: (viewport.width - bounds.width * scale) / 2 - bounds.minX * scale, height: y - bounds.minY * scale)
    }

    private func canvasSize(_ workflow: WorkflowDefinition) -> CGSize {
        let maxX = workflow.nodes.map { $0.x ?? 0 }.max() ?? 0
        let maxY = workflow.nodes.map { $0.y ?? 0 }.max() ?? 0
        return CGSize(width: max(900, maxX + size.width + 260), height: max(640, maxY + size.height + 160))
    }

    // MARK: Nodes

    private func nodeView(_ node: WorkflowNode, workflow: WorkflowDefinition) -> some View {
        let point = editor.point(of: node)
        let selected = editor.selection == .node(node.id)
        return ZStack {
            WorkflowNodeCard(node: node, role: workspace.role(node.role), config: workspace.config, isSelected: selected,
                             isStart: workflow.start == node.id, hasIssue: !editor.issues(for: node.id).isEmpty,
                             dryState: editor.dryState(of: node.id), dryPending: editor.isPendingInDryRun(node.id))
                .onTapGesture { editor.selection = .node(node.id) }
                .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("workflow-canvas"))
                    .onChanged { value in
                        let start = dragStart[node.id] ?? point
                        if dragStart[node.id] == nil { dragStart[node.id] = point }
                        editor.move(node.id, to: CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height))
                    }
                    .onEnded { _ in
                        dragStart[node.id] = nil
                        editor.validate()
                    })
            if node.kind != .end {
                Circle()
                    .fill(Color(nsColor: Theme.accent))
                    .frame(width: 11, height: 11)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.4)))
                    .offset(y: size.height / 2)
                    .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("workflow-canvas"))
                        .onChanged { value in connecting = (node.id, value.location) }
                        .onEnded { value in
                            if let target = workflow.nodes.first(where: { frame(of: $0).contains(value.location) }) {
                                editor.connect(node.id, target.id)
                            }
                            connecting = nil
                        })
                    .help("Drag onto another step to connect them")
            }
        }
        .position(point)
    }

    private func frame(of node: WorkflowNode) -> CGRect {
        let point = editor.point(of: node)
        return CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
    }

    // MARK: Edges

    struct EdgeLayout {
        let edge: WorkflowEdge
        let path: Path
        let arrow: Path
        let mid: CGPoint
        let color: Color
    }

    private func edgeLayouts(_ workflow: WorkflowDefinition) -> [EdgeLayout] {
        var lane = 0
        var layouts: [EdgeLayout] = []
        for edge in workflow.edges {
            guard let from = workflow.node(edge.from), let to = workflow.node(edge.to) else { continue }
            let a = editor.point(of: from)
            let b = editor.point(of: to)
            if b.y - a.y > size.height * 0.75 {
                layouts.append(downward(edge, from: a, to: b, in: workflow))
            } else if abs(b.y - a.y) < size.height * 0.75 {
                layouts.append(across(edge, from: a, to: b, in: workflow))
            } else {
                layouts.append(around(edge, from: a, to: b, lane: lane, in: workflow))
                lane += 1
            }
        }
        return layouts
    }

    /// From the bottom of one step to the top of a step below it, bending around steps on rows in between.
    private func downward(_ edge: WorkflowEdge, from a: CGPoint, to b: CGPoint, in workflow: WorkflowDefinition) -> EdgeLayout {
        let start = CGPoint(x: a.x, y: a.y + size.height / 2 + 6)
        let end = CGPoint(x: b.x, y: b.y - size.height / 2 - 5)
        var arrow = Path()
        arrow.move(to: CGPoint(x: end.x, y: end.y + 5))
        arrow.addLine(to: CGPoint(x: end.x - 5, y: end.y - 4))
        arrow.addLine(to: CGPoint(x: end.x + 5, y: end.y - 4))
        let top: CGFloat = a.y + size.height / 2, bottom: CGFloat = b.y - size.height / 2
        let leftEdge: CGFloat = min(start.x, end.x) - 12 - size.width / 2
        let rightEdge: CGFloat = max(start.x, end.x) + 12 + size.width / 2
        let blocking: [CGFloat] = workflow.nodes.map { editor.point(of: $0) }
            .filter { (point: CGPoint) -> Bool in point.y > top && point.y < bottom && point.x > leftEdge && point.x < rightEdge }
            .map(\.x)
        guard let leftmost = blocking.min(), let rightmost = blocking.max() else {
            let dy = (end.y - start.y) / 2
            return curve(edge, start, CGPoint(x: start.x, y: start.y + dy), CGPoint(x: end.x, y: end.y - dy), end, arrow, in: workflow)
        }
        let left = leftmost - size.width / 2 - 28, right = rightmost + size.width / 2 + 28
        let middle = (start.x + end.x) / 2
        let side = abs(left - middle) <= abs(right - middle) ? left : right
        // Control points that put the curve's middle, where its label sits, at `side`.
        let reach = (side - (start.x + end.x) * 0.125) / 0.75
        return curve(edge, start, CGPoint(x: reach, y: start.y + 40), CGPoint(x: reach, y: end.y - 40), end, arrow, in: workflow)
    }

    /// Between steps on the same row, from the facing sides.
    private func across(_ edge: WorkflowEdge, from a: CGPoint, to b: CGPoint, in workflow: WorkflowDefinition) -> EdgeLayout {
        let direction: CGFloat = b.x < a.x ? -1 : 1
        let start = CGPoint(x: a.x + direction * size.width / 2, y: a.y)
        let end = CGPoint(x: b.x - direction * (size.width / 2 + 5), y: b.y)
        let reach = (end.x - start.x) / 2
        var arrow = Path()
        arrow.move(to: CGPoint(x: end.x + direction * 5, y: end.y))
        arrow.addLine(to: CGPoint(x: end.x - direction * 5, y: end.y - 5))
        arrow.addLine(to: CGPoint(x: end.x - direction * 5, y: end.y + 5))
        return curve(edge, start, CGPoint(x: start.x + reach, y: start.y), CGPoint(x: end.x - reach, y: end.y), end, arrow, in: workflow)
    }

    /// Loops back go around the right of every step they pass, each in its own lane.
    private func around(_ edge: WorkflowEdge, from a: CGPoint, to b: CGPoint, lane: Int, in workflow: WorkflowDefinition) -> EdgeLayout {
        let start = CGPoint(x: a.x + size.width / 2, y: a.y + 8)
        let end = CGPoint(x: b.x + size.width / 2 + 5, y: b.y - 8)
        let low = min(a.y, b.y) - size.height, high = max(a.y, b.y) + size.height
        let passed = workflow.nodes.map { editor.point(of: $0) }.filter { $0.y >= low && $0.y <= high }.map(\.x)
        let bulge = (passed.max() ?? max(a.x, b.x)) + size.width / 2 + 40 + CGFloat(lane) * 24
        // Control points that put the curve's middle, where its label sits, at `bulge`, clear of the steps.
        let reach = (bulge - (start.x + end.x) * 0.125) / 0.75
        var arrow = Path()
        arrow.move(to: CGPoint(x: end.x - 5, y: end.y))
        arrow.addLine(to: CGPoint(x: end.x + 5, y: end.y - 5))
        arrow.addLine(to: CGPoint(x: end.x + 5, y: end.y + 5))
        return curve(edge, start, CGPoint(x: reach, y: start.y), CGPoint(x: reach, y: end.y), end, arrow, in: workflow)
    }

    private func curve(_ edge: WorkflowEdge, _ start: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ end: CGPoint,
                       _ arrow: Path, in workflow: WorkflowDefinition) -> EdgeLayout {
        var path = Path()
        path.move(to: start)
        path.addCurve(to: end, control1: c1, control2: c2)
        var head = arrow
        head.closeSubpath()
        // The curve's point at t = 0.5.
        let midX: CGFloat = (start.x + end.x) * 0.125 + (c1.x + c2.x) * 0.375
        let midY: CGFloat = (start.y + end.y) * 0.125 + (c1.y + c2.y) * 0.375
        return EdgeLayout(edge: edge, path: path, arrow: head, mid: CGPoint(x: midX, y: midY), color: color(for: edge, in: workflow))
    }

    private func color(for edge: WorkflowEdge, in workflow: WorkflowDefinition) -> Color {
        let condition = EdgeCondition.of(edge, in: workflow)
        let words = Set(condition.verdicts)
        if !words.isDisjoint(with: ["escalate", "rejected", "fail", "not-a-bug"]) { return .red.opacity(0.8) }
        if !words.isDisjoint(with: ["changes", "sent-back", "needs-info"]) { return Color(nsColor: Theme.needsYou) }
        if !words.isDisjoint(with: ["approve", "approved"]) { return Color(nsColor: Theme.done) }
        return Color.white.opacity(0.45)
    }

    private func draw(_ workflow: WorkflowDefinition, in context: inout GraphicsContext) {
        for layout in edgeLayouts(workflow) {
            let selected = editor.selection == .edge(layout.edge.id)
            let color = selected ? Color(nsColor: Theme.accent) : layout.color
            let dashed = workflow.node(layout.edge.from)?.kind == .human
            context.stroke(layout.path, with: .color(color), style: StrokeStyle(lineWidth: selected ? 2.5 : 1.5, dash: dashed ? [5, 4] : []))
            context.fill(layout.arrow, with: .color(color))
        }
        if let connecting, let from = workflow.node(connecting.from) {
            let a = editor.point(of: from)
            var line = Path()
            line.move(to: CGPoint(x: a.x, y: a.y + size.height / 2))
            line.addLine(to: connecting.point)
            context.stroke(line, with: .color(Color(nsColor: Theme.accent)), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
        }
    }

    private static func labelText(_ edge: WorkflowEdge) -> String {
        (edge.label ?? edge.when ?? "") + (edge.max.map { " ≤\($0)" } ?? "")
    }

    /// Where each label goes: the middle of its edge, moved down past any label already placed there.
    private func labelSpots(_ layouts: [EdgeLayout]) -> [UUID: CGPoint] {
        var placed: [CGRect] = []
        var spots: [UUID: CGPoint] = [:]
        for layout in layouts {
            let width = CGFloat(Self.labelText(layout.edge).count) * 6 + 16
            var frame = CGRect(x: layout.mid.x - width / 2, y: layout.mid.y - 9, width: width, height: 18)
            var tries = 0
            while tries < 6, let overlap = placed.first(where: { $0.intersects(frame) }) {
                frame.origin.y = overlap.maxY + 3
                tries += 1
            }
            placed.append(frame)
            spots[layout.edge.id] = CGPoint(x: frame.midX, y: frame.midY)
        }
        return spots
    }

    private func edgeLabel(_ layout: EdgeLayout) -> some View {
        let edge = layout.edge
        let text = edge.label ?? edge.when ?? ""
        let selected = editor.selection == .edge(edge.id)
        return Button { editor.selection = .edge(edge.id) } label: {
            Group {
                if text.isEmpty {
                    Circle().fill(layout.color).frame(width: 8, height: 8)
                } else {
                    Text(Self.labelText(edge))
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color(nsColor: Theme.canvas)))
                        .overlay(Capsule().strokeBorder(selected ? Color(nsColor: Theme.accent) : layout.color.opacity(0.7)))
                }
            }
            .padding(4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(edge.from) → \(edge.to)")
    }
}

/// One step on the canvas: its kind, title, and the agent, model and effort it runs with.
struct WorkflowNodeCard: View {
    let node: WorkflowNode
    let role: AgentRole?
    let config: ProjectConfig
    let isSelected: Bool
    let isStart: Bool
    let hasIssue: Bool
    var dryState: NodeRunState?
    var dryPending = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: node.kind.symbol)
                .font(.system(size: 14))
                .foregroundStyle(kindColor)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if hasIssue { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).font(.system(size: 11)) }
        }
        .padding(.horizontal, 10)
        .frame(width: WorkflowEditorModel.nodeSize.width, height: WorkflowEditorModel.nodeSize.height)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(white: dryPending ? 0.2 : 0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(border, lineWidth: isSelected || dryPending ? 2 : 1))
        .overlay(alignment: .topLeading) {
            if isStart { Badge(text: "START", color: Color(nsColor: Theme.accent)).offset(x: 8, y: -9) }
        }
        .overlay(alignment: .topTrailing) {
            if let verdict = dryState?.verdict, dryState?.status == .done, node.kind != .join {
                Badge(text: verdict, color: verdictColor(verdict)).offset(x: -6, y: -9)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10))
    }

    private var border: Color {
        if dryPending { return Color(nsColor: Theme.needsYou) }
        if isSelected { return Color(nsColor: Theme.accent) }
        return kindColor.opacity(0.45)
    }

    private var title: String {
        if let title = node.title { return title }
        if let role { return role.title }
        return AgentRole(name: node.id).title
    }

    private var subtitle: String {
        switch node.kind {
        case .agent:
            let model = node.settings.model ?? role?.model ?? config.defaults.model ?? "default"
            let effort = node.settings.effort ?? role?.effort ?? config.defaults.effort ?? "default"
            var parts = [model, effort]
            if node.session == .resume { parts.append("resumes") }
            if let sizes = node.sizes { parts.append(sizes.map(\.rawValue).joined(separator: "/") + " only") }
            if role == nil { parts = [node.role.map { "no agent \"\($0)\"" } ?? "pick an agent"] }
            return parts.joined(separator: " · ")
        case .join: return node.wait == .all ? "waits for all" : "waits for the first"
        case .human: return "waits for you"
        case .check: return node.run.first ?? "component checks"
        case .git: return (node.action ?? .merge) == .merge ? "merge (\(config.merge.rawValue))" : (node.action?.rawValue ?? "")
        case .workflow: return node.workflow == "children" ? "runs the backlog" : "runs \(node.workflow ?? "?")"
        case .end: return node.outcome == .done ? "done" : "stopped"
        }
    }

    private var kindColor: Color {
        switch node.kind {
        case .agent: Color(nsColor: role?.color.flatMap(Self.color(named:)) ?? Theme.working)
        case .join: .white.opacity(0.7)
        case .human: Color(nsColor: Theme.needsYou)
        case .check: Color(nsColor: Theme.done)
        case .git: Color(nsColor: Theme.paused)
        case .workflow: Color(nsColor: Theme.accent)
        case .end: .white.opacity(0.5)
        }
    }

    static func color(named name: String) -> NSColor? {
        switch name.lowercased() {
        case "red": .systemRed
        case "orange": .systemOrange
        case "yellow": .systemYellow
        case "green": .systemGreen
        case "teal": .systemTeal
        case "blue": .systemBlue
        case "purple": .systemPurple
        case "pink": .systemPink
        case "gray", "grey": .systemGray
        default: nil
        }
    }
}

// MARK: - YAML

struct WorkflowYAMLView: View {
    @ObservedObject var editor: WorkflowEditorModel
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(10)
            Divider()
            HStack {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.system(size: 11)).lineLimit(2)
                } else {
                    Text("Edit the YAML, then Apply to update the graph").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Reset") { reset() }
                Button("Apply") { apply() }.keyboardShortcut(.return, modifiers: .command)
            }
            .padding(10)
        }
        .onAppear(perform: reset)
    }

    private func reset() {
        text = editor.workflow.map(WorkflowCodec.encode) ?? ""
        problem = nil
    }

    private func apply() {
        do {
            let workflow = try WorkflowCodec.decode(text, fileName: "\(editor.workflow?.id ?? "workflow").yml")
            editor.load(workflow, roles: editor.roles, workflowIDs: editor.workflowIDs, keepDirty: true)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }
}

// MARK: - Inspector

struct WorkflowInspector: View {
    @ObservedObject var editor: WorkflowEditorModel
    @ObservedObject var workspace: ProjectWorkspace
    @ObservedObject var board: BoardController
    @State private var idDraft = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if editor.dryRun != nil { dryRunPanel }
                if let workflow = editor.workflow {
                    switch editor.selection {
                    case .node(let id):
                        if let node = workflow.node(id) { nodeSection(node, workflow) }
                    case .edge(let id):
                        if let edge = workflow.edges.first(where: { $0.id == id }) { edgeSection(edge, workflow) }
                    case nil:
                        workflowSection(workflow)
                    }
                    issuesSection
                }
            }
            .padding(16)
        }
    }

    // MARK: Workflow

    private func workflowSection(_ workflow: WorkflowDefinition) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Workflow", symbol: "point.3.connected.trianglepath.dotted")
            field("Name") {
                TextField("Name", text: Binding(get: { editor.workflow?.name ?? "" }, set: { value in editor.change { $0.name = value } }))
            }
            field("ID (the file name)") {
                TextField("id", text: Binding(get: { editor.workflow?.id ?? "" }, set: { value in
                    let id = Slug.make(value, limit: 40)
                    editor.change { $0.id = id }
                }))
            }
            field("Description") {
                TextField("What it's for", text: Binding(get: { editor.workflow?.description ?? "" }, set: { value in editor.change { $0.description = value } }), axis: .vertical)
                    .lineLimit(2...4)
            }
            field("Runs for these items") {
                FlexibleRow(items: ItemKind.allCases) { kind in
                    Toggle(kind.title, isOn: Binding(get: { editor.workflow?.forKinds.contains(kind) ?? false }, set: { on in
                        editor.change { workflow in
                            workflow.forKinds.removeAll { $0 == kind }
                            if on { workflow.forKinds.append(kind) }
                        }
                    }))
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                }
            }
            field("Starts at") {
                Picker("Start", selection: Binding(get: { editor.workflow?.start ?? "" }, set: { value in editor.change { $0.start = value } })) {
                    ForEach(workflow.nodes) { Text(title(of: $0)).tag($0.id) }
                }
                .labelsHidden()
            }
            Text("Select a step or an edge to edit it. Drag from a step's bottom dot onto another step to connect them.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    // MARK: Node

    private func nodeSection(_ node: WorkflowNode, _ workflow: WorkflowDefinition) -> some View {
        let role = workspace.role(node.role)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionTitle(node.kind.title, symbol: node.kind.symbol)
                Spacer()
                if workflow.start != node.id {
                    Button("Make start") { editor.change { $0.start = node.id } }.buttonStyle(.borderless).font(.system(size: 11))
                }
            }
            field("Step ID") {
                TextField("id", text: $idDraft, onCommit: {
                    if !editor.rename(node.id, to: idDraft) { idDraft = node.id }
                })
                .onAppear { idDraft = node.id }
                .onChange(of: node.id) { _, id in idDraft = id }
            }
            field("Title") { TextField(title(of: node), text: text(node, \.title)) }
            Picker("Kind", selection: binding(node, \.kind, default: .agent)) {
                ForEach(NodeKind.allCases) { Text($0.title).tag($0) }
            }

            switch node.kind {
            case .agent:
                HStack {
                    Picker("Agent", selection: Binding(get: { editor.workflow?.node(node.id)?.role ?? "" }, set: { value in
                        update(node.id) { $0.role = value.isEmpty ? nil : value }
                    })) {
                        Text("None").tag("")
                        ForEach(workspace.roles) { Text($0.title).tag($0.name) }
                    }
                    if let role {
                        Button {
                            board.focusRole = role.name
                            board.mode = .agents
                        } label: { Image(systemName: "pencil") }
                            .buttonStyle(.borderless)
                            .help("Edit the \(role.title) agent")
                    }
                }
                SettingPicker(title: "Model", options: AgentSettings.models, value: text(node, \.settings.model).optional,
                              inherited: role?.model ?? workspace.config.defaults.model)
                SettingPicker(title: "Effort", options: AgentSettings.efforts, value: text(node, \.settings.effort).optional,
                              inherited: role?.effort ?? workspace.config.defaults.effort)
                Picker("Permissions", selection: text(node, \.settings.permission)) {
                    Text("Inherit (\(role?.permission ?? workspace.config.defaults.permission ?? "default"))").tag("")
                    ForEach(AgentSettings.permissions, id: \.self) { Text($0).tag($0) }
                }
                Picker("When it runs again", selection: binding(node, \.session, default: .fresh)) {
                    Text("Fresh session").tag(SessionMode.fresh)
                    Text("Resume its session").tag(SessionMode.resume)
                }
                componentPicker(node)
                field("Runs for") {
                    HStack(spacing: 10) {
                        ForEach(ItemSize.allCases) { size in
                            Toggle(size.title, isOn: Binding(get: { editor.workflow?.node(node.id)?.sizes?.contains(size) ?? true }, set: { on in
                                update(node.id) { node in
                                    var sizes = Set(node.sizes ?? ItemSize.allCases)
                                    if on { sizes.insert(size) } else { sizes.remove(size) }
                                    let ordered = ItemSize.allCases.filter(sizes.contains)
                                    node.sizes = ordered.count == ItemSize.allCases.count || ordered.isEmpty ? nil : ordered
                                }
                            }))
                            .toggleStyle(.checkbox)
                        }
                    }
                    Text("For other sizes the step passes at once. Items with no size yet run every step.")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Stepper("Timeout: \(node.timeout.map { "\($0) min" } ?? "90 min (default)")",
                        value: Binding(get: { editor.workflow?.node(node.id)?.timeout ?? 90 }, set: { value in update(node.id) { $0.timeout = value == 90 ? nil : value } }),
                        in: 5...600, step: 5)
                field("Task (optional)") {
                    TextEditor(text: text(node, \.prompt))
                        .font(.system(size: 11))
                        .frame(height: 120)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.12)))
                    Text("Added to every run of this step. Leave empty to use the agent's own instructions.")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
            case .join:
                Picker("Wait for", selection: binding(node, \.wait, default: .all)) {
                    Text("Every incoming step").tag(JoinMode.all)
                    Text("The first one").tag(JoinMode.any)
                }
            case .human:
                field("What to ask") {
                    TextEditor(text: text(node, \.ask)).font(.system(size: 11)).frame(height: 90)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.12)))
                }
                Text("You answer with Approve, Send back or Reject, in Items or with /factory approve.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            case .check:
                componentPicker(node)
                field("Commands, one per line") {
                    TextEditor(text: Binding(get: { editor.workflow?.node(node.id)?.run.joined(separator: "\n") ?? "" }, set: { value in
                        update(node.id) { $0.run = value.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
                    }))
                    .font(.system(size: 11, design: .monospaced))
                    .frame(height: 90)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.white.opacity(0.12)))
                    Text("Empty runs each component's test, lint and build commands from Project settings.")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                if let kind = workspace.config.component(node.component)?.kind, MobileToolkit.isMobile(kind),
                   workspace.config.packs.contains(where: { $0.name == "mobile-core" }) {
                    Menu("Add a mobile-coding-agents check") {
                        ForEach(MobileToolkit.checkPresets(for: kind)) { preset in
                            Button(preset.name) {
                                update(node.id) { if !$0.run.contains(preset.value) { $0.run.append(preset.value) } }
                            }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .font(.system(size: 11))
                }
            case .git:
                Picker("Action", selection: Binding(get: { editor.workflow?.node(node.id)?.action ?? .merge }, set: { value in update(node.id) { $0.action = value } })) {
                    Text("Merge (project setting: \(workspace.config.merge.rawValue))").tag(GitAction.merge)
                    Text("Pull request").tag(GitAction.pullRequest)
                    Text("Local merge").tag(GitAction.localMerge)
                    Text("Commit").tag(GitAction.commit)
                    Text("Tag").tag(GitAction.tag)
                }
            case .workflow:
                Picker("Runs", selection: text(node, \.workflow)) {
                    Text("This run's backlog items").tag("children")
                    ForEach(workspace.workflows) { Text($0.name).tag($0.id) }
                }
                Stepper("At once: \(node.parallel ?? 1)", value: Binding(get: { editor.workflow?.node(node.id)?.parallel ?? 1 },
                                                                       set: { value in update(node.id) { $0.parallel = value } }), in: 1...8)
            case .end:
                Picker("Outcome", selection: binding(node, \.outcome, default: .done)) {
                    Text("Done").tag(EndOutcome.done)
                    Text("Stopped").tag(EndOutcome.cancelled)
                }
            }

            Button(role: .destructive) { editor.deleteSelection() } label: { Label("Delete step", systemImage: "trash") }
                .buttonStyle(.borderless)
        }
    }

    private func componentPicker(_ node: WorkflowNode) -> some View {
        Picker("Works in", selection: text(node, \.component)) {
            Text("The project folder").tag("")
            ForEach(workspace.config.components) { Text("\($0.id) (\($0.path))").tag($0.id) }
        }
    }

    // MARK: Edge

    private func edgeSection(_ edge: WorkflowEdge, _ workflow: WorkflowDefinition) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Edge", symbol: "arrow.down.right")
            Picker("From", selection: edgeBinding(edge.id, \.from, default: edge.from)) {
                ForEach(workflow.nodes) { Text(title(of: $0)).tag($0.id) }
            }
            Picker("To", selection: edgeBinding(edge.id, \.to, default: edge.to)) {
                ForEach(workflow.nodes) { Text(title(of: $0)).tag($0.id) }
            }
            field("When") {
                HStack {
                    TextField(workflow.node(edge.to)?.kind == .join ? "always" : "ok (a success verdict)", text: edgeText(edge.id, \.when))
                    Menu("Pick") {
                        ForEach(conditionSuggestions(for: edge, in: workflow), id: \.self) { suggestion in
                            Button(suggestion) { updateEdge(edge.id) { $0.when = suggestion } }
                        }
                    }
                    .fixedSize()
                }
                Text("The first condition that matches wins; edges with the same condition run in parallel.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            Stepper("Max times: \(edge.max.map(String.init) ?? "no limit")",
                    value: Binding(get: { editor.workflow?.edges.first { $0.id == edge.id }?.max ?? 0 },
                                   set: { value in updateEdge(edge.id) { $0.max = value == 0 ? nil : value } }), in: 0...9)
            if edge.max != nil {
                Picker("After that, go to", selection: edgeText(edge.id, \.exhausted)) {
                    Text("Stop and ask you").tag("")
                    ForEach(workflow.nodes) { Text(title(of: $0)).tag($0.id) }
                }
            }
            field("Label") { TextField("Shown on the graph", text: edgeText(edge.id, \.label)) }
            Button(role: .destructive) { editor.deleteSelection() } label: { Label("Delete edge", systemImage: "trash") }
                .buttonStyle(.borderless)
        }
    }

    private func conditionSuggestions(for edge: WorkflowEdge, in workflow: WorkflowDefinition) -> [String] {
        guard let source = workflow.node(edge.from) else { return ["ok", "always"] }
        let verdicts = WorkflowValidator.possibleVerdicts(of: source, in: workflow, roles: workspace.roles).sorted()
        if source.kind == .join { return verdicts.flatMap { ["any(\($0))", "all(\($0))"] } + ["always"] }
        return ["ok"] + verdicts + ["always"]
    }

    // MARK: Issues and dry run

    @ViewBuilder
    private var issuesSection: some View {
        if !editor.issues.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("Problems", symbol: "exclamationmark.triangle")
                ForEach(editor.issues) { issue in
                    Button {
                        if let node = issue.node { editor.selection = .node(node) }
                    } label: {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: issue.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(issue.severity == .error ? .red : .yellow)
                            Text(issue.message).font(.system(size: 11)).multilineTextAlignment(.leading)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var dryRunPanel: some View {
        if let dry = editor.dryRun, let workflow = editor.workflow {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    sectionTitle("Dry run", symbol: "play.circle")
                    Spacer()
                    Button("Restart") { editor.startDryRun() }.buttonStyle(.borderless).font(.system(size: 11))
                }
                Text("Pick each step's verdict to see where the workflow goes. Nothing runs.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                ForEach(Array(dry.pending.enumerated()), id: \.offset) { _, entry in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(workflow.node(entry.node).map(title(of:)) ?? entry.node).font(.system(size: 12, weight: .semibold))
                        FlexibleRow(items: entry.options) { option in
                            Button(option) { editor.choose(option, for: entry.node) }
                                .buttonStyle(ChipButtonStyle())
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: Theme.needsYou).opacity(0.1)))
                }
                if dry.pending.isEmpty { Text("Nothing is waiting.").font(.system(size: 11)).foregroundStyle(.secondary) }
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(dry.trace.enumerated().reversed()), id: \.offset) { _, line in
                        Text(line).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
        }
    }

    // MARK: Helpers

    private func title(of node: WorkflowNode) -> String {
        WorkflowMachine(workflow: editor.workflow ?? WorkflowDefinition(id: "", name: "", start: "", nodes: [], edges: []), roles: workspace.roles).title(node)
    }

    private func sectionTitle(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 13, weight: .semibold))
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            content()
        }
    }

    private func update(_ id: String, _ change: @escaping (inout WorkflowNode) -> Void) {
        editor.change { workflow in
            if let index = workflow.nodes.firstIndex(where: { $0.id == id }) { change(&workflow.nodes[index]) }
        }
    }

    private func binding<T>(_ node: WorkflowNode, _ keyPath: WritableKeyPath<WorkflowNode, T>, default fallback: T) -> Binding<T> {
        Binding(get: { editor.workflow?.node(node.id)?[keyPath: keyPath] ?? fallback },
                set: { value in update(node.id) { $0[keyPath: keyPath] = value } })
    }

    private func text(_ node: WorkflowNode, _ keyPath: WritableKeyPath<WorkflowNode, String?>) -> Binding<String> {
        Binding(get: { editor.workflow?.node(node.id)?[keyPath: keyPath] ?? "" },
                set: { value in update(node.id) { $0[keyPath: keyPath] = value.isEmpty ? nil : value } })
    }

    private func updateEdge(_ id: UUID, _ change: @escaping (inout WorkflowEdge) -> Void) {
        editor.change { workflow in
            if let index = workflow.edges.firstIndex(where: { $0.id == id }) { change(&workflow.edges[index]) }
        }
    }

    private func edgeBinding(_ id: UUID, _ keyPath: WritableKeyPath<WorkflowEdge, String>, default fallback: String) -> Binding<String> {
        Binding(get: { editor.workflow?.edges.first { $0.id == id }?[keyPath: keyPath] ?? fallback },
                set: { value in updateEdge(id) { $0[keyPath: keyPath] = value } })
    }

    private func edgeText(_ id: UUID, _ keyPath: WritableKeyPath<WorkflowEdge, String?>) -> Binding<String> {
        Binding(get: { editor.workflow?.edges.first { $0.id == id }?[keyPath: keyPath] ?? "" },
                set: { value in updateEdge(id) { $0[keyPath: keyPath] = value.isEmpty ? nil : value } })
    }
}

/// Inherit, or one of a few values, as a segmented control; says what "Inherit" means.
struct SettingPicker: View {
    let title: String
    let options: [String]
    @Binding var value: String?
    let inherited: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                if value == nil, let inherited {
                    Text("inherits \(inherited)").font(.system(size: 10)).foregroundStyle(.tertiary)
                }
            }
            Picker(title, selection: Binding(get: { value ?? "" }, set: { value = $0.isEmpty ? nil : $0 })) {
                Text("Inherit").tag("")
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}

/// Lays its items out in rows that wrap.
struct FlexibleRow<Item: Hashable, Content: View>: View {
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        WrapLayout(spacing: 6) {
            ForEach(items, id: \.self) { content($0) }
        }
    }
}

struct WrapLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(width, widest), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

extension Binding where Value == String {
    /// An empty string read and written as nil.
    var optional: Binding<String?> {
        Binding<String?>(get: { wrappedValue.isEmpty ? nil : wrappedValue }, set: { wrappedValue = $0 ?? "" })
    }
}

/// Scrolling and pinching over its frame: two-finger scrolling (or the wheel) pans, and pinching or ⌘-scrolling zooms
/// around the pointer. Clicks pass through to the views around it.
struct CanvasEvents: NSViewRepresentable {
    let onScroll: (CGSize) -> Void
    let onZoom: (CGFloat, CGPoint) -> Void

    func makeNSView(context: Context) -> EventView { EventView() }

    func updateNSView(_ view: EventView, context: Context) {
        view.onScroll = onScroll
        view.onZoom = onZoom
    }

    final class EventView: NSView {
        var onScroll: ((CGSize) -> Void)?
        var onZoom: ((CGFloat, CGPoint) -> Void)?
        private var monitor: Any?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
                guard let self, event.window === self.window, !self.isHiddenOrHasHiddenAncestor else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(point) else { return event }
                let precise = event.hasPreciseScrollingDeltas
                if event.type == .magnify {
                    self.onZoom?(1 + event.magnification, point)
                } else if event.modifierFlags.contains(.command) {
                    self.onZoom?(exp(event.scrollingDeltaY * (precise ? 0.01 : 0.1)), point)
                } else {
                    let speed: CGFloat = precise ? 1 : 10
                    self.onScroll?(CGSize(width: event.scrollingDeltaX * speed, height: event.scrollingDeltaY * speed))
                }
                return nil
            }
        }
    }
}
