import Foundation
import Network
import Observation
#if os(iOS)
import WidgetKit
#endif

/// App state: open tasks (with disk cache to open offline), optimistic changes and a queue of pending changes when
/// there's no connection.
@MainActor @Observable
final class TaskStore {
    private(set) var tasks: [TaskItem] = []
    /// Areas, projects and subprojects (note «Faena/Áreas y proyectos.md» in the vault).
    private(set) var structure = Structure.empty
    /// Vault notes and folders, to link them to an area or project (requested when the editor opens).
    private(set) var noteList: APIClient.NoteList?
    private(set) var logbook: [TaskItem] = []
    private(set) var today = Day.today
    private(set) var isLoading = false
    private(set) var lastSync: Date?
    var message: String?
    /// Short notice that goes away on its own (bottom of the window), for what went well.
    var toast: String? {
        didSet {
            guard toast != nil else { return }
            let current = toast
            Task { try? await Task.sleep(for: .seconds(4)); if toast == current { toast = nil } }
        }
    }


    /// Just-completed tasks: they stay visible for a moment, as in Things.
    private(set) var justCompleted: Set<String> = []

    private var etag: String?
    private var pending: [PendingChange] = []

    /// When a text change gives the task a new id: old id → new id.
    private var renamed: [String: String] = [:]
    /// Old id and task with the new id: the task's chat with Claude follows it (Mac).
    @ObservationIgnored var onRename: ((String, TaskItem) -> Void)?

    /// Requests are sent one at a time, so each change starts from the line left by the previous one.
    private var sendChain: Task<Void, Never>?

    // MARK: - Filters (tags and priority), shared by all lists

    /// Tags in the filter bar. Changed in Settings.
    var filterTags: [String] = AppSettings.filterTags {
        didSet { AppSettings.filterTags = filterTags }
    }

    /// Selected tag: `nil` = all; `TaskStore.untagged` = no tag.
    var tagFilter: String? = UserDefaults.standard.string(forKey: "tagFilter") {
        didSet { UserDefaults.standard.set(tagFilter, forKey: "tagFilter") }
    }
    static let untagged = "∅"

    /// Selected priorities (empty = all).
    var priorityFilter: Set<Priority> = Set((UserDefaults.standard.stringArray(forKey: "priorityFilter") ?? []).compactMap(Priority.init)) {
        didSet { UserDefaults.standard.set(priorityFilter.map(\.rawValue), forKey: "priorityFilter") }
    }

    /// «Sin prioridad» in the filter: lets tasks without priority through. It adds to the selected priorities (if it's
    /// the only one, only tasks without priority are shown).
    var noPriorityFilter: Bool = UserDefaults.standard.bool(forKey: "noPriorityFilter") {
        didSet { UserDefaults.standard.set(noPriorityFilter, forKey: "noPriorityFilter") }
    }

    /// Selected elimination (Eliminator JR) ranges (empty = all).
    var elFilter: Set<ELBand> = Set((UserDefaults.standard.stringArray(forKey: "elFilter") ?? []).compactMap(ELBand.init)) {
        didSet { UserDefaults.standard.set(elFilter.map(\.rawValue), forKey: "elFilter") }
    }

    func toggleELFilter(_ b: ELBand) {
        if elFilter.contains(b) { elFilter.remove(b) } else { elFilter.insert(b) }
    }

    var isFiltering: Bool { tagFilter != nil || !priorityFilter.isEmpty || noPriorityFilter || !elFilter.isEmpty }

    // MARK: - Sorting (shared by all lists except «Todas»)

    var sortKey: SortKey = SortKey(rawValue: UserDefaults.standard.string(forKey: "sortKey") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(sortKey.rawValue, forKey: "sortKey") }
    }
    var sortAscending: Bool = UserDefaults.standard.object(forKey: "sortAscending") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sortAscending, forKey: "sortAscending") }
    }

    /// Show the creation date (➕) in each row. Turned on in the sort menu.
    var showCreated: Bool = UserDefaults.standard.object(forKey: "tareas.creada") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showCreated, forKey: "tareas.creada") }
    }

    /// Column view (Mac only), as in Thunderbird. Applies to all lists.
    var columnsMode: Bool = UserDefaults.standard.object(forKey: "columnsMode") as? Bool ?? true {
        didSet { UserDefaults.standard.set(columnsMode, forKey: "columnsMode") }
    }
    /// Order, widths and visible columns of the lists that don't have their own.
    var columns: ColumnLayout = ColumnLayout.load() {
        didSet { if columns != oldValue { columns.save() } }
    }
    private(set) var columnsByView: [String: ColumnLayout] = ColumnLayout.loadViews() {
        didSet { if columnsByView != oldValue { ColumnLayout.saveViews(columnsByView) } }
    }

    func columns(in view: String) -> ColumnLayout { columnsByView[view] ?? columns }

    /// From the first change, that list has its own columns.
    func editColumns(in view: String, _ change: (inout ColumnLayout) -> Void) {
        var l = columns(in: view)
        change(&l)
        if l != columns(in: view) { columnsByView[view] = l }
    }

    func useColumnsEverywhere(_ view: String) {
        columns = columns(in: view)
        columnsByView = [:]
    }

    /// `nil`: back to the general ones.
    func resetColumns(in view: String) { columnsByView[view] = nil }

    /// «Todas» always starts from newest to oldest and has its own order; the other lists share theirs.
    struct SortChoice: Equatable { var key: SortKey; var ascending: Bool }

    private var allSort: SortChoice = {
        let d = UserDefaults.standard
        guard let k = d.string(forKey: "todas.orden").flatMap(SortKey.init) else { return SortChoice(key: .created, ascending: false) }
        return SortChoice(key: k, ascending: d.bool(forKey: "todas.ascendente"))
    }() {
        didSet {
            UserDefaults.standard.set(allSort.key.rawValue, forKey: "todas.orden")
            UserDefaults.standard.set(allSort.ascending, forKey: "todas.ascendente")
        }
    }

    /// The list in view, for the menu bar.
    var frontView = "general"

    func sort(in view: String) -> SortChoice {
        view == SmartList.all.rawValue ? allSort : SortChoice(key: sortKey, ascending: sortAscending)
    }

    func setSort(_ s: SortChoice, in view: String) {
        if view == SmartList.all.rawValue {
            allSort = s.key == .auto ? SortChoice(key: .created, ascending: false) : s
        } else {
            sortKey = s.key
            sortAscending = s.ascending
        }
    }

    /// One tap picks the criterion; another tap on the same one reverses the direction.
    func tapSort(_ key: SortKey, in view: String) {
        let now = sort(in: view)
        setSort(SortChoice(key: key, ascending: now.key == key ? !now.ascending : key.defaultAscending), in: view)
    }

    func sectionContext(in view: String) -> SectionContext {
        let s = sort(in: view)
        return SectionContext(today: today, structure: structure, sort: s.key, ascending: s.ascending)
    }

    func clearFilters() {
        tagFilter = nil
        priorityFilter = []
        noPriorityFilter = false
        elFilter = []
    }

    func togglePriorityFilter(_ p: Priority) {
        if priorityFilter.contains(p) { priorityFilter.remove(p) } else { priorityFilter.insert(p) }
    }

    func passesFilters(_ t: TaskItem) -> Bool {
        if let tag = tagFilter {
            if tag == Self.untagged { if !t.tags.isEmpty { return false } } else if !t.hasTag(tag) { return false }
        }
        if !priorityFilter.isEmpty || noPriorityFilter {
            if let p = t.priority {
                if !priorityFilter.contains(p) { return false }
            } else if !noPriorityFilter {
                return false
            }
        }
        if !elFilter.isEmpty, !elFilter.contains(ELBand.of(t.el)) { return false }
        return true
    }

    /// Tags of open tasks, from most to least used.
    var tagCounts: [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for t in tasks where t.isOpen { for tag in t.tags { counts[tag.lowercased(), default: 0] += 1 } }
        return counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map { ($0.key, $0.value) }
    }

    struct PendingChange: Codable {
        var task: TaskItem      // the task as the server last saw it
        var changes: TaskChangesData
    }

    /// `TaskChanges` serialized to store it in the queue.
    struct TaskChangesData: Codable { var json: Data }

    init() {
        loadCache()
        board.onError = { [weak self] in self?.message = tr("No se pudo guardar el tablero: \($0.localizedDescription)") }
        day.onError = { [weak self] in self?.message = tr("No se pudo guardar el plan del día: \($0.localizedDescription)") }
        // Know whether the device has network, so as not to say «servidor caído» when what's missing is internet.
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor in self?.hasInternet = up }
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.horacioeps.faena.red"))
    }

    var isConfigured: Bool { AppSettings.isConfigured }
    var pendingCount: Int { pending.count }

    // MARK: - Connection status (notice at the bottom of the sidebar)

    /// `.ok`; `.noInternet` (the device's network is failing); `.server` (there's network, but the server isn't
    /// responding properly).
    enum LinkState: Equatable {
        case ok
        case noInternet
        case server(title: String, detail: String)
    }

    private(set) var link: LinkState = .ok
    @ObservationIgnored private var hasInternet = true
    @ObservationIgnored private let pathMonitor = NWPathMonitor()

    static func linkState(for error: Error, internet: Bool) -> LinkState {
        if !internet { return .noInternet }
        if let u = error as? URLError {
            switch u.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
                return .noInternet
            case .timedOut: return .server(title: tr("Servidor caído"), detail: tr("No contesta"))
            case .cannotFindHost, .dnsLookupFailed: return .server(title: tr("Servidor caído"), detail: tr("No se encuentra la dirección"))
            case .cannotConnectToHost: return .server(title: tr("Servidor caído"), detail: tr("No acepta conexiones"))
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
                return .server(title: tr("Problema con el servidor"), detail: tr("Certificado no válido"))
            default: return .server(title: tr("Servidor caído"), detail: u.localizedDescription)
            }
        }
        if let a = error as? APIError {
            if a.status == 401 { return .server(title: tr("Problema con el servidor"), detail: tr("No acepta el token (Ajustes)")) }
            if a.status >= 500 { return .server(title: tr("Servidor caído"), detail: tr("Error \(a.status)")) }
            return .server(title: tr("Problema con el servidor"), detail: a.message)
        }
        return .server(title: tr("Servidor caído"), detail: error.localizedDescription)
    }

    private func noteFailure(_ error: Error) {
        let new = Self.linkState(for: error, internet: hasInternet)
        if new != link { link = new }
    }

    // MARK: - Shared documents (outside the vault)

    let board = SharedDoc("board", BoardPrefs())
    let day = SharedDoc("day", DayPlan())
    let summaryDoc = SharedDoc("summary", DaySummaries())
    /// The AI is preparing the plan of the day.
    var planningDay = false

    private func loadDocs() async {
        await board.load()
        await day.load()
        await summaryDoc.load()
    }

    // MARK: - Queries

    /// `filtered: false` = without the tag and priority filters (for the sidebar counts). `everything`: also what the work
    /// view hides.
    func items(in list: SmartList, filtered: Bool = true, everything: Bool = false) -> [TaskItem] {
        let source = list == .logbook ? logbook : tasks
        let c = SmartList.Context(today: today)
        // Paused projects, or those with a review date in the future, don't appear in the lists.
        let hidden = list == .logbook ? [] : hiddenNodes.filter { $0.path != nil }
        return source.filter { t in
            (justCompleted.contains(t.id) || (list.matches(t, c) && (!filtered || passesFilters(t))
                                              && (hidden.isEmpty || !hidden.contains { $0.owns(t) })))
                && (everything || !WorkView.hides(t))
        }
    }

    // MARK: - Project review

    func isHidden(_ n: StructureNode) -> Bool { n.paused == true || (n.review.map { $0 > today } ?? false) }

    /// The hidden nodes and everything under them.
    var hiddenNodes: [StructureNode] {
        let all = structure.flattened
        let roots = all.filter(isHidden)
        guard !roots.isEmpty else { return [] }
        return all.filter { n in roots.contains { structure.isDescendant(n.key, of: $0.key) } }
    }

    var reviewDue: [StructureNode] {
        structure.flattened.filter { $0.completed == nil && $0.paused != true && ($0.review.map { $0 <= today } ?? false) && !WorkView.hides(path: $0.path) }
    }

    func setReview(_ n: StructureNode, _ day: String?) async {
        var c = n
        c.review = day
        if day != nil { c.paused = nil }
        await saveStructure(structure.replacing(n.key, with: c))
    }

    func setPaused(_ n: StructureNode, _ on: Bool) async {
        var c = n
        c.paused = on ? true : nil
        if on { c.review = nil }
        await saveStructure(structure.replacing(n.key, with: c))
    }

    /// Open tasks of an area or project and of everything under it.
    func items(in node: StructureNode) -> [TaskItem] {
        let nodes = structure.flattened.filter { structure.isDescendant($0.key, of: node.key) && $0.path != nil }
        guard !nodes.isEmpty else { return [] }
        return visible.filter { t in
            (justCompleted.contains(t.id) || (t.isOpen && passesFilters(t))) && nodes.contains { $0.owns(t) }
        }
    }

    func count(_ node: StructureNode) -> Int { items(in: node).filter(\.isOpen).count }

    /// Project or area of the task's note, if any.
    func owner(of t: TaskItem) -> StructureNode? { structure.owner(of: t) }

    func isSomeday(_ t: TaskItem) -> Bool { SmartList.Context(today: today).isSomeday(t) }

    /// «Algún día» as in Things: adds the tag and removes the start date. Taking it out removes the tag.
    func setSomeday(_ t: TaskItem, _ on: Bool) {
        let tag = AppSettings.somedayTag
        guard !tag.isEmpty else { return }
        var c = TaskChanges(tags: on ? .init(add: [tag]) : .init(remove: [tag]))
        if on {
            if t.start != nil { c.start = .clear }
            if t.scheduled != nil { c.scheduled = .clear }
        }
        apply(t, c)
    }

    /// Sidebar counts: always the total, without filters (as in Things), so the Mac, iPhone and iPad show the same even
    /// if each has its own filter on.
    func count(_ list: SmartList) -> Int {
        list == .logbook ? 0 : items(in: list, filtered: false).filter(\.isOpen).count
    }

    /// Today's tasks that are already overdue (the red pill in the sidebar).
    var overdueCount: Int {
        items(in: .today, filtered: false).filter { $0.isOpen && ($0.due.map { $0 < today } ?? false) }.count
    }

    func task(id: String) -> TaskItem? {
        var id = id
        var hops = 0
        while let next = renamed[id], hops < 50 { id = next; hops += 1 }
        return tasks.first { $0.id == id } ?? logbook.first { $0.id == id }
    }

    func children(of t: TaskItem) -> [TaskItem] { t.children.compactMap { task(id: $0) } }

    // MARK: - Sync

    /// `silent`: without the loading spinner (the automatic reload every 30 s).
    func refresh(silent: Bool = false) async {
        guard let api = APIClient.fromSettings() else { return }
        if !silent { isLoading = true }
        defer { if !silent { isLoading = false } }
        await flushPending(api)
        do {
            today = Day.today
            // If there are still changes in flight, this response doesn't include them. When done, `send` requests
            // another reload.
            if let result = try await api.tasks(etag: pending.isEmpty ? etag : nil), sendsInFlight == 0 {
                let heirs = Heirs.find(old: tasks, new: result.0.tasks)
                tasks = result.0.tasks
                for h in heirs {
                    renamed[h.old] = h.new.id
                    onRename?(h.old, h.new)
                }
                etag = result.1
                let snapshot = tasks
                if Bundle.main.bundleIdentifier != nil { Task.detached { await Reminders.reschedule(snapshot) } }
                publishWidget()
            }
            await createShared(api)
            // Only if it changed: assigning the same value redraws the sidebar and all the rows (stutter when
            // scrolling).
            if let s = try? await api.structure() { let new = s.indexed(); if new != structure { structure = new } }
            if let p = try? await api.projects(), p != projectPrefs { projectPrefs = p }
            saveCache()
            lastSync = Date()
            Task { await loadNotifications() }
            Task { await loadSummaries() }
            Task { await loadDocs() }
            Task { await scoreNewTasks() }
            Task { await classifyToday(); await assignProjects(); await processBlocks(); await subdivide() }
            if !diaryLoaded { Task { await loadDiary(silent: true) } }   // for the sidebar count
            if message?.hasPrefix(tr("Sin conexión")) == true { message = nil }
            if link != .ok { link = .ok }
        } catch {
            message = tr("Sin conexión con el servidor: \(error.localizedDescription)")
            noteFailure(error)
        }
    }

    func loadLogbook(days: Int = 14) async {
        guard let api = APIClient.fromSettings() else { return }
        do {
            if let result = try await api.tasks(status: "done", doneSince: Day.offset(-days)) {
                logbook = result.0.tasks
            }
        } catch {
            message = error.localizedDescription
        }
    }

    // MARK: - Changes

    func toggleComplete(_ t: TaskItem) {
        if t.isOpen && t.isRecurring {
            message = tr("«\(t.title)» se repite: complétala en Obsidian para que cree la siguiente.")
            return
        }
        let newStatus = t.isOpen ? "x" : " "
        if newStatus == "x" {
            justCompleted.insert(t.id)
            Task {
                try? await Task.sleep(for: .seconds(1.2))
                justCompleted.remove(t.id)
            }
        }
        apply(t, TaskChanges(status: newStatus))
    }

    func setWhen(_ t: TaskItem, _ day: String?) {
        let field: TaskChanges.Field<String> = day.map { .set($0) } ?? .clear
        var c = TaskChanges()
        switch SmartList.whenField {
        case .start: c.start = field
        case .scheduled: c.scheduled = field
        }
        // Choosing another «cuándo» takes the task out of «Esta tarde» and «Algún día».
        var remove: [String] = []
        if isEvening(t) { remove.append(AppSettings.eveningTag) }
        if day != nil, isSomeday(t) { remove.append(AppSettings.somedayTag) }
        if !remove.isEmpty { c.tags = .init(remove: remove) }
        apply(t, c)
    }

    // MARK: - This evening, Anytime

    func isEvening(_ t: TaskItem) -> Bool {
        let tag = AppSettings.eveningTag
        return !tag.isEmpty && t.hasTag(tag)
    }

    /// «Esta tarde»: start today and the evening tag.
    func setEvening(_ t: TaskItem) {
        let tag = AppSettings.eveningTag
        guard !tag.isEmpty else { return }
        var c = TaskChanges(tags: .init(add: [tag], remove: isSomeday(t) ? [AppSettings.somedayTag] : []))
        switch SmartList.whenField {
        case .start: c.start = .set(today)
        case .scheduled: c.scheduled = .set(today)
        }
        apply(t, c)
    }

    /// «En cualquier momento»: no start or scheduled date, out of Algún día and Esta tarde.
    func setAnytime(_ t: TaskItem) {
        var c = TaskChanges()
        if t.start != nil { c.start = .clear }
        if t.scheduled != nil { c.scheduled = .clear }
        var remove: [String] = []
        if isSomeday(t) { remove.append(AppSettings.somedayTag) }
        if isEvening(t) { remove.append(AppSettings.eveningTag) }
        if !remove.isEmpty { c.tags = .init(remove: remove) }
        apply(t, c)
    }

    // MARK: - Move and complete projects

    /// Moves the task to another note (at the end) or on top of another task.
    func move(_ t: TaskItem, to dest: String, before: TaskItem? = nil) async {
        guard let api = APIClient.fromSettings() else { return }
        await sendChain?.value
        let current = task(id: t.id) ?? t
        do {
            let moved = try await api.move(current, to: dest, before: before.flatMap { task(id: $0.id) } ?? before)
            renamed[current.id] = moved.id
            if moved.id != current.id { onRename?(current.id, moved) }
            etag = nil
            await refresh(silent: true)
        } catch {
            message = tr("No se pudo mover: \(error.localizedDescription)")
            await refresh(silent: true)
        }
    }

    /// Completes all open tasks of the project (and its subprojects) and marks it as completed.
    func completeProject(_ node: StructureNode) async {
        guard let api = APIClient.fromSettings() else { return }
        let open = items(in: node).filter(\.isOpen)
        var failed = 0
        if !open.isEmpty {
            do {
                let r = try await api.bulk(open, TaskChanges(status: "x"))
                failed = r.errors.count
            } catch {
                message = tr("No se pudo completar el proyecto: \(error.localizedDescription)")
                return
            }
        }
        var n = node
        n.completed = today
        await saveStructure(structure.replacing(node.key, with: n))
        if failed > 0 { message = tr("\(failed) tareas no se pudieron completar (por ejemplo, repeticiones que Faena no sabe calcular).") }
        etag = nil
        await refresh(silent: true)
    }

    func reopenProject(_ node: StructureNode) async {
        var n = node
        n.completed = nil
        await saveStructure(structure.replacing(node.key, with: n))
    }

    /// Completed projects and areas (for Completadas).
    var completedNodes: [StructureNode] { structure.flattened.filter { $0.completed != nil } }

    /// The column goes first: that way the answer to the change of state already carries it.
    func saveColumn(_ t: TaskItem, _ c: BoardColumn) {
        var now = task(id: t.id) ?? t
        let changes = now.status.lowercased() == c.status ? nil : TaskChanges(status: c.status)
        now.board = c.id
        replace(changes?.applied(to: now, today: today) ?? now)
        etag = nil
        Task {
            do { try await APIClient.fromSettings()?.saveColumn(now.id, column: c.id, status: c.status) } catch {
                message = tr("No se pudo guardar la columna: \(error.localizedDescription)")
            }
            if let changes { apply(now, changes) } else { saveCache() }
        }
    }

    func setPriority(_ t: TaskItem, _ p: Priority?) {
        apply(t, TaskChanges(priority: p.map { .set($0) } ?? .clear))
    }

    /// Adds or removes a tag on the task's line.
    func setTag(_ t: TaskItem, _ tag: String, on: Bool) {
        let tag = tag.trimmingCharacters(in: CharacterSet(charactersIn: "# ").union(.whitespaces))
        guard !tag.isEmpty else { return }
        apply(t, TaskChanges(tags: on ? .init(add: [tag]) : .init(remove: [tag])))
    }

    func apply(_ t: TaskItem, _ changes: TaskChanges) {
        let original = task(id: t.id) ?? t
        replace(changes.applied(to: original, today: today))
        let previous = sendChain
        let id = original.id
        sendsInFlight += 1
        sendChain = Task {
            await previous?.value
            // The current version carries the line («raw») that the server returned in the previous request.
            await send(task(id: id) ?? original, changes)
            sendsInFlight -= 1
        }
    }

    func create(text: String, start: String?, due: String?, priority: Priority?, path: String? = nil) async -> Bool {
        guard let api = APIClient.fromSettings() else { return false }
        do {
            let t = try await api.create(text: text, start: start, due: due, priority: priority, path: path)
            tasks.append(t)
            etag = nil
            saveCache()
            return true
        } catch {
            message = tr("No se pudo crear: \(error.localizedDescription)")
            return false
        }
    }

    /// Changes still on their way to the server. While there are any, a reload would bring stale data.
    private var sendsInFlight = 0

    private func send(_ original: TaskItem, _ changes: TaskChanges) async {
        guard let api = APIClient.fromSettings() else { return }
        do {
            let updated = try await api.update(original, changes)
            replace(updated, oldID: original.id)
            etag = nil
            saveCache()
            refreshSoon()
        } catch let e as APIError where e.isPermanent {
            message = e.message
            await refresh()
        } catch {
            enqueue(original, changes)
            noteFailure(error)
            message = tr("Sin conexión: el cambio se enviará al volver la red.")
        }
    }

    // MARK: - Delete from note and trash

    /// Task awaiting confirmation to delete it (the dialog is in RootView).
    var deleteRequest: TaskItem?
    var showingTrash = false
    private(set) var trashItems: [TrashEntry] = []
    private(set) var trashLoading = false

    /// Subtasks, grandchildren, etc. (to remove them from the list if they're deleted with the task).
    func descendants(of t: TaskItem) -> [TaskItem] {
        children(of: t).flatMap { [$0] + descendants(of: $0) }
    }

    /// Completely removes from the note the task's line and its notes (with its subtasks if it has any; the dialog has
    /// already warned about it). The server keeps what was removed in its trash.
    func delete(_ t: TaskItem) async {
        guard let api = APIClient.fromSettings() else { return }
        await sendChain?.value  // let the changes in flight arrive first
        let current = task(id: t.id) ?? t
        let gone = Set([current.id] + descendants(of: current).map(\.id))
        do {
            let entry = try await api.delete(current, subtasks: !current.children.isEmpty)
            tasks.removeAll { gone.contains($0.id) }
            logbook.removeAll { gone.contains($0.id) }
            trashItems.insert(entry, at: 0)
            etag = nil
            saveCache()
            toast = tr("Borrada de «\(current.note)». Se recupera en Tarea → Papelera.")
            refreshSoon()
        } catch let e as APIError where e.isPermanent {
            message = tr("No se pudo borrar: \(e.message)")
            await refresh()
        } catch {
            message = tr("No se pudo borrar: no hay conexión con el servidor. Borrar necesita conexión.")
        }
    }

    func loadTrash() async {
        guard let api = APIClient.fromSettings() else { return }
        trashLoading = true
        defer { trashLoading = false }
        do { trashItems = try await api.trash() } catch { message = tr("No se pudo leer la papelera: \(error.localizedDescription)") }
    }

    func restore(_ entry: TrashEntry) async {
        guard let api = APIClient.fromSettings() else { return }
        do {
            let t = try await api.restore(entry)
            trashItems.removeAll { $0.id == entry.id }
            toast = tr("Restaurada en «\(t?.note ?? entry.note)».")
            if t == nil { await loadDaily(); if diaryLoaded { await loadDiary() }; if bookmarksLoaded { await loadBookmarks() } }
            etag = nil
            await refresh(silent: true)
        } catch {
            message = tr("No se pudo restaurar: \(error.localizedDescription)")
            await loadTrash()
        }
    }

    // MARK: - Widget and «Compartir» (iOS)

    /// Leaves the server and token in the Keychain group for the widget and «Compartir», and notifies the widget.
    func publishWidget() {
        #if os(iOS)
        AppGroup.serverURL = AppSettings.serverURL
        AppGroup.eveningTag = AppSettings.eveningTag
        if AppGroup.token() != AppSettings.token { AppGroup.saveToken(AppSettings.token) }
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    /// Tasks that arrived via «Compartir» while offline: they're created now.
    private func createShared(_ api: APIClient) async {
        #if os(iOS)
        let pendingShared = AppGroup.takePending()
        for text in pendingShared {
            if let t = try? await api.create(text: text, start: nil, due: nil, priority: nil) { tasks.append(t) } else { AppGroup.enqueue(text) }
        }
        #endif
    }

    private var refreshSoonTask: Task<Void, Never>?

    /// After each change, a reload in 2 s (if several changes arrive in a row, only one). It also brings in whatever
    /// changed in the vault meanwhile, for example the project counters.
    private func refreshSoon() {
        refreshSoonTask?.cancel()
        refreshSoonTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await refresh(silent: true)
        }
    }

    // MARK: - Areas and projects

    /// Saves the whole tree to the vault note. If the note changed in Obsidian, reloads and warns.
    @discardableResult
    func saveStructure(_ new: Structure) async -> Bool {
        guard let api = APIClient.fromSettings() else { return false }
        let old = structure
        structure = new.indexed()
        do {
            structure = try await api.saveStructure(new.items, mtime: old.mtime).indexed()
            saveCache()
            return true
        } catch {
            structure = old
            message = tr("No se pudieron guardar las áreas y proyectos: \(error.localizedDescription)")
            if let s = try? await api.structure() { structure = s.indexed() }
            return false
        }
    }

    // MARK: - Plan of a project (what goes before what; Model/TaskTree.swift)

    var planProposal: PlanProposal?
    private(set) var planAsking: String?
    private(set) var planSaving = false

    /// All its open tasks, whatever the filters say: the plan is the same as in Hypercoder.
    func planTasks(_ path: String) -> [TaskItem] {
        let board = projectBoard, open = visible.filter(\.isOpen)
        return open.filter { $0.path == path }.sorted { $0.line < $1.line }
            + open.filter { $0.path != path && board.proposed[$0.id] == path }.sorted { ($0.path, $0.line) < ($1.path, $1.line) }
    }

    func askPlan(_ path: String) async {
        guard planAsking == nil else { return }
        planAsking = path
        planProposal = nil
        defer { planAsking = nil }
        let all = planTasks(path), some = Array(all.prefix(AIRunner.onDevice ? 40 : 150))
        let items = TaskTree.gather(all.map(\.inTree), among: tasks.filter(\.isOpen).map(\.inTree))
        let size = AIRunner.onDevice ? 120 : 400
        let prompt = TreeIdea.prompt(some.map { t in
            (title: String(t.title.prefix(size)), notes: String(Eliminator.userNotes(t.notes).prefix(size)),
             more: [t.start.map { "start \($0)" }, t.due.map { "due \($0)" }].compactMap { $0 }.joined(separator: ", "))
        }, project: projectName(path), today: today, language: AppLanguage.isEnglish ? "English" : "Spanish")
        do {
            let answer = try await AIRunner.ask(prompt, system: "You put a person's tasks in order. You answer only with valid JSON, without text around it.")
            guard let idea = TreeIdea.read(answer, ids: some.map(\.id), tree: TaskTree(items)) else {
                message = tr("La IA no devolvió una respuesta que se pueda leer. Prueba otra vez.")
                return
            }
            if idea.links.isEmpty { message = tr("La IA no ha encontrado ninguna tarea que tenga que esperar a otra.") } else {
                planProposal = PlanProposal(project: path, idea: idea, left: all.count - some.count)
            }
        } catch { message = error.localizedDescription }
    }

    func acceptPlan(_ items: [TaskTree.Item]) {
        guard let p = planProposal else { return }
        var changes: [String: PlanChange] = [:]
        for l in p.links {
            guard let t = task(id: l.task), let b = task(id: l.before) else { continue }
            changes[t.id, default: PlanChange(task: t)].add.append(b)
        }
        if p.writesDates {
            for (id, when) in TreeIdea.dates(TreeIdea.applied(p.links, to: items), days: p.idea.days, today: today) {
                guard let t = task(id: id) else { continue }
                changes[id, default: PlanChange(task: t)].start = when.start
                changes[id]?.due = when.due
            }
        }
        savePlan(Array(changes.values)) { self.planProposal = nil }
    }

    func savePlan(_ list: [(TaskItem, [TaskItem], [String])]) {
        savePlan(list.map { PlanChange(task: $0.0, add: $0.1, remove: $0.2) })
    }

    private func savePlan(_ list: [PlanChange], then: @escaping () -> Void = {}) {
        guard !list.isEmpty, !planSaving, let api = APIClient.fromSettings() else { return }
        planSaving = true
        Task {
            defer { planSaving = false }
            await sendChain?.value   // changes in flight would leave the lines out of date
            do {
                let saved = try await api.plan(list.map { c in c.json { self.task(id: $0.id) ?? $0 } })
                for t in saved { replace(t, oldID: t.id) }
                etag = nil
                saveCache()
                then()
                refreshSoon()
            } catch {
                message = tr("No se pudo guardar el plan: \(error.localizedDescription)")
                await refresh()
            }
        }
    }

    // MARK: - Projects (notes with several open tasks)

    private(set) var projectPrefs = ProjectPrefs()

    /// Goes through all the tasks: each view asks for it once per redraw.
    var projectBoard: ProjectBoard {
        var p = projectPrefs
        p.pinned.removeAll { WorkView.hides(path: $0) }
        p.hidden.removeAll { WorkView.hides(path: $0) }
        return ProjectBoard(tasks: visible, prefs: p, today: today)
    }
    /// With everything, for what works on its own.
    private var fullBoard: ProjectBoard { ProjectBoard(tasks: tasks, prefs: projectPrefs, today: today) }

    func projectName(_ path: String) -> String {
        path.isEmpty ? tr("Sin proyecto") : projectPrefs.names[path] ?? ProjectBoard.defaultName(path)
    }

    /// The project as a node, so the task list treats it like any note.
    func projectNode(_ path: String) -> StructureNode? {
        guard !path.isEmpty else { return nil }
        var n = StructureNode(name: projectName(path), link: NodeLink(type: .note, target: String(path.dropLast(3))))
        n.path = path
        n.key = "proyecto:" + path
        n.depth = 1
        return n
    }

    /// Open tasks of the project's note and the loose ones proposed for it. Empty path: the loose ones without a project.
    func items(inProject path: String) -> [TaskItem] {
        let board = projectBoard
        return visible.filter { t in
            guard justCompleted.contains(t.id) || (t.isOpen && passesFilters(t)) else { return false }
            return path.isEmpty ? board.orphans.contains(t.id) : t.path == path || board.proposed[t.id] == path
        }
    }

    /// By the note's headings and, at the end, what the AI proposes from other notes.
    func projectSections(_ path: String, _ items: [TaskItem]) -> [TaskSection] {
        guard let node = projectNode(path) else { return SmartList.byNote(items, sectionContext(in: "project")) }
        var single = node
        single.children = []
        var c = sectionContext(in: "project")
        c.structure = Structure(file: "", mtime: nil, items: [single])
        var out = node.sections(for: items.filter { $0.path == path }, c)
        let loose = items.filter { $0.path != path }
        if !loose.isEmpty {
            out.append(TaskSection(id: node.key + "#ia", title: tr("De otras notas (propuestas por la IA)"),
                                   tasks: SortKey.created.sorted(loose, ascending: false)))
        }
        return out
    }

    func setProject(_ path: String, pinned: Bool? = nil, hidden: Bool? = nil, name: String? = nil) async {
        guard let api = APIClient.fromSettings() else { return }
        do {
            projectPrefs = try await api.setProject(path, pinned: pinned, hidden: hidden, name: name)
            saveCache()
        } catch {
            message = tr("No se pudo guardar el proyecto: \(error.localizedDescription)")
        }
    }

    /// The project of a loose task, chosen by hand (empty = none). The AI doesn't look at it again.
    func setTaskProject(_ t: TaskItem, _ path: String) async {
        guard let api = APIClient.fromSettings() else { return }
        do {
            try await api.saveTaskProjects([t.id: path], by: "manual")
            if let i = tasks.firstIndex(where: { $0.id == t.id }) { tasks[i].proj = path }
            saveCache()
        } catch {
            message = tr("No se pudo guardar el proyecto: \(error.localizedDescription)")
        }
    }

    @ObservationIgnored private var assigningProjects = false
    @ObservationIgnored private var assignTried: Set<String> = []
    @ObservationIgnored private var assignRetry = Date.distantPast
    @ObservationIgnored private var unassignedSince: [String: Date] = [:]

    /// Mac: after each reload, a project for the loose tasks that don't have one yet. Subtasks go with their parent.
    private func assignProjects() async {
        #if os(macOS)
        guard Bundle.main.bundleIdentifier != nil, UserDefaults.standard.object(forKey: "tareas.clasesAuto") as? Bool ?? AppSettings.aiByDefault,
              !assigningProjects, Date() >= assignRetry, !AIRunner.onDevice, let api = APIClient.fromSettings() else { return }
        let board = fullBoard
        let projects = board.all
        let now = Date()
        let missing = tasks.filter { $0.isOpen && $0.proj == nil && $0.parent == nil && board.orphans.contains($0.id) && !assignTried.contains($0.id) }
        for t in missing where unassignedSince[t.id] == nil { unassignedSince[t.id] = now }
        // Today's tasks wait a minute, in case the user is still typing them.
        let ready = missing.filter { $0.created != today || now.timeIntervalSince(unassignedSince[$0.id] ?? now) >= 60 }
        guard !ready.isEmpty, !projects.isEmpty else { return }
        assigningProjects = true
        defer { assigningProjects = false }
        let day = today
        do {
            try await AIRunner.inBatches(ready, size: 40, parallel: 2, work: { batch -> ([TaskItem], [String: String]) in
                let raw = try AIRunner.decode(ProjectAdvisor.Raw.self, try await AIRunner.ask(ProjectAdvisor.prompt(batch, projects), system: ProjectAdvisor.system))
                let out = ProjectAdvisor.parse(raw, batch, projects)
                if !out.isEmpty { try await api.saveTaskProjects(out, by: "faena-mac \(day)") }
                return (batch, out)
            }, done: { [self] batch, out in
                assignTried.formUnion(batch.map(\.id))
                var next = tasks
                for i in next.indices { if let p = out[next[i].id] { next[i].proj = p } }
                tasks = next
                saveCache()
            })
        } catch {
            assignRetry = Date().addingTimeInterval(900)   // no network, no Claude or usage limit
        }
        #endif
    }

    // MARK: - Daily notes (blocks from the last 14)

    private(set) var dailyNotes: [DailyNote] = []
    private(set) var dailyLoading = false
    /// Blocks with an operation in progress (to show that it's being done).
    private(set) var blockBusy: Set<String> = []
    /// Last destinations used when moving blocks (the first ones in the «Mover» menu).
    private(set) var recentTargets: [BlockTarget] =
        (UserDefaults.standard.data(forKey: "recentTargets")).flatMap { try? JSONDecoder().decode([BlockTarget].self, from: $0) } ?? []

    func loadDaily(silent: Bool = false) async {
        guard let api = APIClient.fromSettings() else { return }
        dailyLoading = true
        defer { dailyLoading = false }
        do {
            let r = try await api.daily(days: dailyDays)
            dailyNotes = r.notes
            snoozedDaily = r.snoozed ?? []
            dailyLoaded = true
        } catch { if !silent { message = tr("No se pudieron leer las notas diarias: \(error.localizedDescription)") } }
    }

    // X and LinkedIn bookmarks: notes in the Marcadores/ folder (filled by marcadores/marcadores.py on the Mac).
    // Processed the same way as daily note blocks.
    private(set) var bookmarkNotes: [DailyNote] = []
    private(set) var bookmarksLoading = false
    private(set) var bookmarksLoaded = false
    private var dailyLoaded = false

    // MARK: - Notifications (alerts from the scripts, by topic)

    private(set) var notifications: [FaenaNotification] = []
    private(set) var notificationsLoading = false
    /// The topics always shown in the sidebar, even with nothing pending.
    static let notificationTopics: [String] = []

    var notificationTopics: [String] {
        Self.notificationTopics + Array(Set(notifications.map(\.topic)).subtracting(Self.notificationTopics)).sorted()
    }

    func notifications(_ topic: String) -> [FaenaNotification] { notifications.filter { $0.topic == topic } }

    // MARK: - Summaries (one sentence under titles that are hard to understand)

    private(set) var summaries: [String: TaskSummary] = [:] {
        didSet { summaryByMatch = Dictionary(summaries.compactMap { k, v in v.match.map { ($0, k) } }, uniquingKeysWith: { a, _ in a }) }
    }
    @ObservationIgnored private var summaryByMatch: [String: String] = [:]

    /// The task's summary: by its id or, if the id changed (e.g. when the EL changes), by path and text.
    func summary(for t: TaskItem) -> TaskSummary? {
        if let s = summaries[t.id] { return s }
        guard !summaryByMatch.isEmpty, let id = summaryByMatch[TaskSummary.match(for: t)] else { return nil }
        return summaries[id]
    }

    private func summaryID(for t: TaskItem) -> String? {
        summaries[t.id] != nil ? t.id : summaryByMatch[TaskSummary.match(for: t)]
    }

    func loadSummaries() async {
        guard let api = APIClient.fromSettings(), let new = try? await api.summaries() else { return }
        if new != summaries { summaries = new; saveCache() }
    }

    /// Removes the task's summary. Returns the id it was stored under, so it can be undone.
    @discardableResult
    func removeSummary(_ t: TaskItem) async -> String? {
        guard let api = APIClient.fromSettings(), let id = summaryID(for: t) else { return nil }
        let old = summaries[id]
        summaries[id] = nil
        do {
            try await api.removeSummary(id: id)
            saveCache()
            return id
        } catch {
            summaries[id] = old
            message = tr("No se pudo quitar el resumen: \(error.localizedDescription)")
            return nil
        }
    }

    /// Puts the removed summary back (undo).
    func restoreSummary(id: String) async {
        guard let api = APIClient.fromSettings() else { return }
        do {
            try await api.removeSummary(id: id, restore: true)
            await loadSummaries()
        } catch {
            message = tr("No se pudo volver a poner el resumen: \(error.localizedDescription)")
        }
    }

    func loadNotifications() async {
        guard let api = APIClient.fromSettings() else { return }
        notificationsLoading = true
        defer { notificationsLoading = false }
        do {
            notifications = try await api.notifications()
            Task { await subdivideNotifications() }
        } catch {
            message = tr("No se pudieron leer las notificaciones: \(error.localizedDescription)")
        }
    }

    /// Original text of the proposals already opened: notification → position → text.
    private(set) var notificationTexts: [String: [String: String]] = [:]

    func loadContext(_ n: FaenaNotification) async {
        guard notificationTexts[n.id] == nil, let api = APIClient.fromSettings() else { return }
        if let r = try? await api.notificationContext(n.id) { notificationTexts[n.id] = r }
    }

    /// Creates the chosen tasks (text already corrected) and marks the notification as reviewed. With `chosen` empty,
    /// discards it.
    func resolve(_ n: FaenaNotification, chosen: [(text: String, hour: String, context: String)]) async {
        guard let api = APIClient.fromSettings() else { return }
        do {
            let r = try await api.resolveNotification(n.id, tasks: chosen.map { n.taskText($0.text, hour: $0.hour) }, notes: chosen.map(\.context))
            notifications.removeAll { $0.id == n.id }
            toast = r.done.made == 0 ? tr("\(n.dayLabel): descartado entero")
                : tr("\(r.done.made) \(r.done.made == 1 ? tr("tarea creada") : tr("tareas creadas")) al principio de «Investigación diaria» · \(r.done.dropped) descartadas")
            if r.done.made > 0 { etag = nil; await refresh(silent: true) }
        } catch {
            message = tr("No se pudo guardar: \(error.localizedDescription)")
        }
    }

    // MARK: - «Investigación diaria» (a whole note, by blocks)

    private(set) var diaryNotes: [DailyNote] = []
    private(set) var diaryLoading = false
    private(set) var diaryLoaded = false
    private(set) var snoozedDiary: [SnoozedBlock] = []
    /// The note that receives the tasks coming out of «Investigación diaria».
    private(set) var diaryDonePath: String?

    var diaryCount: Int { notes(.diary).reduce(0) { $0 + $1.blocks.count } }
    /// Those that are already tasks (open), newest at the top, as in their note.
    var diaryDone: [TaskItem] {
        guard let p = diaryDonePath else { return [] }
        return visible.filter { $0.path == p && $0.parent == nil && ($0.isOpen || justCompleted.contains($0.id)) }.sorted { $0.line < $1.line }
    }

    func loadDiary(silent: Bool = false) async {
        guard let api = APIClient.fromSettings() else { return }
        diaryLoading = true
        defer { diaryLoading = false }
        do {
            let r = try await api.diary()
            diaryNotes = r.notes
            snoozedDiary = r.snoozed ?? []
            diaryDonePath = r.done
            diaryLoaded = true
        } catch { if !silent { message = tr("No se pudo leer «Investigación diaria»: \(error.localizedDescription)") } }
    }

    func loadBookmarks(silent: Bool = false) async {
        guard let api = APIClient.fromSettings() else { return }
        bookmarksLoading = true
        defer { bookmarksLoading = false }
        do {
            let r = try await api.bookmarks()
            bookmarkNotes = r.notes
            snoozedBookmarks = r.snoozed ?? []
            bookmarksLoaded = true
        } catch { if !silent { message = tr("No se pudieron leer los marcadores: \(error.localizedDescription)") } }
    }

    /// Postponed blocks, EL score and topic groups.
    private(set) var snoozedDaily: [SnoozedBlock] = []
    private(set) var snoozedBookmarks: [SnoozedBlock] = []
    private(set) var scoring = false
    /// How many days back «Notas diarias» looks.
    var dailyDays = max(UserDefaults.standard.integer(forKey: "dailyDays"), 14) {
        didSet { UserDefaults.standard.set(dailyDays, forKey: "dailyDays") }
    }

    func snoozed(_ s: BlockSource) -> [SnoozedBlock] {
        switch s { case .daily: snoozedDaily; case .diary: snoozedDiary; case .bookmarks: snoozedBookmarks }
    }

    func snooze(_ b: DailyBlock, until day: String) async { await blockOp(b, op: "snooze", extra: ["until": day]) }

    func unsnooze(_ s: SnoozedBlock, in source: BlockSource) async {
        guard let api = APIClient.fromSettings() else { return }
        do { try await api.unsnooze(s.id) } catch { message = tr("No se pudo sacar de pospuestos: \(error.localizedDescription)") }
        await load(source)
    }

    /// On the Mac, scores only the new blocks. The result is saved on the server: the iPhone and iPad see it.
    func scoreMissing(_ s: BlockSource) async {
        guard !scoring, !AIRunner.onDevice, let api = APIClient.fromSettings() else { return }
        let missing = notes(s).flatMap(\.blocks).filter { $0.el == nil }
        guard !missing.isEmpty else { return }
        scoring = true
        defer { scoring = false }
        try? await BlockAssist.score(missing) { [self] scores in
            setScores(scores)
            Task { try? await api.saveScores(scores) }
        }
    }

    // MARK: - EL of new tasks

    @ObservationIgnored private var taskScoring = false
    @ObservationIgnored private var taskScoreRetry = Date.distantPast
    /// When each task without EL was first seen: today's wait 5 min, in case it's still being written.
    @ObservationIgnored private var unscoredSince: [String: Date] = [:]
    /// Already sent to the AI in this session: if it didn't return their EL, don't retry on every reload.
    @ObservationIgnored private var scoreTried: Set<String> = []

    /// On the Mac, after each reload: computes with Claude the EL of tasks that don't have it and saves it on the server
    /// (not in the note). The iPhone and iPad see it; they don't compute it.
    func scoreNewTasks() async {
        #if os(macOS)
        guard UserDefaults.standard.object(forKey: "tareas.elAuto") as? Bool ?? AppSettings.aiByDefault,
              !taskScoring, Date() >= taskScoreRetry, !AIRunner.onDevice, let api = APIClient.fromSettings() else { return }
        let now = Date()
        let missing = tasks.filter { $0.isOpen && $0.el == nil && !scoreTried.contains($0.id) }
        for t in missing where unscoredSince[t.id] == nil { unscoredSince[t.id] = now }
        let list = Array(missing.filter { $0.created != today || now.timeIntervalSince(unscoredSince[$0.id] ?? now) >= 300 }.prefix(150))
        guard !list.isEmpty else { return }
        taskScoring = true
        defer { taskScoring = false }
        let day = today
        do {
            try await AIRunner.inBatches(list, size: 25, parallel: 2, work: { batch -> ([TaskItem], [String: BlockScore]) in
                let raw = try AIRunner.decode(TaskScorer.Raw.self, try await AIRunner.ask(TaskScorer.prompt(batch, today: day), system: TaskScorer.system))
                let scores = TaskScorer.parse(raw, batch)
                if !scores.isEmpty { try await api.saveTaskScores(scores, by: "faena-mac \(day)") }
                return (batch, scores)
            }, done: { [self] batch, scores in
                scoreTried.formUnion(batch.map(\.id))
                var next = tasks
                for i in next.indices { if let v = scores[next[i].id] { next[i].el_srv = v.el; next[i].el_why = v.why } }
                tasks = next
                saveCache()
            })
        } catch {
            taskScoreRetry = Date().addingTimeInterval(1800)   // no network, no Claude or usage limit: in half an hour
        }
        #endif
    }

    // MARK: - Task classes (Today tabs and related)

    /// Tasks being classified right now on this Mac.
    private(set) var classifying: Set<String> = []
    @ObservationIgnored private var classifyRetry = Date.distantPast
    @ObservationIgnored private var unclassifiedSince: [String: Date] = [:]
    @ObservationIgnored private var classifyTried: Set<String> = []

    /// On the Mac, after each reload: classifies the Hoy and Agentes tasks that aren't classified yet. Only the new ones.
    func classifyToday() async {
        #if os(macOS)
        guard UserDefaults.standard.object(forKey: "tareas.clasesAuto") as? Bool ?? AppSettings.aiByDefault, Date() >= classifyRetry else { return }
        let now = Date()
        var seen = Set<String>()
        let missing = (items(in: .today, filtered: false) + items(in: .agents, filtered: false))
            .filter { $0.isOpen && $0.cls == nil && !classifyTried.contains($0.id) && seen.insert($0.id).inserted }
        for t in missing where unclassifiedSince[t.id] == nil { unclassifiedSince[t.id] = now }
        // Today's tasks wait a minute, in case the user is still typing them.
        await classify(missing.filter { $0.created != today || now.timeIntervalSince(unclassifiedSince[$0.id] ?? now) >= 60 })
        #endif
    }

    /// On opening a task that isn't in Hoy (Mac): it's classified to show its group and related tasks.
    func classifyOpened(_ t: TaskItem) async {
        #if os(macOS)
        guard UserDefaults.standard.object(forKey: "tareas.clasesAuto") as? Bool ?? AppSettings.aiByDefault,
              t.isOpen, t.cls == nil, !classifyTried.contains(t.id), Date() >= classifyRetry else { return }
        await classify([t])
        #endif
    }

    private func classify(_ list: [TaskItem]) async {
        guard !list.isEmpty, classifying.isEmpty, !AIRunner.onDevice, let api = APIClient.fromSettings() else { return }
        classifying = Set(list.map(\.id))
        defer { classifying = [] }
        let day = today
        let (catalog, phrases) = classifyCatalog()
        do {
            var topics = knownTopics
            if topics.count < 5 {
                let lines = items(in: .today, filtered: false).prefix(300).map { TaskClassifier.line($0, phrases[$0.id], limit: 120) }
                let raw = try AIRunner.decode(TaskClassifier.RawTopics.self, try await AIRunner.ask(TaskClassifier.topicsPrompt(Array(lines)), system: TaskClassifier.system))
                topics = raw.temas.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0.count <= 40 }
            }
            let vocabulary = topics
            try await AIRunner.inBatches(list, size: 20, parallel: 3, work: { batch -> ([TaskItem], [String: TaskClass]) in
                let p = TaskClassifier.prompt(batch, topics: vocabulary, catalog: catalog, today: day) { phrases[$0.id] }
                let raw = try AIRunner.decode(TaskClassifier.Raw.self, try await AIRunner.ask(p, system: TaskClassifier.system))
                let out = TaskClassifier.parse(raw, batch.map(\.id), topics: vocabulary, catalog: catalog)
                if !out.isEmpty { try await api.saveClasses(out, by: "faena-mac \(day)") }
                return (batch, out)
            }, done: { [self] batch, out in
                classifyTried.formUnion(batch.map(\.id))
                classifying.subtract(batch.map(\.id))
                var next = tasks
                for i in next.indices { if let c = out[next[i].id] { next[i].cls = c } }
                tasks = next
                saveCache()
            })
        } catch {
            classifyRetry = Date().addingTimeInterval(900)   // no network, no Claude or usage limit
        }
    }

    /// Related: searched among the open ones that aren't dispensable (EL < 80), the most recent if there are many.
    private func classifyCatalog() -> ([TaskItem], [String: String]) {
        let phrases = Dictionary(tasks.compactMap { t in summary(for: t).map { (t.id, $0.text) } }, uniquingKeysWith: { a, _ in a })
        let catalog = tasks.filter { $0.isOpen && ($0.el ?? 0) < 80 }
            .sorted { ($0.created ?? $0.note_created ?? "") > ($1.created ?? $1.note_created ?? "") }.prefix(1000)
        return (Array(catalog), phrases)
    }

    /// Topics already in use, in tasks and blocks, from most to least used.
    private var knownTopics: [String] {
        var counts: [String: Int] = [:]
        for c in tasks.map(\.cls) + (dailyNotes + diaryNotes).flatMap(\.blocks).map(\.cls) {
            if let k = c?.topic, k != TaskClassifier.other { counts[k, default: 0] += 1 }
        }
        return counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
    }

    // MARK: - Block classes («Notas diarias» and «Investigación diaria»)

    /// Blocks being classified right now on this Mac.
    private(set) var classifyingBlocks: Set<String> = []
    @ObservationIgnored private var blocksTried: Set<String> = []
    @ObservationIgnored private var blocksLooked = Date.distantPast

    /// On the Mac, every half hour: reads both lists and assigns EL and classes to new blocks, even if their sections
    /// aren't opened. That way iPhone and iPad see them already classified.
    private func processBlocks() async {
        #if os(macOS)
        guard Bundle.main.bundleIdentifier != nil, Date().timeIntervalSince(blocksLooked) > 1800 else { return }
        blocksLooked = Date()
        await loadDaily(silent: true)
        await loadDiary(silent: true)
        await loadBookmarks(silent: true)
        for s in [BlockSource.daily, .diary, .bookmarks] { await scoreMissing(s); await classifyBlocks(s) }
        #endif
    }

    // MARK: - Subtopics (groups of more than 10 and more than 30)

    private static let bookmarkScope = "marcadores:"

    /// Topics being split right now on this Mac.
    private(set) var subdividing: Set<String> = []
    /// What the AI couldn't place in this session: don't retry.
    @ObservationIgnored private var subTried: Set<String> = []

    /// On the Mac: splits topics with more than 10 (tasks and blocks together, so subtopics are the same on every screen)
    /// and places new items in the existing subtopics.
    func subdivide() async {
        #if os(macOS)
        guard Bundle.main.bundleIdentifier != nil, UserDefaults.standard.object(forKey: "tareas.clasesAuto") as? Bool ?? AppSettings.aiByDefault,
              subdividing.isEmpty, classifying.isEmpty, classifyingBlocks.isEmpty, dailyLoaded, diaryLoaded, bookmarksLoaded,
              Date() >= classifyRetry, !AIRunner.onDevice, let api = APIClient.fromSettings() else { return }
        struct Job { var topic: String; var items: [Subgroups.Item]; var paths: [[String]] }   // no paths: split everything
        var byTopic: [String: [(id: String, text: String, cls: TaskClass)]] = [:]
        for t in tasks where t.isOpen {
            if let c = t.cls, let k = c.topic { byTopic[k, default: []].append((t.id, t.title + (summary(for: t).map { " — \($0.text)" } ?? ""), c)) }
        }
        for b in (dailyNotes + diaryNotes).flatMap(\.blocks) { if let c = b.cls, let k = c.topic { byTopic[k, default: []].append((b.id, b.text, c)) } }
        // Bookmarks go separately: they're other people's news and shouldn't change the subtopics of your own stuff.
        for b in bookmarkNotes.flatMap(\.blocks) { if let c = b.cls, let k = c.topic { byTopic[Self.bookmarkScope + k, default: []].append((b.id, b.text, c)) } }
        var jobs: [Job] = []
        for (topic, rows) in byTopic where rows.count > Subgroups.splitOver {
            let missing = rows.filter { $0.cls.sub == nil }
            let shallow = rows.count > Subgroups.deepOver && !rows.contains { $0.cls.sub2 != nil }
            if missing.count * 2 > rows.count || shallow {
                if rows.contains(where: { !subTried.contains($0.id) }) {
                    jobs.append(Job(topic: topic, items: rows.prefix(400).map { .init(id: $0.id, text: $0.text) }, paths: []))
                }
            } else {
                let new = missing.filter { !subTried.contains($0.id) }
                guard !new.isEmpty else { continue }
                let paths = Set(rows.compactMap { r in r.cls.sub.map { s in [s] + (r.cls.sub2.map { [$0] } ?? []) } }).filter { $0 != [Subgroups.rest] }
                jobs.append(Job(topic: topic, items: new.prefix(100).map { .init(id: $0.id, text: $0.text) }, paths: paths.sorted { $0.joined(separator: "/") < $1.joined(separator: "/") }))
            }
        }
        guard !jobs.isEmpty else { return }
        subdividing = Set(jobs.map(\.topic))
        defer { subdividing = [] }
        let day = today
        do {
            try await AIRunner.inBatches(jobs, size: 1, parallel: 4, work: { batch -> (Job, [String: [String]]) in
                let job = batch[0]
                let title = String(job.topic.trimmingPrefix(Self.bookmarkScope))
                guard job.paths.isEmpty else { return (job, try await Subgroups.place(job.items, title: title, paths: job.paths)) }
                let g = try await Subgroups.split(job.items, title: title)
                var out: [String: [String]] = [:]
                for s in g.children {
                    for id in s.taskIDs { out[id] = [s.title] }
                    for p in s.children { for id in p.allTaskIDs { out[id] = [s.title, p.title] } }
                }
                return (job, out)
            }, done: { [self] job, out in
                subTried.formUnion(job.items.map(\.id))
                subdividing.remove(job.topic)
                func with(_ c: TaskClass?, _ path: [String]) -> TaskClass {
                    var c = c ?? TaskClass()
                    c.sub = path.first
                    c.sub2 = path.count > 1 ? path[1] : nil
                    return c
                }
                var forTasks: [String: TaskClass] = [:], forBlocks: [String: TaskClass] = [:]
                var next = tasks
                for i in next.indices { if let p = out[next[i].id] { next[i].cls = with(next[i].cls, p); forTasks[next[i].id] = next[i].cls } }
                tasks = next
                func merge(_ list: inout [DailyNote]) {
                    for i in list.indices { for j in list[i].blocks.indices { if let p = out[list[i].blocks[j].id] {
                        list[i].blocks[j].cls = with(list[i].blocks[j].cls, p)
                        forBlocks[list[i].blocks[j].id] = list[i].blocks[j].cls
                    } } }
                }
                merge(&dailyNotes)
                merge(&diaryNotes)
                merge(&bookmarkNotes)
                saveCache()
                Task { [forTasks, forBlocks] in
                    do {
                        if !forTasks.isEmpty { try await api.saveClasses(forTasks, by: "faena-mac \(day)") }
                        if !forBlocks.isEmpty { try await api.saveBlockClasses(forBlocks) }
                    } catch { subTried.subtract(job.items.map(\.id)) }   // not saved: retried later
                }
            })
        } catch {
            classifyRetry = Date().addingTimeInterval(900)
        }
        #endif
    }

    /// Notices (Mac): groups of more than 10 proposed tasks, without subgroups from its script, get split.
    private func subdivideNotifications() async {
        #if os(macOS)
        guard Bundle.main.bundleIdentifier != nil, UserDefaults.standard.object(forKey: "tareas.clasesAuto") as? Bool ?? AppSettings.aiByDefault,
              Date() >= classifyRetry, !AIRunner.onDevice, let api = APIClient.fromSettings() else { return }
        var jobs: [(n: String, g: String, items: [Subgroups.Item])] = []
        for n in notifications {
            for (g, its) in Dictionary(grouping: n.items, by: \.g) where its.count > Subgroups.splitOver && its.allSatisfy(\.s.isEmpty) {
                guard subTried.insert("notif:\(n.id):\(g)").inserted else { continue }
                jobs.append((n.id, g, its.map { .init(id: String($0.i), text: $0.t) }))
            }
        }
        for j in jobs {
            guard let tree = try? await Subgroups.split(j.items, title: j.g.isEmpty ? "Avisos" : j.g) else { continue }
            var s: [Int: String] = [:]
            for c in tree.children { for id in c.allTaskIDs { if let i = Int(id) { s[i] = c.title } } }
            if let n = try? await api.groupNotification(j.n, s), let k = notifications.firstIndex(where: { $0.id == n.id }) { notifications[k] = n }
        }
        #endif
    }

    /// On the Mac: classifies the blocks that aren't classified. Same topics as tasks.
    func classifyBlocks(_ s: BlockSource) async {
        #if os(macOS)
        guard UserDefaults.standard.object(forKey: "tareas.clasesAuto") as? Bool ?? AppSettings.aiByDefault,
              classifyingBlocks.isEmpty, Date() >= classifyRetry, !AIRunner.onDevice, !tasks.isEmpty,
              let api = APIClient.fromSettings() else { return }
        let list = notes(s).flatMap(\.blocks).filter { $0.cls == nil && !blocksTried.contains($0.id) }
        guard !list.isEmpty else { return }
        classifyingBlocks = Set(list.map(\.id))
        defer { classifyingBlocks = [] }
        let day = today
        let (catalog, phrases) = classifyCatalog()
        let topics = knownTopics
        do {
            try await AIRunner.inBatches(list, size: 30, parallel: 4, work: { batch -> ([DailyBlock], [String: TaskClass]) in
                let p = TaskClassifier.prompt(batch, topics: topics, catalog: catalog, today: day) { phrases[$0.id] }
                let raw = try AIRunner.decode(TaskClassifier.Raw.self, try await AIRunner.ask(p, system: TaskClassifier.system))
                let out = TaskClassifier.parse(raw, batch.map(\.id), topics: topics, catalog: catalog)
                if !out.isEmpty { try await api.saveBlockClasses(out) }
                return (batch, out)
            }, done: { [self] batch, out in
                blocksTried.formUnion(batch.map(\.id))
                classifyingBlocks.subtract(batch.map(\.id))
                func merge(_ list: inout [DailyNote]) {
                    for i in list.indices { for j in list[i].blocks.indices { if let c = out[list[i].blocks[j].id] { list[i].blocks[j].cls = c } } }
                }
                merge(&dailyNotes)
                merge(&diaryNotes)
            })
        } catch {
            classifyRetry = Date().addingTimeInterval(900)
        }
        #endif
    }

    /// Open tasks related to a block; those that already say the same come first.
    func related(to b: DailyBlock) -> [(task: TaskItem, dup: Bool)] {
        guard let rel = b.cls?.related, !rel.isEmpty else { return [] }
        let all = rel.compactMap { r in tasks.first { $0.id == r.id && $0.isOpen }.map { (task: $0, dup: r.dup ?? false) } }
        return all.filter(\.dup) + all.filter { !$0.dup }
    }

    /// Open tasks related to this one: those the AI picked for it and those that picked it.
    func related(to t: TaskItem) -> [(task: TaskItem, dup: Bool)] {
        var dup: [String: Bool] = [:]
        var order: [String] = []
        func add(_ id: String, _ d: Bool) {
            if dup[id] == nil { order.append(id) }
            dup[id] = (dup[id] ?? false) || d
        }
        for r in t.cls?.related ?? [] { add(r.id, r.dup ?? false) }
        for o in tasks where o.id != t.id { if let r = o.cls?.related?.first(where: { $0.id == t.id }) { add(o.id, r.dup ?? false) } }
        let byID = Dictionary(tasks.lazy.filter { dup[$0.id] != nil }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let all = order.compactMap { id in byID[id].flatMap { $0.isOpen ? (task: $0, dup: dup[id]!) : nil } }
        return Array((all.filter(\.dup) + all.filter { !$0.dup }).prefix(6))
    }

    private func setScores(_ scores: [String: BlockScore]) {
        func merge(_ list: inout [DailyNote]) {
            for i in list.indices { for j in list[i].blocks.indices {
                if let v = scores[list[i].blocks[j].id] { list[i].blocks[j].el = v.el; list[i].blocks[j].elReason = v.why }
            } }
        }
        merge(&dailyNotes)
        merge(&diaryNotes)
        merge(&bookmarkNotes)
    }


    // MARK: - Analyze tasks with AI

    private(set) var taskAdvice: [String: TaskAdvice] =
        (UserDefaults.standard.data(forKey: "taskAdvice")).flatMap { try? JSONDecoder().decode([String: TaskAdvice].self, from: $0) } ?? [:]
    private(set) var advising: Set<String> = []

    /// The key doesn't depend on the line or the dates: it stays valid when applying a proposal.
    func adviceKey(_ t: TaskItem) -> String { t.path + "|" + t.title }
    func advice(_ t: TaskItem) -> TaskAdvice? { taskAdvice[adviceKey(t)] }

    private func saveAdvice() {
        if let data = try? JSONEncoder().encode(taskAdvice) { UserDefaults.standard.set(data, forKey: "taskAdvice") }
    }

    func setAdvice(_ a: TaskAdvice?, for t: TaskItem) {
        taskAdvice[adviceKey(t)] = (a?.isEmpty ?? true) ? nil : a
        saveAdvice()
    }

    func advise(_ list: [TaskItem]) async {
        let list = list.filter { !advising.contains(adviceKey($0)) }
        guard !list.isEmpty else { return }
        let keys = list.map(adviceKey)
        advising.formUnion(keys)
        defer { advising.subtract(keys) }
        let day = today, compact = AIRunner.onDevice
        do {
            try await AIRunner.inBatches(list, size: compact ? 4 : 20, parallel: compact ? 1 : 4, work: { batch in
                let raw = try AIRunner.decode(TaskAdvisor.Raw.self, try await AIRunner.ask(TaskAdvisor.prompt(batch, today: day, limit: compact ? 90 : 220), system: TaskAdvisor.system))
                return TaskAdvisor.parse(raw, batch)
            }, done: { [self] items in
                for (t, a) in items { taskAdvice[adviceKey(t)] = a.isEmpty ? nil : a }
                saveAdvice()
            })
        } catch { message = tr("No se pudo analizar: \(error.localizedDescription)") }
    }

    /// Urgency, resources and delegation go in the task's notes, one line each.
    private func notesAdding(_ t: TaskItem, _ lines: [String]) -> String {
        let cur = task(id: t.id)?.notes ?? t.notes ?? ""
        return (cur.isEmpty ? "" : cur + "\n") + lines.joined(separator: "\n")
    }

    func applyAdvice(_ a: TaskAdvice, to t: TaskItem) {
        var c = TaskChanges()
        if let p = a.priority { c.priority = .set(p) }
        if let d = a.start { c.start = .set(d) }
        if let d = a.due { c.due = .set(d) }
        var add: [String] = []
        if a.parallel == true { add.append(TaskItem.parallelTag) }
        if a.firstHour == true { add.append(TaskItem.firstHourTag) }
        if !add.isEmpty { c.tags = .init(add: add) }
        var lines: [String] = []
        if let u = a.urgency { lines.append(tr("Urgencia: \(u)")) }
        if let r = a.resources { lines.append(tr("Recursos: \(r)")) }
        if let d = a.delegate { lines.append(tr("Delegar en: \(d)")) }
        if !lines.isEmpty { c.notes = notesAdding(t, lines) }
        apply(t, c)
    }

    // MARK: - «¿Qué hago ahora?» and Algún día review

    private(set) var whatNowPicks: [TaskPick] = []
    private(set) var whatNowBusy = false
    private(set) var somedayPicks: [TaskPick] =
        (UserDefaults.standard.data(forKey: "somedayPicks")).flatMap { try? JSONDecoder().decode([TaskPick].self, from: $0) } ?? []
    private(set) var somedayBusy = false
    var agentSessions: [AgentSession] = []

    func whatNow(energy: String, time: String, place: String, note: String) async {
        guard !whatNowBusy else { return }
        whatNowBusy = true
        defer { whatNowBusy = false }
        await loadLogbook(days: 7)
        var seen = Set<String>()
        let cands = (items(in: .inProgress, filtered: false) + items(in: .today, filtered: false) + items(in: .priority, filtered: false))
            .filter { $0.isOpen && !isSomeday($0) && seen.insert($0.id).inserted }
        let d = UserDefaults.standard
        let history = d.stringArray(forKey: "whatNowHistory") ?? []
        let openTitles = Set(tasks.filter(\.isOpen).map(\.title))
        do {
            whatNowPicks = try await PickAdvisor.whatNow(cands, energy: energy, time: time, place: place, note: note,
                                                         done: logbook.map(\.title), ignored: history.filter(openTitles.contains),
                                                         today: today, hour: Calendar.current.component(.hour, from: Date()))
            d.set(Array((whatNowPicks.map(\.title) + history).prefix(30)), forKey: "whatNowHistory")
        } catch { message = tr("No se pudo proponer: \(error.localizedDescription)") }
    }

    func dropPick(_ p: TaskPick) { whatNowPicks.removeAll { $0.id == p.id } }

    func dropSomedayPick(_ p: TaskPick) {
        somedayPicks.removeAll { $0.id == p.id }
        if let data = try? JSONEncoder().encode(somedayPicks) { UserDefaults.standard.set(data, forKey: "somedayPicks") }
    }

    /// `force: false`: only if more than 7 days have passed since the last review (on the Mac it runs when Revisión is
    /// opened).
    func reviewSomeday(force: Bool) async {
        let d = UserDefaults.standard
        guard !somedayBusy else { return }
        if !force {
            guard !AIRunner.onDevice, Date().timeIntervalSince1970 - d.double(forKey: "somedayReviewedAt") > 7 * 86400 else { return }
        }
        somedayBusy = true
        defer { somedayBusy = false }
        if dailyNotes.isEmpty { await loadDaily() }
        let ctx = items(in: .inProgress, filtered: false).map(\.title) + items(in: .today, filtered: false).map(\.title)
            + structure.flattened.filter { $0.completed == nil && !isHidden($0) }.map { "Proyecto: " + $0.name }
            + dailyNotes.prefix(5).flatMap(\.blocks).map(\.title)
        do {
            somedayPicks = try await PickAdvisor.someday(items(in: .someday, filtered: false), context: ctx, today: today)
            if let data = try? JSONEncoder().encode(somedayPicks) { d.set(data, forKey: "somedayPicks") }
            d.set(Date().timeIntervalSince1970, forKey: "somedayReviewedAt")
        } catch { if force { message = tr("No se pudo repasar Algún día: \(error.localizedDescription)") } }
    }

    func notes(_ s: BlockSource) -> [DailyNote] {
        let all = switch s { case .daily: dailyNotes; case .diary: diaryNotes; case .bookmarks: bookmarkNotes }
        guard all.contains(where: { $0.blocks.contains(where: WorkView.hides) }) else { return all }
        return all.map { n in
            var n = n
            n.blocks.removeAll(where: WorkView.hides)
            return n
        }.filter { !$0.blocks.isEmpty }
    }
    func isLoading(_ s: BlockSource) -> Bool {
        switch s { case .daily: dailyLoading; case .diary: diaryLoading; case .bookmarks: bookmarksLoading }
    }
    func load(_ s: BlockSource) async {
        switch s { case .daily: await loadDaily(); case .diary: await loadDiary(); case .bookmarks: await loadBookmarks() }
    }

    func block(id: String) -> DailyBlock? {
        (dailyNotes + diaryNotes + bookmarkNotes).lazy.flatMap(\.blocks).first { $0.id == id }
    }

    private func dropBlockLocally(_ b: DailyBlock) {
        for i in dailyNotes.indices { dailyNotes[i].blocks.removeAll { $0.id == b.id } }
        for i in diaryNotes.indices { diaryNotes[i].blocks.removeAll { $0.id == b.id } }
        for i in bookmarkNotes.indices { bookmarkNotes[i].blocks.removeAll { $0.id == b.id } }
    }

    /// Rereads the list the block comes from.
    private func reload(after b: DailyBlock) async {
        await load(source(of: b))
    }

    /// Changes a block on the server. The block leaves the list right away; then it reloads.
    @discardableResult
    func blockOp(_ b: DailyBlock, op: String, extra: [String: Any] = [:]) async -> APIClient.BlockResult? {
        guard let api = APIClient.fromSettings() else { return nil }
        blockBusy.insert(b.id)
        defer { blockBusy.remove(b.id) }
        if op != "edit" { dropBlockLocally(b) }
        do {
            let r = try await api.blockOp(b, op: op, extra: extra)
            switch op {
            case "task": toast = r.dest == nil ? tr("Ahora es una tarea en «\(b.note)».") : tr("Ahora es una tarea. La tienes arriba, en «Ya son tareas», y en Hoy.")
            case "delete": toast = tr("Bloque borrado. Se recupera en Tarea → Papelera.")
            case "snooze": toast = tr("Pospuesto hasta \(Day.label(extra["until"] as? String ?? "")).")
            case "move": toast = tr("Movido a «\(((r.dest ?? "") as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: ""))».")
            default: break
            }
            await reload(after: b)
            if op == "task" { etag = nil; await refresh(silent: true) }
            return r
        } catch {
            message = tr("No se pudo cambiar el bloque: \(error.localizedDescription)")
            await reload(after: b)
            return nil
        }
    }

    func moveBlock(_ b: DailyBlock, to target: BlockTarget, name: String? = nil) async {
        var extra = target.payload
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { extra["name"] = name }
        if await blockOp(b, op: "move", extra: extra) != nil { remember(target) }
    }

    private func remember(_ t: BlockTarget) {
        recentTargets.removeAll { $0 == t }
        recentTargets.insert(t, at: 0)
        recentTargets = Array(recentTargets.prefix(6))
        if let data = try? JSONEncoder().encode(recentTargets) { UserDefaults.standard.set(data, forKey: "recentTargets") }
    }

    /// Destination for an area or project: its note (at the end) or a new note in its folder.
    func target(for node: StructureNode) -> BlockTarget? {
        guard let link = node.link, let path = node.path else { return nil }
        return link.type == .note ? .note(path: path, place: "end", heading: nil) : .folder(path: path)
    }

    // MARK: - AI proposals for blocks

    /// Proposals by block id (saved so they aren't requested again).
    private(set) var suggestions: [String: [BlockSuggestion]] =
        (UserDefaults.standard.data(forKey: "blockSuggestions")).flatMap { try? JSONDecoder().decode([String: [BlockSuggestion]].self, from: $0) } ?? [:]
    /// Blocks with a proposal in progress (several days or blocks can be requested at once).
    private(set) var suggestingIDs: Set<String> = []

    private func saveSuggestions() {
        // Only those for blocks still in the notes. (only once both lists have been read: otherwise the other list's
        // would be lost)
        let alive = Set((dailyNotes + diaryNotes + bookmarkNotes).flatMap(\.blocks).map(\.id))
        if dailyLoaded, diaryLoaded, bookmarksLoaded, !alive.isEmpty { suggestions = suggestions.filter { alive.contains($0.key) } }
        if let data = try? JSONEncoder().encode(suggestions) { UserDefaults.standard.set(data, forKey: "blockSuggestions") }
    }

    /// Destinations the AI sees: areas and projects, recents, folders (up to 2 levels) and notes with tasks.
    func blockCandidates(full: Bool) -> [BlockAdvisor.Candidate] {
        var out: [BlockAdvisor.Candidate] = []
        var seen = Set<BlockTarget>()
        func add(_ label: String, _ t: BlockTarget) { if seen.insert(t).inserted { out.append(.init(label: label, target: t)) } }
        for n in structure.flattened where n.completed == nil {
            guard let t = target(for: n) else { continue }
            let kind = n.isArea ? "Área" : "Proyecto"
            switch t {
            case let .note(path, _, _): add("\(kind) «\(n.name)»: al final de la nota \(path)", t)
            case let .folder(path): add("\(kind) «\(n.name)»: nota nueva en la carpeta \(path)", t)
            }
        }
        for t in recentTargets { add("Usado hace poco: \(t.label)", t) }
        guard full else { return out }
        for f in noteList?.folders ?? [] where f.split(separator: "/").count <= 2 && !f.hasPrefix("Daily_Notes") {
            add("Carpeta \(f): nota nueva", .folder(path: f))
        }
        var count: [String: Int] = [:]
        for t in tasks where t.isOpen { count[t.path, default: 0] += 1 }
        for (path, _) in count.sorted(by: { $0.value > $1.value }).prefix(200) where !path.hasPrefix("Daily_Notes" + "/") {
            add("Nota «\(((path as NSString).lastPathComponent as NSString).deletingPathExtension)» (\(path)): al final", .note(path: path, place: "end", heading: nil))
        }
        return out
    }

    /// Requests proposals for these blocks (a whole day or just one).
    func suggest(_ blocks: [DailyBlock]) async {
        let blocks = blocks.filter { !suggestingIDs.contains($0.id) }
        guard !blocks.isEmpty else { return }
        if noteList == nil { await loadNotes() }
        suggestingIDs.formUnion(blocks.map(\.id))
        defer { suggestingIDs.subtract(blocks.map(\.id)) }
        do {
            try await BlockAdvisor.suggest(blocks, blockCandidates(full: true), small: blockCandidates(full: false)) { [weak self] got in
                guard let self else { return }
                self.suggestions.merge(got) { _, new in new }
                self.suggestingIDs.subtract(got.keys)
                self.saveSuggestions()
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func isSuggesting(_ note: DailyNote) -> Bool { note.blocks.contains { suggestingIDs.contains($0.id) } }

    func dismissSuggestions(_ b: DailyBlock) {
        suggestions[b.id] = nil
        saveSuggestions()
    }

    func apply(_ s: BlockSuggestion, to b: DailyBlock) async {
        switch s.action {
        case .task: await blockOp(b, op: "task")
        case .delete: await blockOp(b, op: "delete")
        case .keep: dismissSuggestions(b)
        case .move:
            if let t = s.target { await moveBlock(b, to: t, name: s.name) }
        }
        if s.action != .keep { suggestions[b.id] = nil; saveSuggestions() }
    }

    /// Applies the first proposal of each block of the day that has one (except «Dejar»).
    func applyFirstSuggestions(_ note: DailyNote) async {
        let pairs = note.blocks.compactMap { b in suggestions[b.id]?.first.map { (b, $0) } }
        for (b, s) in pairs where s.action != .keep { await apply(s, to: b) }
    }

    func pendingSuggestions(_ note: DailyNote) -> Int {
        note.blocks.filter { suggestions[$0.id]?.first.map { $0.action != .keep } ?? false }.count
    }

    func headings(_ path: String) async -> [NoteHeading] {
        guard let api = APIClient.fromSettings() else { return [] }
        return (try? await api.headings(path)) ?? []
    }

    func loadNotes() async {
        guard let api = APIClient.fromSettings() else { return }
        if let list = try? await api.notes() { noteList = list }
    }

    private func replace(_ t: TaskItem, oldID: String? = nil) {
        let key = oldID ?? t.id
        if let i = tasks.firstIndex(where: { $0.id == key }) { tasks[i] = t }
        if let i = logbook.firstIndex(where: { $0.id == key }) { logbook[i] = t }
        if let oldID, oldID != t.id {
            renamed[oldID] = t.id
            onRename?(oldID, t)
            if justCompleted.remove(key) != nil { justCompleted.insert(t.id) }
        }
    }

    private func enqueue(_ original: TaskItem, _ changes: TaskChanges) {
        guard let json = try? JSONEncoder().encode(changes) else { return }
        pending.append(PendingChange(task: original, changes: TaskChangesData(json: json)))
        saveCache()
    }

    private func flushPending(_ api: APIClient) async {
        guard !pending.isEmpty else { return }
        var left: [PendingChange] = []
        for p in pending {
            do {
                _ = try await api.update(p.task, changesJSON: p.changes.json)
            } catch let e as APIError where e.isPermanent {
                message = tr("Un cambio pendiente no se pudo aplicar: \(e.message)")
            } catch {
                left.append(p)
            }
        }
        pending = left
        saveCache()
    }

    // MARK: - Cache

    private struct Cache: Codable {
        var today: String
        var tasks: [TaskItem]
        var pending: [PendingChange]
        var structure: Structure?
        var summaries: [String: TaskSummary]?
        var projects: ProjectPrefs?
    }

    private var cacheURL: URL {
        let dir = URL.applicationSupportDirectory.appending(path: "Faena")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "cache.json")
    }

    private func loadCache() {
        guard let data = try? Data(contentsOf: cacheURL),
              let c = try? JSONDecoder().decode(Cache.self, from: data) else { return }
        tasks = c.tasks
        pending = c.pending
        if let s = c.structure { structure = s.indexed() }
        if let m = c.summaries { summaries = m }
        if let p = c.projects { projectPrefs = p }
    }

    @ObservationIgnored private var cacheWrite: Task<Void, Never>?

    /// Before a restart: waits (5 s at most) for the changes on their way and for the copy on disk. What can't be sent stays in the queue.
    func settle() async {
        for _ in 0..<50 where sendsInFlight > 0 { try? await Task.sleep(for: .milliseconds(100)) }
        await cacheWrite?.value
    }

    private func saveCache() {
        // Encoding about 2,000 tasks is slow: done off the main thread so the list doesn't stall.
        let c = Cache(today: today, tasks: tasks, pending: pending, structure: structure, summaries: summaries, projects: projectPrefs)
        let url = cacheURL
        // Queued: each write waits for the previous one, so a stale copy never wins.
        let previous = cacheWrite
        cacheWrite = Task.detached(priority: .utility) {
            await previous?.value
            try? JSONEncoder().encode(c).write(to: url, options: .atomic)
        }
    }
}
