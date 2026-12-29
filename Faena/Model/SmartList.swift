import SwiftUI

/// Sidebar lists, Things style.
enum SmartList: String, CaseIterable, Identifiable, Hashable {
    case inbox, today, upcoming, anytime, someday, all, logbook, priority, inProgress, projects, agents

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inbox: tr("Entrada")
        case .today: tr("Hoy")
        case .upcoming: tr("Próximo")
        case .anytime: tr("En cualquier momento")
        case .someday: tr("Algún día")
        case .priority: tr("Prioritarias")
        case .inProgress: tr("En marcha")
        case .projects: tr("Por nota")
        case .all: tr("Todas")
        case .logbook: tr("Completadas")
        case .agents: tr("Agentes")
        }
    }

    var icon: String {
        switch self {
        case .inbox: "tray.fill"
        case .today: "star.fill"
        case .upcoming: "calendar"
        case .anytime: "square.stack.3d.up.fill"
        case .someday: "archivebox.fill"
        case .priority: "flag.fill"
        case .inProgress: "circle.lefthalf.filled"
        case .projects: "doc.text.fill"
        case .all: "list.bullet.rectangle.fill"
        case .logbook: "checkmark.circle.fill"
        case .agents: "cpu"
        }
    }

    var tint: Color {
        switch self {
        case .inbox: Theme.blue
        case .today: Theme.yellow
        case .upcoming: Theme.red
        case .anytime: Theme.teal
        case .someday: Theme.beige
        case .priority: Theme.orange
        case .inProgress: Theme.teal
        case .projects: Theme.indigo
        case .all: Theme.blue
        case .logbook: Theme.green
        case .agents: Theme.indigo
        }
    }

    /// Its section in the manual.
    var manual: String {
        switch self {
        case .priority, .inProgress, .projects: ""
        default: rawValue
        }
    }

    /// Short explanation (the text that appears on hover).
    var explanation: String {
        switch self {
        case .inbox: tr("Entrada: tareas nuevas sin fecha propia (creadas en los últimos 7 días o en la nota de entrada). Las nuevas empiezan hoy, así que también salen en Hoy")
        case .today: tr("Hoy: tareas con inicio, programada o fecha límite hoy o antes. Esta tarde va al final")
        case .upcoming: tr("Próximo: tareas con fecha en el futuro, por día")
        case .anytime: tr("En cualquier momento: lo que se puede hacer ya (sin inicio futuro), por carpetas")
        case .someday: tr("Algún día: tareas con la etiqueta #someday")
        case .priority: tr("Prioritarias: tareas abiertas con prioridad, de la más alta a la más baja")
        case .inProgress: tr("En marcha: tareas marcadas [/]")
        case .projects: tr("Por nota: todas las tareas abiertas, por carpetas y notas del vault")
        case .all: tr("Todas: todas las tareas abiertas, de la más nueva a la más antigua, como el correo")
        case .logbook: tr("Completadas: tareas hechas o canceladas en los últimos 14 días y proyectos completados")
        case .agents: tr("Agentes: tareas ligadas a una sesión de Claude Code o Cursor y, en el Mac, las sesiones que te están esperando")
        }
    }

    /// The lists grouped by note or project (the rest, by date or priority).
    var groupsByNote: Bool { [.inbox, .anytime, .someday, .inProgress, .projects].contains(self) }

    /// Field set by the «Hoy», «Mañana»… shortcuts. Your tasks use 🛫 (start); change to `.scheduled` if you prefer ⏳.
    static let whenField: WhenField = .start
    enum WhenField { case start, scheduled }

    /// How many days a newly created task counts as «Entrada».
    static let inboxDays = 7

    /// Data the lists need to decide; computed once per pass.
    struct Context {
        var today: String
        var inboxFile: String
        var somedayTag: String
        var inboxSince: String

        init(today: String, inboxFile: String = AppSettings.inboxFile, somedayTag: String = AppSettings.somedayTag) {
            self.today = today
            self.inboxFile = inboxFile
            self.somedayTag = somedayTag
            self.inboxSince = Day.offset(-SmartList.inboxDays)
        }

        func isSomeday(_ t: TaskItem) -> Bool { !somedayTag.isEmpty && t.hasTag(somedayTag) }
    }

    func matches(_ t: TaskItem, _ c: Context) -> Bool {
        switch self {
        case .inbox:
            // New tasks start today (🛫 = ➕): that start date alone doesn't take them out of Entrada.
            let autoStart = t.start != nil && t.start == t.created && t.scheduled == nil
            guard t.isOpen, t.whenDate == nil || autoStart, t.due == nil, !c.isSomeday(t) else { return false }
            if t.path == c.inboxFile { return true }
            guard let created = t.created else { return false }
            return created >= c.inboxSince
        case .today:
            guard t.isOpen else { return false }
            return [t.start, t.scheduled, t.due].contains { $0.map { $0 <= c.today } ?? false }
        case .upcoming:
            guard t.isOpen, !SmartList.today.matches(t, c) else { return false }
            return t.whenDate != nil || t.due != nil
        case .anytime:
            // What can be done now: no future start date, not in Algún día, not in Entrada.
            guard t.isOpen, !c.isSomeday(t), !SmartList.inbox.matches(t, c) else { return false }
            return t.whenDate.map { $0 <= c.today } ?? true
        case .someday:
            return t.isOpen && c.isSomeday(t)
        case .priority:
            return t.isOpen && t.priority != nil
        case .inProgress:
            return t.isInProgress
        case .projects, .all:
            return t.isOpen
        case .logbook:
            return !t.isOpen
        case .agents:
            return t.isOpen && t.agentProject != nil
        }
    }
}

/// Group of rows within a list (by date, by note, by priority…).
struct TaskSection: Identifiable {
    var id: String
    var title: String
    var subtitle: String?
    var tasks: [TaskItem]
    /// If the section is an area or project, its key (to open it from the header).
    var nodeKey: String? = nil
}

/// What `sections` needs: the day, the tree of areas and projects, and the chosen order.
struct SectionContext {
    var today: String
    var structure: Structure
    var sort: SortKey = .auto
    var ascending = true

    /// A task's «note or project» group: the project if the note is associated with one.
    func group(of t: TaskItem) -> (key: String, title: String, subtitle: String?, order: Int) {
        if let node = structure.owner(of: t) {
            let order = structure.flattened.firstIndex { $0.key == node.key } ?? 0
            let parent = structure.parentKey(of: node.key).flatMap { structure.node($0)?.name }
            return (node.key, node.name, parent, order)
        }
        return (t.path, t.note, t.folder, Int.max)
    }
}

extension SmartList {
    /// Already sorted by creation date: today, yesterday, the last 7 days, month by month for a year and then by year.
    static func byAge(_ tasks: [TaskItem], today: String) -> [TaskSection] {
        let base = Day.date(today) ?? Date()
        let yesterday = Day.offset(-1, from: base), week = Day.offset(-6, from: base), year = Day.offset(-365, from: base)
        var out: [TaskSection] = []
        for t in tasks {
            let id: String, title: String
            if let d = t.addedDate, let day = t.addedDay {
                if day >= today { (id, title) = ("hoy", tr("Hoy")) }
                else if day == yesterday { (id, title) = ("ayer", tr("Ayer")) }
                else if day >= week { (id, title) = ("semana", tr("Últimos 7 días")) }
                else if day >= year { (id, title) = (String(day.prefix(7)), BlockDate.month(d)) }
                else { (id, title) = (String(day.prefix(4)), String(day.prefix(4))) }
            } else { (id, title) = ("sin-fecha", tr("Sin fecha")) }
            if out.last?.id == id { out[out.count - 1].tasks.append(t) } else { out.append(TaskSection(id: id, title: title, tasks: [t])) }
        }
        return out
    }

    func sections(for tasks: [TaskItem], _ c: SectionContext) -> [TaskSection] {
        // With a chosen order, the date lists become a single sorted list.
        if self == .all, c.sort == .created { return Self.byAge(c.sort.sorted(tasks, ascending: c.ascending), today: c.today) }
        if c.sort != .auto && !groupsByNote {
            return [TaskSection(id: "sorted", title: "", tasks: c.sort.sorted(tasks, ascending: c.ascending))].filter { !$0.tasks.isEmpty }
        }
        let today = c.today
        switch self {
        case .today:
            let eveningTag = AppSettings.eveningTag
            let isEvening: (TaskItem) -> Bool = { !eveningTag.isEmpty && $0.hasTag(eveningTag) }
            let overdue = tasks.filter { ($0.due.map { $0 < today } ?? false) && !isEvening($0) }
            let evening = tasks.filter(isEvening)
            let first = tasks.filter { $0.isFirstHour && !($0.due.map { $0 < today } ?? false) && !isEvening($0) }
            let rest = tasks.filter { !($0.due.map { $0 < today } ?? false) && !isEvening($0) && !$0.isFirstHour }
            return [
                TaskSection(id: "overdue", title: tr("Vencidas"), tasks: overdue.sorted(by: Self.byPriorityThenDate)),
                TaskSection(id: "firsthour", title: tr("A primera hora"), tasks: first.sorted(by: Self.byPriorityThenDate)),
                TaskSection(id: "today", title: first.isEmpty ? "" : tr("El resto del día"), tasks: rest.sorted(by: Self.byPriorityThenDate)),
                TaskSection(id: "evening", title: tr("Esta tarde"), tasks: evening.sorted(by: Self.byPriorityThenDate)),
            ].filter { !$0.tasks.isEmpty }
        case .upcoming:
            let groups = Dictionary(grouping: tasks) { [$0.whenDate, $0.due].compactMap { $0 }.min() ?? "" }
            return groups.keys.sorted().map { key in
                TaskSection(id: key, title: Day.sectionTitle(key), tasks: groups[key]!.sorted(by: Self.byPriorityThenDate))
            }
        case .priority:
            let groups = Dictionary(grouping: tasks) { $0.priority ?? .lowest }
            return groups.keys.sorted().map { p in
                TaskSection(id: p.rawValue, title: "\(p.emoji) \(p.label)", tasks: groups[p]!.sorted(by: Self.byDateThenNote))
            }
        case .logbook:
            let groups = Dictionary(grouping: tasks) { $0.done ?? $0.cancelled ?? "" }
            return groups.keys.sorted(by: >).map { key in
                TaskSection(id: key, title: Day.sectionTitle(key), tasks: groups[key]!)
            }
        case .all:
            return Self.byAge(SortKey.created.sorted(tasks, ascending: false), today: today)
        case .projects, .inbox, .inProgress, .anytime, .someday:
            return Self.byNote(tasks, c)
        case .agents:
            let groups = Dictionary(grouping: tasks) { $0.agentProject ?? "" }
            return groups.keys.sorted().map { key in
                TaskSection(id: key, title: key, tasks: groups[key]!.sorted(by: Self.byPriorityThenDate))
            }
        }
    }

    /// Groups by project (if the note is associated) or by note. Projects come first, in sidebar order; then the notes
    /// with the most tasks.
    static func byNote(_ tasks: [TaskItem], _ c: SectionContext) -> [TaskSection] {
        var groups: [String: (title: String, subtitle: String?, order: Int, tasks: [TaskItem])] = [:]
        for t in tasks {
            let g = c.group(of: t)
            groups[g.key, default: (g.title, g.subtitle, g.order, [])].tasks.append(t)
        }
        return groups.sorted { a, b in
            (a.value.order, -a.value.tasks.count, a.key) < (b.value.order, -b.value.tasks.count, b.key)
        }.map { key, g in
            let items = c.sort == .auto ? g.tasks.sorted { ($0.path, $0.line) < ($1.path, $1.line) } : c.sort.sorted(g.tasks, ascending: c.ascending)
            return TaskSection(id: key, title: g.title, subtitle: g.subtitle, tasks: items,
                               nodeKey: g.order == Int.max ? nil : key)
        }
    }

    static func byPriorityThenDate(_ a: TaskItem, _ b: TaskItem) -> Bool {
        let pa = a.priority?.rank ?? 99, pb = b.priority?.rank ?? 99
        if pa != pb { return pa < pb }
        return (a.due ?? a.whenDate ?? "9", a.note) < (b.due ?? b.whenDate ?? "9", b.note)
    }

    static func byDateThenNote(_ a: TaskItem, _ b: TaskItem) -> Bool {
        (a.due ?? a.whenDate ?? "9", a.note, a.line) < (b.due ?? b.whenDate ?? "9", b.note, b.line)
    }
}

extension StructureNode {
    /// Sections of an area or project view: first its own tasks (by note heading, like Things headings), then those of
    /// each project or subproject.
    func sections(for tasks: [TaskItem], _ c: SectionContext) -> [TaskSection] {
        func sorted(_ ts: [TaskItem]) -> [TaskItem] {
            c.sort == .auto ? ts.sorted { ($0.path, $0.line) < ($1.path, $1.line) } : c.sort.sorted(ts, ascending: c.ascending)
        }
        let owner: (TaskItem) -> String? = { c.structure.owner(of: $0)?.key }
        var out: [TaskSection] = []
        let own = tasks.filter { owner($0) == key }
        if c.sort == .auto {
            // Note: by the note's headings. Folder: by note.
            let byNote = link?.type == .folder
            var order: [String] = []
            var byHeading: [String: [TaskItem]] = [:]
            for t in sorted(own) {
                let h = byNote ? t.note : (t.heading ?? "")
                if byHeading[h] == nil { order.append(h) }
                byHeading[h, default: []].append(t)
            }
            out += order.map { TaskSection(id: key + "#" + $0, title: $0, tasks: byHeading[$0]!) }
        } else if !own.isEmpty {
            out.append(TaskSection(id: key, title: "", tasks: sorted(own)))
        }
        for child in c.structure.flattened where child.key.hasPrefix(key + "/") {
            let mine = tasks.filter { owner($0) == child.key }
            if !mine.isEmpty {
                let rel = String(child.key.dropFirst(key.count + 1)).replacingOccurrences(of: "/", with: " › ")
                out.append(TaskSection(id: child.key, title: rel, subtitle: nil, tasks: sorted(mine), nodeKey: child.key))
            }
        }
        return out
    }
}
