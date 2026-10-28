import CoreGraphics
import Foundation

/// Where a workflow's steps go in the editor, and the order the item detail lists them in.
///
/// The main flow (edges taken on success, and edges into joins) runs down one column, in rows by the longest
/// path from the start, with each row ordered under its steps' parents so edges cross less. Steps reached only
/// by escalations, rejections, failures or send-backs (people's gates, "stopped") sit just right of their row.
enum WorkflowLayout {
    static func readingOrder(_ workflow: WorkflowDefinition) -> [String] {
        let order = breadthFirst(workflow)
        let layer = layers(workflow)
        let index = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        return order.sorted { (layer[$0] ?? 0, index[$0] ?? 0) < (layer[$1] ?? 0, index[$1] ?? 0) }
    }

    /// An edge on the main flow: taken on success, or into a join.
    static func isMain(_ edge: WorkflowEdge, in workflow: WorkflowDefinition) -> Bool {
        let condition = EdgeCondition.of(edge, in: workflow)
        return condition.isAlways || condition.isOk || condition.verdicts.contains { EdgeCondition.successVerdicts.contains($0) }
    }

    /// Steps from the start, main-flow edges first, then the rest.
    private static func breadthFirst(_ workflow: WorkflowDefinition) -> [String] {
        var order: [String] = []
        var seen: Set<String> = []
        for mainOnly in [true, false] {
            var queue = mainOnly ? [workflow.start] : order
            while !queue.isEmpty {
                let next = queue.removeFirst()
                guard workflow.node(next) != nil else { continue }
                if seen.insert(next).inserted { order.append(next) }
                let edges = workflow.outgoing(next).filter { !mainOnly || isMain($0, in: workflow) }
                queue += edges.map(\.to).filter { !seen.contains($0) }
            }
        }
        return order + workflow.nodes.map(\.id).filter { !seen.contains($0) }
    }

    /// Edges that close a loop: they lead back to a step on the path that reached them.
    private static func loopEdges(_ edges: [WorkflowEdge], order: [String]) -> Set<UUID> {
        var state: [String: Int] = [:]  // 1 on the current path, 2 finished
        var loops: Set<UUID> = []
        func visit(_ node: String) {
            state[node] = 1
            for edge in edges where edge.from == node {
                switch state[edge.to] {
                case 1: loops.insert(edge.id)
                case nil: visit(edge.to)
                default: break
                }
            }
            state[node] = 2
        }
        for node in order where state[node] == nil { visit(node) }
        return loops
    }

    /// Each step's row: the main flow by longest path from the start, then every other step one row below
    /// the deepest step that leads to it (at most one row below the main flow).
    static func layers(_ workflow: WorkflowDefinition) -> [String: Int] {
        let order = breadthFirst(workflow)
        let mainEdges = workflow.edges.filter { isMain($0, in: workflow) }
        let loops = loopEdges(mainEdges, order: order)
        let forward = mainEdges.filter { !loops.contains($0.id) }

        var layer: [String: Int] = [workflow.start: 0]
        for _ in 0...order.count {
            var changed = false
            for edge in forward {
                guard let from = layer[edge.from], (layer[edge.to] ?? -1) < from + 1 else { continue }
                layer[edge.to] = from + 1
                changed = true
            }
            if !changed { break }
        }

        let deepest = layer.values.max() ?? 0
        var side: [String: Int] = [:]
        for _ in 0...order.count {
            var changed = false
            for node in order where layer[node] == nil {
                let parents = workflow.incoming(node).compactMap { layer[$0.from] ?? side[$0.from] }
                guard let parent = parents.max() else { continue }
                let row = min(parent + 1, deepest + 1)
                if side[node] != row {
                    side[node] = row
                    changed = true
                }
            }
            if !changed { break }
        }
        for node in order where layer[node] == nil { layer[node] = side[node] ?? deepest + 1 }
        return layer
    }

    static func autoLayout(_ workflow: WorkflowDefinition, spacing: CGSize = CGSize(width: 230, height: 120)) -> [String: CGPoint] {
        let order = breadthFirst(workflow)
        let layer = layers(workflow)
        let mainEdges = workflow.edges.filter { isMain($0, in: workflow) }
        let loops = loopEdges(mainEdges, order: order)
        let forward = mainEdges.filter { !loops.contains($0.id) }

        // Steps on the main flow: reached from the start by forward main edges.
        var onMain: Set<String> = [workflow.start]
        var queue = [workflow.start]
        while !queue.isEmpty {
            let next = queue.removeFirst()
            for edge in forward where edge.from == next && onMain.insert(edge.to).inserted { queue.append(edge.to) }
        }

        var rows: [Int: [String]] = [:]
        for node in order where onMain.contains(node) { rows[layer[node] ?? 0, default: []].append(node) }
        let widest = rows.values.map(\.count).max() ?? 1
        let center = 140 + CGFloat(widest - 1) * spacing.width / 2
        var x: [String: CGFloat] = [:]

        for row in rows.keys.sorted() {
            var nodes = rows[row] ?? []
            // Under the middle of their parents, keeping the current order for ties.
            let position = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($1, $0) })
            func parentCenter(_ node: String) -> CGFloat? {
                let parents = forward.filter { $0.to == node }.compactMap { x[$0.from] }
                return parents.isEmpty ? nil : parents.reduce(0, +) / CGFloat(parents.count)
            }
            nodes.sort { a, b in
                switch (parentCenter(a), parentCenter(b)) {
                case let (left?, right?) where left != right: left < right
                default: position[a]! < position[b]!
                }
            }
            for (column, node) in nodes.enumerated() {
                x[node] = center + (CGFloat(column) - CGFloat(nodes.count - 1) / 2) * spacing.width
            }
        }

        // Everything else just right of its row.
        var sideCount: [Int: Int] = [:]
        for node in order where !onMain.contains(node) {
            let row = layer[node] ?? 0
            let rightmost = rows[row]?.compactMap { x[$0] }.max() ?? center
            let slot = sideCount[row, default: 0]
            sideCount[row] = slot + 1
            x[node] = rightmost + CGFloat(slot + 1) * spacing.width
        }

        var positions: [String: CGPoint] = [:]
        for node in order {
            positions[node] = CGPoint(x: x[node] ?? center, y: 70 + CGFloat(layer[node] ?? 0) * spacing.height)
        }
        return positions
    }
}
