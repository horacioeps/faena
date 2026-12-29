import Foundation

/// What the user decides about the projects, the same on every device: it lives on the server (`proyectos.json`, outside
/// the vault). Everything else comes from the tasks.
struct ProjectPrefs: Codable, Equatable {
    var pinned: [String] = []
    var hidden: [String] = []
    var names: [String: String] = [:]
}

/// A project: an Obsidian note with several open tasks.
struct ProjectInfo: Identifiable, Hashable {
    var path: String
    var name: String
    /// Open tasks in its note and, apart, those the AI proposes from daily notes and the inbox.
    var open = 0
    var loose = 0
    /// Latest creation or start date of its tasks.
    var last = ""

    var id: String { path }
    /// Top-level folder of the vault, for the filter.
    var folder: String { path.contains("/") ? String(path.prefix { $0 != "/" }) : tr("Raíz") }
    var parentFolder: String { (path as NSString).deletingLastPathComponent }
}

/// The projects, worked out from the open tasks: nobody has to create them.
struct ProjectBoard {
    static let minTasks = 3
    /// Without anything new in this many days, a project counts as stalled.
    static let activeDays = 90

    var pinned: [ProjectInfo] = []
    var active: [ProjectInfo] = []
    var stalled: [ProjectInfo] = []
    var hidden: [ProjectInfo] = []
    /// Loose tasks without a project, by id.
    var orphans: Set<String> = []
    /// Loose task → project proposed by the AI.
    var proposed: [String: String] = [:]

    var all: [ProjectInfo] { pinned + active + stalled }

    /// Daily notes and the inbox hold tasks of any project: they are not projects unless pinned.
    static func isLoose(_ path: String) -> Bool {
        path.hasPrefix("Inbox/") || (path as NSString).lastPathComponent.prefixMatch(of: /\d{4}-\d{2}-\d{2}/) != nil
    }

    static func defaultName(_ path: String) -> String {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return name
    }

    init(tasks: [TaskItem], prefs: ProjectPrefs, today: String) {
        let open = tasks.filter(\.isOpen)
        let pins = Set(prefs.pinned), hiddenPaths = Set(prefs.hidden)
        var found: [String: ProjectInfo] = [:]
        func info(_ path: String) -> ProjectInfo { ProjectInfo(path: path, name: prefs.names[path] ?? Self.defaultName(path)) }
        func add(_ t: TaskItem, _ p: inout ProjectInfo) { p.last = max(p.last, (t.addedIsApprox ? nil : t.addedDay) ?? "", t.start ?? "") }

        for (path, list) in Dictionary(grouping: open, by: \.path) {
            guard pins.contains(path) || (list.count >= Self.minTasks && !Self.isLoose(path)) else { continue }
            var p = info(path)
            p.open = list.count
            list.forEach { add($0, &p) }
            found[path] = p
        }
        for path in prefs.pinned where found[path] == nil { found[path] = info(path) }

        // A subtask goes with its parent.
        let loose = open.filter { Self.isLoose($0.path) && found[$0.path] == nil }
        let byID = Dictionary(loose.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for t in loose {
            var root = t, hops = 0
            while let up = root.parent.flatMap({ byID[$0] }), hops < 20 { root = up; hops += 1 }
            if let path = root.proj, found[path] != nil, !hiddenPaths.contains(path) {
                proposed[t.id] = path
                found[path]!.loose += 1
                add(t, &found[path]!)
            } else {
                orphans.insert(t.id)
            }
        }

        let limit = Day.offset(-Self.activeDays, from: Day.date(today) ?? Date())
        let rest = found.values.filter { !pins.contains($0.path) && !hiddenPaths.contains($0.path) }
            .sorted { ($0.last, $0.open, $1.name) > ($1.last, $1.open, $0.name) }
        pinned = prefs.pinned.filter { !hiddenPaths.contains($0) }.compactMap { found[$0] }
        active = rest.filter { $0.last >= limit }
        stalled = rest.filter { $0.last < limit }
        hidden = prefs.hidden.map { found[$0] ?? info($0) }
    }
}
