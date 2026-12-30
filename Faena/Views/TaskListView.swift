import SwiftUI

struct TaskListView: View {
    let destination: Destination
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var hSize
    #endif
    @Binding var selection: Destination?
    /// Opens «Nueva tarea» (Space on the Mac, as in Things).
    var newTask: () -> Void = {}
    @Environment(TaskStore.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.fontScale) private var scale
    @State private var search = ""
    @State private var listWidth: CGFloat = 0
    @State private var scope: SearchScope = .list
    @FocusState private var searchFocused: Bool
    @State private var editing: TaskItem?
    @State private var editingNode: NodeEditor.Mode?
    /// Task open as a card inside the list.
    @State private var expanded: String?
    /// Selected task (arrows and Mac shortcuts).
    @State private var selectedID: String?
    /// Multiple selection: ⌘click and ⇧click on the Mac; «Seleccionar» on iPhone and iPad.
    @State private var multi: Set<String> = []
    @State private var selectMode = false
    /// Tasks in the «Posponer» window (B key).
    @State private var snoozing: [TaskItem]?
    @State private var movingOthers: [TaskItem] = []
    #if os(macOS)
    @State private var keyMonitor: Any?
    /// Keyboard focus on the task list: without it, ↑ ↓ move the sidebar (Entrada, Próximo…).
    @FocusState private var listFocused: Bool
    #endif
    @State private var movingTask: TaskItem?
    @State private var calendarTask: TaskItem?
    @State private var calendar = CalendarService()
    /// Virtual grouping made with AI: it only lives while you stay in this list.
    @State private var aiGroups: [AIGroup]?
    @State private var aiCriterion: ClusterCriterion?
    @State private var aiBusy = false
    @State private var aiError: String?
    @State private var aiAskCustom = false
    @State private var aiCustomText = ""
    @State private var aiCollapsed: Set<String> = []
    /// Collapsed sections of the lists without groups (Vencidas, Esta tarde, each day or each note).
    @State private var foldedSections: Set<String> = []
    /// Hoy tab (Lista, Tema, Esfuerzo…). Remembered. AI tabs: in Hoy and in Agentes. Each list remembers its own.
    @AppStorage("hoy.pestana") private var hoyTab: TodayTab = .list
    @AppStorage("agentes.pestana") private var agentsTab: TodayTab = .list
    private var isAgents: Bool { destination == .list(.agents) }
    private var todayTab: TodayTab { isAgents ? agentsTab : hoyTab }
    private var showsTabs: Bool { (destination == .list(.today) || isAgents) && !searchingAll }

    /// Lista, Árbol or Calendario, in a project's page.
    @AppStorage("proyecto.vista") private var projectMode: ProjectMode = .list
    /// Searching goes back to the list: the tree has no filters.
    private var showsPlan: Bool { projectPath?.isEmpty == false && projectMode != .list && query.isEmpty }

    enum SearchScope: Hashable { case list, all }

    /// The fixed list (if it is one). An area or project is treated as «Por nota».
    private var list: SmartList {
        if case .list(let l) = destination { return l }
        return .projects
    }

    private var projectPath: String? {
        if case .project(let path) = destination { return path }
        return nil
    }

    private var node: StructureNode? {
        if case .node(let key) = destination { return store.structure.node(key) }
        if let projectPath { return store.projectNode(projectPath) }
        return nil
    }

    private var viewKey: String { destination.viewKey }

    private var title: String { projectPath.map(store.projectName) ?? node?.name ?? list.title }

    private var query: String { search.trimmingCharacters(in: .whitespaces) }
    private var searchingAll: Bool { scope == .all && !query.isEmpty }

    private var allItems: [TaskItem] {
        if let projectPath { return store.items(inProject: projectPath) }
        if case .node = destination { return node.map { store.items(in: $0) } ?? [] }
        return store.items(in: list)
    }

    private func matches(_ t: TaskItem) -> Bool {
        if let code = ShortCode.test(query) { return code(t) }
        return t.text.localizedStandardContains(query) || t.note.localizedStandardContains(query)
            || (t.notes ?? "").localizedStandardContains(query)
            || (store.summary(for: t)?.text.localizedStandardContains(query) ?? false)
    }

    private var sections: [TaskSection] {
        // Search everything (⌘F): all open tasks and those in Completadas, without filters.
        if searchingAll {
            var seen = Set<String>()
            let hits = (store.tasks + store.logbook).filter { seen.insert($0.id).inserted && matches($0) && !WorkView.hides($0) }
            return SmartList.byNote(hits, store.sectionContext(in: viewKey))
        }
        var items = allItems
        if !query.isEmpty { items = items.filter(matches) }
        if let projectPath { return store.projectSections(projectPath, items) }
        if let node { return node.sections(for: items, store.sectionContext(in: viewKey)) }
        let all = list.sections(for: items, store.sectionContext(in: viewKey))
        return list == .all ? Self.first(shown, of: all) : all
    }

    /// «Todas» holds some 2,000 tasks: drawing them all at once stops the app for seconds. They arrive in pages, on scrolling.
    private static let page = 100
    @State private var shown = Self.page

    private static func first(_ n: Int, of sections: [TaskSection]) -> [TaskSection] {
        var left = n
        return sections.compactMap { s in
            guard left > 0 else { return nil }
            var s = s
            s.tasks = Array(s.tasks.prefix(left))
            left -= s.tasks.count
            return s
        }
    }

    /// Dragging a task onto another moves it to that spot in the note (only in note order).
    private var reorderAllowed: Bool {
        store.sort(in: viewKey).key == .auto && !searchingAll && (node != nil || list.groupsByNote)
    }

    private var focusedTask: TaskItem? {
        (expanded ?? selectedID).flatMap { store.task(id: $0) }
    }

    private var multiTasks: [TaskItem] { multi.compactMap { store.task(id: $0) } }

    /// Right-hand panel only if enabled in Ajustes (Mac and iPad). By default, the task opens below, inside the list:
    /// with the panel, the mouse had to cross the whole window.
    @AppStorage("tareas.panel") private var panelSetting = false
    private var usesPanel: Bool {
        #if os(macOS)
        panelSetting
        #else
        panelSetting && hSize == .regular
        #endif
    }

    /// What an action applies to: the multiple selection or, if there is none, the current task.
    private var targets: [TaskItem] {
        if !multi.isEmpty { return multiTasks }
        return focusedTask.map { [$0] } ?? []
    }

    private func startSnooze() {
        let list = targets
        if !list.isEmpty { snoozing = list }
    }

    private var snoozeTitle: String {
        guard let list = snoozing else { return "" }
        return list.count == 1 ? list[0].title : tr("\(list.count) tareas")
    }

    #if os(macOS)
    /// Gmail's «B»: works with a task selected or open, except while typing.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.charactersIgnoringModifiers?.lowercased() == "b",
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  let w = NSApp.keyWindow, w.attachedSheet == nil, !w.isSheet,
                  !(w.firstResponder is NSText), !targets.isEmpty else { return event }
            startSnooze()
            return nil
        }
    }

    private func handleClick(_ t: TaskItem, _ sections: [TaskSection]) {
        listFocused = true
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if multi.isEmpty, let s = selectedID { multi.insert(s) }
            if multi.contains(t.id) { multi.remove(t.id) } else { multi.insert(t.id) }
            selectedID = t.id
            expanded = nil
        } else if flags.contains(.shift), let from = selectedID {
            let ids = visibleIDs(sections)
            if let a = ids.firstIndex(of: from), let b = ids.firstIndex(of: t.id) {
                multi = Set(ids[min(a, b)...max(a, b)])
                expanded = nil
            }
        } else {
            multi = []
            selectedID = t.id
            // Click on the already open task: closes the panel.
            expanded = expanded == t.id ? nil : t.id
        }
    }
    #endif

    var body: some View {
        let sections = self.sections
        let shownIDs = sections.flatMap { $0.tasks.map(\.id) }
        platformList(sections)
            .listStyle(.plain)
            #if os(iOS)
            // iPad: a reading column of about 760 pt, centered, instead of the full width.
            .frame(maxWidth: hSize == .regular ? 760 : .infinity)
            .frame(maxWidth: .infinity)
            #endif
            .environment(\.viewKey, viewKey)
            .environment(\.columnLayout, fittedColumns ?? store.columns(in: viewKey))
            .onAppear { store.frontView = viewKey }
            .environment(\.defaultMinListRowHeight, 0)  // compact rows, as in Things
            .animation(list == .all ? nil : .default, value: shownIDs)  // with the sections already built: don't go through all the tasks again
            .animation(.snappy, value: expanded)
            .navigationTitle(title)
            #if os(macOS)
            .toolbar(removing: .title)
            #else
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .searchable(text: $search, prompt: scope == .all ? "Buscar en todo" : "Buscar en \(title.lowercased())")
            .searchScopes($scope) {
                Text("Esta lista").tag(SearchScope.list)
                Text("Todo").tag(SearchScope.all)
            }
            .searchFocused($searchFocused)
            .refreshable { await reload() }
            .task(id: list) { if list == .logbook { await store.loadLogbook() } }
            .onChange(of: destination) { _, _ in clearAI() }
            // The task got another id (its text or its note changed): it's still the one open or selected.
            .onChange(of: focusedTask?.id) { _, _ in
                if let id = expanded.flatMap({ store.task(id: $0)?.id }), id != expanded { expanded = id }
                if let id = selectedID.flatMap({ store.task(id: $0)?.id }), id != selectedID { selectedID = id }
            }
            .alert("No se pudo agrupar", isPresented: Binding(get: { aiError != nil }, set: { if !$0 { aiError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(aiError ?? "") }
            .alert("Agrupar con IA", isPresented: $aiAskCustom) {
                TextField("Ej.: por lo que me acerca a terminar la tesis", text: $aiCustomText)
                Button("Agrupar") {
                    let c = aiCustomText.trimmingCharacters(in: .whitespaces)
                    if !c.isEmpty { runAI(.custom(c), sections) }
                }
                Button("Cancelar", role: .cancel) {}
            } message: { Text("¿Con qué criterio agrupo las tareas de esta lista?") }
            .task(id: destination) {
                if destination == .list(.today) { await calendar.load() }
                #if DEBUG
                // FAENA_EXPAND=1 opens the first task as a card (for test screenshots); =carátula, the first one that
                // has a cover.
                if let e = ProcessInfo.processInfo.environment["FAENA_EXPAND"] {
                    try? await Task.sleep(for: .seconds(2))
                    let all = self.sections.flatMap(\.tasks)
                    expanded = (e == "caratula" ? all.first { $0.cover != nil } : nil)?.id ?? all.first?.id
                }
                #endif
            }
            .safeAreaInset(edge: .bottom) {
                if !multi.isEmpty {
                    SelectionBar(tasks: multiTasks, move: {
                        let list = multiTasks
                        movingOthers = Array(list.dropFirst())
                        movingTask = list.first
                        multi = []
                    }, clear: { multi = []; selectMode = false })
                }
            }
            .sheet(isPresented: Binding(get: { snoozing != nil }, set: { if !$0 { snoozing = nil } })) {
                SnoozeSheet(title: snoozeTitle) { day in
                    let list = (snoozing ?? []).sorted { ($0.path, $0.line) > ($1.path, $1.line) }
                    list.forEach { store.setWhen($0, day) }
                    multi = []
                    expanded = nil
                    store.toast = tr("Pospuesta hasta \(Day.label(day)).")
                }
                .environment(\.fontScale, 1)
            }
            #if os(macOS)
            .onAppear { installKeyMonitor() }
            .onDisappear {
                if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
                keyMonitor = nil
            }
            .onChange(of: destination) { _, _ in multi = [] }
            #endif
            #if DEBUG
            .task {
                if let n = ProcessInfo.processInfo.environment["FAENA_MULTI"].flatMap(Int.init) {
                    try? await Task.sleep(for: .seconds(8))
                    multi = Set(self.sections.flatMap { $0.tasks.map(\.id) }.prefix(n))
                }
            }
            #endif
            .focusedSceneValue(\.taskActions, TaskActions(
                task: focusedTask, store: store,
                expand: { if let id = selectedID ?? expanded { expanded = id } },
                move: { movingTask = focusedTask },
                calendar: { calendarTask = focusedTask },
                snooze: { startSnooze() },
                findAll: { scope = .all; searchFocused = true },
                newTask: newTask))
            .sheet(item: $editing) { t in
                NavigationStack { TaskDetailView(taskID: t.id) }
                    #if os(macOS)
                    .frame(minWidth: 460, minHeight: 520)
                    #endif
            }
            .sheet(item: $movingTask) { t in
                NavigationStack { MoveSheet(task: t, others: movingOthers) }
                    .onDisappear { movingOthers = [] }
            }
            .sheet(item: $calendarTask) { t in CalendarEventSheet(task: t) }
            .sheet(item: $editingNode) { mode in
                NavigationStack {
                    NodeEditor(mode: mode) { key in if let key { selection = .node(key) } }
                }
                #if os(macOS)
                .frame(minWidth: 460, minHeight: 460)
                #endif
            }
            .toolbar {
                #if os(macOS)
                ToolbarItem {
                    Button(action: newTask) { Image(systemName: "plus") }
                        .help("Nueva tarea (Espacio o ⌘N)")
                        .explains("new")
                }
                // Font size (⌘+ ⌘−) and Lista/Columnas (⇧⌘L) are in the Visualización menu.
                #endif
                #if os(iOS)
                ToolbarItem {
                    Button(selectMode ? "Listo" : "Seleccionar") {
                        selectMode.toggle()
                        if !selectMode { multi = [] }
                    }
                }
                #endif
                ToolbarItem { aiMenu(sections) }
                #if os(iOS)
                // The + goes in the bottom bar, with the system glass (previously, a floating blue circle).
                ToolbarItem(placement: .bottomBar) {
                    Button(action: newTask) { Label("Nueva tarea", systemImage: "plus") }
                        .disabled(!store.isConfigured)
                }
                #endif
                // Reload: the app already reloads by itself; manually, ⇧⌘R (Archivo) or pull the list down.
            }
            .inspector(isPresented: panelShown) {
                panelContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    // Opaque background: on iPad in portrait the panel floats over the list and the glass lets the text
                    // behind show through.
                    #if os(iOS)
                    .background(Color(uiColor: .systemBackground))
                    .presentationBackground(Color(uiColor: .systemBackground))
                    #endif
                    .inspectorColumnWidth(min: 320, ideal: 420, max: 600)
            }
    }

    // MARK: - List (on the Mac, with selection, arrows and keyboard)

    @ViewBuilder private func platformList(_ sections: [TaskSection]) -> some View {
        #if os(macOS)
        // Custom selection (very light blue, like Things), not the system's intense blue.
        ScrollViewReader { proxy in
        List { listContent(sections) }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { listWidth = $0 }
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            // With a card open, the keys are for typing in it (Esc closes it).
            .onKeyPress(.downArrow) {
                guard expanded == nil || usesPanel else { return .ignored }
                moveSelection(1, in: sections, proxy); return .handled
            }
            .onKeyPress(.upArrow) {
                guard expanded == nil || usesPanel else { return .ignored }
                moveSelection(-1, in: sections, proxy); return .handled
            }
            .onKeyPress(.space) {
                guard expanded == nil || usesPanel else { return .ignored }
                newTask(); return .handled
            }
            .onKeyPress(.return) {
                guard expanded == nil || usesPanel, let id = selectedID else { return .ignored }
                expanded = expanded == id ? nil : id
                return .handled
            }
            .onKeyPress(.escape) {
                if !multi.isEmpty { multi = []; return .handled }
                guard expanded != nil else { return .ignored }
                expanded = nil
                return .handled
            }
            .onCommand(#selector(NSText.selectAll(_:))) {
                multi = Set(visibleIDs(sections))
                expanded = nil
            }
        }
        #else
        ScrollViewReader { proxy in
            List { listContent(sections) }
                #if DEBUG
                // FAENA_SCROLL=1: scrolls down and up the list by itself, to measure stutter without touching the
                // screen.
                .task {
                    guard ProcessInfo.processInfo.environment["FAENA_SCROLL"] != nil else { return }
                    try? await Task.sleep(for: .seconds(6))
                    let ids = self.sections.flatMap { $0.tasks.map(\.id) }
                    for round in 0..<20 {
                        for id in (round % 2 == 0 ? ids : ids.reversed()) {
                            withAnimation(.linear(duration: 0.15)) { proxy.scrollTo(id) }
                            try? await Task.sleep(for: .milliseconds(150))
                        }
                    }
                }
                #endif
        }
        #endif
    }

    @ViewBuilder private func listContent(_ sections: [TaskSection]) -> some View {
        Group {
            if searchingAll {
                ListHeader(list: list, titleOverride: tr("Buscar en todo"), icon: "magnifyingglass")
            } else if let projectPath {
                ProjectHeader(path: projectPath, title: title, selection: $selection)
            } else if let node {
                NodeHeader(node: node, edit: { editingNode = .edit(node.key) })
            } else {
                ListHeader(list: list)
            }
        }
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets(top: 12))

        if projectPath?.isEmpty == false, !searchingAll {
            Picker("Vista", selection: $projectMode) {
                ForEach(ProjectMode.allCases, id: \.self) { m in Text(m.label).tag(m) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .explains("projects")
            .help("El árbol y el calendario enseñan qué tarea va antes de cuál, igual que en Hypercoder")
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets(top: 4))
        }

        if let projectPath, showsPlan {
            Group {
                if projectMode == .board {
                    VStack(alignment: .leading, spacing: Gap.m) {
                        BoardColumnsButton()
                        BoardView(scope: .project(projectPath), open: { editing = $0 })
                    }
                } else {
                    PlanView(project: projectPath, calendar: projectMode == .calendar, open: { editing = $0 })
                }
            }
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets(top: 6))
        } else {
            tasksContent(sections)
        }
    }

    @ViewBuilder private func tasksContent(_ sections: [TaskSection]) -> some View {
        let tree = clustered && aiGroups == nil ? clusters : []
        if !searchingAll {
            controls(foldTree(sections, tree))
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets(top: 4))
        }

        if list == .agents, node == nil, !searchingAll {
            AgentBox()
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets(top: 4))
        }

        #if os(macOS)
        if columnsOn, !sections.isEmpty {
            ColumnHeader()
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets(top: 2))
        }
        #endif

        if destination == .list(.today), AppSettings.showCalendar, !calendar.events.isEmpty, query.isEmpty {
            CalendarBox(events: calendar.events)
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets(top: 6))
        }

        if searchingAll {
            ForEach(store.projectBoard.all.filter { $0.name.localizedStandardContains(query) }) { p in
                Button { search = ""; selection = .project(p.path) } label: {
                    Label { Text(p.name).textRole(.title) } icon: { Image(systemName: "doc.text").foregroundStyle(.secondary) }
                }
                .buttonStyle(.plain)
                .listRowSeparator(.hidden)
                .listRowInsets(rowInsets())
            }
        }

        if list == .logbook, node == nil, !store.completedNodes.isEmpty, query.isEmpty {
            Section {
                ForEach(sectionFolded("projects-done") ? [] : store.completedNodes) { n in
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.blue)
                        Text(n.name).textRole(.title).strikethrough(color: .secondary)
                        Text(Day.label(n.completed ?? "")).textRole(.meta).foregroundStyle(.secondary)
                        Spacer()
                        Button("Reabrir") { Task { await store.reopenProject(n) } }
                            .buttonStyle(.borderless)
                    }
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets())
                }
            } header: {
                sectionHeader(TaskSection(id: "projects-done", title: tr("Proyectos completados"), tasks: []))
            }
        }

        if aiBusy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Agrupando con IA… puede tardar un minuto").textRole(.meta).foregroundStyle(.secondary)
            }
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets(top: 6))
        }

        if let groups = aiGroups, !searchingAll {
            aiContent(groups, sections)
        } else if showsTabs, todayTab != .list {
            groupRows(tabGroups(sections), sections, rest: tr("Sin clasificar"))
        } else if clustered {
            clusterContent(tree)
        } else {
            ForEach(sections) { section in
                Section {
                    if !sectionFolded(section.id) { ForEach(section.tasks) { t in taskRow(t) } }
                } header: {
                    sectionHeader(section)
                }
            }
        }

        // The end of the page: seeing it brings the next one.
        if list == .all, !searchingAll, sections.reduce(0, { $0 + $1.tasks.count }) >= shown {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Cargando más…").textRole(.meta).foregroundStyle(.secondary)
            }
            .id("mas-\(shown)")
            .onAppear { shown += Self.page }
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets(top: 12))
        }

        if sections.isEmpty {
            ContentUnavailableView {
                Label(emptyTitle, systemImage: searchingAll ? "magnifyingglass" : list.icon)
            } description: {
                Text(emptyText)
            } actions: {
                if store.isFiltering && !searchingAll { Button("Quitar filtros") { store.clearFilters() } }
            }
            .listRowSeparator(.hidden)
            .padding(.top, 40)
        }
    }

    // MARK: - Collapse and expand

    /// While searching, sections don't collapse: they would hide results.
    private var sectionsFold: Bool { query.isEmpty }
    private func sectionFolded(_ id: String) -> Bool { sectionsFold && foldedSections.contains(id) }

    /// The groups visible now: those from «Agrupar con IA» or those of the tab.
    private func shownGroups(_ sections: [TaskSection]) -> [AIGroup]? {
        if searchingAll { return nil }
        return aiGroups ?? (showsTabs && todayTab != .list ? tabGroups(sections) : nil)
    }

    /// What can be collapsed in what is visible now (`folders`: the folders, if the list is organized by folders).
    private func foldTree(_ sections: [TaskSection], _ folders: [FolderCluster]) -> FoldTree {
        if let groups = shownGroups(sections) {
            return FoldTree(nodes: FoldNode.groups(groups, order: sections.flatMap { $0.tasks.map(\.id) })) { !aiCollapsed.contains($0) }
        }
        if clustered {
            let open = expandedClusters
            return FoldTree(nodes: FoldNode.folders(folders)) { open.contains($0) }
        }
        guard sectionsFold else { return FoldTree(nodes: []) { _ in true } }
        var nodes = sections.filter { !$0.title.isEmpty }.map { FoldNode(id: $0.id) }
        if list == .logbook, node == nil, !store.completedNodes.isEmpty { nodes.append(FoldNode(id: "projects-done")) }
        return FoldTree(nodes: nodes) { !foldedSections.contains($0) }
    }

    /// The same, for the button of each header.
    private var shownFolds: FoldTree { foldTree(sections, clustered && aiGroups == nil ? clusters : []) }

    private func applyFold(_ c: FoldTree.Change) {
        if aiGroups == nil, clustered {
            setExpanded(expandedClusters.subtracting(c.close).union(c.open))
        } else if aiGroups != nil || (showsTabs && todayTab != .list) {
            aiCollapsed = aiCollapsed.subtracting(c.open).union(c.close)
        } else {
            foldedSections = foldedSections.subtracting(c.open).union(c.close)
        }
    }

    /// The visible tasks, in order: arrows and selection don't enter collapsed content.
    private func visibleIDs(_ sections: [TaskSection]) -> [String] {
        if let groups = shownGroups(sections) {
            var seen = Set<String>()
            let order = sections.flatMap { $0.tasks.map(\.id) }.filter { seen.insert($0).inserted }
            return GroupRow.rows(groups, order: order, rest: "", isOpen: { !aiCollapsed.contains($0.id) }).compactMap {
                if case .item(let id, _) = $0 { return id }
                return nil
            }
        }
        if clustered {
            return FolderClusters.rows(clusters, expanded: expandedClusters).compactMap {
                if case .task(let t, _) = $0 { return t.id }
                return nil
            }
        }
        return sections.filter { !sectionFolded($0.id) }.flatMap { $0.tasks.map(\.id) }
    }

    /// The row of a task, for scrolling to it: its id depends on how the list is grouped now.
    private func rowID(_ id: String, _ sections: [TaskSection]) -> String {
        if let groups = shownGroups(sections) {
            return GroupRow.rows(groups, order: sections.flatMap { $0.tasks.map(\.id) }, rest: "", isOpen: { !aiCollapsed.contains($0.id) })
                .first { if case .item(id, _) = $0 { true } else { false } }?.id ?? id
        }
        return clustered ? "t:" + id : id
    }

    private func moveSelection(_ step: Int, in sections: [TaskSection], _ proxy: ScrollViewProxy? = nil) {
        let ids = visibleIDs(sections)
        guard !ids.isEmpty else { return }
        let i = selectedID.flatMap { ids.firstIndex(of: $0) } ?? (step > 0 ? -1 : ids.count)
        selectedID = ids[max(0, min(ids.count - 1, i + step))]
        // With the panel open, the arrows move between tasks in the panel.
        if expanded != nil { expanded = usesPanel ? selectedID : nil }
        if let selectedID { proxy?.scrollTo(rowID(selectedID, sections)) }
    }


    /// Is this the task of the Claude panel? Its row stays marked while the panel is open, whatever is selected.
    private func inClaude(_ t: TaskItem) -> Bool {
        return false
    }

    /// Column view (Mac only), the same in every list. Do the columns fit while leaving the title a readable width? If
    /// not (narrow window with the Claude panel), show the list.
    private var fittedColumns: ColumnLayout? {
        let layout = store.columns(in: viewKey)
        return listWidth == 0 ? layout : layout.fitting((listWidth - 56) / scale)
    }

    private var columnsOn: Bool {
        #if os(macOS)
        store.columnsMode && fittedColumns != nil
        #else
        false
        #endif
    }

    /// A single line: on the left, grouping and collapsing; on the right, filter and sort. If it doesn't fit, two or
    /// three.
    @ViewBuilder private func controls(_ tree: FoldTree) -> some View {
        let fold = FoldButtons(tree: tree, apply: applyFold)
        let filter = FilterBar(showDoneSort: list == .logbook)
        if showsTabs {
            let tabs = TodayTabBar(tab: isAgents ? $agentsTab : $hoyTab, what: isAgents ? tr("Agentes") : tr("Hoy"), listLabel: isAgents ? tr("Proyecto") : nil)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Gap.l) { tabs; fold; Spacer(minLength: 0); filter }
                VStack(alignment: .leading, spacing: Gap.s) {
                    HStack(spacing: Gap.l) { tabs.fixedSize(); fold }
                    filter
                }
                VStack(alignment: .leading, spacing: Gap.s) { tabs.fixedSize(); HStack(spacing: Gap.l) { fold; filter } }
                VStack(alignment: .leading, spacing: Gap.s) { tabs; fold; filter }
            }
            .padding(.bottom, Gap.s)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Gap.l) { fold; filter; Spacer(minLength: 0) }
                VStack(alignment: .leading, spacing: Gap.s) { fold; filter }
            }
            .padding(.bottom, Gap.s)
        }
    }

    /// `indent`: indentation for folders and groups. In columns it goes inside the «Tarea» column.
    @ViewBuilder private func taskRow(_ t: TaskItem, indent: CGFloat = 0) -> some View {
        Group {
            if expanded == t.id && !usesPanel {
                TaskCard(task: t, close: { expanded = nil }, openFull: { editing = t }, addToCalendar: { calendarTask = t }, openTask: openRelated, columns: columnsOn)
                    .padding(.leading, indent)
            } else {
                TaskRow(task: t, showNote: showNote || searchingAll, showTodayStar: destination != .list(.today), preferNote: node != nil,
                        addToCalendar: { calendarTask = t }, columns: columnsOn, titleIndent: indent)
                    .padding(.leading, columnsOn ? 0 : indent)
                    .contentShape(Rectangle())
                    #if os(iOS)
                    .onTapGesture {
                        if selectMode {
                            if multi.contains(t.id) { multi.remove(t.id) } else { multi.insert(t.id) }
                        } else {
                            expanded = t.id
                        }
                    }
                    #else
                    // A click selects the task and opens the card; ⌘click and ⇧click select several.
                    .onTapGesture { handleClick(t, sections) }
                    #endif
                    .contextMenu { TaskMenu(task: t, move: { movingTask = t }, calendar: { calendarTask = t }) }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) { leadingActions(t) }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) { trailingActions(t) }
                    .draggable("faena-task:" + t.id)
                    .dropDestination(for: String.self) { items, _ in dropTasks(items, before: t) }
            }
        }
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets())
        .listRowBackground(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(rowSelected(t) || inClaude(t) ? Theme.selection : .clear)
                .padding(.horizontal, rowInsets().leading - 8)
        )
    }

    private func rowSelected(_ t: TaskItem) -> Bool {
        if multi.contains(t.id) { return true }
        if usesPanel { return expanded == t.id || (expanded == nil && selectedID == t.id) }
        return selectedID == t.id && expanded != t.id
    }

    // MARK: - Side panel (Mac and iPad)

    private var panelShown: Binding<Bool> {
        Binding(get: { usesPanel && expanded != nil }, set: { if !$0 { expanded = nil } })
    }

    @ViewBuilder private var panelContent: some View {
        if let t = expanded.flatMap({ store.task(id: $0) }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(t.note).textRole(.meta).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button { expanded = nil } label: {
                            Image(systemName: "xmark").textRole(.title).foregroundStyle(.secondary)
                                .frame(width: 32, height: 32).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Cerrar el panel (Esc)")
                    }
                    TaskCard(task: t, close: { expanded = nil }, openFull: { editing = t },
                             addToCalendar: { calendarTask = t }, openTask: openRelated, panel: true)
                        .id(t.id)  // another task: new state (and the previous one is saved when it disappears)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        } else {
            ContentUnavailableView("Sin tarea", systemImage: "checklist", description: Text("Elige una tarea de la lista."))
        }
    }

    // MARK: - Group with AI (virtual: doesn't touch the notes and disappears when leaving the list)

    @ViewBuilder private func aiMenu(_ sections: [TaskSection]) -> some View {
        Menu {
            Section("Agrupar con IA") {
                ForEach(ClusterCriterion.presets) { c in
                    Button(c.label, systemImage: c.icon) { runAI(c, sections) }
                }
                Button("Otro criterio…", systemImage: ClusterCriterion.custom("").icon) { aiAskCustom = true }
            }
            if aiGroups != nil {
                Divider()
                if let c = aiCriterion {
                    Button("Volver a agrupar (\(c.label.lowercased()))", systemImage: "arrow.triangle.2.circlepath") { runAI(c, sections) }
                }
                Button("Quitar la agrupación", systemImage: "xmark") { clearAI() }
            }
        } label: {
            if aiBusy {
                ProgressView().controlSize(.small)
            } else {
                Label("Agrupar", systemImage: aiGroups == nil ? "sparkles" : "sparkles.rectangle.stack.fill")
            }
        }
        .menuIndicator(.hidden)
        .disabled(aiBusy)
        .explains("group")
        .help(aiGroups == nil ? "Agrupar las tareas con IA (grupos virtuales: no cambian las notas)" : "Agrupado con IA: \(aiCriterion?.label ?? "")")
    }

    /// Opens a related task: in the list if it's visible; otherwise in its details window.
    private func openRelated(_ t: TaskItem) {
        if sections.contains(where: { $0.tasks.contains { $0.id == t.id } }), todayTab == .list || !showsTabs, aiGroups == nil {
            selectedID = t.id
            expanded = t.id
        } else {
            editing = t
        }
    }

    private func runAI(_ c: ClusterCriterion, _ sections: [TaskSection]) {
        var seen = Set<String>()
        let tasks = sections.flatMap(\.tasks).filter { seen.insert($0.id).inserted }
        guard !tasks.isEmpty else { aiError = tr("No hay tareas en la lista."); return }
        let dest = destination
        aiBusy = true
        Task {
            do {
                let groups = try await AIClusterer.cluster(tasks, by: c)
                guard dest == destination else { aiBusy = false; return }  // already gone from the list
                aiCollapsed = []
                aiCriterion = c
                aiGroups = groups
            } catch {
                aiError = error.localizedDescription
            }
            aiBusy = false
        }
    }

    private func clearAI() {
        aiGroups = nil
        aiCriterion = nil
        aiCollapsed = []
    }

    /// The groups of the Today tab, with what's in the list now.
    private func tabGroups(_ sections: [TaskSection]) -> [AIGroup] {
        var seen = Set<String>()
        return todayTab.groups(sections.flatMap(\.tasks).filter { seen.insert($0.id).inserted }, today: store.today)
    }

    @ViewBuilder private func aiContent(_ groups: [AIGroup], _ sections: [TaskSection]) -> some View {
        HStack(spacing: 14) {
            Label("Agrupado con IA · \(aiCriterion?.label ?? "")", systemImage: "sparkles")
                .foregroundStyle(Theme.blue)
            Spacer()
            Button("Quitar", systemImage: "xmark") { clearAI() }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .textRole(.pill)
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets(top: 4))

        groupRows(groups, sections, rest: tr("Sin agrupar"))
    }

    private func groupRows(_ groups: [AIGroup], _ sections: [TaskSection], rest: String) -> some View {
        // Tasks appear as they are now (filters, completed, changes).
        var byID: [String: TaskItem] = [:]
        var order: [String] = []
        for t in sections.flatMap(\.tasks) where byID[t.id] == nil { byID[t.id] = t; order.append(t.id) }
        return ForEach(GroupRow.rows(groups, order: order, rest: rest, isOpen: { !aiCollapsed.contains($0.id) })) { row in
            switch row {
            case .group(let g, let depth, let count, let open):
                aiGroupHeader(g, depth: depth, count: count, open: open)
            case .item(let id, let depth):
                if let t = byID[id] { taskRow(t, indent: CGFloat(max(depth - 1, 0)) * 18) }
            }
        }
    }

    private func aiGroupHeader(_ g: AIGroup, depth: Int, count: Int, open: Bool) -> some View {
        Button {
            if open { aiCollapsed.insert(g.id) } else { aiCollapsed.remove(g.id) }
        } label: {
            // The arrow, in the checkbox column; the name, where the titles start.
            HStack(spacing: 0) {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .foregroundStyle(.secondary)
                    .frame(width: 18 * scale)
                    .padding(.trailing, columnsOn ? (ColumnMetrics.check - 18) * scale + ColumnMetrics.pad : 10)
                Text(trName(g.title))
                    .textRole(depth == 0 ? .header : .title, weight: depth == 0 ? .semibold : .medium)
                    .foregroundStyle(.primary)
                Text("\(count)").textRole(.meta).foregroundStyle(.secondary).monospacedDigit().padding(.leading, Gap.s)
                Spacer()
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Grupo virtual hecho con IA · \(count) tareas. Clic: \(open ? tr("plegar") : tr("desplegar"))")
        .foldAllHere(depth == 0, g.id, open: open, tree: { shownFolds }, apply: applyFold)
        .padding(.leading, CGFloat(depth) * 18)
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets(top: depth == 0 ? Gap.l : 4))
    }

    // MARK: - Folder clusters («Por nota» and «En cualquier momento»)

    /// Grouped by folders except when searching.
    private var clustered: Bool {
        node == nil && projectPath == nil && (list == .projects || list == .anytime) && query.isEmpty && !searchingAll
    }

    private var clusterKey: String { "clustersAbiertos." + list.rawValue }

    private var clusters: [FolderCluster] {
        let ctx = store.sectionContext(in: viewKey)
        return FolderClusters.build(allItems, title: { t in
            if let o = store.owner(of: t), o.link?.type == .note { return o.name }
            return t.note
        }, sort: { ts in
            ctx.sort == .auto ? ts.sorted { $0.line < $1.line } : ctx.sort.sorted(ts, ascending: ctx.ascending)
        })
    }

    private func clusterContent(_ tree: [FolderCluster]) -> some View {
        ForEach(FolderClusters.rows(tree, expanded: expandedClusters)) { row in
            switch row {
            case .cluster(let c, let open):
                clusterHeader(c, open: open)
            case .note(let s, let depth):
                noteHeader(s)
                    .padding(.leading, CGFloat(depth) * 18)
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets(top: 8))
            case .task(let t, let depth):
                taskRow(t, indent: CGFloat(depth) * 18)
            }
        }
    }

    private func clusterHeader(_ c: FolderCluster, open: Bool) -> some View {
        Button {
            var e = expandedClusters
            if open { e = e.filter { !($0 == c.id || $0.hasPrefix(c.id + "/")) } } else { e.insert(c.id) }
            setExpanded(e)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                Image(systemName: open ? "folder" : "folder.fill")
                    .foregroundStyle(c.depth == 0 ? Theme.blue : Theme.blue.opacity(0.6))
                Text(c.name)
                    .textRole(c.depth == 0 ? .header : .title, weight: c.depth == 0 ? .semibold : .medium)
                    .foregroundStyle(.primary)
                Text("\(c.count)").textRole(.meta).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
            }
            .padding(.vertical, c.depth == 0 ? 6 : 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Carpeta \(c.id) · \(c.count) tareas. Clic: \(open ? tr("plegar") : tr("desplegar"))")
        .foldAllHere(c.depth == 0, c.id, open: open, tree: { shownFolds }, apply: applyFold)
        .padding(.leading, CGFloat(c.depth) * 18)
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets(top: c.depth == 0 ? 6 : 0))
    }

    private func noteHeader(_ s: TaskSection) -> some View {
        HStack(spacing: 6) {
            Text(s.title).textRole(.title, weight: .semibold).foregroundStyle(Theme.blue)
            Button { openURL(ObsidianLink.url(file: s.id)) } label: { Image(systemName: "arrow.up.forward.app") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Abrir la nota en Obsidian")
            Spacer()
        }
    }

    @State private var expandedStorage: [String: Set<String>] = [:]

    private var expandedClusters: Set<String> {
        expandedStorage[clusterKey] ?? Set(UserDefaults.standard.stringArray(forKey: clusterKey) ?? [])
    }

    private func setExpanded(_ e: Set<String>) {
        expandedStorage[clusterKey] = e
        UserDefaults.standard.set(Array(e), forKey: clusterKey)
    }

    private func dropTasks(_ items: [String], before anchor: TaskItem) -> Bool {
        guard reorderAllowed,
              let id = items.first(where: { $0.hasPrefix("faena-task:") }).map({ String($0.dropFirst(11)) }),
              id != anchor.id, let t = store.task(id: id) else { return false }
        Task { await store.move(t, to: anchor.path, before: anchor) }
        return true
    }

    private var showNote: Bool {
        if node != nil { return false }  // already grouped by note or by heading
        return !list.groupsByNote
    }

    private func rowInsets(top: CGFloat = 0) -> EdgeInsets {
        #if os(macOS)
        EdgeInsets(top: top, leading: 28, bottom: 0, trailing: 28)
        #else
        EdgeInsets(top: top, leading: 18, bottom: 0, trailing: 16)
        #endif
    }

    // MARK: - Things-style section headers

    @ViewBuilder private func sectionHeader(_ section: TaskSection) -> some View {
        if section.title.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if sectionsFold {
                        FoldChevron(open: !foldedSections.contains(section.id)).textRole(.header).frame(width: 18 * scale)
                    }
                    if list == .upcoming, let d = Day.date(section.id) {
                        Text(d.formatted(.dateTime.day()))
                            .textRole(.listTitle)
                            .foregroundStyle(.primary)
                        Text(Day.sectionTitle(section.id))
                            .textRole(.header)
                            .foregroundStyle(.secondary)
                    } else {
                        if section.id == "evening" {
                            Image(systemName: "moon.fill").foregroundStyle(Theme.indigo).textRole(.header)
                        }
                        Text(section.title)
                            .textRole(.header, weight: .bold)
                            .foregroundStyle(section.id == "overdue" ? Theme.red : .primary)
                        if let sub = section.subtitle {
                            Text(sub).textRole(.meta).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    // Collapsed: how many tasks it hides.
                    if sectionFolded(section.id), !section.tasks.isEmpty {
                        Text("\(section.tasks.count)").textRole(.meta).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Spacer(minLength: 0)
                    if let key = section.nodeKey, destination != .node(key) {
                        Button { selection = .node(key) } label: {
                            Image(systemName: "chevron.right.circle")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Abrir el proyecto")
                    } else if section.tasks.first.map({ $0.path == section.id }) == true {
                        Button { openURL(ObsidianLink.url(file: section.id)) } label: {
                            Image(systemName: "arrow.up.forward.app")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Abrir la nota en Obsidian")
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard sectionsFold else { return }
                withAnimation(.snappy) { foldedSections.formSymmetricDifference([section.id]) }
            }
            .foldAllHere(sectionsFold, section.id, open: !foldedSections.contains(section.id), tree: { shownFolds }, apply: applyFold)
            .textCase(nil)
            .padding(.top, 22)   // spacing separates, not a line
            #if os(macOS)
            .padding(.horizontal, 18)
            #endif
        }
    }

    private func reload() async {
        await store.refresh()
        if list == .logbook { await store.loadLogbook() }
    }

    /// Swipe right: complete (full swipe) or raise priority.
    @ViewBuilder private func leadingActions(_ t: TaskItem) -> some View {
        Button { store.toggleComplete(t) } label: {
            Label(t.isOpen ? "Hecha" : "Reabrir", systemImage: t.isOpen ? "checkmark" : "arrow.uturn.backward")
        }
        .tint(Theme.blue)
        if t.isOpen {
            Button { store.setPriority(t, t.priority == .high ? nil : .high) } label: {
                Label(t.priority == .high ? "Sin prioridad" : "Prioridad", systemImage: "flag")
            }
            .tint(Theme.orange)
        }
    }

    /// Swipe left: today, tomorrow, Monday (full swipe = today or tomorrow).
    @ViewBuilder private func trailingActions(_ t: TaskItem) -> some View {
        if t.isOpen {
            let isToday = t.whenDate.map { $0 <= store.today } ?? false
            Button { store.setWhen(t, isToday ? Day.offset(1) : store.today) } label: {
                Label(isToday ? "Mañana" : "Hoy", systemImage: isToday ? "sunrise" : "star.fill")
            }
            .tint(isToday ? Theme.indigo : Theme.yellow)
            // This evening, next week and Someday: on long press.
        }
        Button { store.deleteRequest = t } label: {
            Label("Borrar", systemImage: "trash")
        }
        .tint(Theme.red)
    }

    private var emptyTitle: String {
        if !query.isEmpty { return tr("Sin resultados") }
        if store.isFiltering { return tr("Nada con estos filtros") }
        return tr("Nada en \((projectPath == nil ? list.title : title).lowercased())")
    }

    private var emptyText: String {
        if store.isFiltering { return tr("Cambia la etiqueta, la prioridad o el tramo de eliminación (EL) de arriba.") }
        if let node {
            return node.path == nil ? tr("Asocia una nota o carpeta de Obsidian con «Editar».") : tr("No hay tareas abiertas en «\(node.link?.label ?? "")».")
        }
        switch list {
        case .someday: return tr("Las tareas con #\(AppSettings.somedayTag). Desliza una tarea a la izquierda → Algún día.")
        case .anytime: return tr("Las tareas que se pueden hacer ya: sin fecha de inicio futura.")
        case .today: return tr("Desliza una tarea a la izquierda en cualquier lista para traerla a Hoy.")
        case .inbox: return tr("Aquí salen las tareas recién creadas que aún no tienen fecha.")
        case .all: return tr("Aquí salen todas las tareas abiertas, de la más nueva a la más antigua.")
        case .logbook: return tr("Las tareas completadas en los últimos 14 días.")
        default: return ""
        }
    }
}

/// Large title with icon, as in Things.
struct ListHeader: View {
    let list: SmartList
    var titleOverride: String? = nil
    var icon: String? = nil
    @Environment(TaskStore.self) private var store

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon ?? list.icon)
                .foregroundStyle(icon == nil ? Theme.blue : .secondary)
                .textRole(.listTitle, weight: .semibold)
            Text(titleOverride ?? list.title)
                .textRole(.listTitle)
            // With a filter on: how many are shown out of the total (the sidebar number is the total).
            if store.isFiltering, titleOverride == nil, list != .logbook {
                Text("\(store.items(in: list).filter(\.isOpen).count) de \(store.count(list))")
                    .textRole(.meta)
                    .foregroundStyle(.secondary)
                    .help("Con el filtro de arriba se ven \(store.items(in: list).filter(\.isOpen).count) de las \(store.count(list)) tareas de la lista")
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 2)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Today and block tabs. Classifications update on their own: new items are classified on the Mac.
struct TodayTabBar: View {
    @Binding var tab: TodayTab
    var tabs = TodayTab.tasks
    /// What's being grouped («Hoy», «Notas diarias»…) and how many are being classified now.
    var what = tr("Hoy")
    var busy: Int? = nil
    /// Another name for «Lista»: in Agents, the normal list is by project.
    var listLabel: String? = nil
    @Environment(TaskStore.self) private var store

    private var working: Int { busy ?? store.classifying.count }

    private func help(_ t: TodayTab) -> String {
        switch t {
        case .list: listLabel.map { tr("\(what) por \($0.lowercased())") } ?? tr("\(what), sin agrupar")
        case .date: tr("\(what) por la fecha en que escribiste cada bloque, según el historial de Obsidian Sync")
        default: tr("\(what) por \(t.label.lowercased()). Lo hace la IA y se actualiza solo")
        }
    }

    var body: some View {
        FlowLayout(spacing: 2) {
            ForEach(tabs) { t in
                Button { tab = t } label: {
                    Text(t == .list ? listLabel ?? t.label : t.label)
                    .textRole(.pill, weight: tab == t ? .semibold : .regular)
                    .foregroundStyle(tab == t ? .primary : .secondary)
                    .padding(.horizontal, 11).padding(.vertical, 4)
                    .background(Capsule().fill(Color.secondary.opacity(tab == t ? 0.22 : 0)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(help(t))
                .explains("tabs")
                .accessibilityAddTraits(tab == t ? .isSelected : [])
            }
            if working > 0 {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Clasificando \(working)…").textRole(.pill).foregroundStyle(.secondary)
                }
                .padding(.vertical, 5)
            }
        }
    }
}

/// Area or project header: icon, name, «···» and the associated note (like notes in Things).
struct NodeHeader: View {
    let node: StructureNode
    let edit: () -> Void
    @Environment(\.openURL) private var openURL
    @Environment(TaskStore.self) private var store
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                NodeIcon(node: node).textRole(.listTitle, weight: .semibold)
                Text(node.name).textRole(.listTitle)
                Menu {
                    Button("Editar…", systemImage: "pencil", action: edit)
                    if let path = node.path, node.link?.type == .note { OpenNoteButton(path: path) }
                    Divider()
                    Button(node.isArea ? "Completar el área…" : "Completar el proyecto…", systemImage: "checkmark.circle") { confirming = true }
                } label: {
                    ToolIcon("ellipsis").foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                Spacer(minLength: 0)
            }
            if let link = node.link {
                Button {
                    if let path = node.path, link.type == .note { openURL(ObsidianLink.url(file: path)) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: link.type == .note ? "doc.text" : "folder")
                        let label = link.type == .folder ? link.target : link.label
                        Text(node.path == nil ? tr("\(label) (no la encuentro en el vault)") : label)
                        if !node.isArea, let o = node.open, let d = node.done, o + d > 0 {
                            Text("· \(d) de \(o + d) hechas").foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(node.path == nil ? Theme.red : .secondary)
                    .textRole(.meta)
                }
                .buttonStyle(.plain)
                .help("Abrir en Obsidian")
            }
            if let deadline = node.deadline {
                let d = Day.dueLabel(deadline, today: store.today)
                Label(d.urgent ? d.text : tr("Fecha límite: \(d.text)"), systemImage: "flag.fill")
                    .foregroundStyle(d.urgent ? Theme.red : .secondary)
                    .textRole(.meta)
            }
        }
        .padding(.bottom, 2)
        .confirmationDialog("¿Completar «\(node.name)»?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Completar \(store.count(node)) tareas y el \(node.isArea ? tr("área") : tr("proyecto"))") {
                Task { await store.completeProject(node) }
            }
        } message: {
            Text("Se marcan como hechas sus tareas abiertas (también las de sus subproyectos) y pasa a Completadas. Se puede reabrir desde allí.")
        }
    }
}

/// Today's calendar events, in a box like the one in Things.
struct CalendarBox: View {
    let events: [CalendarService.Event]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(events) { e in
                HStack(spacing: 6) {
                    if let time = e.time {
                        Text(time).foregroundStyle(e.color).monospacedDigit()
                    } else {
                        RoundedRectangle(cornerRadius: 1).fill(e.color).frame(width: 3, height: 14)
                    }
                    Text(e.title).foregroundStyle(.primary).lineLimit(1)
                }
                .textRole(.meta)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.secondary.opacity(0.05)))
    }
}

/// Filters: a single «Filtrar» button that opens a panel (a sheet on iPhone). Next to it, only the active filters, each
/// with its ✕, and the sort order. There used to be about 20 pills always visible.
struct FilterBar: View {
    var showDoneSort = false
    /// Only the filters: the board has its own order and no table columns.
    var onlyFilters = false
    @Environment(TaskStore.self) private var store
    @Environment(\.viewKey) private var viewKey
    @State private var open = false

    var body: some View {
        FlowLayout(spacing: 6) {
            Button { open.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: store.isFiltering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    Text("Filtrar")
                }
                .textRole(.pill, weight: .medium)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9).padding(.vertical, 3)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Filtrar por etiqueta, prioridad o EL")
            .explains("filters")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                options
                    .padding(16)
                    #if os(macOS)
                    .frame(width: 380)
                    #endif
                    .presentationDetents([.medium, .large])
                    .environment(store)
            }
            ForEach(activeChips, id: \.label) { chip in
                Button(action: chip.clear) {
                    HStack(spacing: 4) {
                        Text(chip.label)
                        Image(systemName: "xmark").imageScale(.small)
                    }
                    .textRole(.pill)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(Capsule().fill(Color.secondary.opacity(0.14)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Quitar este filtro")
            }
            if !onlyFilters {
                sortControls
                #if os(macOS)
                ColumnsButton()
                #endif
            }
        }
    }

    private struct Chip { var label: String; var clear: () -> Void }

    private var activeChips: [Chip] {
        var out: [Chip] = []
        if let tag = store.tagFilter {
            let name = tag == TaskStore.untagged ? tr("Sin etiqueta") : tag == TaskItem.parallelTag ? tr("Paralelo")
                : tag == TaskItem.firstHourTag ? tr("1ª hora") : "#\(tag)"
            out.append(Chip(label: name) { store.tagFilter = nil })
        }
        for p in Priority.allCases where store.priorityFilter.contains(p) {
            out.append(Chip(label: tr("Prioridad \(p.label.lowercased())")) { store.togglePriorityFilter(p) })
        }
        if store.noPriorityFilter {
            out.append(Chip(label: tr("Sin prioridad")) { store.noPriorityFilter = false })
        }
        for b in ELBand.allCases where store.elFilter.contains(b) {
            out.append(Chip(label: "EL \(b.label)") { store.toggleELFilter(b) })
        }
        return out
    }

    /// The panel: tags, priority and EL, in groups.
    private var options: some View {
        VStack(alignment: .leading, spacing: 14) {
            group(tr("Etiqueta")) {
                ForEach(store.filterTags, id: \.self) { tag in
                    pill(tag, selected: store.tagFilter == tag) { store.tagFilter = store.tagFilter == tag ? nil : tag }
                }
                pill(tr("Sin etiqueta"), selected: store.tagFilter == TaskStore.untagged) {
                    store.tagFilter = store.tagFilter == TaskStore.untagged ? nil : TaskStore.untagged
                }
                pill(tr("Paralelo"), selected: store.tagFilter == TaskItem.parallelTag) {
                    store.tagFilter = store.tagFilter == TaskItem.parallelTag ? nil : TaskItem.parallelTag
                }
                pill(tr("1ª hora"), selected: store.tagFilter == TaskItem.firstHourTag) {
                    store.tagFilter = store.tagFilter == TaskItem.firstHourTag ? nil : TaskItem.firstHourTag
                }
            }
            group(tr("Prioridad (se pueden marcar varias)")) {
                ForEach(Priority.allCases) { p in
                    pill(p.label, selected: store.priorityFilter.contains(p)) { store.togglePriorityFilter(p) }
                }
                pill(tr("Sin prioridad"), selected: store.noPriorityFilter) { store.noPriorityFilter.toggle() }
            }
            group(tr("Eliminación, EL (se pueden marcar varios)")) {
                ForEach(ELBand.allCases) { b in
                    pill(b.label, selected: store.elFilter.contains(b)) { store.toggleELFilter(b) }
                        .help(b.help)
                }
            }
            if store.isFiltering {
                Button("Quitar todos los filtros") { store.clearFilters() }
                    .buttonStyle(.plain).foregroundStyle(Theme.blue).textRole(.meta, weight: .medium)
            }
        }
    }

    private func group<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).textRole(.meta, weight: .semibold).foregroundStyle(.secondary)
            FlowLayout(spacing: 6) { content() }
        }
    }

    @ViewBuilder private var sortControls: some View {
        let sort = store.sort(in: viewKey)
        HStack(spacing: 4) {
            Menu {
                Picker("Ordenar por", selection: Binding(get: { sort.key }, set: { store.tapSort($0, in: viewKey) })) {
                    ForEach(SortKey.allCases.filter { (![.done, .cancelled].contains($0) || showDoneSort) && ($0 != .auto || viewKey != SmartList.all.rawValue) }) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                if sort.key != .auto {
                    Divider()
                    Picker("Sentido", selection: Binding(get: { sort.ascending }, set: { store.setSort(.init(key: sort.key, ascending: $0), in: viewKey) })) {
                        Text("↑ " + sort.key.directionLabel(ascending: true)).tag(true)
                        Text("↓ " + sort.key.directionLabel(ascending: false)).tag(false)
                    }
                    .pickerStyle(.inline)
                }
                Divider()
                Toggle("Mostrar la fecha de creación (➕)", isOn: Binding(get: { store.showCreated }, set: { store.showCreated = $0 }))
            } label: {
                HStack(spacing: 3) {
                    ToolIcon("arrow.up.arrow.down", side: 13)
                    if sort.key != .auto {
                        Text(sort.key.label + (sort.ascending ? " ↑" : " ↓"))
                    }
                }
                .textRole(.pill)
                .foregroundStyle(.secondary)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Ordenar las tareas y mostrar u ocultar la fecha de creación")
        }
        .padding(.leading, 8)
    }

    /// Panel option: gray text; the selected one, in a gray pill with black text.
    private func pill(_ text: String, selected: Bool, color: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .textRole(.pill, weight: selected ? .semibold : .medium)
                .lineLimit(1)
                .foregroundStyle(color ?? (selected ? Color.primary : Color.secondary))
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Capsule().fill(selected ? Color.secondary.opacity(0.18) : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Long-press menu (and right-click on Mac).
struct TaskMenu: View {
    let task: TaskItem
    var move: () -> Void = {}
    var calendar: () -> Void = {}
    @Environment(TaskStore.self) private var store
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button { store.toggleComplete(task) } label: {
            Label(task.isOpen ? "Completar" : "Reabrir", systemImage: "checkmark.square")
        }
        if let c = task.code {
            Button { ShortCode.copy(c); store.toast = tr("Copiado: \(c)") } label: { Label("Copiar \(c)", systemImage: "number") }
        } else if task.isOpen {
            Button { store.apply(task, TaskChanges(uid: true)) } label: { Label("Dar código TF", systemImage: "number") }
        }
        if task.isOpen {
            ColumnMenu(task: task)
            Button { store.addToDay([task]) } label: { Label("Añadir al plan del día", systemImage: "list.number") }
            Menu {
                Button("Hoy") { store.setWhen(task, Day.today) }
                Button("Esta tarde") { store.setEvening(task) }
                Button("Mañana") { store.setWhen(task, Day.offset(1)) }
                Button("Este fin de semana") { store.setWhen(task, Day.weekend) }
                Button("La semana que viene") { store.setWhen(task, Day.nextWeek) }
                Divider()
                let someday = store.isSomeday(task)
                Button(someday ? "Sacar de Algún día" : "Algún día") { store.setSomeday(task, !someday) }
                if task.whenDate != nil {
                    Divider()
                    Button("Quitar fecha", role: .destructive) { store.setWhen(task, nil) }
                }
            } label: { Label("Cuándo", systemImage: "calendar") }
            Menu { SnoozeMenuItems { store.setWhen(task, $0) } } label: { Label("Posponer", systemImage: "clock") }
            Button { store.setTag(task, TaskItem.parallelTag, on: !task.isParallel) } label: {
                Label(task.isParallel ? "Quitar «en paralelo»" : "Se puede en paralelo", systemImage: "arrow.triangle.branch")
            }
            Button { store.setTag(task, TaskItem.firstHourTag, on: !task.isFirstHour) } label: {
                Label(task.isFirstHour ? "Quitar «a primera hora»" : "A primera hora", systemImage: "sunrise")
            }
            Button { Task { await store.advise([task]) } } label: { Label("Analizar con IA", systemImage: "sparkles") }
            Menu {
                ForEach(Priority.allCases) { p in
                    Button("\(p.emoji) \(p.label)") { store.setPriority(task, p) }
                }
                if task.priority != nil {
                    Divider()
                    Button("Sin prioridad") { store.setPriority(task, nil) }
                }
            } label: { Label("Prioridad", systemImage: "flag") }
            Menu {
                ForEach(store.filterTags, id: \.self) { tag in
                    let has = task.tags.contains { $0.lowercased() == tag.lowercased() }
                    Button { store.setTag(task, tag, on: !has) } label: {
                        if has { Label("#\(tag)", systemImage: "checkmark") } else { Text("#\(tag)") }
                    }
                }
            } label: { Label("Etiquetas", systemImage: "tag") }
        }
        if task.isOpen, let path = task.proj, !path.isEmpty, ProjectBoard.isLoose(task.path) {
            Menu {
                Button("Mover a su nota") { Task { await store.move(task, to: path) } }
                Button("No es de este proyecto") { Task { await store.setTaskProject(task, "") } }
            } label: { Label("Proyecto: \(store.projectName(path))", systemImage: "folder") }
        }
        Button(action: move) { Label("Mover a…", systemImage: "arrow.right") }
        Button(action: calendar) { Label("Añadir a Calendario…", systemImage: "calendar.badge.plus") }
        Divider()
        Button { openURL(ObsidianLink.url(for: task)) } label: {
            Label("Abrir «\(task.note)» en Obsidian", systemImage: "arrow.up.forward.app")
        }
        ForEach(task.links.prefix(5)) { link in
            Button { openURL(link.url) } label: {
                Label(link.title, systemImage: link.isObsidian ? "doc.text" : "link")
            }
        }
        Divider()
        Button(role: .destructive) { store.deleteRequest = task } label: {
            Label("Borrar de la nota…", systemImage: "trash")
        }
    }
}
