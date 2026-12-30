import SwiftUI

/// Two-line task row: on top the checkbox, priority and title; below, in gray, the note, tags, EL (if it matters) and
/// dates.
struct TaskRow: View {
    let task: TaskItem
    var showNote = true
    /// The «Hoy» list doesn't need the yellow star.
    var showTodayStar = true
    /// Inside an area or project, the note goes underneath (the project is already known).
    var preferNote = false
    /// Opens the «Añadir a Calendario» sheet.
    var addToCalendar: (() -> Void)? = nil
    /// Column view (Mac), as in Thunderbird.
    var columns = false
    /// Indentation of the «Tarea» column (folders and groups), so the other columns stay aligned.
    var titleIndent: CGFloat = 0
    @Environment(TaskStore.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.fontScale) private var scale
    @Environment(\.viewKey) private var viewKey
    @Environment(\.columnLayout) private var columnLayout
    @AppStorage("tareas.resumenes") private var showSummaries = true
    @AppStorage("tareas.caratulas") private var showCovers = true
    @State private var hovering = false

    /// With the finger, rows need more room than with the mouse.
    #if os(iOS)
    static let rowPadding: CGFloat = 12
    #else
    static let rowPadding: CGFloat = 6
    #endif

    /// The small cover art, on the right of the row.
    @ViewBuilder private var thumbnail: some View {
        if showCovers, let f = task.cover {
            CoverImage(file: f, side: 44 * scale)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] - 6 * scale }
                .padding(.leading, 8)
        }
    }

    var body: some View {
        #if os(macOS)
        if columns { columnsBody } else { listBody }
        #else
        listBody
        #endif
    }

    /// Two fixed lines. Line 1: checkbox, priority and title. Line 2, in gray: the note, tags, EL (only if it matters)
    /// and dates. Status icons appear on hover (Mac).
    private var listBody: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            CheckBox(status: task.status, priority: task.priority) {
                store.toggleComplete(task)
            }
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if showTodayStar, isToday {
                        Image(systemName: store.isEvening(task) ? "moon.fill" : "star.fill")
                            .foregroundStyle(store.isEvening(task) ? Theme.indigo : Theme.yellow).textRole(.meta)
                            .help(store.isEvening(task) ? "Está en Hoy, en Esta tarde" : "Está en Hoy (inicio o programada hoy o antes)")
                    }
                    if let mark = PriorityMark(task.priority) {
                        Text(mark.text).foregroundStyle(mark.color).textRole(.title, weight: .bold)
                            .fixedSize()  // so «!!!» doesn't break into three lines with long titles
                            .help("Prioridad \(task.priority?.label.lowercased() ?? "") (\(task.priority?.emoji ?? "") en la nota)")
                    }
                    if let ai = aiTitle {
                        aiTitleText(ai).lineLimit(2).layoutPriority(1)
                    } else {
                        Text(task.attributedTitle)
                            .textRole(.title)
                            .strikethrough(!task.isOpen, color: .secondary)
                            .foregroundStyle(task.isOpen ? .primary : .secondary)
                            .tint(Theme.blue)
                            .lineLimit(2)
                            .layoutPriority(1)
                    }
                    #if os(macOS)
                    Spacer(minLength: 8)
                    agendaButtons
                    #endif
                }
                secondLine
            }
            #if os(iOS)
            Spacer(minLength: 0)
            #endif
            thumbnail
        }
        .padding(.vertical, Self.rowPadding)
        .padding(.leading, CGFloat(min(task.indent, 12)) * 3)
        #if os(macOS)
        .onHover { hovering = $0 }
        #endif
    }

    /// If the task has an AI phrase (and it's enabled in Ajustes), the row shows that phrase instead of the title; the
    /// note title and the rest are visible on opening the task.
    private var aiTitle: String? { showSummaries ? store.summary(for: task)?.text : nil }

    private func aiTitleText(_ text: String) -> some View {
        // The ✨ mark goes at the end: that way all titles start at the same spot.
        (Text(text).strikethrough(!task.isOpen, color: .secondary)
            + Text("\u{00A0}") + Text(Image(systemName: "sparkle")).foregroundStyle(.secondary).font(.system(size: 9 * scale)))
        .textRole(.title)
        .foregroundStyle(task.isOpen ? .primary : .secondary)
        .help("Resumen de la IA. En la nota pone: «\(task.title)». Ábrela para ver el resto.")
    }

    private var plainTags: [String] {
        guard aiTitle == nil else { return [] }
        return Array(task.tags.filter { ![TaskItem.parallelTag, TaskItem.firstHourTag].contains($0.lowercased()) }.prefix(3))
    }

    /// EL only shows if it's high or if you're viewing by EL (sort or filter).
    private var showsEL: Bool {
        guard let el = task.el else { return false }
        return el >= 80 || store.sort(in: viewKey).key == .el || !store.elFilter.isEmpty
    }

    private var hasStatus: Bool {
        task.isFirstHour || task.isParallel || !Eliminator.userNotes(task.notes).isEmpty
    }

    @ViewBuilder private var secondLine: some View {
        let tags = plainTags
        #if os(macOS)
        let status = hasStatus && hovering
        #else
        let status = hasStatus
        #endif
        if (showNote && aiTitle == nil) || !tags.isEmpty || showsEL || hasDates || status || task.uid != nil {
            HStack(spacing: 8) {
                if showNote && aiTitle == nil { noteLink }
                if !tags.isEmpty {
                    Text(tags.map { "#" + $0 }.joined(separator: " "))
                        .foregroundStyle(.secondary).textRole(.meta).lineLimit(1)
                }
                if showsEL { ELPill(task: task) }
                if hasDates { dates }
                if let c = task.code { Text(verbatim: c).monospaced().foregroundStyle(.secondary).textRole(.meta).help("El código de esta tarea") }
                if status { statusIcons }
            }
            .lineLimit(1)
        }
    }


    @ViewBuilder private var statusIcons: some View {
        HStack(spacing: 6) {
            if task.isFirstHour {
                Image(systemName: "sunrise").help("Conviene empezarla a primera hora")
            }
            if task.isParallel {
                Image(systemName: "arrow.triangle.branch").help("Se puede llevar en paralelo con otras cosas")
            }
            if !Eliminator.userNotes(task.notes).isEmpty {
                Image(systemName: "doc.plaintext").help("Tiene notas: \(Eliminator.userNotes(task.notes).prefix(200))")
            }
        }
        .foregroundStyle(.secondary)
        .textRole(.meta)
    }

    // MARK: - Column view (Mac)

    #if os(macOS)
    private var columnsBody: some View {
        let layout = columnLayout
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            CheckBox(status: task.status, priority: task.priority) { store.toggleComplete(task) }
                .frame(width: ColumnMetrics.check * scale, alignment: .leading)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            ForEach(layout.visible) { c in
                // The ZStack makes the cell take up its width even when empty (no date, no EL…).
                ZStack(alignment: .leading) { Color.clear.frame(height: 0); cell(c, layout) }
                    .columnCell(c, width: layout.width(c) * scale)
            }
        }
        .padding(.vertical, 5)
        .onHover { hovering = $0 }
    }

    @ViewBuilder private func cell(_ c: TaskColumn, _ layout: ColumnLayout) -> some View {
        switch c {
        case .title: titleCell(layout)
        case .el:
            if let el = task.el {
                Text("\(el) %")
                    .textRole(.meta).monospacedDigit()
                    .foregroundStyle(Eliminator.color(el))
                    .fixedSize()
                    .help(Eliminator.help(task))
            }
        case .priority:
            if let p = task.priority {
                let mark = PriorityMark(p)
                Text(mark?.text ?? (p == .low ? "↓" : "↓↓"))
                    .textRole(.title, weight: .bold)
                    .foregroundStyle(mark?.color ?? Color.secondary)
                    .help("Prioridad \(p.label.lowercased()) (\(p.emoji) en la nota)")
            }
        case .due:
            if let due = task.due {
                let urgent = Day.dueLabel(due, today: store.today).urgent && task.isOpen
                dateText(due, urgent ? Theme.red : .secondary)
                    .help("Fecha límite: \(Day.dueLabel(due, today: store.today).text)")
            }
        case .start:
            if let s = task.start { dateText(s, s > store.today ? .secondary : Theme.blue).help("Empieza \(Day.label(s)): ese día pasa a Hoy") }
        case .scheduled:
            if let s = task.scheduled { dateText(s, .secondary).help("Programada para \(Day.label(s))") }
        case .created:
            if let s = task.addedLabel(today: store.today) {
                Text(s).textRole(.meta).monospacedDigit().lineLimit(1).help(task.addedHelp)
                    .foregroundStyle(task.addedIsApprox ? Color.secondary.opacity(0.75) : .secondary)
            }
        case .note:
            noteLink
        case .tags:
            HStack(spacing: 4) {
                ForEach(task.tags.prefix(4), id: \.self) { tag in
                    Button { store.tagFilter = store.tagFilter == tag ? nil : tag } label: { TagPill(text: tag) }
                        .buttonStyle(.plain)
                        .help("Filtrar por #\(tag)")
                }
            }
        }
    }

    private func dateText(_ s: String, _ color: Color) -> some View {
        Text(Day.label(s)).textRole(.meta).foregroundStyle(color).monospacedDigit()
    }

    /// «Tarea» column: title and, only if their column isn't visible, priority, EL and tags. If everything fits, it goes
    /// on one line; otherwise the tags drop below the title (which is never covered).
    private func titleCell(_ layout: ColumnLayout) -> some View {
        let shown = Set(layout.visible)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            if showTodayStar, isToday {
                Image(systemName: store.isEvening(task) ? "moon.fill" : "star.fill")
                    .foregroundStyle(store.isEvening(task) ? Theme.indigo : Theme.yellow).textRole(.meta)
                    .help(store.isEvening(task) ? "Está en Hoy, en Esta tarde" : "Está en Hoy (inicio o programada hoy o antes)")
            }
            if !shown.contains(.priority), let mark = PriorityMark(task.priority) {
                Text(mark.text).foregroundStyle(mark.color).textRole(.title, weight: .bold).fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        titleText
                        badges(shown)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        titleText
                        if hasBadges(shown) {
                            FlowLayout(spacing: 5) { badges(shown) }   // and if they don't fit on one line, they wrap to another
                        }
                    }
                }
                // The Obsidian note, below the title, without opening the task (not if the title is from the AI).
                if showNote && aiTitle == nil && !shown.contains(.note) { noteLink }
            }
            Spacer(minLength: 4)
            agendaButtons
            thumbnail   // inside «Tarea»: outside, it pushed the other columns of that row
        }
        .padding(.leading, titleIndent + CGFloat(min(task.indent, 12)) * 3)
    }

    @ViewBuilder private var titleText: some View {
        if let ai = aiTitle {
            aiTitleText(ai).fixedSize(horizontal: false, vertical: true)
        } else {
            Text(task.attributedTitle)
                .textRole(.title)
                .strikethrough(!task.isOpen, color: .secondary)
                .foregroundStyle(task.isOpen ? .primary : .secondary)
                .tint(Theme.blue)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func rowTags(_ shown: Set<TaskColumn>) -> [String] {
        // With an AI title, the row shows only the phrase: tags are visible on opening the task.
        shown.contains(.tags) || aiTitle != nil ? [] : Array(task.tags.filter {
            let t = $0.lowercased()
            // Every task has the tag being filtered by: no need to repeat it.
            return t != TaskItem.parallelTag && t != TaskItem.firstHourTag && t != store.tagFilter?.lowercased()
        }.prefix(3))
    }

    private func hasBadges(_ shown: Set<TaskColumn>) -> Bool {
        (!shown.contains(.el) && showsEL) || (hovering && hasStatus) || !rowTags(shown).isEmpty
            || task.reminder != nil || task.isRecurring || !task.children.isEmpty
    }

    @ViewBuilder private func badges(_ shown: Set<TaskColumn>) -> some View {
        if !shown.contains(.el), showsEL { ELPill(task: task) }
        ForEach(rowTags(shown), id: \.self) { tag in
            Button { store.tagFilter = store.tagFilter == tag ? nil : tag } label: { TagPill(text: tag) }
                .buttonStyle(.plain)
                .help("Filtrar por #\(tag)")
                .fixedSize()
        }
        if hovering, hasStatus { statusIcons }
        if let r = task.reminder {
            Image(systemName: "bell").foregroundStyle(.secondary).textRole(.meta).help("Recordatorio: avisa \(Day.reminderLabel(r))")
        }
        if task.isRecurring {
            Image(systemName: "repeat").foregroundStyle(.secondary).textRole(.meta).help("Se repite: \(task.recurrence ?? "")")
        }
        if !task.children.isEmpty {
            Label("\(task.children.count)", systemImage: "checklist").foregroundStyle(.secondary).textRole(.meta)
                .help("\(task.children.count) subtareas")
        }
    }
    #endif

    /// On Mac, on the right of the row: «agendada» (if it already is) and, on hover, the buttons to schedule in the Excel
    /// file and to add to Calendar.
    @ViewBuilder private var agendaButtons: some View {
        let show = hovering
        if task.isOpen, show {
            HStack(spacing: 8) {
                if hovering, let addToCalendar {
                    Button(action: addToCalendar) { ToolIcon("calendar.badge.plus", side: 14) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Añadir a Calendario")
                }
            }
            .textRole(.meta)
        }
    }

    private var isToday: Bool {
        task.isOpen && [task.start, task.scheduled].contains { $0.map { $0 <= store.today } ?? false }
    }

    private var hasDates: Bool {
        task.due != nil || task.reminder != nil || (task.whenDate.map { $0 > store.today } ?? false)
            || task.isRecurring || !task.children.isEmpty || (store.showCreated && task.addedDate != nil)
            || store.sort(in: viewKey).key.isDate
    }

    /// Dates and alerts, in gray; the deadline in red when it's pressing (as in Things).
    private var dates: some View {
        HStack(spacing: 8) {
            let key = store.sort(in: viewKey).key
            if key == .created, let c = task.addedLabel(today: store.today) {
                chip(key.icon, c, Theme.blue).help(task.addedHelp)
            } else if key.isDate {
                // When sorting by a date, that date always shows, in blue (and «sin fecha» if there is none).
                let v = key.dateValue(task)
                chip(key.icon, v.map(Day.label) ?? tr("sin fecha"), v == nil ? Color.secondary.opacity(0.6) : Theme.blue)
                    .help(v.map { "\(key.plainLabel): \(Day.label($0)). Es el dato por el que ordenas" } ?? "No tiene \(key.plainLabel.lowercased()): por eso va al final")
            }
            if store.showCreated, key != .created, let c = task.addedLabel(today: store.today) {
                chip("plus.circle", c, .secondary).help(task.addedHelp)
            }
            if key != .start, key != .scheduled, let when = task.whenDate, when > store.today, when != task.due {
                chip("calendar", Day.label(when), .secondary).help("Empieza \(Day.label(when)): ese día pasa a Hoy")
            }
            if let r = task.reminder { chip("bell", Day.reminderLabel(r), .secondary).help("Recordatorio: avisa \(Day.reminderLabel(r))") }
            if task.isRecurring { chip("repeat", nil, .secondary).help("Se repite: \(task.recurrence ?? "")") }
            if !task.children.isEmpty { chip("checklist", "\(task.children.count)", .secondary).help("\(task.children.count) subtareas") }
            if key != .due, let due = task.due {
                let d = Day.dueLabel(due, today: store.today)
                chip("flag.fill", d.text, d.urgent && task.isOpen ? Theme.red : .secondary).help("Fecha límite: \(Day.label(due))")
            }
        }
        .textRole(.meta)
        .fixedSize()
    }

    /// Below the title: the title of the Obsidian note containing the task and, if different, its project. A click opens
    /// the note in Obsidian.
    private var noteLink: some View {
        let project = preferNote ? nil : store.owner(of: task)
        let extra = project.map(\.name).flatMap { $0 == task.note ? nil : $0 }
        return Button { openURL(ObsidianLink.url(for: task)) } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.text")
                Text(task.note + (extra.map { " · \($0)" } ?? ""))
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .textRole(.meta)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Abrir «\(task.note)» en Obsidian")
    }

    private func chip(_ icon: String, _ text: String?, _ color: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
            if let text { Text(text) }
        }
        .foregroundStyle(color)
    }
}

/// Priority as in Reminders: colored «!!!», «!!», «!» before the title.
struct PriorityMark {
    var text: String
    var color: Color

    init?(_ p: Priority?) {
        switch p {
        case .highest: text = "!!!"; color = Theme.red
        // A single alarm color: red for the highest; the rest in the text color (high contrast).
        case .high: text = "!!"; color = .primary
        case .medium: text = "!"; color = .primary
        default: return nil
        }
    }
}

/// Row tag: «#personal» in gray, no box.
struct TagPill: View {
    let text: String

    var body: some View {
        Text("#" + text)
            .textRole(.pill)
            .lineLimit(1)
            .foregroundStyle(.secondary)
    }
}

/// Gray square checkbox with rounded corners, as in Things (priority is shown with «!» in the title).
struct CheckBox: View {
    let status: String
    let priority: Priority?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
                shape.fill(Color.primary.opacity(0.001))
                shape.strokeBorder(Color.secondary.opacity(0.7), lineWidth: 1.5)
                switch status {
                case "x", "X":
                    shape.fill(Theme.blue)
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                case "-":
                    shape.fill(Color.secondary.opacity(0.35))
                    Image(systemName: "xmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                case "/":
                    shape.inset(by: 3.5).fill(Theme.teal.opacity(0.8)).mask(alignment: .leading) {
                        Rectangle().scale(x: 0.5, anchor: .leading)
                    }
                default:
                    EmptyView()
                }
            }
            .scaledSquare(18)
            .contentShape(Rectangle().inset(by: -10))
            .animation(.snappy, value: status)
        }
        .buttonStyle(.plain)
        .help(status == " " || status == "/" ? "Completar (✅ en la nota)" : "Reabrir")
        .sensoryFeedback(.success, trigger: status) { _, new in new == "x" }
    }
}
