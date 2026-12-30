import SwiftUI

/// Task detail. Every change is written to the note's line (server → vault → Obsidian).
struct TaskDetailView: View {
    let taskID: String
    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var text = ""
    @State private var loaded = false
    /// Text as it was on opening or at the last save: it's only sent if the user changed it.
    @State private var baseText = ""
    @State private var notes = ""
    @State private var baseNotes = ""
    @State private var newTag = ""

    var body: some View {
        if let t = store.task(id: taskID) {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        CheckBox(status: t.status, priority: t.priority) { store.toggleComplete(t) }
                            .padding(.top, 4)
                        TextField("Tarea", text: $text, axis: .vertical)
                            .textRole(.title, weight: .medium)
                            .onSubmit { saveText() }
                    }
                    Button { openURL(ObsidianLink.url(for: t)) } label: {
                        Label("Abrir «\(t.note)» en Obsidian", systemImage: "doc.text")
                    }
                    CodeLine(task: t)
                    ForEach(t.otherLinks) { link in
                        Button { openURL(link.url) } label: {
                            Label(link.title, systemImage: link.isObsidian ? "arrow.up.forward.app" : "link")
                                .lineLimit(1)
                        }
                    }
                }

                Section("Etiquetas") {
                    TagPicker(selected: t.tags, available: store.filterTags) { tag, on in
                        saveText()
                        store.setTag(t, tag, on: on)
                    }
                    HStack {
                        TextField("Otra etiqueta", text: $newTag)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                            .onSubmit { addNewTag(t) }
                        Button("Añadir") { addNewTag(t) }
                            .disabled(cleanTag(newTag).isEmpty)
                    }
                }

                Section("Notas") {
                    TextField("Notas (líneas con sangría debajo de la tarea)", text: $notes, axis: .vertical)
                        .lineLimit(3...12)
                }

                Section("Fechas") {
                    DateRow(title: tr("🛫 Inicio"), value: t.start) { store.apply(t, TaskChanges(start: $0.map { .set($0) } ?? .clear)) }
                    DateRow(title: tr("⏳ Programada"), value: t.scheduled) { store.apply(t, TaskChanges(scheduled: $0.map { .set($0) } ?? .clear)) }
                    DateRow(title: "📅 Vence", value: t.due) { store.apply(t, TaskChanges(due: $0.map { .set($0) } ?? .clear)) }
                    Toggle("⏰ Recordatorio", isOn: Binding(get: { t.reminder != nil }, set: { on in
                        store.apply(t, TaskChanges(reminder: on ? .set(Day.dateTimeString(Calendar.current.date(byAdding: .hour, value: 1, to: Date())!)) : .clear))
                    }))
                    if let r = t.reminder, let d = Day.dateTime(r) {
                        DatePicker("Avisar", selection: Binding(get: { d }, set: { store.apply(t, TaskChanges(reminder: .set(Day.dateTimeString($0)))) }))
                            .environment(\.locale, AppLanguage.locale)
                    }
                    Picker("🔁 Repetir", selection: Binding(get: { t.recurrence ?? "" }, set: { v in
                        store.apply(t, TaskChanges(recurrence: v.isEmpty ? .clear : .set(v)))
                    })) {
                        Text("No").tag("")
                        ForEach(Recurrence.presets, id: \.rule) { Text($0.label).tag($0.rule) }
                        if let r = t.recurrence, !Recurrence.presets.contains(where: { $0.rule == r }) { Text(r).tag(r) }
                    }
                }

                Section("Prioridad") {
                    Picker("Prioridad", selection: Binding(get: { t.priority }, set: { store.setPriority(t, $0) })) {
                        Text("Ninguna").tag(Priority?.none)
                        ForEach(Priority.allCases) { p in
                            Text("\(p.emoji) \(p.label)").tag(Priority?.some(p))
                        }
                    }
                    .pickerStyle(.menu)
                }

                if !store.children(of: t).isEmpty {
                    Section("Subtareas") {
                        ForEach(store.children(of: t)) { c in
                            TaskRow(task: c, showNote: false)
                        }
                    }
                }

                Section("En Obsidian") {
                    LabeledContent("Nota", value: t.note)
                    if let h = t.heading { LabeledContent("Sección", value: h) }
                    LabeledContent("Carpeta", value: t.folder)
                    if let c = t.addedLabel(today: store.today) { LabeledContent("➕ Creada", value: c) }
                    Text(t.raw.trimmingCharacters(in: .whitespaces))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Tarea")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { saveText(); dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .onAppear {
                if !loaded { text = t.text; baseText = t.text; notes = t.notes ?? ""; baseNotes = notes; loaded = true }
            }
            // If the line changes elsewhere (a tag, Obsidian) and you're not editing it, it updates.
            .onChange(of: t.text) { _, new in
                if text == baseText { text = new; baseText = new }
            }
            // Swiping down to close (or Esc) also saves the text.
            .onDisappear { saveText() }
        } else {
            ContentUnavailableView("La tarea ya no está", systemImage: "questionmark.circle",
                                   description: Text("Se borró o cambió en Obsidian. Recarga la lista."))
        }
    }

    private func saveText() {
        guard loaded, let t = store.task(id: taskID) else { return }
        var c = TaskChanges()
        if notes != baseNotes, notes != (t.notes ?? "") { c.notes = notes }
        baseNotes = notes
        if text != baseText {
            let new = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            if !new.isEmpty, new != t.text { c.text = new }
        }
        baseText = text
        if c.text != nil || c.notes != nil { store.apply(t, c) }
    }

    private func cleanTag(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .replacingOccurrences(of: " ", with: "-")
    }

    private func addNewTag(_ t: TaskItem) {
        let tag = cleanTag(newTag)
        guard !tag.isEmpty else { return }
        saveText()
        store.setTag(t, tag, on: true)
        newTag = ""
    }
}

/// Pills to add or remove tags: those from the filters and those the task already has.
struct TagPicker: View {
    let selected: [String]
    let available: [String]
    let toggle: (String, Bool) -> Void

    var body: some View {
        let lower = Set(selected.map { $0.lowercased() })
        let extra = selected.filter { tag in !available.contains { $0.lowercased() == tag.lowercased() } }
        FlowLayout(spacing: 6) {
            ForEach(available + extra, id: \.self) { tag in
                let on = lower.contains(tag.lowercased())
                Button { toggle(tag, !on) } label: { Pill(text: "#\(tag)", selected: on, tint: .primary.opacity(0.75)) }
                    .buttonStyle(.plain)
            }
        }
    }
}

/// Lays out the views in rows and wraps when they don't fit.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ maxWidth: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for (i, v) in subviews.enumerated() {
            let s = v.sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + s.width > maxWidth {
                rows.append(Row())
            }
            var r = rows[rows.count - 1]
            r.width += (r.items.isEmpty ? 0 : spacing) + s.width
            r.height = max(r.height, s.height)
            r.items.append(i)
            rows[rows.count - 1] = r
        }
        return rows
    }
}

/// Icon and text side by side. Inside a `FlowLayout`, iOS reduces a plain `Label` to its icon and gives it a wrong height.
struct SideBySideLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) { configuration.icon; configuration.title }.fixedSize()
    }
}

/// Date row with a toggle: off = no date in the line.
private struct DateRow: View {
    let title: String
    let value: String?
    let onChange: (String?) -> Void

    var body: some View {
        let isOn = Binding(get: { value != nil }, set: { onChange($0 ? Day.today : nil) })
        Toggle(title, isOn: isOn)
        if let value, let d = Day.date(value) {
            DatePicker(selection: Binding(get: { d }, set: { onChange(Day.string($0)) }), displayedComponents: .date) {
                Text(Day.label(value)).foregroundStyle(.secondary)
            }
            .environment(\.locale, AppLanguage.locale)
        }
    }
}
