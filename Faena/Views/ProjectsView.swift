import SwiftUI

/// «Proyectos»: the notes with open tasks, worked out on their own. Pinned first, then those with something new and,
/// folded, the stalled ones.
struct ProjectsView: View {
    @Binding var selection: Destination?
    @Environment(TaskStore.self) private var store
    @AppStorage("proyectos.plegados") private var foldedRaw = "parados,ocultos"
    @AppStorage("proyectos.carpeta") private var folder = ""
    @State private var search = ""
    @State private var renaming: ProjectInfo?
    @State private var newName = ""
    @State private var picking = false
    @State private var picked: NodeLink?

    private struct Block { var id: String; var title: String; var projects: [ProjectInfo] }

    private var query: String { search.trimmingCharacters(in: .whitespaces) }
    private var folded: Set<String> { Set(foldedRaw.split(separator: ",").map(String.init)) }

    /// While searching everything is open: a match inside a folded section would not be seen.
    private func isOpen(_ id: String) -> Bool { !query.isEmpty || !folded.contains(id) }

    private func blocks(_ b: ProjectBoard, _ folder: String) -> [Block] {
        func visible(_ list: [ProjectInfo]) -> [ProjectInfo] {
            list.filter { (folder.isEmpty || $0.folder == folder)
                && (query.isEmpty || $0.name.localizedStandardContains(query) || $0.path.localizedStandardContains(query)) }
        }
        return [Block(id: "fijados", title: tr("Fijados"), projects: visible(b.pinned)),
                Block(id: "activos", title: tr("Con algo nuevo en 3 meses"), projects: visible(b.active)),
                Block(id: "parados", title: tr("Parados"), projects: visible(b.stalled)),
                Block(id: "ocultos", title: tr("Ocultos"), projects: visible(b.hidden))].filter { !$0.projects.isEmpty }
    }

    var body: some View {
        let board = store.projectBoard
        let folders = Dictionary(grouping: board.all, by: \.folder).sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.map(\.key)
        let chosen = folders.contains(folder) ? folder : ""   // the folder may no longer have projects
        let blocks = blocks(board, chosen)
        List {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "folder.fill").foregroundStyle(Theme.blue).textRole(.listTitle, weight: .semibold)
                Text("Proyectos").textRole(.listTitle)
                Spacer(minLength: 0)
                Button { picking = true } label: { Label("Fijar una nota…", systemImage: "pin").textRole(.meta).foregroundStyle(Theme.blue) }
                    .buttonStyle(.plain)
                    .help("Tener arriba cualquier nota de Obsidian, aunque tenga pocas tareas")
            }
            .listRowSeparator(.hidden)

            FlowLayout(spacing: 6) {
                chip(tr("Todo"), "", chosen)
                ForEach(folders, id: \.self) { chip($0, $0, chosen) }
                FoldButtons(tree: FoldTree(nodes: query.isEmpty ? blocks.map { FoldNode(id: $0.id) } : [], isOpen: isOpen)) { c in
                    foldedRaw = folded.subtracting(c.open).union(c.close).sorted().joined(separator: ",")
                }
            }
            .listRowSeparator(.hidden)

            ForEach(blocks, id: \.id) { b in
                header(b)
                if isOpen(b.id) { ForEach(b.projects) { row($0, hidden: b.id == "ocultos") } }
            }
            if blocks.isEmpty {
                Text(query.isEmpty ? tr("Aún no hay proyectos: salen solos cuando una nota tiene 3 tareas abiertas o más.") : tr("Sin resultados"))
                    .textRole(.meta).foregroundStyle(.secondary).listRowSeparator(.hidden)
            }
            if query.isEmpty, chosen.isEmpty, !board.orphans.isEmpty {
                Button { selection = .project("") } label: {
                    line(icon: "tray", name: tr("Sin proyecto"), detail: tr("Tareas de notas diarias y de Inbox que no encajan en ninguno"),
                         count: board.orphans.count, loose: 0)
                }
                .buttonStyle(.plain)
                .padding(.top, 14)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .searchable(text: $search, prompt: "Buscar un proyecto")
        .refreshable { await store.refresh() }
        .navigationTitle("Proyectos")
        #if os(macOS)
        .toolbar(removing: .title)
        #else
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .alert("Cambiar el nombre", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Nombre", text: $newName)
            Button("Guardar") {
                if let p = renaming { Task { await store.setProject(p.path, name: newName) } }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Solo cambia en Faena: la nota de Obsidian sigue igual. Vacío: el nombre de la nota.")
        }
        .sheet(isPresented: $picking) {
            NavigationStack {
                NotePicker(selection: $picked)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { picking = false } } }
            }
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 440)
            #endif
        }
        .onChange(of: picked) { _, link in
            guard let link else { return }
            picking = false
            picked = nil
            if link.type == .note {
                Task { await store.setProject(link.target.hasSuffix(".md") ? link.target : link.target + ".md", pinned: true) }
            } else {
                store.message = tr("Un proyecto es una nota: elige una nota, no una carpeta.")
            }
        }
    }

    private func chip(_ title: String, _ value: String, _ chosen: String) -> some View {
        Button { folder = value } label: {
            Text(title).textRole(.pill, weight: .medium)
                .foregroundStyle(chosen == value ? Color.white : .primary)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(chosen == value ? Theme.blue : Color.secondary.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }

    private func header(_ b: Block) -> some View {
        Button {
            withAnimation(.snappy) { foldedRaw = folded.symmetricDifference([b.id]).sorted().joined(separator: ",") }
        } label: {
            HStack(spacing: 8) {
                Text(b.title).textRole(.title, weight: .bold)
                Text("\(b.projects.count)").textRole(.meta).foregroundStyle(.secondary).monospacedDigit()
                FoldChevron(open: isOpen(b.id)).textRole(.meta)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 14)
        .listRowSeparator(.hidden)
    }

    private func row(_ p: ProjectInfo, hidden: Bool) -> some View {
        Button { selection = .project(p.path) } label: {
            line(icon: "doc.text", name: p.name, detail: p.parentFolder, count: p.open, loose: p.loose)
        }
        .buttonStyle(.plain)
        .listRowSeparator(.hidden)
        .contextMenu {
            ProjectMenuItems(path: p.path, selection: $selection) { newName = p.name; renaming = p }
        }
    }

    private func line(icon: String, name: String, detail: String, count: Int, loose: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(.secondary).textRole(.title)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).textRole(.title, weight: .medium)
                if !detail.isEmpty { Text(detail).textRole(.meta).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            if loose > 0 {
                Text("+\(loose)").textRole(.meta).foregroundStyle(Theme.blue).monospacedDigit()
                    .help("Tareas de notas diarias y de Inbox que la IA propone para este proyecto")
            }
            Text("\(count)").textRole(.meta).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

/// Actions on a project, in the list and in its header.
struct ProjectMenuItems: View {
    let path: String
    @Binding var selection: Destination?
    var rename: (() -> Void)?
    @Environment(TaskStore.self) private var store

    var body: some View {
        let pinned = store.projectPrefs.pinned.contains(path), hidden = store.projectPrefs.hidden.contains(path)
        Button(pinned ? "Dejar de fijar" : "Fijar arriba", systemImage: pinned ? "pin.slash" : "pin") {
            Task { await store.setProject(path, pinned: !pinned) }
        }
        if let rename { Button("Cambiar el nombre…", systemImage: "pencil", action: rename) }
        Button(hidden ? "Volver a mostrar" : "Ocultar", systemImage: hidden ? "eye" : "eye.slash") {
            Task { await store.setProject(path, hidden: !hidden) }
        }
        OpenNoteButton(path: path)
        // Only those in the note of areas and projects have a deadline and a review date.
        if let n = store.structure.flattened.first(where: { $0.path == path && $0.link?.type == .note }) {
            Divider()
            Menu("Revisar…", systemImage: "binoculars") { ReviewMenuItems(node: n) }
            Button(n.paused == true ? "Relanzar" : "Parar (en revisión)", systemImage: "pause.circle") {
                Task { await store.setPaused(n, n.paused != true) }
            }
            Button("Fecha límite, completar…", systemImage: "flag") { selection = .node(n.key) }
        }
    }
}

/// Top of a project: the way back, its name and its note.
struct ProjectHeader: View {
    let path: String
    let title: String
    @Binding var selection: Destination?
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { selection = .projects } label: {
                Label("Proyectos", systemImage: "chevron.left").textRole(.meta, weight: .medium).foregroundStyle(Theme.blue)
            }
            .buttonStyle(.plain)
            HStack(spacing: 10) {
                Image(systemName: path.isEmpty ? "tray" : "doc.text").foregroundStyle(Theme.blue).textRole(.listTitle, weight: .semibold)
                Text(title).textRole(.listTitle)
                if !path.isEmpty {
                    Menu { ProjectMenuItems(path: path, selection: $selection) } label: {
                        ToolIcon("ellipsis").foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
                Spacer(minLength: 0)
            }
            if !path.isEmpty {
                Button { openURL(ObsidianLink.url(file: path)) } label: {
                    Label((path as NSString).deletingPathExtension, systemImage: "arrow.up.forward.app")
                        .textRole(.meta).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Abrir en Obsidian")
            }
        }
        .padding(.bottom, 2)
    }
}
