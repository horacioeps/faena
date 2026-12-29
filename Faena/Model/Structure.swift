import Foundation

/// Obsidian note or folder linked to an area or project.
struct NodeLink: Codable, Hashable {
    enum Kind: String, Codable { case note, folder }
    var type: Kind
    /// As written in the structure note: path without «.md» (note) or folder path.
    var target: String

    var label: String {
        switch type {
        case .note: (target as NSString).lastPathComponent
        case .folder: "📁 " + target
        }
    }
}

/// Area (level 0), project (level 1) or subproject (level 2 or deeper). Lives in the vault note
/// «@Sistema/Apps/Faena/Áreas y proyectos.md»; the server reads and writes it.
struct StructureNode: Codable, Hashable, Identifiable {
    var name: String
    var link: NodeLink?
    var children: [StructureNode] = []
    // Read-only, computed by the server:
    var path: String?
    var open: Int?
    var done: Int?
    /// Project deadline (📅) and completion date (✅), in the structure note.
    var deadline: String?
    var completed: String?
    /// Next review (🔎): until that day the project and its tasks don't show in the lists.
    var review: String?
    /// Paused project, "under review" (⏸): hidden until it's relaunched.
    var paused: Bool?

    /// Name path («Work/Séneca PdC»), unique within the tree. Set by `Structure.indexed`.
    var key = ""
    var depth = 0
    var id: String { key }

    enum CodingKeys: String, CodingKey { case name, link, children, path, open, done, deadline, completed, review, paused }

    var isArea: Bool { depth == 0 }

    /// Is the task in this node's note (or folder)?
    func owns(_ t: TaskItem) -> Bool {
        guard let path, let link else { return false }
        switch link.type {
        case .note: return t.path == path
        case .folder: return t.path.hasPrefix(path + "/")
        }
    }

    /// Completed fraction, for the project progress circle (as in Things).
    var progress: Double {
        let total = (open ?? 0) + (done ?? 0)
        return total == 0 ? 0 : Double(done ?? 0) / Double(total)
    }

    /// To send to the server: only name, link and children.
    var payload: [String: Any] {
        var d: [String: Any] = ["name": name, "children": children.map(\.payload)]
        if let link { d["link"] = ["type": link.type.rawValue, "target": link.target] }
        if let deadline { d["deadline"] = deadline }
        if let completed { d["completed"] = completed }
        if let review { d["review"] = review }
        if paused == true { d["paused"] = true }
        return d
    }
}

struct Structure: Codable, Equatable {
    var file: String
    var mtime: Double?
    var items: [StructureNode]

    static let empty = Structure(file: "@Sistema/Apps/Faena/Áreas y proyectos.md", mtime: nil, items: [])

    /// Sets `key` and `depth` on each node.
    func indexed() -> Structure {
        func walk(_ nodes: [StructureNode], _ prefix: String, _ depth: Int) -> [StructureNode] {
            var seen: [String: Int] = [:]
            return nodes.map { n in
                var n = n
                let base = prefix.isEmpty ? n.name : prefix + "/" + n.name
                let count = seen[base, default: 0]
                seen[base] = count + 1
                n.key = count == 0 ? base : "\(base)#\(count)"
                n.depth = depth
                n.children = walk(n.children, n.key, depth + 1)
                return n
            }
        }
        var s = self
        s.items = walk(items, "", 0)
        return s
    }

    /// All nodes in sidebar order (area, its projects, its subprojects…).
    var flattened: [StructureNode] {
        func walk(_ nodes: [StructureNode]) -> [StructureNode] { nodes.flatMap { [$0] + walk($0.children) } }
        return walk(items)
    }

    func node(_ key: String) -> StructureNode? { flattened.first { $0.key == key } }

    /// Most specific node containing the task (a subproject wins over its project and area).
    func owner(of t: TaskItem) -> StructureNode? {
        flattened.filter { $0.owns(t) }.max { a, b in
            (a.link?.type == .note ? 1 : 0, a.depth) < (b.link?.type == .note ? 1 : 0, b.depth)
        }
    }

    func parentKey(of key: String) -> String? {
        flattened.first { $0.children.contains { $0.key == key } }?.key
    }

    // MARK: - Tree changes (they return a copy)

    private static func edit(_ nodes: inout [StructureNode], _ key: String, _ f: (inout [StructureNode], Int) -> Void) -> Bool {
        if let i = nodes.firstIndex(where: { $0.key == key }) { f(&nodes, i); return true }
        for i in nodes.indices where edit(&nodes[i].children, key, f) { return true }
        return false
    }

    func removing(_ key: String) -> (Structure, StructureNode?) {
        var s = self
        var removed: StructureNode?
        _ = Self.edit(&s.items, key) { nodes, i in removed = nodes.remove(at: i) }
        return (s, removed)
    }

    /// Inserts `node` as the last child of `parent` (or as an area if `parent` is nil).
    func inserting(_ node: StructureNode, under parent: String?) -> Structure {
        var s = self
        if let parent {
            _ = Self.edit(&s.items, parent) { nodes, i in nodes[i].children.append(node) }
        } else {
            s.items.append(node)
        }
        return s
    }

    func replacing(_ key: String, with node: StructureNode) -> Structure {
        var s = self
        _ = Self.edit(&s.items, key) { nodes, i in nodes[i] = node }
        return s
    }

    func moving(_ key: String, by offset: Int) -> Structure {
        var s = self
        _ = Self.edit(&s.items, key) { nodes, i in
            let j = i + offset
            guard nodes.indices.contains(j) else { return }
            nodes.swapAt(i, j)
        }
        return s
    }

    /// Is `key` `ancestor` or a descendant of it? (to avoid putting a project inside itself).
    func isDescendant(_ key: String, of ancestor: String) -> Bool {
        key == ancestor || key.hasPrefix(ancestor + "/")
    }
}

/// Sort criteria. Tasks missing the value always go last.
enum SortKey: String, CaseIterable, Identifiable {
    case auto, start, created, noteCreated, due, scheduled, priority, el, note, title, done, cancelled

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: tr("Automático")
        case .start: tr("🛫 Inicio")
        case .created: tr("➕ Tarea creada")
        case .due: "📅 Vence"
        case .scheduled: tr("⏳ Programada")
        case .priority: tr("Prioridad")
        case .el: tr("Eliminación (EL)")
        case .noteCreated: tr("📄 Nota creada")
        case .note: tr("Nota")
        case .title: "A–Z"
        case .done: tr("✅ Completada")
        case .cancelled: tr("❌ Cancelada")
        }
    }

    var isDate: Bool { [.start, .created, .noteCreated, .due, .scheduled, .done, .cancelled].contains(self) }

    /// The date being sorted by (to show it in the row).
    func dateValue(_ t: TaskItem) -> String? {
        switch self {
        case .start: t.start
        case .created: t.addedDay
        case .noteCreated: t.note_created
        case .due: t.due
        case .scheduled: t.scheduled
        case .done: t.done
        case .cancelled: t.cancelled
        default: nil
        }
    }

    var icon: String {
        switch self {
        case .start: "airplane.departure"
        case .created: "plus.circle"
        case .noteCreated: "doc.badge.clock"
        case .due: "flag"
        case .scheduled: "hourglass"
        case .done: "checkmark.circle"
        case .cancelled: "xmark.circle"
        default: "arrow.up.arrow.down"
        }
    }

    /// Name without emoji («Fecha de creación»).
    var plainLabel: String {
        switch self {
        case .start: tr("Fecha de inicio")
        case .created: tr("Fecha de creación")
        case .noteCreated: tr("Fecha de creación de la nota")
        case .due: tr("Fecha límite")
        case .scheduled: tr("Fecha programada")
        case .done: tr("Fecha de completada")
        case .cancelled: tr("Fecha de cancelada")
        case .priority: tr("Prioridad")
        case .el: tr("Eliminación")
        case .note: tr("Nota")
        case .title: tr("Título")
        case .auto: tr("Automático")
        }
    }

    /// What each direction means for this criterion.
    func directionLabel(ascending: Bool) -> String {
        switch self {
        case .start, .created, .noteCreated, .due, .scheduled, .done, .cancelled: ascending ? tr("Más antiguas primero") : tr("Más recientes primero")
        case .priority: ascending ? tr("Prioridad más alta primero") : tr("Prioridad más baja primero")
        case .el: ascending ? tr("EL más bajo primero") : tr("EL más alto primero")
        case .note, .title: ascending ? "A → Z" : "Z → A"
        case .auto: ""
        }
    }

    /// Initial direction when selected (a second tap reverses it).
    var defaultAscending: Bool {
        switch self {
        case .done, .cancelled, .created, .noteCreated, .el: false     // most recent first; EL: most expendable first
        default: true                   // dates: nearest first; priority: highest first
        }
    }

    private func value(_ t: TaskItem) -> String? {
        switch self {
        case .auto: nil
        case .start: t.start
        case .created: t.addedDate.map { String(format: "%012d", max(0, Int($0.timeIntervalSince1970))) }
        case .due: t.due
        case .scheduled: t.scheduled
        case .priority: t.priority.map { String($0.rank) }
        case .el: t.el.map { String(format: "%03d", $0) }
        case .noteCreated: t.note_created
        case .note: t.note.lowercased()
        case .title: t.title.lowercased()
        case .done: t.done
        case .cancelled: t.cancelled
        }
    }

    /// Tiebreaker for two tasks with the same value. With equal priority, the most recently created goes first (in both
    /// directions); those without ➕, last. Then by note and line.
    private func tieBreak(_ a: TaskItem, _ b: TaskItem) -> Bool {
        if self == .priority {
            let ca = a.created ?? "", cb = b.created ?? ""
            if ca != cb { return ca > cb }
        }
        return (a.path, a.line) < (b.path, b.line)
    }

    func sorted(_ tasks: [TaskItem], ascending: Bool) -> [TaskItem] {
        guard self != .auto else { return tasks }
        // Each value is worked out once: inside the comparison it would be thousands of times.
        return tasks.map { (task: $0, value: value($0)) }.sorted { a, b in
            switch (a.value, b.value) {
            case let (x?, y?):
                if x != y { return ascending ? x < y : x > y }
                return tieBreak(a.task, b.task)
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return tieBreak(a.task, b.task)
            }
        }.map(\.task)
    }
}
