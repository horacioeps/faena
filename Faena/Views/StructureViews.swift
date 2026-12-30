import SwiftUI

/// What is selected in the sidebar: a fixed list or an area/project.
enum Destination: Hashable {
    case list(SmartList)
    case node(String)  // area or project key
    case projects      // the notes with open tasks
    case project(String)  // one of them, by its path; empty = loose tasks without a project
    case daily         // blocks from the latest daily notes
    case diary         // blocks from the «Investigación diaria» note
    case bookmarks     // unprocessed X and LinkedIn bookmarks
    case whatNow       // What do I do now?
    case review        // projects to review, stalled ones and Someday
    case board         // tasks by state, in columns
    case dayPlan       // the plan of the day, with times
    case notifications(String)   // notices for a topic from your scripts
}

extension Destination {
    /// Name under which a list keeps its columns. All the projects share theirs, and so do all the areas.
    var viewKey: String {
        switch self {
        case .list(let l): l.rawValue
        case .project: "project"
        case .node: "node"
        default: "general"
        }
    }
}

extension Destination {
    /// Short name of the page, to come back to it after a restart. `init(key:)` reads it.
    var key: String {
        switch self {
        case .list(let l): l.rawValue
        case .node(let k): "nodo:" + k
        case .projects: "proyectos"
        case .project(let path): "proyecto:" + path
        case .daily: "diarias"
        case .diary: "investigacion"
        case .bookmarks: "marcadores"
        case .whatNow: "ahora"
        case .review: "revision"
        case .board: "tablero"
        case .dayPlan: "plan"
        case .notifications(let topic): "notif:" + topic
        }
    }

    init?(key: String) {
        func rest(_ prefix: String) -> String? { key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : nil }
        if let l = SmartList(rawValue: key) { self = .list(l); return }
        if let k = rest("nodo:") { self = .node(k); return }
        if let path = rest("proyecto:") { self = .project(path); return }
        if let topic = rest("notif:") { self = .notifications(topic); return }
        let pages: [Destination] = [.projects, .daily, .diary, .bookmarks, .whatNow, .review, .board, .dayPlan]
        if let d = pages.first(where: { $0.key == key }) { self = d; return }
        return nil
    }
}

extension EnvironmentValues {
    /// The list being shown (`Destination.viewKey`) and its columns, already fitted to the window.
    @Entry var viewKey = "general"
    @Entry var columnLayout = ColumnLayout.standard
}

extension StructureNode {
    /// The node and everything under it, in order.
    static func subtree(_ n: StructureNode) -> [StructureNode] {
        guard n.completed == nil else { return [] }   // completed ones go to the Logbook
        return [n] + n.children.flatMap(subtree)
    }
}

/// Area icon (cube) or project icon (circle with progress, as in Things).
struct NodeIcon: View {
    let node: StructureNode

    var body: some View {
        if node.isArea {
            Image(systemName: "cube").foregroundStyle(.secondary)
        } else {
            ProgressPie(progress: node.progress, tint: node.path == nil ? .secondary : Theme.blue)
        }
    }
}

struct ProgressPie: View {
    let progress: Double
    var tint: Color = Theme.blue

    var body: some View {
        Image(systemName: "circle")
            .hidden()
            .overlay {
                ZStack {
                    Circle().strokeBorder(tint.opacity(0.7), lineWidth: 1.5)
                    PieSlice(fraction: progress).fill(tint.opacity(0.7)).padding(3)
                }
            }
    }
}

private struct PieSlice: Shape {
    var fraction: Double

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard fraction > 0 else { return p }
        let c = CGPoint(x: rect.midX, y: rect.midY)
        p.move(to: c)
        p.addArc(center: c, radius: min(rect.width, rect.height) / 2, startAngle: .degrees(-90),
                 endAngle: .degrees(-90 + 360 * min(fraction, 1)), clockwise: false)
        p.closeSubpath()
        return p
    }
}

struct OpenNoteButton: View {
    let path: String
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Abrir la nota en Obsidian", systemImage: "arrow.up.forward.app") {
            openURL(ObsidianLink.url(file: path))
        }
    }
}

// MARK: - Area and project editor

struct NodeEditor: View {
    enum Mode: Identifiable, Hashable {
        case new(parent: String?)   // nil = new area
        case edit(String)
        var id: Self { self }
    }

    let mode: Mode
    /// Called on save with the new key (to open the area or project).
    var onSave: (String?) -> Void = { _ in }

    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isArea = true
    @State private var parent: String?
    @State private var link: NodeLink?
    @State private var deadline: String?
    @State private var loaded = false
    @State private var saving = false

    private var original: StructureNode? {
        if case .edit(let key) = mode { return store.structure.node(key) }
        return nil
    }

    /// Where a project can go: any area or project that is neither itself nor under it.
    private var parentOptions: [StructureNode] {
        store.structure.flattened.filter { n in
            guard let original else { return true }
            return !store.structure.isDescendant(n.key, of: original.key)
        }
    }

    var body: some View {
        Form {
            Section {
                TextField("Nombre", text: $name)
                    .textRole(.title, weight: .medium)
                Picker("Tipo", selection: $isArea) {
                    Text("Área").tag(true)
                    Text("Proyecto").tag(false)
                }
                .pickerStyle(.segmented)
                .disabled(!store.structure.items.contains { $0.key != original?.key } && original?.isArea != false)
                if !isArea {
                    Picker("Dentro de", selection: $parent) {
                        ForEach(parentOptions) { n in
                            Text(String(repeating: "   ", count: n.depth) + n.name).tag(String?.some(n.key))
                        }
                    }
                }
            } footer: {
                Text(isArea ? "Un área agrupa proyectos (Work, Personal, Docencia…)." :
                        "Un proyecto puede ir dentro de un área o dentro de otro proyecto (subproyecto).")
            }

            Section {
                NavigationLink {
                    NotePicker(selection: $link, suggestion: name)
                } label: {
                    LabeledContent("Nota o carpeta", value: link?.label ?? tr("Ninguna"))
                }
                if link != nil {
                    Button("Quitar la nota", role: .destructive) { link = nil }
                }
            } header: {
                Text("En Obsidian")
            } footer: {
                Text("Las tareas de esa nota (o de las notas de esa carpeta) son las de este \(isArea ? tr("área") : tr("proyecto")). Con el botón + dentro del \(isArea ? tr("área") : tr("proyecto")), la tarea nueva va a esa nota.")
            }

            Section("Fecha límite") {
                Toggle("📅 Fecha límite", isOn: Binding(get: { deadline != nil }, set: { deadline = $0 ? Day.offset(7) : nil }))
                if let d = deadline.flatMap(Day.date) {
                    DatePicker("Vence", selection: Binding(get: { d }, set: { deadline = Day.string($0) }), displayedComponents: .date)
                        .environment(\.locale, AppLanguage.locale)
                }
            }

            Section {
                Text("Todo se guarda en la nota «\(store.structure.file)» del vault. También puedes editarla a mano en Obsidian.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(original == nil ? (isArea ? "Nueva área" : "Nuevo proyecto") : "Editar")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Guardar") { Task { await save() } }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || saving || (!isArea && parent == nil))
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        switch mode {
        case .new(let p):
            isArea = p == nil
            parent = p ?? store.structure.items.first?.key
        case .edit:
            guard let o = original else { return }
            name = o.name
            isArea = o.isArea
            link = o.link
            deadline = o.deadline
            parent = store.structure.parentKey(of: o.key) ?? store.structure.items.first { $0.key != o.key }?.key
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let clean = name.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " · ", with: " - ")
        var s = store.structure
        var node = original ?? StructureNode(name: clean)
        node.name = clean
        node.link = link
        node.deadline = deadline
        let newParent = isArea ? nil : parent
        if let o = original, store.structure.parentKey(of: o.key) == newParent {
            s = s.replacing(o.key, with: node)            // same place: it keeps its position
        } else {
            if let o = original { s = s.removing(o.key).0 }
            s = s.inserting(node, under: newParent)
        }
        if await store.saveStructure(s) {
            let key = (newParent.map { $0 + "/" } ?? "") + clean
            onSave(store.structure.node(key) != nil ? key : nil)
            dismiss()
        }
    }
}

/// Search for vault notes and folders.
struct NotePicker: View {
    @Binding var selection: NodeLink?
    var suggestion = ""
    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var withTasks: Set<String> { Set(store.tasks.map(\.path)) }

    private var folders: [String] {
        guard let list = store.noteList else { return [] }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return Array(list.folders.filter { $0.localizedStandardContains(q) }.prefix(15))
    }

    private var notes: [String] {
        guard let list = store.noteList else { return [] }
        let q = query.trimmingCharacters(in: .whitespaces)
        let hits = q.isEmpty ? list.notes.filter { withTasks.contains($0) } : list.notes.filter { $0.localizedStandardContains(q) }
        // Notes with open tasks and those with shorter names come first.
        return Array(hits.sorted { a, b in
            (withTasks.contains(a) ? 0 : 1, a.count) < (withTasks.contains(b) ? 0 : 1, b.count)
        }.prefix(80))
    }

    var body: some View {
        List {
            if store.noteList == nil {
                HStack { ProgressView().controlSize(.small); Text("Cargando las notas del vault…") }
            }
            if !folders.isEmpty {
                Section("Carpetas") {
                    ForEach(folders, id: \.self) { f in
                        row(title: "📁 " + (f as NSString).lastPathComponent, subtitle: f) {
                            selection = NodeLink(type: .folder, target: f)
                        }
                    }
                }
            }
            Section(query.isEmpty ? "Notas con tareas" : "Notas") {
                ForEach(notes, id: \.self) { n in
                    let name = ((n as NSString).lastPathComponent as NSString).deletingPathExtension
                    row(title: name, subtitle: (n as NSString).deletingLastPathComponent) {
                        selection = NodeLink(type: .note, target: String(n.dropLast(3)))
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Buscar nota o carpeta")
        .navigationTitle("Nota o carpeta")
        .task {
            if query.isEmpty { query = suggestion }
            await store.loadNotes()
        }
    }

    private func row(title: String, subtitle: String, pick: @escaping () -> Void) -> some View {
        Button {
            pick()
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
