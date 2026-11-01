import Foundation

/// A backlog's order of work: which items wait for which, and which can start now.
enum Backlog {
    /// The item IDs each proposed item depends on. `dependsOn` names earlier items by title (or by their 1-based
    /// number in `proposed`); a title can also be an item that already exists under the same parent. Names that
    /// match nothing, and an item naming itself, are dropped.
    static func dependencies(of proposed: [ProposedItem], ids: [String], existing: [WorkItem]) -> [[String]] {
        func key(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        var byTitle: [String: String] = [:]
        for item in existing { byTitle[key(item.title)] = item.id }
        for (item, id) in zip(proposed, ids) { byTitle[key(item.title)] = id }
        return zip(proposed, ids).map { item, id in
            var seen = Set<String>()
            return item.dependsOn.compactMap { reference -> String? in
                if let number = Int(reference.trimmingCharacters(in: .whitespaces)), (1...ids.count).contains(number) {
                    return ids[number - 1]
                }
                return byTitle[key(reference)]
            }.filter { $0 != id && seen.insert($0).inserted }
        }
    }

    struct Plan: Equatable {
        /// Items to start now, in order.
        var start: [String] = []
        /// Nothing is running and nothing more can start: the backlog step is over.
        var finished = false
        /// Items that can't start, with the items they still wait for (once finished, these never will).
        var waiting: [String: [String]] = [:]
    }

    /// What to start next. `children` are the backlog items in priority order; `started` are the ones this backlog
    /// step has started; `status` gives an item's latest run status (any item, in the backlog or not); `exists`
    /// says whether an item is still there. An item starts once every item it depends on is done; one depending
    /// on an item that's gone doesn't wait for it.
    static func plan(children: [WorkItem], started: Set<String>, active: Int, parallel: Int,
                     status: (String) -> RunStatus?, exists: (String) -> Bool) -> Plan {
        var plan = Plan()
        let pending = children.filter { !started.contains($0.id) && status($0.id) != .done }
        // Without a single dependency, nothing says which items are safe to build side by side (a planner that
        // didn't say, or one from before dependencies), so they go one at a time, in the planned order.
        let planned = children.contains { !$0.dependsOn.isEmpty }
        var free = (planned ? max(1, parallel) : 1) - active
        for item in pending {
            let unmet = item.dependsOn.filter { exists($0) && status($0) != .done }
            if unmet.isEmpty, free > 0 {
                plan.start.append(item.id)
                free -= 1
            } else if !unmet.isEmpty {
                plan.waiting[item.id] = unmet
            }
        }
        plan.finished = active == 0 && plan.start.isEmpty
        return plan
    }
}
