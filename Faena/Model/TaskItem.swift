import SwiftUI

/// A vault task as returned by the server (`GET /tasks`).
struct TaskItem: Codable, Identifiable, Hashable {
    var id: String
    var path: String
    var line: Int
    var raw: String
    var status: String
    var text: String
    var tags: [String]
    var priority: Priority?
    var due: String?
    var scheduled: String?
    var start: String?
    var created: String?
    var done: String?
    var cancelled: String?
    var recurrence: String?
    var indent: Int
    var heading: String?
    var note: String
    var parent: String?
    var children: [String]
    /// «2026-11-02 09:30» (⏰, Reminder plugin format). No time = at 9:00.
    var reminder: String?
    /// Indented lines below the task (the Things «notes»).
    var notes: String?
    /// Creation date of the Obsidian note (Obsidian Sync's). Named as in the JSON.
    var note_created: String?
    /// EL that the server stores (outside the note) for tasks that don't carry it in the title, and its reason.
    var el_srv: Int?
    var el_why: String?
    /// Classes assigned by the AI (topic, effort, urgency, action, related), also from the server.
    var cls: TaskClass?
    /// Cover (AI drawing) stored by the server: file name in `GET /covers/…`.
    var cover: String?
    /// Loose tasks: note of the project that the AI proposes. Empty = none fits; `nil` = not looked at yet.
    var proj: String?
    /// When it was written (seconds), kept by the server. `added_src`: «time», exact; «day», only the day is known;
    /// «note», not known: it's the date of its note.
    var added: Int?
    var added_src: String?
    /// Its name for other tasks (🆔), and the names of those it waits for (⛔), as the Tasks plugin writes them.
    var uid: String?
    var depends_on: [String]?

    /// Column of the board, if one was chosen (`BoardPrefs.column(of:)`).
    var board: String?

    var addedDate: Date? { added.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? created.flatMap(Day.date) }
    var addedDay: String? { addedDate.map(Day.string) }
    /// The day isn't known: the task is from that date or later.
    var addedIsApprox: Bool { added_src == "note" }

    /// Date and, if known, time: «Hoy 10:41», «Ayer 9:05», «28 dic 10:41», «3 mar 2024 10:41».
    func addedLabel(today: String) -> String? {
        guard let d = addedDate, let day = addedDay else { return nil }
        let date = day == today ? tr("Hoy") : day == Day.offset(-1) ? tr("Ayer") : BlockDate.day(d)
        return (addedIsApprox ? "≈ " : "") + date + (added_src == "time" ? " " + BlockDate.time(d) : "")
    }

    var addedHelp: String {
        guard let d = addedDate else { return tr("No se sabe cuándo se creó") }
        if addedIsApprox { return tr("No se sabe el día exacto: su nota es del \(BlockDate.day(d)) y la tarea puede ser posterior") }
        return tr("Creada el \(added_src == "time" ? BlockDate.full(d) : BlockDate.day(d))")
    }

    var isOpen: Bool { status == " " || status == "/" }
    var isInProgress: Bool { status == "/" }
    var isRecurring: Bool { recurrence != nil }

    /// The note's folder («Investigación/Grupo/Proyectos»), for grouping like projects.
    var folder: String {
        let parts = path.split(separator: "/").dropLast()
        return parts.isEmpty ? tr("Raíz") : parts.joined(separator: "/")
    }

    /// Text without tags or link syntax, for the row (tags are shown separately).
    var title: String {
        let stripped = textWithoutEL
            .replacing(/\[([^\]]+)\]\([^)]*\)/) { String($0.1) }               // [text](url) → text
            .replacing(/\[\[(?:[^\]|]*\|)?([^\]]+)\]\]/) { String($0.1) }      // [[note|alias]] → alias
            .replacing(/(?:^|\s)#[\w\/-]+/, with: "")
        let trimmed = stripped.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? textWithoutEL : trimmed
    }

    /// «When» date, Things style: the earlier of start and scheduled.
    var whenDate: String? { [start, scheduled].compactMap { $0 }.min() }
}

/// Tasks plugin priorities. To add or rename levels, edit only here (and the PRIORITIES dictionary in
/// server/faena_server.py if the emoji changes).
enum Priority: String, Codable, CaseIterable, Identifiable, Comparable {
    case highest, high, medium, low, lowest

    var id: String { rawValue }

    var label: String {
        switch self {
        case .highest: tr("Máxima")
        case .high: tr("Alta")
        case .medium: tr("Media")
        case .low: tr("Baja")
        case .lowest: tr("Mínima")
        }
    }

    var emoji: String {
        switch self {
        case .highest: "🔺"
        case .high: "⏫"
        case .medium: "🔼"
        case .low: "🔽"
        case .lowest: "⏬"
        }
    }

    var color: Color {
        switch self {
        case .highest: .red
        case .high: .orange
        case .medium: .yellow
        case .low: .blue
        case .lowest: .gray
        }
    }

    var rank: Int { Priority.allCases.firstIndex(of: self)! }

    static func < (a: Priority, b: Priority) -> Bool { a.rank < b.rank }
}

/// Changes accepted by `PATCH /tasks/{id}`. A field with value `.clear` is removed from the line.
extension TaskItem {
    /// Dimensions: can be done in parallel with other things / best started first thing in the morning.
    static let parallelTag = "paralelo"
    static let firstHourTag = "primera_hora"
    var isParallel: Bool { hasTag(Self.parallelTag) }
    var isFirstHour: Bool { hasTag(Self.firstHourTag) }

    /// «▶ Claude: Proyecto» or «▶ Cursor: Proyecto»: the task is linked to an agent session.
    var agentProject: String? {
        guard raw.contains("[▶ "), let m = raw.firstMatch(of: /\[▶ [^:\]]+:\s*([^\]]+)\]/) else { return nil }
        return String(m.1).trimmingCharacters(in: .whitespaces)
    }
}

struct TaskChanges: Encodable {
    enum Field<T: Encodable>: Encodable {
        case set(T), clear
        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case .set(let v): try c.encode(v)
            case .clear: try c.encodeNil()
            }
        }
    }

    var status: String?
    var text: String?
    var start: Field<String>?
    var due: Field<String>?
    var scheduled: Field<String>?
    var priority: Field<Priority>?
    var tags: TagChange?
    var notes: String?
    var reminder: Field<String>?
    var recurrence: Field<String>?
    /// `true`: the server gives it a short code (🆔) if it has none.
    var uid: Bool?

    /// Tags to add or remove (anywhere in the line).
    struct TagChange: Encodable {
        var add: [String] = []
        var remove: [String] = []
    }

    enum CodingKeys: String, CodingKey { case status, text, start, due, scheduled, priority, tags, notes, reminder, recurrence, uid }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(start, forKey: .start)
        try c.encodeIfPresent(due, forKey: .due)
        try c.encodeIfPresent(scheduled, forKey: .scheduled)
        try c.encodeIfPresent(priority, forKey: .priority)
        try c.encodeIfPresent(tags, forKey: .tags)
        try c.encodeIfPresent(notes, forKey: .notes)
        try c.encodeIfPresent(reminder, forKey: .reminder)
        try c.encodeIfPresent(recurrence, forKey: .recurrence)
        try c.encodeIfPresent(uid, forKey: .uid)
    }

    /// Applies the change locally so the interface responds instantly.
    func applied(to t: TaskItem, today: String) -> TaskItem {
        var t = t
        if let status {
            t.status = status
            t.done = status == "x" ? today : nil
            t.cancelled = status == "-" ? today : nil
        }
        if let text { t.text = text }
        if let start { t.start = start.value }
        if let due { t.due = due.value }
        if let scheduled { t.scheduled = scheduled.value }
        if let priority { t.priority = priority.value }
        if let notes { t.notes = notes }
        if let reminder { t.reminder = reminder.value }
        if let recurrence { t.recurrence = recurrence.value }
        if let tags {
            let removed = Set(tags.remove.map { $0.lowercased() })
            t.tags.removeAll { removed.contains($0.lowercased()) }
            for tag in tags.add where !t.tags.contains(where: { $0.lowercased() == tag.lowercased() }) {
                t.tags.append(tag)
            }
            t.tags.sort()
        }
        return t
    }
}

extension TaskChanges.Field {
    var value: T? {
        if case .set(let v) = self { return v }
        return nil
    }
}

struct TaskList: Codable {
    var today: String
    var tasks: [TaskItem]
}
