import SwiftUI

/// «Notas diarias»: the last 14, each with its text blocks (tasks already appear in the lists). Each block can be
/// rewritten, turned into a task, moved to another note or folder, or deleted. With `source: .diary` it's «Investigación
/// diaria»: a single long note; the first 30 blocks and «Más» are shown, and its tasks move out to another note («Ya son
/// tareas»). With `source: .bookmarks` it's «Marcadores»: the unprocessed X and LinkedIn ones, one per block.
struct DailyNotesView: View {
    var source: BlockSource = .daily
    @Binding var selection: Destination?
    @Environment(TaskStore.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var open: String?
    @State private var collapsed: Set<String> = []
    @State private var moving: DailyBlock?
    @State private var search = ""
    @State private var confirmApply: DailyNote?
    /// Bookmarks: hidden networks (X, LinkedIn), one per line. Remembered across sessions.
    @AppStorage("marcadores.ocultas") private var hiddenNets = ""
    /// «Investigación diaria»: how many blocks are shown, in what order, and those that are already tasks.
    @State private var limit = 30
    @AppStorage("diary.orden") private var diaryOrder: DiaryOrder = .note
    @State private var showDone = false
    @State private var openTaskID: String?
    @State private var detail: TaskItem?

    /// Each section's tab (List, Date, Topic…), separately.
    @AppStorage("diarias.pestana") private var dailyTab: TodayTab = .list
    @AppStorage("diary.pestana") private var diaryTab: TodayTab = .list
    @AppStorage("marcadores.pestana") private var bookmarksTab: TodayTab = .list
    /// «Investigación diaria» has hundreds of blocks: its groups start collapsed; here, the open ones.
    @State private var opened: Set<String> = []

    private var tab: TodayTab { isDaily ? dailyTab : isDiary ? diaryTab : bookmarksTab }
    private var tabBinding: Binding<TodayTab> { isDaily ? $dailyTab : isDiary ? $diaryTab : $bookmarksTab }
    /// «Fecha» in the two that have it: Investigación diaria (when it was written) and Marcadores (when it was
    /// published).
    private var tabs: [TodayTab] { isDaily ? TodayTab.tasks : TodayTab.allCases }
    /// Investigación diaria and Marcadores can be sorted by EL and by date.
    private var sortable: Bool { !isDaily }

    enum DiaryOrder: String, CaseIterable {
        case note, newest, oldest, elLow, elHigh
        var label: String {
            switch self {
            case .note: tr("Como en la nota")
            case .newest: tr("Lo último que escribí, primero")
            case .oldest: tr("Lo más antiguo, primero")
            case .elLow: tr("EL más bajo primero (lo que se queda)")
            case .elHigh: tr("EL más alto primero (para borrar)")
            }
        }
    }

    private var query: String { search.trimmingCharacters(in: .whitespaces) }

    private var hidden: Set<String> { source != .bookmarks ? [] : Set(hiddenNets.split(separator: "\n").map(String.init)) }
    private func netName(_ n: DailyNote) -> String { ((n.path as NSString).lastPathComponent as NSString).deletingPathExtension }

    /// The visible notes: without the hidden networks and, when searching, only with the matching blocks.
    private var notes: [DailyNote] {
        let all = store.notes(source).filter { !hidden.contains(netName($0)) }.map(sorted)
        guard !query.isEmpty else { return all }
        return all.compactMap { n in
            var n = n
            n.blocks = n.blocks.filter { "\($0.text) \($0.digest?.title ?? "") \($0.digest?.text ?? "")".localizedStandardContains(query) }
            return n.blocks.isEmpty ? nil : n
        }
    }

    private func sorted(_ n: DailyNote) -> DailyNote {
        guard sortable, diaryOrder != .note else { return n }
        var n = n
        let byDate = diaryOrder == .newest || diaryOrder == .oldest
        let up = diaryOrder == .oldest || diaryOrder == .elLow
        // Those without EL (or date) yet go last. On equal values, the note's order.
        n.blocks = n.blocks.enumerated().map { ($0.offset, $0.element, byDate ? $0.element.added : $0.element.el) }.sorted { a, b in
            guard let x = a.2, let y = b.2 else { return (a.2 == nil ? 1 : 0, a.0) < (b.2 == nil ? 1 : 0, b.0) }
            return x == y ? a.0 < b.0 : (up ? x < y : x > y)
        }.map(\.1)
        return n
    }

    /// What gets rendered from a note: in «Investigación diaria», in batches (the note has hundreds of blocks).
    private func shown(_ n: DailyNote) -> DailyNote {
        guard isDiary, query.isEmpty, n.blocks.count > limit else { return n }
        var n = n
        n.blocks = Array(n.blocks.prefix(limit))
        return n
    }

    private var total: Int { store.notes(source).reduce(0) { $0 + $1.blocks.count } }

    private func toggleNet(_ name: String) {
        var h = hidden
        if h.contains(name) { h.remove(name) } else { h.insert(name) }
        hiddenNets = h.sorted().joined(separator: "\n")
    }

    /// Bookmarks: a button per network to show or hide it. Both, one or none can be shown.
    private var netPicker: some View {
        HStack(spacing: 8) {
            ForEach(store.notes(source)) { n in
                let name = netName(n)
                let on = !hidden.contains(name)
                Button { toggleNet(name) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        Text("\(name) · \(n.blocks.count)")
                    }
                    .textRole(.pill, weight: on ? .semibold : .regular)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(on ? Theme.blue.opacity(0.14) : Color.secondary.opacity(0.08), in: Capsule())
                    .foregroundStyle(on ? Theme.blue : .secondary)
                }
                .buttonStyle(.plain)
                .help(on ? "Ocultar los marcadores de \(name)" : "Ver los marcadores de \(name)")
            }
            Spacer()
        }
    }

    var body: some View {
        List {
            header
                .listRowSeparator(.hidden)
                .listRowInsets(insets(top: 12))
            if isDiary, !store.diaryDone.isEmpty, query.isEmpty { doneSection }
            if source == .bookmarks, !store.notes(source).isEmpty {
                netPicker
                    .listRowSeparator(.hidden)
                    .listRowInsets(insets(top: 2))
            }

            if total > 0 {
                let bar = TodayTabBar(tab: tabBinding, tabs: tabs, what: name, busy: classifyingCount, listLabel: source == .bookmarks ? tr("Red") : nil)
                let fold = FoldButtons(tree: foldTree, apply: applyFold)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Gap.l) { bar; fold; Spacer(minLength: 0) }
                    VStack(alignment: .leading, spacing: Gap.s) { bar; fold }
                }
                    .listRowSeparator(.hidden)
                    .listRowInsets(insets(top: 2))
            }

            if let groups = shownGroups {
                groupRows(groups)
            } else {
            ForEach(notes) { full in
                let note = shown(full)
                noteHeader(note, total: full.blocks.count)
                    .listRowSeparator(.hidden)
                    .listRowInsets(insets(top: 14))
                if !collapsed.contains(note.path) {
                    ForEach(note.blocks) { b in blockRow(b, origin: isDiary ? b.heading : nil) }
                    if note.blocks.count < full.blocks.count {
                        Button { limit += 30 } label: {
                            Label("Más (quedan \(full.blocks.count - note.blocks.count))", systemImage: "chevron.down.circle")
                                .textRole(.title).foregroundStyle(Theme.blue)
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowSeparator(.hidden)
                        .listRowInsets(insets())
                    }
                }
            }

            }

            if notes.isEmpty, !store.isLoading(source), query.isEmpty, !hidden.isEmpty, total > 0 {
                ContentUnavailableView("Todo oculto", systemImage: "eye.slash",
                                       description: Text("Pulsa X o LinkedIn arriba para ver sus marcadores."))
                    .listRowSeparator(.hidden)
                    .padding(.top, 40)
            } else if notes.isEmpty, !store.isLoading(source) {
                ContentUnavailableView(query.isEmpty ? (source == .bookmarks ? "No hay marcadores" : "No hay bloques") : "Sin resultados",
                                       systemImage: icon,
                                       description: Text(query.isEmpty
                                                         ? (isDaily ? "Las últimas 14 notas diarias no tienen texto suelto: todo está procesado."
                                                                    : isDiary ? "La nota «Investigación diaria» no tiene texto suelto: todo está procesado."
                                                                    : "No queda ningún marcador de X ni de LinkedIn por procesar.")
                                                         : "Ningún bloque contiene «\(query)»."))
                    .listRowSeparator(.hidden)
                    .padding(.top, 40)
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .animation(.default, value: store.notes(source))
        .animation(.snappy, value: open)
        .navigationTitle(name)
        #if os(macOS)
        .toolbar(removing: .title)
        #else
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .searchable(text: $search, prompt: source == .bookmarks ? "Buscar en los marcadores" : "Buscar en los bloques")
        .sheet(item: $detail) { t in
            NavigationStack { TaskDetailView(taskID: t.id) }
                #if os(macOS)
                .frame(minWidth: 460, minHeight: 520)
                #endif
        }
        .refreshable { await store.load(source) }
        .task {
            await store.load(source)
            #if DEBUG
            // FAENA_EXPAND=1 opens a block with related tasks (for test screenshots).
            if ProcessInfo.processInfo.environment["FAENA_EXPAND"] != nil { open = notes.flatMap(\.blocks).first { $0.cls?.related?.count ?? 0 > 1 || $0.digest != nil }?.id }
            #endif
            async let el: Void = store.scoreMissing(source)
            async let classes: Void = store.classifyBlocks(source)
            _ = await (el, classes)
            await store.subdivide()
        }
        #if os(macOS)
        .onKeyPress(.escape) {
            guard open != nil else { return .ignored }
            open = nil
            return .handled
        }
        #endif
        .confirmationDialog("¿Aplicar la primera propuesta de \(confirmApply.map { store.pendingSuggestions($0) } ?? 0) bloques\(isDaily ? tr(" de este día") : "")?",
                            isPresented: Binding(get: { confirmApply != nil }, set: { if !$0 { confirmApply = nil } })) {
            Button("Aplicar") { if let n = confirmApply { Task { await store.applyFirstSuggestions(n) } } }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Cada bloque se convierte en tarea, se mueve o se borra según su primera propuesta. Lo borrado va a la papelera.")
        }
        .sheet(item: $moving) { b in
            MoveBlockSheet(block: b)
                #if os(macOS)
                .frame(minWidth: 480, minHeight: 520)
                #endif
        }
        .toolbar {
            ToolbarItem {
                Button { Task { await store.load(source) } } label: {
                    if store.isLoading(source) { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                }
                .help("Volver a leer: \(name)")
            }
        }
    }

    /// The tab's groups or, in Marcadores, the ones the AI made. With what's there now: processed items disappear and
    /// ungrouped ones go last (`restTitle`).
    private var shownGroups: [AIGroup]? {
        tab == .list ? nil : tab.groups(notes.flatMap(\.blocks))
    }

    private var restTitle: String { tab == .date ? tr("Sin fecha") : tr("Sin clasificar") }

    private func groupRows(_ groups: [AIGroup]) -> some View {
        let blocks = notes.flatMap(\.blocks)
        let byID = Dictionary(blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ForEach(GroupRow.rows(groups, order: blocks.map(\.id), rest: restTitle, isOpen: isOpen)) { row in
            switch row {
            case .group(let g, let depth, let count, let open):
                groupHeader(g, depth: depth, count: count, isOpen: open)
                    .listRowSeparator(.hidden)
                    .listRowInsets(insets(top: depth == 0 ? 12 : 4))
            case .item(let id, let depth):
                if let b = byID[id] { blockRow(b, origin: originLabel(b)).padding(.leading, Self.indent(depth - 1)) }
            }
        }
    }

    private static func indent(_ depth: Int) -> CGFloat {
        #if os(iOS)
        CGFloat(max(depth, 0)) * 12
        #else
        CGFloat(max(depth, 0)) * 18
        #endif
    }

    private func isOpen(_ g: AIGroup) -> Bool { isOpen(g.id) }

    private func isOpen(_ id: String) -> Bool {
        isDiary && query.isEmpty ? opened.contains(id) : !collapsed.contains("g:" + id)
    }

    /// The ones in this section that the AI is classifying now.
    private var classifyingCount: Int {
        guard !store.classifyingBlocks.isEmpty else { return 0 }
        return store.notes(source).reduce(0) { $0 + $1.blocks.filter { store.classifyingBlocks.contains($0.id) }.count }
    }

    private func originLabel(_ b: DailyBlock) -> String? { isDaily ? Day.label(b.note) : isDiary ? b.heading : b.note }

    /// Tasks that came out of «Investigación diaria» and are still open.
    @ViewBuilder private var doneSection: some View {
        Button { showDone.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(showDone ? 90 : 0))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                Text("Ya son tareas").textRole(.header).foregroundStyle(Theme.blue)
                Text("\(store.diaryDone.count)").textRole(.meta).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Las tareas que has sacado de esta nota. También salen en Hoy")
        .listRowSeparator(.hidden)
        .listRowInsets(insets(top: 12))
        if showDone {
            ForEach(store.diaryDone) { t in
                Group {
                    if openTaskID == t.id {
                        TaskCard(task: t, close: { openTaskID = nil }, openFull: { detail = t }, openTask: { detail = $0 })
                    } else {
                        TaskRow(task: t, showNote: false)
                            .contentShape(Rectangle())
                            .onTapGesture { openTaskID = t.id }
                    }
                }
                .listRowSeparator(.hidden)
                .listRowInsets(insets())
            }
        }
    }

    /// What can be collapsed: the tab's groups or, in «Lista», the notes.
    private var foldTree: FoldTree {
        if let groups = shownGroups {
            return FoldTree(nodes: FoldNode.groups(groups, order: notes.flatMap(\.blocks).map(\.id)), isOpen: isOpen)
        }
        return FoldTree(nodes: notes.map { FoldNode(id: $0.path) }) { !collapsed.contains($0) }
    }

    private func applyFold(_ c: FoldTree.Change) {
        let key = { (id: String) in shownGroups == nil ? id : "g:" + id }
        collapsed = collapsed.subtracting(c.open.map(key)).union(c.close.map(key))
        opened = opened.subtracting(c.close).union(c.open)
    }

    private func groupHeader(_ g: AIGroup, depth: Int, count: Int, isOpen: Bool) -> some View {
        let key = "g:" + g.id
        return Button {
            if isOpen { collapsed.insert(key); opened.remove(g.id) } else { collapsed.remove(key); opened.insert(g.id) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                Text(trName(g.title))
                    .textRole(depth == 0 ? .header : .title, weight: depth == 2 ? .medium : .semibold)
                    .foregroundStyle(.primary)
                Text("\(count)").textRole(.meta).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
            }
            .padding(.vertical, depth == 0 ? 0 : 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foldAllHere(depth == 0, g.id, open: isOpen, tree: { foldTree }, apply: applyFold)
        .padding(.leading, Self.indent(depth))
    }

    private func blockRow(_ b: DailyBlock, origin: String? = nil) -> some View {
        Group {
            if open == b.id {
                BlockCard(block: b, close: { open = nil }, move: { moving = b }, openTask: { detail = $0 })
            } else {
                BlockRow(block: b, move: { moving = b }, origin: origin)
                    .contentShape(Rectangle())
                    .onTapGesture { open = b.id }
                    .draggable("faena-block:" + b.id)
                    #if os(iOS)
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button { Task { await store.blockOp(b, op: "task") } } label: { Label("Tarea", systemImage: "checklist") }
                            .tint(Theme.blue)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { Task { await store.blockOp(b, op: "delete") } } label: { Label("Borrar", systemImage: "trash") }
                        Button { moving = b } label: { Label("Mover", systemImage: "folder") }
                            .tint(Theme.indigo)
                        Button { Task { await store.snooze(b, until: Day.offset(7)) } } label: { Label("1 semana", systemImage: "clock") }
                            .tint(Theme.orange)
                    }
                    #endif
            }
        }
        .listRowSeparator(.hidden)
        .listRowInsets(insets())
    }

    /// What's snoozed: one click brings it back. Everything not used daily, in a single «···»: sort order, days and
    /// snoozed.
    private var moreMenu: some View {
        Menu {
            if isDaily {
                Menu("Mirar hacia atrás: \(store.dailyDays) días") {
                    ForEach([14, 30, 60, 120], id: \.self) { d in
                        Button("Últimos \(d) días") {
                            store.dailyDays = d
                            Task { await store.load(source); await store.scoreMissing(source); await store.classifyBlocks(source) }
                        }
                    }
                }
            }
            if sortable {
                Picker("Orden", selection: $diaryOrder) {
                    ForEach(DiaryOrder.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            }
            let list = store.snoozed(source)
            if !list.isEmpty {
                Menu("\(list.count) pospuestos: que vuelva ahora") {
                    ForEach(list) { s in
                        Button("\(Day.label(s.until)) · \(s.title.prefix(60))") { Task { await store.unsnooze(s, in: source) } }
                    }
                }
            }
        } label: {
            ToolIcon("ellipsis.circle").foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Orden, días y pospuestos")
    }

    /// On iPhone, the title takes up almost the whole line: the number goes below.
    private var narrowTitle: Bool {
        #if os(iOS)
        source != .bookmarks
        #else
        false
        #endif
    }

    private var countText: some View {
        Text(store.isLoading(source) && store.notes(source).isEmpty ? "Leyendo…"
             : isDiary ? "\(total) bloques"
             : isDaily ? "\(total) bloques en \(store.notes(source).count) notas"
             : hidden.isEmpty ? "\(total) sin procesar" : "\(notes.reduce(0) { $0 + $1.blocks.count }) de \(total) sin procesar")
            .textRole(.meta).foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            titleLine
            if narrowTitle { countText }
        }
        .padding(.bottom, 4)
    }

    private var titleLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.blue).textRole(.listTitle)
            Text(name).textRole(.listTitle)
                .lineLimit(1).fixedSize()   // on iPad in portrait it split into two lines
            if !narrowTitle { countText }
            Spacer()
            if store.scoring {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Puntuando EL…").textRole(.pill).foregroundStyle(.secondary) }
            }
            moreMenu
        }
    }

    /// Each day's «✨»: the AI suggests what to do with that day's blocks (only those without a suggestion).
    @ViewBuilder private func daySuggest(_ note: DailyNote) -> some View {
        if store.isSuggesting(note) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Proponiendo…").textRole(.pill).foregroundStyle(.secondary)
            }
        } else {
            let missing = note.blocks.filter { store.suggestions[$0.id] == nil }
            let pending = store.pendingSuggestions(note)
            Menu {
                Button("Proponer para los \(missing.count) bloques sin propuesta", systemImage: "sparkles") { Task { await store.suggest(missing) } }
                    .disabled(missing.isEmpty)
                Button(isDaily ? "Volver a proponer para todo el día" : "Volver a proponer para todos", systemImage: "arrow.triangle.2.circlepath") { Task { await store.suggest(note.blocks) } }
                if pending > 0 {
                    Divider()
                    Button("Aplicar la primera propuesta de cada bloque (\(pending))…", systemImage: "checkmark.circle") { confirmApply = note }
                }
            } label: {
                HStack(spacing: 4) { ToolIcon("sparkles", side: 12); Text("Proponer") }
                    .lineLimit(1).fixedSize()
                    .textRole(.pill)
                    .foregroundStyle(Theme.blue)
            } primaryAction: {
                Task { await store.suggest(missing.isEmpty ? note.blocks : missing) }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("La IA propone qué hacer con los bloques \(isDaily ? tr("de este día") : tr("de esta lista")) (tarea, a qué nota o carpeta, borrar). Nada cambia hasta que haces clic en una propuesta")
        }
    }

    private func noteHeader(_ note: DailyNote, total: Int) -> some View {
        let isOpen = !collapsed.contains(note.path)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button {
                    if isOpen { collapsed.insert(note.path) } else { collapsed.remove(note.path) }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)
                        Text(isDaily ? Day.label(note.date) : isDiary ? tr("Por procesar") : note.date).textRole(.header).foregroundStyle(Theme.blue)
                        Text(note.blocks.count < total ? "\(note.blocks.count) de \(total)" : "\(total)")
                            .textRole(.meta).foregroundStyle(.secondary).monospacedDigit()
                            .lineLimit(1).fixedSize()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(isDaily ? tr("Nota diaria") : isDiary ? tr("Nota") : tr("Marcadores de")) \(note.date). Clic: \(isOpen ? tr("plegar") : tr("desplegar"))")
                Spacer()
                if !note.blocks.isEmpty { daySuggest(note) }
                Button { openURL(ObsidianLink.url(file: note.path)) } label: { Image(systemName: "arrow.up.forward.app") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Abrir la nota en Obsidian")
            }
            .foldAllHere(!isDiary, note.path, open: isOpen, tree: { foldTree }, apply: applyFold)
            Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1)
        }
    }

    private var isDaily: Bool { source == .daily }
    private var isDiary: Bool { source == .diary }
    private var name: String {
        switch source { case .daily: tr("Notas diarias"); case .diary: tr("Investigación diaria"); case .bookmarks: tr("Marcadores") }
    }
    private var icon: String {
        switch source { case .daily: "note.text"; case .diary: "tray.full"; case .bookmarks: "bookmark" }
    }

    private func insets(top: CGFloat = 0) -> EdgeInsets {
        #if os(macOS)
        EdgeInsets(top: top, leading: 28, bottom: 0, trailing: 28)
        #else
        EdgeInsets(top: top, leading: 18, bottom: 0, trailing: 16)
        #endif
    }
}

/// A block's «EL 40 %» pill.
struct BlockELPill: View {
    let el: Int
    var why: String?

    var body: some View {
        Text("EL \(el)%")
            .textRole(.pill, weight: .semibold)
            .foregroundStyle(Eliminator.color(el))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(Eliminator.color(el).opacity(0.12)))
            .fixedSize()
            .help(tr("Eliminator: \(el) % de probabilidad de que sobre") + (why.map { tr(". Motivo: \($0)") } ?? ""))
    }
}

/// Block row: first line and, below it, up to three more lines. On hover, the buttons to turn into a task, move and
/// delete.
struct BlockRow: View {
    let block: DailyBlock
    var move: () -> Void
    /// Where it comes from (when grouping by topic, the note's date or the network).
    var origin: String? = nil
    @Environment(TaskStore.self) private var store
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "text.alignleft").foregroundStyle(.secondary).textRole(.meta)
            VStack(alignment: .leading, spacing: 2) {
                Text(NotesEditor.inline(block.digest?.title ?? block.title))
                    .textRole(.title)
                    .tint(Theme.blue)
                    .fixedSize(horizontal: false, vertical: true)
                if let d = block.digest, d.title != nil {
                    // Bookmarks: what it's about, and whose it is; the original text shows on opening it.
                    if let p = d.text?.split(separator: "\n").first {
                        Text(p.trimmingPrefix("- ")).textRole(.meta).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if let a = BookmarkText(block.lines).author {
                        Text(a).textRole(.pill).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else if !block.rest.isEmpty {
                    Text(block.rest.prefix(3).map(Self.plain).joined(separator: "\n") + (block.rest.count > 3 ? "\n…" : ""))
                        .textRole(.meta)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
                if origin != nil || block.el != nil || block.added != nil {
                    FlowLayout(spacing: 8) {
                        if let o = origin { Text(o).textRole(.pill).foregroundStyle(.secondary).lineLimit(1) }
                        if let d = dateText {
                            HStack(spacing: 4) { Image(systemName: sameDay ? "clock" : "calendar"); Text(d) }
                                .textRole(.pill).foregroundStyle(.secondary)
                                .lineLimit(1).fixedSize()
                                .help(block.addedDetail ?? "")
                        }
                        if let el = block.el { BlockELPill(el: el, why: block.elReason) }
                        if block.cls?.related?.contains(where: { $0.dup == true }) == true, store.related(to: block).contains(where: \.dup) {
                            HStack(spacing: 4) { Image(systemName: "doc.on.doc"); Text("Ya hay una tarea parecida") }
                                .textRole(.pill, weight: .semibold).foregroundStyle(Color.orange)
                                .lineLimit(1).fixedSize()
                                .help("La IA cree que esto ya está apuntado como tarea. Abre el bloque y compara")
                        }
                    }
                }
                SuggestionChips(block: block)
            }
            Spacer(minLength: 8)
            if store.blockBusy.contains(block.id) {
                ProgressView().controlSize(.small)
            } else {
                #if os(macOS)
                if hovering { BlockActions(block: block, move: move, compact: true) }
                #endif
            }
        }
        .padding(.vertical, TaskRow.rowPadding)
        #if os(macOS)
        .onHover { hovering = $0 }
        #endif
        .contextMenu { BlockMenuItems(block: block, move: move) }
    }

    /// When it was written. In a daily note, if it was that same day, the time is enough.
    private var dateText: String? {
        sameDay ? block.addedDate.map(BlockDate.time) : block.addedLabel
    }

    private var sameDay: Bool { block.addedBefore != true && block.addedDate.map(Day.string) == block.note }

    /// Preview line: indentation becomes spaces and «- » becomes «• ».
    static func plain(_ l: String) -> String {
        let indent = l.prefix { $0 == "\t" || $0 == " " }
        let level = indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 4
        var t = l.dropFirst(indent.count)
        if t.hasPrefix("- ") || t.hasPrefix("* ") { t = "• " + t.dropFirst(2) }
        return String(repeating: "   ", count: level) + t
    }
}

/// Block buttons: task, move (with recent destinations and projects), delete.
struct BlockActions: View {
    let block: DailyBlock
    var move: () -> Void
    var compact = false
    @Environment(TaskStore.self) private var store

    /// On iPhone the buttons don't fit on one line: they wrap to the next one.
    private var layout: AnyLayout {
        #if os(iOS)
        AnyLayout(FlowLayout(spacing: 14))
        #else
        AnyLayout(HStackLayout(spacing: compact ? 10 : 14))
        #endif
    }

    var body: some View {
        layout {
            Button { Task { await store.blockOp(block, op: "task") } } label: {
                label(tr("Tarea"), "checklist")
            }
            .help("Convertir en tarea: la primera línea es la tarea y el resto, sus notas")
            Menu { MoveMenuItems(block: block, more: move) } label: {
                label(tr("Mover"), "folder")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Llevar el bloque a otra nota (al principio, al final o bajo un encabezado) o a una nota nueva en una carpeta")
            Menu { SnoozeMenuItems { d in Task { await store.snooze(block, until: d) } } } label: {
                label(tr("Posponer"), "clock")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Ocultar el bloque hasta una fecha, como posponer un correo. La nota no cambia")
            Button { Task { await store.blockOp(block, op: "delete") } } label: {
                label(tr("Borrar"), "trash")
            }
            .help("Borrar el bloque de la nota (se recupera en Tarea → Papelera)")
            if store.suggestingIDs.contains(block.id) {
                ProgressView().controlSize(.small)
            } else {
                Button { Task { await store.suggest([block]) } } label: {
                    label(tr("Proponer"), "sparkles")
                }
                .help("La IA propone qué hacer con este bloque. Nada cambia hasta que haces clic en una propuesta")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .textRole(.meta)
    }

    @ViewBuilder private func label(_ text: String, _ icon: String) -> some View {
        Group {
            if compact {
                ToolIcon(icon, side: 14)
            } else {
                // HStack rather than Label: in iOS lists, Label keeps only the icon.
                HStack(spacing: 5) { ToolIcon(icon, side: 14); Text(text) }.lineLimit(1).fixedSize()
            }
        }
        .textRole(.meta)
        .foregroundStyle(.secondary)   // also inside the «Mover» menu, which doesn't inherit the style
    }
}

/// Destinations in the «Mover» menu: recent ones, areas and projects, and «Otra nota o carpeta…».
struct MoveMenuItems: View {
    let block: DailyBlock
    var more: () -> Void
    @Environment(TaskStore.self) private var store

    var body: some View {
        if !store.recentTargets.isEmpty {
            Section("Recientes") {
                ForEach(store.recentTargets, id: \.self) { t in
                    Button(t.label) { Task { await store.moveBlock(block, to: t) } }
                }
            }
        }
        let nodes = store.structure.flattened.filter { $0.completed == nil && store.target(for: $0) != nil }
        if !nodes.isEmpty {
            Section("Áreas y proyectos") {
                ForEach(nodes) { n in
                    if let t = store.target(for: n) {
                        Button(String(repeating: "   ", count: n.depth) + n.name + (n.link?.type == .folder ? tr(" (nota nueva)") : "")) {
                            Task { await store.moveBlock(block, to: t) }
                        }
                    }
                }
            }
        }
        Divider()
        Button("Otra nota o carpeta…", action: more)
    }
}

struct BlockMenuItems: View {
    let block: DailyBlock
    var move: () -> Void
    @Environment(TaskStore.self) private var store
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Convertir en tarea", systemImage: "checklist") { Task { await store.blockOp(block, op: "task") } }
        Menu("Mover a") { MoveMenuItems(block: block, more: move) }
        Menu("Posponer") { SnoozeMenuItems { d in Task { await store.snooze(block, until: d) } } }
        Button("Proponer con IA", systemImage: "sparkles") { Task { await store.suggest([block]) } }
        Button("Abrir en Obsidian", systemImage: "arrow.up.forward.app") { openURL(ObsidianLink.url(file: block.path)) }
        Divider()
        Button("Borrar", systemImage: "trash", role: .destructive) { Task { await store.blockOp(block, op: "delete") } }
    }
}

/// The open block: edited like a task's notes (bullets, Tab, Esc) and saved on finishing. Below it, the actions and
/// «Reescribir con IA».
struct BlockCard: View {
    let block: DailyBlock
    var close: () -> Void
    var move: () -> Void
    var openTask: (TaskItem) -> Void
    @Environment(TaskStore.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var text = ""
    @State private var loaded = false
    @State private var rewriting = false
    @State private var proposal: String?
    @State private var aiError: String?
    /// Bookmarks open to be read; the text is edited only on request.
    @State private var editing = false

    private var isBookmark: Bool { store.source(of: block) == .bookmarks }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isBookmark, !editing {
                BookmarkReading(block: block) { editing = true }
            } else {
                NotesEditor(text: $text, commit: save, placeholder: tr("Texto del bloque"))
            }
            if !isBookmark, let d = block.addedDetail {
                HStack(alignment: .firstTextBaseline, spacing: 5) { Image(systemName: "calendar"); Text(d) }
                    .textRole(.meta).foregroundStyle(.secondary)
                    .help("Sale del historial de versiones de la nota en Obsidian Sync")
            }
            if block.cls != nil {
                FlowLayout(spacing: 12) {
                    ForEach(TodayTab.allCases.compactMap { t in t.group(of: block.cls).map { (t, $0) } }, id: \.0) { t, name in
                        HStack(spacing: 5) { Image(systemName: t.icon); Text(name) }
                            .lineLimit(1).fixedSize()
                            .textRole(.meta).foregroundStyle(.secondary)
                            .help("\(t.label): \(name)")
                    }
                }
            }
            RelatedList(title: tr("Tareas relacionadas"), dupLabel: tr("Parece lo mismo"), related: store.related(to: block), open: { save(); openTask($0) })
                .textRole(.meta)
            SuggestionChips(block: block)
            if let proposal {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Propuesta de la IA", systemImage: "sparkles").textRole(.meta).foregroundStyle(Theme.blue)
                    Text(proposal).textRole(.meta).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 14) {
                        Button("Usar este texto") { text = proposal; self.proposal = nil; save() }
                            .buttonStyle(.borderedProminent)
                        Button("Descartar") { self.proposal = nil }
                    }
                    .textRole(.meta)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.blue.opacity(0.08)))
            }
            if let aiError {
                Text(aiError).textRole(.meta).foregroundStyle(Theme.red)
            }
            #if os(iOS)
            BlockActions(block: block, move: move)
            HStack(spacing: 14) { footer }
            #else
            HStack(spacing: 14) {
                BlockActions(block: block, move: move)
                footer
            }
            #endif
        }
        .padding(12)
        .contentShape(Rectangle())
        .onTapGesture { save(); close() }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.secondary.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.secondary.opacity(0.15)))
        .padding(.vertical, 6)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            text = block.text
        }
        .onDisappear(perform: save)
    }

    /// «Reescribir» and the link to the note.
    @ViewBuilder private var footer: some View {
        Button { rewrite() } label: {
            if rewriting { ProgressView().controlSize(.small) } else {
                HStack(spacing: 5) { ToolIcon("sparkles", side: 14); Text("Reescribir") }.lineLimit(1).fixedSize()
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .textRole(.meta)
        .disabled(rewriting)
        .help("Reescribir con IA (erratas, claridad). Primero ves la propuesta; nada se guarda sin tu clic")
        Spacer()
        Button { openURL(ObsidianLink.url(file: block.path)) } label: {
            HStack(spacing: 5) { Image(systemName: "arrow.up.forward.app"); Text(block.note).lineLimit(1) }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.blue)
        .textRole(.meta)
        .help("Abrir la nota en Obsidian")
    }

    private func save() {
        let new = text.trimmingCharacters(in: .newlines)
        guard loaded, new != block.text, !new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { await store.blockOp(block, op: "edit", extra: ["text": new]) }
    }

    private func rewrite() {
        rewriting = true
        aiError = nil
        let input = text
        Task {
            do { proposal = try await AIClusterer.rewrite(input) } catch { aiError = error.localizedDescription }
            rewriting = false
        }
    }
}

/// An open bookmark: what it's about (written by the AI after reading its links) and, below, the original with its
/// paragraphs.
struct BookmarkReading: View {
    let block: DailyBlock
    var edit: () -> Void
    @State private var whole = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        let post = BookmarkText(block.lines)
        let digest = block.digest
        let short = digest?.title == nil || whole
        VStack(alignment: .leading, spacing: 12) {
            if let title = digest?.title {
                Text(title).textRole(.header).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array((digest?.text ?? "").split(separator: "\n").enumerated()), id: \.offset) { _, p in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•").foregroundStyle(.secondary)
                            Text(p.trimmingPrefix("- ")).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .textRole(.title)
            }
            FlowLayout(spacing: 14) {
                if let a = post.author { Text(a).foregroundStyle(.secondary) }
                if let u = post.link { link(tr("Abrir en \(post.network ?? tr("la red"))"), u) }
                if let s = digest?.link, let u = URL(string: s), let host = u.host() { link(host.replacingOccurrences(of: "www.", with: ""), u) }
            }
            .textRole(.meta)
            if digest?.title != nil {
                Button { withAnimation(.snappy(duration: 0.2)) { whole.toggle() } } label: {
                    HStack(spacing: 6) { FoldChevron(open: whole); Text("Texto original") }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).textRole(.meta, weight: .semibold)
            }
            if short {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(post.paragraphs.enumerated()), id: \.offset) { _, p in
                        Text(NotesEditor.inline(p)).tint(Theme.blue).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("Editar el texto", action: edit).buttonStyle(.plain).foregroundStyle(Theme.blue).textRole(.meta)
                }
                .textRole(.title)
                .textSelection(.enabled)
                .frame(maxWidth: 760, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func link(_ name: String, _ url: URL) -> some View {
        Button { openURL(url) } label: {
            HStack(spacing: 5) { Image(systemName: "arrow.up.right.square"); Text(name) }.lineLimit(1).fixedSize()
        }
        .buttonStyle(.plain).foregroundStyle(Theme.blue).help(url.absoluteString)
    }
}

/// «Otra nota o carpeta…»: first you pick the note or folder; then the spot inside the note (at the top, at the end or
/// under a heading) or the new note's name.
struct MoveBlockSheet: View {
    let block: DailyBlock
    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var link: NodeLink?
    @State private var path: [Int] = [1]
    @State private var headings: [NoteHeading] = []
    @State private var name = ""

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("Bloque") {
                    Text(block.title).lineLimit(2)
                }
                if let link {
                    switch link.type {
                    case .folder:
                        Section("Nota nueva en 📁 \(link.target)") {
                            TextField("Nombre de la nota", text: $name)
                            Button("Crear la nota con este bloque") { go(.folder(path: link.target), name: name) }
                                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    case .note:
                        let file = link.target + ".md"
                        Section("En «\((link.target as NSString).lastPathComponent)»") {
                            Button("Al final") { go(.note(path: file, place: "end", heading: nil)) }
                            Button("Al principio") { go(.note(path: file, place: "start", heading: nil)) }
                        }
                        if !headings.isEmpty {
                            Section("Al final de la sección") {
                                ForEach(headings, id: \.self) { h in
                                    Button(String(repeating: "   ", count: max(h.level - 1, 0)) + h.text) {
                                        go(.note(path: file, place: "heading", heading: h.text))
                                    }
                                }
                            }
                        }
                    }
                    Section {
                        Button("Elegir otra nota o carpeta") { path = [1] }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Mover el bloque")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
            }
            .navigationDestination(for: Int.self) { _ in
                NotePicker(selection: $link)
            }
            .onChange(of: link) { _, l in
                headings = []
                name = block.title
                if let l, l.type == .note {
                    Task { headings = await store.headings(l.target + ".md") }
                }
            }
        }
    }

    private func go(_ t: BlockTarget, name: String? = nil) {
        dismiss()
        Task { await store.moveBlock(block, to: t, name: name) }
    }
}

/// The AI's suggestions for a block, as pills: one click applies the suggestion. The first (the best) is blue; below it,
/// its reason.
struct SuggestionChips: View {
    let block: DailyBlock
    @Environment(TaskStore.self) private var store

    var body: some View {
        if store.suggestingIDs.contains(block.id) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("La IA está pensando qué hacer con este bloque…").textRole(.pill).foregroundStyle(.secondary)
            }
            .padding(.top, 3)
        } else if let opts = store.suggestions[block.id], !opts.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                FlowLayout(spacing: 6) {
                    ToolIcon("sparkles", side: 11).foregroundStyle(Theme.blue)
                    ForEach(Array(opts.enumerated()), id: \.element.id) { i, o in
                        Button { Task { await store.apply(o, to: block) } } label: {
                            HStack(spacing: 4) {
                                ToolIcon(o.icon, side: 11)
                                Text(o.label).lineLimit(1)
                            }
                            .textRole(.pill, weight: i == 0 ? .semibold : .medium)
                            .foregroundStyle(i == 0 ? Theme.blue : Color.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Capsule().fill(i == 0 ? Theme.blue.opacity(0.12) : Color.secondary.opacity(0.10)))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(Self.help(o))
                    }
                    Button { store.dismissSuggestions(block) } label: { Image(systemName: "xmark").textRole(.pill) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Quitar las propuestas de este bloque")
                }
                if let r = opts.first?.reason, !r.isEmpty {
                    Text(r).textRole(.pill).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .padding(.top, 3)
        }
    }

    static func help(_ o: BlockSuggestion) -> String {
        var parts: [String] = []
        if let t = o.target { parts.append(t.label) }
        if !o.reason.isEmpty { parts.append(o.reason) }
        parts.append(tr("Clic: aplicarlo"))
        return parts.joined(separator: ". ")
    }
}
