import Foundation

/// A column of the board. The note only knows four states (open, in progress, done and cancelled): each column has one of
/// them, and the server remembers which column was chosen.
struct BoardColumn: Codable, Identifiable, Hashable {
    var id: String
    /// Empty: the standard name.
    var name = ""
    /// What the note says: « », «/», «x» or «-».
    var status: String
    var hidden = false

    static let standard: [BoardColumn] = [
        .init(id: "pending", status: " "), .init(id: "next", status: " "), .init(id: "doing", status: "/"),
        .init(id: "waiting", status: " "), .init(id: "review", status: "/"), .init(id: "done", status: "x"),
        .init(id: "dropped", status: "-", hidden: true),
    ]

    var isStandard: Bool { Self.standard.contains { $0.id == id } }

    var title: String {
        if !name.isEmpty { return name }
        switch id {
        case "pending": return tr("Pendiente")
        case "next": return tr("Siguiente")
        case "doing": return tr("En marcha")
        case "waiting": return tr("Esperando")
        case "review": return tr("Por revisar")
        case "done": return tr("Hecha")
        case "dropped": return tr("Descartada")
        default: return id
        }
    }

    var icon: String {
        switch id {
        case "pending": "circle"
        case "next": "arrow.right.circle"
        case "doing": "circle.lefthalf.filled"
        case "waiting": "hourglass"
        case "review": "eye"
        case "done": "checkmark.circle.fill"
        case "dropped": "xmark.circle"
        default: "circle.dotted"
        }
    }

    /// The column a state goes to when none was chosen.
    static func base(_ status: String) -> String {
        switch status {
        case "/": "doing"
        case "x", "X": "done"
        case "-": "dropped"
        default: "pending"
        }
    }

    /// The states there are to choose from in a new column.
    static func statusLabel(_ s: String) -> String {
        s == "/" ? tr("Como en marcha") : tr("Como pendiente")
    }
}

struct BoardPrefs: Codable, Equatable {
    var columns = BoardColumn.standard

    var visible: [BoardColumn] { columns.filter { !$0.hidden } }

    func column(of t: TaskItem) -> BoardColumn {
        let base = BoardColumn.base(t.status)
        return columns.first { $0.id == t.board && $0.status == t.status.lowercased() }
            ?? columns.first { $0.id == base } ?? BoardColumn.standard.first { $0.id == base }!
    }
}

/// Which tasks the board shows.
enum BoardScope: Hashable {
    case today, all, project(String)

    init(key: String) {
        self = key == "all" ? .all : key.hasPrefix("p:") ? .project(String(key.dropFirst(2))) : .today
    }

    var key: String {
        switch self {
        case .today: "today"
        case .all: "all"
        case .project(let p): "p:" + p
        }
    }
}

extension TaskStore {
    /// The tasks of each column, the important ones first. Finished ones: today's, or the last two weeks' in the rest.
    func boardTasks(_ scope: BoardScope) -> [String: [TaskItem]] {
        var open: [TaskItem], done = (logbook + tasks.filter { !$0.isOpen }).filter { passesFilters($0) && !WorkView.hides($0) }
        switch scope {
        case .today:
            open = items(in: .today)
            done = done.filter { ($0.done ?? $0.cancelled) == today }
        case .all:
            open = visible.filter { $0.isOpen && passesFilters($0) }
        case .project(let path):
            open = items(inProject: path)
            done = done.filter { $0.path == path || $0.proj == path }
        }
        var seen = Set<String>()
        let prefs = board.value
        var out = Dictionary(grouping: (open + done).filter { seen.insert($0.id).inserted }) { prefs.column(of: $0).id }
        for k in out.keys {
            out[k]!.sort { a, b in
                if !a.isOpen, !b.isOpen { return (a.done ?? a.cancelled ?? "") > (b.done ?? b.cancelled ?? "") }
                let pa = a.priority?.rank ?? 2, pb = b.priority?.rank ?? 2
                if pa != pb { return pa < pb }
                if (a.due ?? "9") != (b.due ?? "9") { return (a.due ?? "9") < (b.due ?? "9") }
                return (a.added ?? 0) > (b.added ?? 0)
            }
        }
        return out
    }

    func setColumn(_ t: TaskItem, _ c: BoardColumn) {
        guard board.value.column(of: t).id != c.id else { return }
        if c.status == "x", t.isRecurring { toggleComplete(t); return }   // says why it can't be done from here
        saveColumn(t, c)
    }
}
