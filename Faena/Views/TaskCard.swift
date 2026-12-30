import SwiftUI

/// The open task inside the list, like the Things card: title, notes and, below, the buttons for when, tags, deadline,
/// reminder, repeat and move.
struct TaskCard: View {
    let task: TaskItem
    let close: () -> Void
    var openFull: () -> Void = {}
    var addToCalendar: () -> Void = {}
    /// Open a related task.
    var openTask: (TaskItem) -> Void = { _ in }
    /// In the side panel (Mac and iPad): no card frame, and a click doesn't close it.
    var panel = false
    /// The list is in columns: the checkbox and title sit at the same height as in them.
    var columns = false
    @Environment(TaskStore.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var title = ""
    @State private var notes = ""
    @State private var baseTitle = ""
    @State private var baseNotes = ""
    @State private var loaded = false
    @State private var picking: Picking?
    @State private var moving = false
    /// On the Mac, the title looks like text: a click closes the card and a double-click edits it.
    @State private var editingTitle = false
    @State private var showContext = false
    @State private var context: NoteContextView.Content = .loading
    /// Id of the summary removed on this card, for «Volver a ponerlo».
    @State private var removedSummary: String?
    @AppStorage("tareas.resumenes") private var showSummaries = true
    @AppStorage("tareas.caratulas") private var showCovers = true
    @FocusState private var focus: Field?
    @Environment(\.fontScale) private var scale
    /// Between the checkbox and the title: the same as in the closed row, so the title doesn't move on opening.
    private var gutter: CGFloat {
        #if os(macOS)
        columns && !panel ? (ColumnMetrics.check - 18) * scale + ColumnMetrics.pad : 10
        #else
        10
        #endif
    }
    /// Indent of everything under the title: checkbox (18, grows with the font) + gap.
    private var inset: CGFloat { 18 * scale + gutter }
    /// Whether «Detalles» is collapsed; it is remembered.
    @AppStorage("tarea.detalles") private var showDetails = false

    enum Field { case title, notes }
    enum Picking: String, Identifiable { case when, deadline, reminder; var id: String { rawValue } }

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.m) {
            // 1. What it is: title, AI sentence and notes.
            HStack(alignment: .firstTextBaseline, spacing: gutter) {
                CheckBox(status: task.status, priority: task.priority) { store.toggleComplete(task) }
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                VStack(alignment: .leading, spacing: 4) {
                    #if os(macOS)
                    if editingTitle || title.isEmpty {
                        titleField
                    } else {
                        // The tags already appear below; when editing the title they show as they are in the note.
                        Text(title == baseTitle && !task.title.isEmpty ? task.title : title)
                            .textRole(.header)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { editTitle() }
                            .onTapGesture { if panel { editTitle() } else { save(); close() } }
                            .help(panel ? "Clic: cambiar el título" : "Clic: cerrar la tarea. Doble clic: cambiar el título")
                    }
                    #else
                    titleField
                    #endif
                    summaryLine
                    CodeLine(task: task).padding(.top, 2)
                }
            }

            VStack(alignment: .leading, spacing: Gap.m) {
                if showCovers, let f = task.cover {
                    CoverImage(file: f, side: 220).help("Carátula hecha con IA. Se quitan en Ajustes")
                }
                // As in Obsidian: bullets and indentation; a click edits them.
                NotesEditor(text: $notes, commit: save, placeholder: tr("Añadir notas"))
                if !task.otherLinks.isEmpty { links }
                // An AI proposal asks for an answer: it shows without opening the details.
                if task.isOpen, store.advice(task) != nil || store.advising.contains(store.adviceKey(task)) {
                    TaskAdviceBox(task: task, inset: 0)
                }
                // 2. Where it comes from and why it is here, collapsed.
                source
                if showDetails { details }
            }
            .padding(.leading, inset)

            // 3. What it has set and what can be done.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Gap.l) { chips; Spacer(minLength: 0); toolbar }
                VStack(alignment: .leading, spacing: Gap.m) {
                    chips
                    HStack { Spacer(minLength: 0); toolbar }
                }
            }
            .padding(.leading, inset)
        }
        // If it isn't in Today, it has no classes yet: on the Mac they are requested after leaving it open for a moment.
        .task(id: task.id) {
            guard task.isOpen, task.cls == nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { let t = task; Task { await store.classifyOpened(t) } }
        }
        .padding(.vertical, Gap.m).padding(.horizontal, panel ? 0 : Gap.m)
        .contentShape(Rectangle())
        // Click on an empty area of the card: it closes (fields and buttons take precedence).
        .onTapGesture { if !panel { save(); close() } }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.secondary.opacity(panel ? 0 : 0.07)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.secondary.opacity(panel ? 0 : 0.15)))
        .padding(.vertical, 6)
        // The frame extends outward: the checkbox and title stay where they were in the list.
        .padding(.horizontal, panel ? 0 : -Gap.m)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            title = task.textWithoutEL; baseTitle = title
            notes = Eliminator.userNotes(task.notes); baseNotes = notes
            // No focus on the title: this way the whole text isn't selected when opening the task.
        }
        .onChange(of: task.text) { _, new in
            if title == baseTitle { title = task.textWithoutEL; baseTitle = title }
        }
        .onChange(of: task.notes) { _, new in
            if notes == baseNotes { notes = Eliminator.userNotes(new); baseNotes = notes }
        }
        .onDisappear(perform: save)
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: AppUpdate.willRestart)) { _ in save() }
        #endif
        .onKeyPress(.escape) { save(); close(); return .handled }
        .sheet(item: $picking) { p in
            DatePickSheet(kind: p, task: task)
        }
        .sheet(isPresented: $moving) {
            NavigationStack { MoveSheet(task: task) }
        }
    }

    private func editTitle() {
        editingTitle = true
        DispatchQueue.main.async { focus = .title }
    }

    private var titleField: some View {
        TextField("Nueva tarea", text: $title, axis: .vertical)
            .textFieldStyle(.plain)
            .textRole(.header)
            .focused($focus, equals: .title)
            .help("Título de la tarea. Intro guarda y cierra; Esc cierra")
            .onSubmit { save(); close() }
    }

    // MARK: - What is already set (a click changes or removes it)

    private var chips: some View {
        FlowLayout(spacing: 16) {
            if store.isEvening(task) {
                chip("moon.fill", tr("Esta tarde"), Theme.indigo, help: tr("Esta tarde: inicio hoy y etiqueta #\(AppSettings.eveningTag). Clic para cambiarla o quitarla"),
                     remove: { store.setWhen(task, nil) }) { whenMenu }
            } else if let when = task.whenDate {
                let field = task.start != nil ? tr("Fecha de inicio (🛫)") : tr("Fecha programada (⏳)")
                chip(when <= store.today ? "star.fill" : "calendar", Day.label(when), when <= store.today ? Theme.yellow : .secondary,
                     help: tr("\(field): \(Day.label(when))\(when <= store.today ? tr(" · por eso sale en Hoy") : ""). Clic para cambiarla o quitarla"),
                     remove: { store.setWhen(task, nil) }) { whenMenu }
            }
            if let p = task.priority {
                chip("exclamationmark", p.label, PriorityMark(p)?.color ?? .secondary,
                     help: tr("Prioridad \(p.label.lowercased()) (\(p.emoji) en la nota). Clic para cambiarla o quitarla"),
                     remove: { store.setPriority(task, nil) }) { priorityMenu }
            }
            if store.isSomeday(task) {
                chip("archivebox.fill", tr("Algún día"), Theme.beige, help: tr("En Algún día (etiqueta #\(AppSettings.somedayTag)). Clic para cambiarlo o quitarla"),
                     remove: { store.setSomeday(task, false) }) { whenMenu }
            }
            if let due = task.due {
                let d = Day.dueLabel(due, today: store.today)
                chip("flag.fill", d.text, d.urgent ? Theme.red : .secondary, help: tr("Fecha límite (📅): \(Day.label(due)). Clic para cambiarla o quitarla"),
                     remove: { store.apply(task, TaskChanges(due: .clear)) }) { dueMenu }
            }
            if let r = task.reminder {
                chip("bell.fill", Day.reminderLabel(r), Theme.orange, help: tr("Recordatorio (⏰): avisa \(Day.reminderLabel(r)). Clic para cambiarlo o quitarlo"),
                     remove: { store.apply(task, TaskChanges(reminder: .clear)) }) {
                    Button("Cambiar fecha y hora…", systemImage: "bell") { picking = .reminder }
                }
            }
            if let rule = task.recurrence {
                chip("repeat", Recurrence.label(rule), .secondary, help: tr("Se repite (🔁 \(rule)). Clic para cambiarlo o quitarlo"),
                     remove: { store.apply(task, TaskChanges(recurrence: .clear)) }) { recurrenceMenu }
            }
            ForEach(task.tags, id: \.self) { tag in
                chip("tag", tag, .secondary, help: tr("Etiqueta #\(tag). Clic para poner o quitar etiquetas o quitarla"),
                     remove: { store.setTag(task, tag, on: false) }) { tagsMenu }
            }
        }
    }

    /// A click opens the menu to change or remove the value.
    private func chip<M: View>(_ icon: String, _ text: String, _ color: Color, help: String,
                               remove: @escaping () -> Void, @ViewBuilder menu: () -> M) -> some View {
        Menu {
            menu()
            Divider()
            Button("Quitar «\(text)»", systemImage: "xmark", action: remove)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(color)
                Text(text).foregroundStyle(.primary)
            }
            .textRole(.pill)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help(help)
    }

    // MARK: - Bottom buttons, as in Things

    private var toolbar: some View {
        HStack(spacing: 18) {
            Menu { whenMenu } label: { ToolIcon("calendar") }
            .help("Cuándo (⌘S)")

            Menu { tagsMenu } label: { ToolIcon("tag") }
            .help("Etiquetas")

            Menu { dueMenu } label: { ToolIcon("flag") }
            .help("Fecha límite")

            // The rest goes inside «···»: 4 visible buttons instead of 11.
            Menu {
                Menu("Prioridad", systemImage: "exclamationmark.triangle") { priorityMenu }
                Button("Recordatorio con hora…", systemImage: "bell") { picking = .reminder }
                Menu("Repetir", systemImage: "repeat") { recurrenceMenu }
                Button("Mover a otro proyecto o nota… (⌘⇧M)", systemImage: "arrow.right") { moving = true }
                Button("Añadir a Calendario…", systemImage: "calendar.badge.plus", action: addToCalendar)
                Divider()
                if showSummaries, store.summary(for: task) != nil {
                    Button("Quitar la frase de la IA", systemImage: "sparkles") { Task { removedSummary = await store.removeSummary(task) } }
                }
                Button("Abrir «\(task.note)» en Obsidian", systemImage: "arrow.up.forward.app") { openURL(ObsidianLink.url(for: task)) }
                Button("Todos los detalles…", systemImage: "info.circle") { save(); openFull() }
                Button(task.isInProgress ? "Quitar «en marcha»" : "Marcar en marcha", systemImage: "circle.lefthalf.filled") {
                    store.apply(task, TaskChanges(status: task.isInProgress ? " " : "/"))
                }
                Divider()
                Button("Borrar de la nota…", systemImage: "trash", role: .destructive) { save(); store.deleteRequest = task }
            } label: { ToolIcon("ellipsis") }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .textRole(.title)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - AI summary

    /// The AI sentence, in gray under the title. Removed from «···»; if it was just removed, «Volver a ponerla».
    @ViewBuilder private var summaryLine: some View {
        if showSummaries, let s = store.summary(for: task) {
            Text(s.text).textRole(.meta).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .help("Resumen de la IA. Para quitarlo: «···»")
        } else if let id = removedSummary {
            HStack(spacing: 8) {
                Text("Frase quitada.").foregroundStyle(.secondary)
                Button("Volver a ponerla") {
                    Task { await store.restoreSummary(id: id); removedSummary = nil }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.blue)
            }
            .textRole(.meta)
        }
    }

    // MARK: - Source and details

    /// A gray line: the note and «Detalles», with what is inside.
    private var source: some View {
        HStack(spacing: Gap.l) {
            Button { openURL(ObsidianLink.url(for: task)) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.text")
                    Text(task.note + (task.heading.flatMap { $0.isEmpty || $0 == task.note ? nil : " › " + $0 } ?? "")).lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .help("Abrir «\(task.path)» en Obsidian")
            Button { withAnimation(.snappy) { showDetails.toggle() } } label: {
                HStack(spacing: 5) {
                    Text(detailsLabel).lineLimit(1)
                    Image(systemName: "chevron.right").imageScale(.small).rotationEffect(.degrees(showDetails ? 90 : 0))
                }
                .fixedSize()
                .contentShape(Rectangle())
            }
            .help("EL, grupos, tareas relacionadas, contexto de la nota y analizar con IA")
        }
        .buttonStyle(.plain)
        .textRole(.meta)
        .foregroundStyle(.secondary)
    }

    private var detailsLabel: String {
        let r = task.isOpen ? store.related(to: task) : []
        if r.contains(where: \.dup) { return tr("Detalles · parece repetida") }
        return r.isEmpty ? tr("Detalles") : tr("Detalles · \(r.count) \(r.count == 1 ? tr("relacionada") : tr("relacionadas"))")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Gap.m) {
            // The Eliminator score: «EL 8 % · reason».
            if let el = task.el {
                (Text("EL \(el) %").foregroundStyle(.primary) + Text(task.elReason.map { " · " + $0 } ?? ""))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(Eliminator.help(task))
            }
            if task.addedDate != nil { Text(task.addedHelp).foregroundStyle(.secondary) }
            if task.isOpen { RelatedBox(task: task, open: { t in save(); openTask(t) }) }
            HStack(spacing: Gap.l) {
                Button(showContext ? "Ocultar contexto" : "Ver contexto") { toggleContext() }
                    .help("Ver 10 líneas de la nota por arriba y por abajo de la tarea")
                if task.isOpen, store.advice(task) == nil, !store.advising.contains(store.adviceKey(task)) {
                    Button("Analizar con IA") { Task { await store.advise([task]) } }
                        .help("La IA propone prioridad, urgencia, fechas, recursos, a quién delegar y si va en paralelo. Nada cambia hasta que haces clic")
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.blue)
            if showContext { NoteContextView(state: context, taskLine: task.line) }
        }
        .textRole(.meta)
        .padding(.leading, Gap.m)
        .overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.25)).frame(width: 1) }
    }

    private var links: some View {
        FlowLayout(spacing: Gap.m) {
            ForEach(task.otherLinks) { link in
                Button { openURL(link.url) } label: {
                    HStack(spacing: 5) { Image(systemName: link.isObsidian ? "arrow.up.forward.app" : "link"); Text(link.title).lineLimit(1) }
                        .textRole(.meta)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.blue)
            }
        }
    }

    // MARK: - Note context

    private func toggleContext() {
        withAnimation(.snappy) { showContext.toggle() }
        guard showContext else { return }
        context = .loading
        let t = task
        Task {
            guard let api = APIClient.fromSettings() else { context = .failed(tr("Sin servidor")); return }
            do {
                let text = try await api.noteText(t.path)
                context = NoteContextView.slice(text, task: t)
            } catch {
                context = .failed(tr("No se pudo leer la nota"))
            }
        }
    }

    // MARK: - Menus (used by the bottom bar and the pills)

    @ViewBuilder private var whenMenu: some View {
        Button("Hoy", systemImage: "star.fill") { store.setWhen(task, Day.today) }
        Button("Esta tarde", systemImage: "moon.fill") { store.setEvening(task) }
        Button("Mañana", systemImage: "sunrise") { store.setWhen(task, Day.offset(1)) }
        Button("Este fin de semana", systemImage: "sofa") { store.setWhen(task, Day.weekend) }
        Button("La semana que viene", systemImage: "calendar.badge.clock") { store.setWhen(task, Day.nextWeek) }
        Button("Elegir fecha…", systemImage: "calendar") { picking = .when }
        Divider()
        Button("En cualquier momento", systemImage: "square.stack.3d.up") { store.setAnytime(task) }
        Button("Algún día", systemImage: "archivebox") { store.setSomeday(task, true) }
    }

    @ViewBuilder private var tagsMenu: some View {
        ForEach(tagOptions, id: \.self) { tag in
            let has = task.tags.contains { $0.lowercased() == tag.lowercased() }
            Toggle("#\(tag)", isOn: Binding(get: { has }, set: { store.setTag(task, tag, on: $0) }))
        }
    }

    @ViewBuilder private var dueMenu: some View {
        Button("Hoy") { setDue(Day.today) }
        Button("Mañana") { setDue(Day.offset(1)) }
        Button("En una semana") { setDue(Day.offset(7)) }
        Button("Elegir fecha…") { picking = .deadline }
        if task.due != nil { Divider(); Button("Quitar fecha límite", role: .destructive) { store.apply(task, TaskChanges(due: .clear)) } }
    }

    @ViewBuilder private var priorityMenu: some View {
        ForEach(Priority.allCases) { p in Button("\(p.emoji) \(p.label)") { store.setPriority(task, p) } }
        if task.priority != nil { Divider(); Button("Sin prioridad") { store.setPriority(task, nil) } }
    }

    @ViewBuilder private var recurrenceMenu: some View {
        ForEach(Recurrence.presets, id: \.rule) { p in Button(p.label) { store.apply(task, TaskChanges(recurrence: .set(p.rule))) } }
        if task.recurrence != nil { Divider(); Button("No repetir", role: .destructive) { store.apply(task, TaskChanges(recurrence: .clear)) } }
    }

    private var tagOptions: [String] {
        var out = store.filterTags
        for t in task.tags where !out.contains(where: { $0.lowercased() == t.lowercased() }) { out.append(t) }
        return out
    }

    private func setDue(_ d: String) { store.apply(task, TaskChanges(due: .set(d))) }

    private func save() {
        guard loaded, let t = store.task(id: task.id) else { return }
        var c = TaskChanges()
        // The title is edited as it is in the note, with its tags (#work…): deleting one removes it.
        var newTitle = title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        // The Eliminator JR score isn't edited on the card: it is kept at the end of the text.
        if let el = t.elInNote, !newTitle.contains("(EL=") { newTitle += " (EL=\(el)%)" }
        if title != baseTitle, !title.trimmingCharacters(in: .whitespaces).isEmpty, newTitle != t.text { c.text = newTitle }
        if notes != baseNotes {
            let merged = Eliminator.merge(user: notes, original: t.notes)
            if merged != (t.notes ?? "") { c.notes = merged }
        }
        baseTitle = title
        baseNotes = notes
        if c.text != nil || c.notes != nil { store.apply(t, c) }
    }
}

/// In the open task: which groups it falls into (topic, effort, urgency, action) and which other tasks are related.
struct RelatedBox: View {
    let task: TaskItem
    var open: (TaskItem) -> Void
    @Environment(TaskStore.self) private var store

    private var groups: [(TodayTab, String)] {
        TodayTab.allCases.compactMap { tab in tab.group(of: task, today: store.today).map { (tab, $0) } }
    }

    var body: some View {
        let related = store.related(to: task)
        VStack(alignment: .leading, spacing: 8) {
            if store.classifying.contains(task.id) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Buscando su grupo y tareas relacionadas…").foregroundStyle(.secondary)
                }
            }
            if task.cls != nil {
                Text(groups.map(\.1).joined(separator: " · "))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(groups.map { "\($0.0.label): \($0.1)" }.joined(separator: "\n"))
            }
            RelatedList(title: tr("Relacionadas"), dupLabel: tr("Parece repetida"), related: related, open: open)
        }
        .textRole(.meta)
    }
}

/// The tasks related to a task or a block. A click opens the task.
struct RelatedList: View {
    let title: String
    let dupLabel: String
    let related: [(task: TaskItem, dup: Bool)]
    var open: (TaskItem) -> Void
    @Environment(TaskStore.self) private var store
    @AppStorage("tareas.resumenes") private var showSummaries = true

    var body: some View {
        if !related.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).fontWeight(.semibold).foregroundStyle(.secondary)
                ForEach(related, id: \.task.id) { r in
                    Button { open(r.task) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: r.dup ? "doc.on.doc" : "link").foregroundStyle(r.dup ? Color.orange : .secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text((showSummaries ? store.summary(for: r.task)?.text : nil) ?? r.task.title)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                HStack(spacing: 6) {
                                    if r.dup { Text(dupLabel).fontWeight(.semibold).foregroundStyle(Color.orange).fixedSize() }
                                    Text(r.task.note).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Abrir «\(r.task.title)» (nota «\(r.task.note)»)")
                }
            }
        }
    }
}

/// Tasks plugin recurrence rules that Faena can repeat on completion.
enum Recurrence {
    static let presets: [(label: String, rule: String)] = [
        (tr("Cada día"), "every day"),
        (tr("Cada semana"), "every week"),
        (tr("Cada 2 semanas"), "every 2 weeks"),
        (tr("Cada mes"), "every month"),
        (tr("Cada 3 meses"), "every 3 months"),
        (tr("Cada año"), "every year"),
        (tr("Cada semana después de hacerla"), "every week when done"),
        (tr("Cada mes después de hacerla"), "every month when done"),
    ]

    static func label(_ rule: String) -> String {
        presets.first { $0.rule == rule.lowercased() }?.label ?? rule
    }
}

/// Pick a date (when, deadline) or date and time (reminder).
struct DatePickSheet: View {
    let kind: TaskCard.Picking
    let task: TaskItem
    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date()

    var body: some View {
        NavigationStack {
            Form {
                DatePicker(kind == .reminder ? "Fecha y hora" : "Fecha", selection: $date,
                           displayedComponents: kind == .reminder ? [.date, .hourAndMinute] : [.date])
                    .datePickerStyle(.graphical)
                    .environment(\.locale, AppLanguage.locale)
            }
            .formStyle(.grouped)
            .navigationTitle(kind == .when ? "Cuándo" : kind == .deadline ? "Fecha límite" : "Recordatorio")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        switch kind {
                        case .when: store.setWhen(task, Day.string(date))
                        case .deadline: store.apply(task, TaskChanges(due: .set(Day.string(date))))
                        case .reminder: store.apply(task, TaskChanges(reminder: .set(Day.dateTimeString(date))))
                        }
                        dismiss()
                    }
                }
            }
            .onAppear {
                switch kind {
                case .when: date = task.whenDate.flatMap(Day.date) ?? Date()
                case .deadline: date = task.due.flatMap(Day.date) ?? Date()
                case .reminder: date = task.reminder.flatMap(Day.dateTime) ?? Calendar.current.date(byAdding: .hour, value: 1, to: Date())!
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 340, minHeight: 420)
        #endif
    }
}

/// Move the task to an area or project (to its note) or to any vault note.
struct MoveSheet: View {
    let task: TaskItem
    /// Other tasks that move with this one (multiple selection).
    var others: [TaskItem] = []
    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var other: NodeLink?

    var body: some View {
        List {
            Section("Áreas y proyectos") {
                let targets = store.structure.flattened.filter { $0.completed == nil && $0.link?.type == .note && $0.path != nil }
                if targets.isEmpty {
                    Text("Aún no hay áreas ni proyectos con nota. Créalos con «+ Nueva lista».").foregroundStyle(.secondary)
                }
                ForEach(targets) { n in
                    Button {
                        go(n.path!)
                    } label: {
                        Label { Text(n.name) } icon: { NodeIcon(node: n) }
                            .padding(.leading, CGFloat(n.depth) * 14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(n.path == task.path)
                }
            }
            Section {
                NavigationLink("Otra nota…") { NotePicker(selection: $other) }
            }
        }
        .navigationTitle(others.isEmpty ? "Mover «\(task.title)»" : "Mover \(others.count + 1) tareas")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } } }
        .onChange(of: other) { _, link in
            if let link, link.type == .note { go(link.target + ".md") }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 420)
        #endif
    }

    private func go(_ path: String) {
        let list = ([task] + others).sorted { ($0.path, $0.line) > ($1.path, $1.line) }
        Task { for t in list { await store.move(t, to: path) } }
        dismiss()
    }
}

/// 10 lines of the note above and below the task. The task line is highlighted.
struct NoteContextView: View {
    struct Row { var n: Int; var text: String }
    enum Content {
        case loading
        case failed(String)
        case lines([Row], focus: Int)
    }

    static let radius = 10

    /// Finds the task line (by its text, near `line`; otherwise `line`) and cuts around it.
    static func slice(_ text: String, task: TaskItem) -> Content {
        let all = text.components(separatedBy: "\n")
        guard !all.isEmpty else { return .failed(tr("La nota está vacía")) }
        let guess = min(max(task.line - 1, 0), all.count - 1)
        let raw = task.raw.trimmingCharacters(in: .whitespaces)
        let found = all.indices
            .filter { all[$0].trimmingCharacters(in: .whitespaces) == raw }
            .min { abs($0 - guess) < abs($1 - guess) }
        let idx = found ?? guess
        let lo = max(0, idx - radius), hi = min(all.count - 1, idx + radius)
        return .lines((lo...hi).map { Row(n: $0 + 1, text: all[$0]) }, focus: idx + 1)
    }

    var state: Content
    var taskLine: Int

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, alignment: .leading)
            case .failed(let msg):
                Text(msg).textRole(.meta).foregroundStyle(.secondary)
            case .lines(let rows, let focus):
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(rows, id: \.n) { row in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(row.n)")
                                .textRole(.meta).monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 34, alignment: .trailing)
                            Text(row.text.isEmpty ? " " : row.text)
                                .textRole(.title)
                                .fontWeight(row.n == focus ? .semibold : .regular)
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 1).padding(.horizontal, 6)
                        .background(row.n == focus ? Theme.blue.opacity(0.18) : .clear,
                                    in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .textSelection(.enabled)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.2)))
    }
}
