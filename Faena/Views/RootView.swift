import SwiftUI

struct RootView: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: Destination? = RootView.initialSelection

    /// In DEBUG, FAENA_OPEN=«area or project key» opens that view at launch (for test screenshots).
    private static var initialSelection: Destination? {
        #if DEBUG
        if let key = ProcessInfo.processInfo.environment["FAENA_OPEN"] {
            if key == "barra" { return nil }  // iPhone: the sidebar, with no list open
            if let list = SmartList(rawValue: key) { return .list(list) }
            if key == "marcadores" { return .bookmarks }
            if key.hasPrefix("notif:") { return .notifications(String(key.dropFirst(6))) }
            if key == "diarias" { return .daily }
            if key == "investigacion" { return .diary }
            return .node(key)
        }
        #endif
        return .list(.today)
    }
    @State private var editing: NodeEditor.Mode?
    @State private var deleting: StructureNode?
    @State private var showingSettings = false
    @State private var showingAdd = false
    @AppStorage(FontScale.key) private var fontScale = 1.0
    /// Collapsed sidebar blocks (comma-separated keys; remembered). Keys: «listas», «procesar», «mas» and each area's
    /// key.
    @AppStorage("sidebar.plegados") private var foldedRaw = "mas"

    private func isFolded(_ key: String) -> Bool { foldedRaw.split(separator: ",").contains { $0 == key } }

    private func toggleFold(_ key: String) {
        var keys = foldedRaw.split(separator: ",").map(String.init)
        if let i = keys.firstIndex(of: key) { keys.remove(at: i) } else { keys.append(key) }
        withAnimation(.snappy) { foldedRaw = keys.joined(separator: ",") }
    }

    /// Arrow to fold or unfold a block. Always visible (the system one on Mac only shows on hover).
    private func foldChevron(_ key: String) -> some View {
        Image(systemName: isFolded(key) ? "chevron.right" : "chevron.down")
            .textRole(.meta, weight: .semibold)
            .foregroundStyle(.secondary)
            .frame(width: 28, height: 24)
            .contentShape(Rectangle())
            .onTapGesture { toggleFold(key) }
            .help(isFolded(key) ? "Desplegar" : "Plegar")
    }

    /// Block header: title and arrow; a click anywhere folds or unfolds it. It leaves a blank line above to separate the
    /// blocks.
    private func blockHeader(_ title: String, _ key: String) -> some View {
        HStack {
            Text(title).textRole(.meta, weight: .semibold).foregroundStyle(.secondary)
            Spacer()
            foldChevron(key)
        }
        .contentShape(Rectangle())
        .onTapGesture { toggleFold(key) }
        .padding(.top, 14)
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                // Three groups: the everyday lists, what needs processing and «Más» (collapsible).
                Section {
                    if !isFolded("listas") {
                        sidebarRow(.inbox)
                        ForEach([SmartList.today, .upcoming, .anytime, .someday]) { sidebarRow($0) }
                    }
                } header: { blockHeader(tr("Listas"), "listas") }
                Section {
                    if !isFolded("procesar") {
                    NavigationLink(value: Destination.daily) {
                        Label {
                            Text("Notas diarias").textRole(.sidebar)
                                .help("Los bloques de texto de las últimas 14 notas diarias: reescribirlos, convertirlos en tareas, llevarlos a otra nota o borrarlos")
                        } icon: {
                            Image(systemName: "note.text").foregroundStyle(.secondary).textRole(.sidebar)
                        }
                    }
                    NavigationLink(value: Destination.diary) {
                        Label {
                            HStack {
                                Text("Investigación diaria").textRole(.sidebar)
                                if store.diaryCount > 0 {
                                    Spacer()
                                    Text("\(store.diaryCount)").textRole(.meta).foregroundStyle(Theme.blue).monospacedDigit()
                                }
                            }
                            .help("Los bloques de la nota «Investigación diaria»: convertirlos en tareas, posponerlos, llevarlos a otra nota o borrarlos")
                        } icon: {
                            Image(systemName: "tray.full").foregroundStyle(.secondary).textRole(.sidebar)
                        }
                    }
                    NavigationLink(value: Destination.bookmarks) {
                        Label {
                            Text("Marcadores").textRole(.sidebar)
                                .help("Los marcadores de X y LinkedIn sin procesar: convertirlos en tareas, llevarlos a una nota o borrarlos")
                        } icon: {
                            Image(systemName: "bookmark").foregroundStyle(.secondary).textRole(.sidebar)
                        }
                    }
                    ForEach(store.notificationTopics, id: \.self) { topic in
                        NavigationLink(value: Destination.notifications(topic)) {
                            Label {
                                HStack {
                                    Text(topic).textRole(.sidebar)
                                    let n = store.notifications(topic).count
                                    if n > 0 {
                                        Spacer()
                                        Text("\(n)").textRole(.meta).foregroundStyle(Theme.blue).monospacedDigit()
                                    }
                                }
                                .help("Avisos de \(topic) sin revisar: elige lo que vale y descarta el resto")
                            } icon: {
                                Image(systemName: NotificationsView.icon(topic)).foregroundStyle(.secondary).textRole(.sidebar)
                            }
                        }
                    }
                    sidebarRow(.agents)
                    }
                } header: { blockHeader(tr("Procesar"), "procesar") }
                Section {
                    if !isFolded("mas") {
                    ForEach([SmartList.priority, .inProgress, .projects]) { sidebarRow($0) }
                    NavigationLink(value: Destination.whatNow) {
                        Label {
                            Text("¿Qué hago ahora?").textRole(.sidebar)
                                .help("Según tu energía, tu tiempo y dónde estás, la IA elige 3 tareas y dice por qué")
                        } icon: {
                            Image(systemName: "sparkle.magnifyingglass").foregroundStyle(.secondary).textRole(.sidebar)
                        }
                    }
                    NavigationLink(value: Destination.review) {
                        Label {
                            HStack {
                                Text("Revisión").textRole(.sidebar)
                                    .help("Proyectos por revisar, ocultos hasta su fecha y parados; y qué traer de Algún día")
                                if !store.reviewDue.isEmpty {
                                    Spacer()
                                    Text("\(store.reviewDue.count)").textRole(.meta).foregroundStyle(Theme.red).monospacedDigit()
                                }
                            }
                        } icon: {
                            Image(systemName: "binoculars.fill").foregroundStyle(.secondary).textRole(.sidebar)
                        }
                    }
                    sidebarRow(.logbook)
                    }
                } header: { blockHeader(tr("Más"), "mas") }
                // Areas and, under each one, its projects and subprojects. The area's arrow folds the block.
                ForEach(store.structure.items) { area in
                    Section {
                        ForEach(StructureNode.subtree(area).filter { n in
                            !store.hiddenNodes.contains { $0.key == n.key } && (n.key == area.key || !isFolded(area.key))
                        }) { node in nodeRow(node, foldKey: node.key == area.key ? area.key : nil) }
                    } header: { Color.clear.frame(height: 14) }
                }
            }
            .navigationTitle("Faena")
            #if os(macOS)
            .navigationSplitViewColumnWidth(min: 250, ideal: 260)
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                }
                #endif
            }
            .safeAreaInset(edge: .bottom) {
                // Opaque footer with a line above: if transparent, the areas show through behind it when scrolling.
                VStack(spacing: 0) {
                    Divider()
                    statusBar
                    newListBar
                }
                .background(footerBackground)
            }
        } detail: {
            Group {
            if selection == .daily {
                DailyNotesView(selection: $selection)
                    .id("daily")
            } else if selection == .diary {
                DailyNotesView(source: .diary, selection: $selection)
                    .id("diary")
            } else if selection == .bookmarks {
                DailyNotesView(source: .bookmarks, selection: $selection)
                    .id("bookmarks")
            } else if selection == .whatNow {
                WhatNowView(selection: $selection)
            } else if selection == .review {
                ReviewView(selection: $selection)
            } else if case .notifications(let topic) = selection {
                NotificationsView(topic: topic)
                    .id("notif-" + topic)
            } else if let selection {
                TaskListView(destination: selection, selection: $selection, newTask: { if store.isConfigured { showingAdd = true } })
                    .id(selection)
            } else {
                ContentUnavailableView("Elige una lista", systemImage: "sidebar.left")
            }
            }
        }
        // iOS: the + is in the bottom bar of each list (TaskListView). faena://notificaciones/<topic>, faena://hoy…
        .onOpenURL { url in
            guard url.scheme == "faena" else { return }
            let parts = ([url.host] + url.pathComponents.filter { $0 != "/" }).compactMap { $0?.removingPercentEncoding ?? $0 }
            switch parts.first?.lowercased() {
            case "notificaciones": selection = .notifications(parts.count > 1 ? parts[1] : store.notificationTopics.first ?? "")
            case "marcadores": selection = .bookmarks
            case "diarias": selection = .daily
            case "investigacion": selection = .diary
            default: if let l = parts.first.flatMap(SmartList.init(rawValue:)) { selection = .list(l) }
            }
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack { SettingsView() }
                .environment(\.fontScale, FontScale.clamp(fontScale))
        }
        .sheet(isPresented: $showingAdd) {
            QuickAddView(target: quickAddTarget)
                .presentationDetents([.medium, .large])
                .environment(\.fontScale, FontScale.clamp(fontScale))
        }
        .sheet(item: $editing) { mode in
            NavigationStack {
                NodeEditor(mode: mode) { newKey in if let newKey { selection = .node(newKey) } }
            }
            .environment(\.fontScale, FontScale.clamp(fontScale))
            #if os(macOS)
            .frame(minWidth: 460, minHeight: 420)
            #endif
        }
        .confirmationDialog("¿Quitar «\(deleting?.name ?? "")» de Faena?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Quitar", role: .destructive) {
                if let node = deleting {
                    if case .node(let k) = selection, store.structure.isDescendant(k, of: node.key) { selection = .list(.today) }
                    Task { await store.saveStructure(store.structure.removing(node.key).0) }
                }
                deleting = nil
            }
        } message: {
            Text("Se quita de la lista de áreas y proyectos con todo lo que cuelga de él. Las notas y las tareas de Obsidian no se tocan.")
        }
        .confirmationDialog("¿Borrar «\(store.deleteRequest?.title ?? "")» de la nota?",
                            isPresented: Binding(get: { store.deleteRequest != nil }, set: { if !$0 { store.deleteRequest = nil } }),
                            titleVisibility: .visible, presenting: store.deleteRequest) { t in
            let subs = store.descendants(of: t).count
            Button(subs > 0 ? "Borrar con sus \(subs) subtareas" : "Borrar de la nota", role: .destructive) {
                store.deleteRequest = nil
                Task { await store.delete(t) }
            }
        } message: { t in
            Text(deleteMessage(t))
        }
        .sheet(isPresented: Binding(get: { store.showingTrash }, set: { store.showingTrash = $0 })) {
            NavigationStack { TrashView(closable: true) }
                .environment(\.fontScale, FontScale.clamp(fontScale))
                #if os(macOS)
                .frame(minWidth: 520, minHeight: 440)
                #endif
        }
        .overlay(alignment: .bottom) {
            if let toast = store.toast {
                Text(toast)
                    .textRole(.meta, weight: .medium)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(.regularMaterial))
                    .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.2)))
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onTapGesture { store.toast = nil }
            }
        }
        .animation(.snappy, value: store.toast)
        .alert("Faena", isPresented: Binding(get: { store.message != nil && !(store.message?.hasPrefix(tr("Sin conexión")) ?? false) }, set: { if !$0 { store.message = nil } })) {
            Button("Vale", role: .cancel) { store.message = nil }
        } message: {
            Text(store.message ?? "")
        }
        .environment(\.fontScale, FontScale.clamp(fontScale))
        .task {
            if store.isConfigured { await store.refresh() } else { showingSettings = true }
        }
        // While the app is in the foreground, reloads every 2 min (configurable in Ajustes) to pick up what you change
        // in Obsidian. It also reloads on returning to the app and 2 s after each change. The server replies 304 if
        // nothing changed, so it costs very little.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await store.refresh(silent: true)
            while !Task.isCancelled {
                let seconds = AppSettings.refreshSeconds
                try? await Task.sleep(for: .seconds(seconds > 0 ? seconds : 60))
                if Task.isCancelled { break }
                if seconds > 0 { await store.refresh(silent: true) }
            }
        }
    }

    /// In an area or project with its own note, the + button creates the task in that note.
    private var quickAddTarget: StructureNode? {
        guard case .node(let key) = selection, let node = store.structure.node(key),
              node.link?.type == .note, node.path != nil else { return nil }
        return node
    }

    private func nodeRow(_ node: StructureNode, foldKey: String? = nil) -> some View {
        NavigationLink(value: Destination.node(node.key)) {
            Label {
                HStack(spacing: 6) {
                    Text(node.name)
                        .textRole(.sidebar, weight: node.isArea ? .bold : .medium)
                        .lineLimit(1)
                        .help(nodeHelp(node))
                    Spacer()
                    if let foldKey { foldChevron(foldKey) }
                }
            } icon: {
                NodeIcon(node: node).textRole(.sidebar)
            }
            .padding(.leading, CGFloat(max(node.depth - 1, 0)) * 14)
        }
        .contextMenu { nodeMenu(node) }
        .draggable("faena-node:" + node.key)
        .dropDestination(for: String.self) { items, _ in drop(items, on: .node(node.key)) }
    }

    /// Drop on the sidebar, as in Things: a task on Hoy, Algún día, Registro… or on a project (it moves to its note); a
    /// project on another (it becomes its child).
    private func drop(_ items: [String], on target: Destination) -> Bool {
        guard let item = items.first else { return false }
        if item.hasPrefix("faena-node:") {
            let key = String(item.dropFirst(11))
            guard case .node(let parent) = target, !store.structure.isDescendant(parent, of: key),
                  let (rest, moved) = Optional(store.structure.removing(key)), let moved else { return false }
            Task { await store.saveStructure(rest.inserting(moved, under: parent)) }
            return true
        }
        if item.hasPrefix("faena-block:") {
            // A block from a daily note dropped on an area or project: it goes to its note (at the end) or to a new note
            // in its folder.
            guard case .node(let key) = target, let n = store.structure.node(key), let b = store.block(id: String(item.dropFirst(12))),
                  let dest = store.target(for: n) else {
                store.message = tr("Suelta el bloque en un área o proyecto con nota o carpeta asociada.")
                return false
            }
            Task { await store.moveBlock(b, to: dest) }
            return true
        }
        guard item.hasPrefix("faena-task:"), let t = store.task(id: String(item.dropFirst(11))) else { return false }
        switch target {
        case .list(.today): store.setWhen(t, Day.today)
        case .list(.upcoming): store.setWhen(t, Day.offset(1))
        case .list(.anytime): store.setAnytime(t)
        case .list(.someday): store.setSomeday(t, true)
        case .list(.logbook): if t.isOpen { store.toggleComplete(t) }
        case .list(.inProgress): store.apply(t, TaskChanges(status: "/"))
        case .node(let key):
            guard let n = store.structure.node(key), n.link?.type == .note, let path = n.path else {
                store.message = tr("Ese área o proyecto no tiene una nota asociada: edítalo para elegirla.")
                return false
            }
            Task { await store.move(t, to: path) }
        default: return false
        }
        return true
    }

    private func nodeHelp(_ n: StructureNode) -> String {
        var s = n.isArea ? tr("Área «\(n.name)»") : tr("Proyecto «\(n.name)»")
        if let link = n.link { s += " · \(link.type == .note ? tr("nota") : tr("carpeta")) \(link.target)" } else { s += tr(" · sin nota asociada") }
        if !n.isArea, let o = n.open, let d = n.done { s += tr(" · \(d) hechas de \(o + d)") }
        return s + tr(". Clic derecho: editar, subir, bajar, quitar")
    }

    @ViewBuilder private func nodeMenu(_ node: StructureNode) -> some View {
        Button("Editar…", systemImage: "pencil") { editing = .edit(node.key) }
        Button(node.isArea ? "Nuevo proyecto en esta área…" : "Nuevo subproyecto…", systemImage: "plus") { editing = .new(parent: node.key) }
        if let path = node.path, node.link?.type == .note {
            OpenNoteButton(path: path)
        }
        if !node.isArea {
            Divider()
            Menu("Revisar…", systemImage: "binoculars") { ReviewMenuItems(node: node) }
            Button(node.paused == true ? "Relanzar" : "Parar (en revisión)", systemImage: "pause.circle") {
                let on = node.paused != true
                Task { await store.setPaused(node, on) }
            }
        }
        Divider()
        Button("Subir", systemImage: "arrow.up") { Task { await store.saveStructure(store.structure.moving(node.key, by: -1)) } }
        Button("Bajar", systemImage: "arrow.down") { Task { await store.saveStructure(store.structure.moving(node.key, by: 1)) } }
        Divider()
        Button("Quitar de Faena…", systemImage: "trash", role: .destructive) { deleting = node }
    }

    /// Bottom of the sidebar: «+ Nueva lista» and the version with its build date.
    private var footerBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemGroupedBackground)
        #endif
    }

    private var newListBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            newListRow
            Text(AppBuild.label)
                .textRole(.title)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
        }
    }

    /// «+ Nueva lista», as in Things.
    private var newListRow: some View {
        HStack {
            Menu {
                Button("Nueva área", systemImage: "cube") { editing = .new(parent: nil) }
                Button("Nuevo proyecto", systemImage: "circle.circle") { editing = .new(parent: store.structure.items.first?.key ?? "") }
                    .disabled(store.structure.items.isEmpty)
            } label: {
                Label("Nueva lista", systemImage: "plus").textRole(.sidebar).foregroundStyle(Theme.blue)
            }
            // Borderless button style: with .borderlessButton, the Mac uses its small font and ignores .textRole.
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            Spacer()
            #if os(macOS)
            SettingsLink { Image(systemName: "slider.horizontal.3").textRole(.sidebar) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Ajustes")
            #endif
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .disabled(!store.isConfigured)
    }

    private func sidebarRow(_ list: SmartList) -> some View {
        sidebarLink(list)
            .dropDestination(for: String.self) { items, _ in drop(items, on: .list(list)) }
    }

    private func sidebarLink(_ list: SmartList) -> some View {
        NavigationLink(value: Destination.list(list)) {
            Label {
                // No numbers: a clean sidebar.
                Text(list.title).textRole(.sidebar).help(list.explanation)
            } icon: {
                Image(systemName: list.icon).foregroundStyle(.secondary).textRole(.sidebar)
            }
        }
    }

    private var statusBar: some View {
        return VStack(spacing: 0) {
        if store.isFiltering {
            Button { store.clearFilters() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill").foregroundStyle(Theme.blue)
                    Text(filterSummary).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .textRole(.sidebar)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Quitar los filtros")
        }
        if !store.isConfigured || store.link != .ok || store.pendingCount > 0 {
            connectionNotice
        }
        }
    }

    /// Connection notice: no internet, server down or changes waiting to be sent.
    private var connectionNotice: some View {
        let n = store.pendingCount
        let pendingText = n == 1 ? tr("1 cambio por enviar") : tr("\(n) cambios por enviar")
        let (icon, color, title, detail): (String, Color, String, String?) = {
            if !store.isConfigured { return ("exclamationmark.triangle.fill", .orange, tr("Configura el servidor"), nil) }
            switch store.link {
            case .noInternet: return ("wifi.slash", .orange, tr("Sin internet"), nil)
            case .server(let t, let d): return ("exclamationmark.icloud.fill", .red, t, d)
            case .ok: return ("arrow.triangle.2.circlepath", Theme.blue, pendingText, nil)
            }
        }()
        return VStack(spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(color)
                Text(title).fontWeight(.semibold)
            }
            .textRole(.title)
            if let detail { Text(detail).textRole(.meta).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            if store.isConfigured && store.link != .ok && n > 0 {
                Text(pendingText + tr(" al volver")).textRole(.meta).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .help(store.link == .noInternet ? "El aparato no tiene red. Los cambios se guardan y se envían al volver."
              : "Los cambios se guardan en este aparato y se envían solos cuando el servidor contesta.")
    }

    private func deleteMessage(_ t: TaskItem) -> String {
        var parts = [tr("Se quita del todo de «\(t.note)» la línea de la tarea")]
        if !(t.notes ?? "").isEmpty { parts.append(tr("sus notas")) }
        let subs = store.descendants(of: t).count
        if subs > 0 { parts.append(tr("sus \(subs) subtareas")) }
        var s = parts.count == 1 ? parts[0] : parts.dropLast().joined(separator: ", ") + tr(" y ") + parts.last!
        s += tr(". No queda ✅ ni ❌: desaparece de Obsidian.")
        if t.isRecurring { s += tr(" Se repite: tampoco se creará la siguiente.") }
        s += tr(" Queda una copia en la papelera de Faena (Tarea → Papelera) para restaurarla.")
        return s
    }

    private var filterSummary: String {
        var parts: [String] = []
        if let tag = store.tagFilter { parts.append(tag == TaskStore.untagged ? tr("Sin etiqueta") : "#\(tag)") }
        parts += Priority.allCases.filter { store.priorityFilter.contains($0) }.map(\.emoji)
        if store.noPriorityFilter { parts.append(tr("Sin prioridad")) }
        parts += ELBand.allCases.filter { store.elFilter.contains($0) }.map(\.label)
        return tr("Filtro: ") + parts.joined(separator: " ")
    }

    private var addButton: some View {
        Button { showingAdd = true } label: {
            Image(systemName: "plus")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(Circle().fill(Theme.blue))
                .shadow(radius: 4, y: 2)
        }
        .buttonStyle(.plain)
        .padding(24)
        #if os(iOS)
        .padding(.bottom, 64)  // above the search bar
        #endif
        .keyboardShortcut("n")
        .disabled(!store.isConfigured)
    }
}
