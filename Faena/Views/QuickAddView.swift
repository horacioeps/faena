import SwiftUI

/// Create a task: it goes to today's daily note (or to the inbox note if that doesn't exist yet).
struct QuickAddView: View {
    /// Open area or project: the task goes to its note.
    var target: StructureNode? = nil
    /// In the Mac's quick entry (floating panel), close the panel.
    var onClose: (() -> Void)? = nil
    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var when: String?
    @State private var due: String?
    @State private var priority: Priority?
    @State private var tags: [String] = []
    @State private var saving = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                TextField("Nueva tarea", text: $text, axis: .vertical)
                    .focused($focused)
                    .font(.title3)
                    .onSubmit(save)

                Section("Cuándo") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            option(tr("Hoy"), Day.today)
                            option(tr("Mañana"), Day.offset(1))
                            option(tr("Finde"), Day.weekend)
                            option(tr("Lunes"), Day.nextWeek)
                        }
                    }
                }

                Section("Etiquetas") {
                    TagPicker(selected: tags, available: store.filterTags) { tag, on in
                        if on { tags.append(tag) } else { tags.removeAll { $0 == tag } }
                    }
                }

                Section {
                    Picker("Prioridad", selection: $priority) {
                        Text("Ninguna").tag(Priority?.none)
                        ForEach(Priority.allCases) { p in Text("\(p.emoji) \(p.label)").tag(Priority?.some(p)) }
                    }
                    Toggle("Fecha límite", isOn: Binding(get: { due != nil }, set: { due = $0 ? Day.offset(1) : nil }))
                    if let d = due.flatMap(Day.date) {
                        DatePicker("📅 Vence", selection: Binding(get: { d }, set: { due = Day.string($0) }), displayedComponents: .date)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(target.map { "Nueva tarea en \($0.name)" } ?? "Nueva tarea")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { close() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Añadir", action: save)
                        .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty || saving)
                }
            }
            .onAppear {
                focused = true
                // If you're filtering by a tag or a priority, the new task gets it.
                if let tag = store.tagFilter, tag != TaskStore.untagged { tags = [tag] }
                if store.priorityFilter.count == 1 { priority = store.priorityFilter.first }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    private func option(_ title: String, _ day: String) -> some View {
        let selected = when == day
        return Button(title) { when = selected ? nil : day }
            .buttonStyle(.bordered)
            .tint(selected ? .accentColor : .secondary)
    }

    private func save() {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !saving else { return }
        for tag in tags where !t.localizedCaseInsensitiveContains("#\(tag)") { t += " #\(tag)" }
        saving = true
        Task {
            if await store.create(text: t, start: when, due: due, priority: priority, path: target?.path) { close() }
            saving = false
        }
    }
}
