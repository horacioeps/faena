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
            if let d = Destination(key: key) { return d }
            return .node(key)
        }
        #endif
        return returning ?? .list(.today)
    }
    /// After «Restart», the page that was open. Used once.
    private static let returnKey = "reiniciar.vuelta"
    private static let returning: Destination? = {
        defer { UserDefaults.standard.removeObject(forKey: returnKey) }
        return UserDefaults.standard.string(forKey: returnKey).flatMap(Destination.init(key:))
    }()
    @State private var codeAsked: String?
    @State private var showingSettings = false
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #else
    @State private var showingNews = false
    #endif
    @AppStorage(HelpCenter.newsKey) private var newsSeen = ""
    @State private var showingAdd = false
    @AppStorage(FontScale.key) private var fontScale = 1.0
    /// Collapsed sidebar blocks (comma-separated keys; remembered). Keys: «listas», «procesar», «mas».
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

    /// An open project keeps «Proyectos» marked in the sidebar.
    private var sidebarSelection: Binding<Destination?> {
        Binding(get: { if case .project = selection { return .projects } else { return selection } }, set: { selection = $0 })
    }

    var body: some View {
        NavigationSplitView {
            List(selection: sidebarSelection) {
                // Three groups: the everyday lists, what needs processing and «Más» (collapsible).
                Section {
                    if !isFolded("listas") {
                        sidebarRow(.inbox)
                        sidebarRow(.today)
                        NavigationLink(value: Destination.dayPlan) {
                            Label {
                                Text("Plan del día").textRole(.sidebar)
                                    .explains("plan")
                                    .help("Las tareas de hoy en orden, con un tiempo máximo cada una, y un modo para hacerlas una a una con reloj")
                            } icon: {
                                Image(systemName: "list.number").foregroundStyle(.secondary).textRole(.sidebar)
                            }
                        }
                        ForEach([SmartList.upcoming, .anytime, .someday, .all]) { sidebarRow($0) }
                        NavigationLink(value: Destination.board) {
                            Label {
                                Text("Tablero").textRole(.sidebar)
                                    .explains("board")
                                    .help("Las tareas en columnas, según su estado. Se arrastran de una a otra")
                            } icon: {
                                Image(systemName: "rectangle.split.3x1.fill").foregroundStyle(.secondary).textRole(.sidebar)
                            }
                        }
                        NavigationLink(value: Destination.projects) {
                            Label {
                                Text("Proyectos").textRole(.sidebar)
                                    .explains("projects")
                                    .help("Proyectos: las notas de Obsidian con 3 tareas abiertas o más. Salen solos")
                            } icon: {
                                Image(systemName: "folder.fill").foregroundStyle(.secondary).textRole(.sidebar)
                            }
                        }
                        sidebarRow(.logbook)
                    }
                } header: { blockHeader(tr("Listas"), "listas") }
                Section {
                    if !isFolded("procesar") {
                    NavigationLink(value: Destination.daily) {
                        Label {
                            Text("Notas diarias").textRole(.sidebar)
                                .explains("daily")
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
                            .explains("diary")
                            .help("Los bloques de la nota «Investigación diaria»: convertirlos en tareas, posponerlos, llevarlos a otra nota o borrarlos")
                        } icon: {
                            Image(systemName: "tray.full").foregroundStyle(.secondary).textRole(.sidebar)
                        }
                    }
                    NavigationLink(value: Destination.bookmarks) {
                        Label {
                            Text("Marcadores").textRole(.sidebar)
                                .explains("bookmarks")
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
                                .explains("notices")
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
                                .explains("whatnow")
                                .help("Según tu energía, tu tiempo y dónde estás, la IA elige 3 tareas y dice por qué")
                        } icon: {
                            Image(systemName: "sparkle.magnifyingglass").foregroundStyle(.secondary).textRole(.sidebar)
                        }
                    }
                    NavigationLink(value: Destination.review) {
                        Label {
                            HStack {
                                Text("Revisión").textRole(.sidebar)
                                    .explains("review")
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
                    }
                } header: { blockHeader(tr("Más"), "mas") }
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
                    sidebarFooter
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
            } else if selection == .projects {
                ProjectsView(selection: $selection)
            } else if selection == .board {
                BoardPage(selection: $selection)
            } else if selection == .dayPlan {
                DayPlanView(selection: $selection)
            } else if ownPage {
                ownPageView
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
            .updateBar()
        }
        // iOS: the + is in the bottom bar of each list (TaskListView). faena://notificaciones/<topic>, faena://hoy…
        .onOpenURL { url in
            guard url.scheme == "faena" else { return }
            let parts = ([url.host] + url.pathComponents.filter { $0 != "/" }).compactMap { $0?.removingPercentEncoding ?? $0 }
            switch parts.first?.lowercased() {
            case "notificaciones": selection = .notifications(parts.count > 1 ? parts[1] : store.notificationTopics.first ?? "")
            case "tf": codeAsked = parts.count > 1 ? parts[1] : nil
            case "marcadores": selection = .bookmarks
            case "diarias": selection = .daily
            case "proyectos": selection = .projects
            case "tablero": selection = .board
            case "plan": selection = .dayPlan
            case "investigacion": selection = .diary
            default: if let l = parts.first.flatMap(SmartList.init(rawValue:)) { selection = .list(l) }
            }
        }
        .opensCodes($codeAsked)
        .sheet(isPresented: $showingSettings) {
            NavigationStack { SettingsView() }
                .environment(\.fontScale, FontScale.clamp(fontScale))
        }
        .sheet(isPresented: $showingAdd) {
            QuickAddView(target: quickAddTarget)
                .presentationDetents([.medium, .large])
                .environment(\.fontScale, FontScale.clamp(fontScale))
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
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: AppUpdate.willRestart)) { _ in
            UserDefaults.standard.set(selection?.key, forKey: Self.returnKey)
        }
        #endif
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

    private var ownPage: Bool { false }
    private var ownPageView: some View { EmptyView() }

    /// In an area or project with its own note, the + button creates the task in that note.
    private var quickAddTarget: StructureNode? {
        if case .project(let path) = selection { return store.projectNode(path) }
        guard case .node(let key) = selection, let node = store.structure.node(key),
              node.link?.type == .note, node.path != nil else { return nil }
        return node
    }

    /// Drop a task on a sidebar list, as in Things: Hoy, Algún día, Completadas…
    private func drop(_ items: [String], on target: Destination) -> Bool {
        guard let item = items.first else { return false }
        guard item.hasPrefix("faena-task:"), let t = store.task(id: String(item.dropFirst(11))) else { return false }
        switch target {
        case .list(.today): store.setWhen(t, Day.today)
        case .list(.upcoming): store.setWhen(t, Day.offset(1))
        case .list(.anytime): store.setAnytime(t)
        case .list(.someday): store.setSomeday(t, true)
        case .list(.logbook): if t.isOpen { store.toggleComplete(t) }
        case .list(.inProgress): store.apply(t, TaskChanges(status: "/"))
        default: return false
        }
        return true
    }

    /// Bottom of the sidebar: the settings and the version with its build date.
    private var footerBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemGroupedBackground)
        #endif
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            settingsRow
            Button {
                #if os(macOS)
                HelpCenter.shared.open(.news)
                #else
                HelpCenter.shared.tab = .news
                showingNews = true
                #endif
            } label: {
                HStack(spacing: 6) {
                    Text(AppBuild.label).textRole(.title).foregroundStyle(.secondary)
                    if newsSeen != AppBuild.version { Circle().fill(Theme.blue).frame(width: 8, height: 8) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Qué hay de nuevo en esta versión")
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            #if os(macOS)
            .onAppear { HelpCenter.shared.openWindow = { [openWindow] in openWindow(id: HelpCenter.window) } }
            #else
            .sheet(isPresented: $showingNews) {
                NavigationStack {
                    HelpView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { showingNews = false } } }
                }
                .environment(\.fontScale, FontScale.clamp(fontScale))
            }
            #endif
        }
    }

    @ViewBuilder private var settingsRow: some View {
        #if os(macOS)
        HStack(spacing: 14) {
            Spacer()
            SettingsLink { Image(systemName: "slider.horizontal.3").textRole(.sidebar) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Ajustes")
                .explains("settings")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .disabled(!store.isConfigured)
        #else
        Color.clear.frame(height: 6)
        #endif
    }

    private func sidebarRow(_ list: SmartList) -> some View {
        sidebarLink(list)
            .dropDestination(for: String.self) { items, _ in drop(items, on: .list(list)) }
    }

    private func sidebarLink(_ list: SmartList) -> some View {
        NavigationLink(value: Destination.list(list)) {
            Label {
                // No numbers: a clean sidebar.
                Text(list.title).textRole(.sidebar).help(list.explanation).explains(list.manual)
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
