import Foundation

/// Something collapsible (a group, a folder, a day) with what it contains.
struct FoldNode {
    var id: String
    var children: [FoldNode] = []

    var allIDs: [String] { [id] + children.flatMap(\.allIDs) }
}

/// Collapse and expand by levels, regardless of how each view stores the collapsed state.
/// - Expand: opens the highest closed level among those visible; what's inside appears closed.
/// - Collapse: closes the deepest open level.
struct FoldTree {
    struct Change: Equatable {
        var open: Set<String> = []
        var close: Set<String> = []
    }

    var nodes: [FoldNode]
    var isOpen: (String) -> Bool

    /// What's visible: the top level and whatever hangs from something open.
    private var visible: [(node: FoldNode, depth: Int, open: Bool)] {
        var out: [(node: FoldNode, depth: Int, open: Bool)] = []
        func walk(_ list: [FoldNode], _ depth: Int) {
            for n in list {
                let open = isOpen(n.id)
                out.append((n, depth, open))
                if open { walk(n.children, depth + 1) }
            }
        }
        walk(nodes, 0)
        return out
    }

    var isEmpty: Bool { nodes.isEmpty }

    /// How many levels there are.
    var levels: Int {
        func deep(_ list: [FoldNode]) -> Int { (list.map { deep($0.children) }.max() ?? -1) + 1 }
        return deep(nodes)
    }

    /// One more level. `nil` if everything is already open.
    var unfoldLevel: Change? {
        let closed = visible.filter { !$0.open }
        guard let depth = closed.map(\.depth).min() else { return nil }
        let now = closed.filter { $0.depth == depth }.map(\.node)
        return Change(open: Set(now.map(\.id)), close: Set(now.flatMap(\.children).flatMap(\.allIDs)))
    }

    /// One level less. `nil` if everything is already closed.
    var foldLevel: Change? {
        let opened = visible.filter(\.open)
        guard let depth = opened.map(\.depth).max() else { return nil }
        return Change(close: Set(opened.filter { $0.depth == depth }.flatMap { $0.node.allIDs }))
    }

    var unfoldAll: Change { Change(open: Set(nodes.flatMap(\.allIDs))) }
    var foldAll: Change { Change(close: Set(nodes.flatMap(\.allIDs))) }

    /// Everything closed except this one and what contains it.
    func only(_ id: String) -> Change {
        func path(_ list: [FoldNode]) -> [String]? {
            for n in list {
                if n.id == id { return [id] }
                if let p = path(n.children) { return [n.id] + p }
            }
            return nil
        }
        let keep = Set(path(nodes) ?? [id])
        return Change(open: keep, close: foldAll.close.subtracting(keep))
    }
}

extension FoldNode {
    /// The groups that contain something from the current set (`order`), plus one for whatever isn't in any, as in
    /// `GroupRow.rows`.
    static func groups(_ groups: [AIGroup], order: [String]) -> [FoldNode] {
        let present = Set(order)
        func node(_ g: AIGroup) -> FoldNode? {
            guard g.allTaskIDs.contains(where: present.contains) else { return nil }
            return FoldNode(id: g.id, children: g.children.compactMap(node))
        }
        var out = groups.compactMap(node)
        if !present.subtracting(groups.flatMap(\.allTaskIDs)).isEmpty { out.append(FoldNode(id: "sin-agrupar")) }
        return out
    }

    static func folders(_ list: [FolderCluster]) -> [FoldNode] {
        list.map { FoldNode(id: $0.id, children: folders($0.children)) }
    }
}
