import SwiftUI

/// The board as a page of its own: which tasks to see and, below, the columns.
struct BoardPage: View {
    @Binding var selection: Destination?
    @Environment(TaskStore.self) private var store
    @AppStorage("tablero.que") private var scopeKey = "today"
    @State private var detail: TaskItem?

    private var scope: BoardScope { BoardScope(key: scopeKey) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Gap.m) {
                HStack(alignment: .firstTextBaseline, spacing: Gap.m) {
                    Image(systemName: "rectangle.split.3x1.fill").foregroundStyle(Theme.blue).textRole(.listTitle, weight: .semibold)
                    Text("Tablero").textRole(.listTitle)
                    Spacer(minLength: 0)
                }
                FlowLayout(spacing: Gap.s) {
                    scopeMenu
                    BoardColumnsButton()
                    FilterBar(onlyFilters: true)
                }
                BoardView(scope: scope, open: { detail = $0 })
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
        }
        .navigationTitle("Tablero")
        #if os(macOS)
        .toolbar(removing: .title)
        #else
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .refreshable { await store.refresh() }
        .sheet(item: $detail) { t in
            NavigationStack { TaskDetailView(taskID: t.id) }
                #if os(macOS)
                .frame(minWidth: 460, minHeight: 520)
                #endif
        }
    }

    private var scopeMenu: some View {
        let projects = store.projectBoard
        return Menu {
            Button("Hoy") { scopeKey = BoardScope.today.key }
            Button("Todas") { scopeKey = BoardScope.all.key }
            Section("Proyectos") {
                ForEach((projects.pinned + projects.active).prefix(40)) { p in
                    Button(p.name) { scopeKey = BoardScope.project(p.path).key }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(scopeName).fontWeight(.semibold)
                Image(systemName: "chevron.down").imageScale(.small)
            }
            .textRole(.title).foregroundStyle(.primary)
        }
        .menuStyle(.button).buttonStyle(.plain)   // the borderless one ignores the font size
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Qué tareas salen en el tablero")
    }

    private var scopeName: String {
        switch scope {
        case .today: tr("Hoy")
        case .all: tr("Todas")
        case .project(let p): store.projectName(p)
        }
    }
}

/// The columns, side by side. A task changes column by dragging it or from its menu. It doesn't scroll down on its own: the
/// page it's in does.
struct BoardView: View {
    let scope: BoardScope
    var open: (TaskItem) -> Void
    @Environment(TaskStore.self) private var store
    @Environment(\.fontScale) private var scale
    /// How many tasks each column shows; the rest, with «Más».
    @State private var shown: [String: Int] = [:]
    @State private var over: String?
    @State private var width: CGFloat = 0

    private static let page = 20

    var body: some View {
        let columns = store.board.value.visible
        let tasks = store.boardTasks(scope)
        let least = 175 * scale
        let gaps = CGFloat(max(columns.count - 1, 0)) * Gap.m
        let side = max(least, (width - gaps) / CGFloat(max(columns.count, 1)))
        ScrollView(.horizontal, showsIndicators: side == least) {
            HStack(alignment: .top, spacing: Gap.m) {
                ForEach(columns) { c in
                    column(c, tasks[c.id] ?? []).frame(width: side)
                }
            }
            .padding(.bottom, Gap.m)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task { await store.loadLogbook() }
        let away = store.board.value.columns.filter { $0.hidden && $0.status != "x" && $0.status != "-" }.map { ($0, tasks[$0.id]?.count ?? 0) }.filter { $0.1 > 0 }
        if !away.isEmpty {
            Text("En columnas ocultas: \(away.map { "\($0.0.title) \($0.1)" }.joined(separator: " · "))")
                .textRole(.meta).foregroundStyle(.secondary)
        }
    }

    private func column(_ c: BoardColumn, _ list: [TaskItem]) -> some View {
        let limit = shown[c.id] ?? Self.page
        return VStack(alignment: .leading, spacing: Gap.s) {
            HStack(spacing: 6) {
                Image(systemName: c.icon).foregroundStyle(.secondary)
                Text(c.title).fontWeight(.semibold).lineLimit(1)
                Text("\(list.count)").foregroundStyle(.secondary).monospacedDigit()
                Spacer(minLength: 0)
            }
            .textRole(.title)
            .padding(.horizontal, 4)
            .contextMenu {
                Button("Ocultar esta columna", systemImage: "eye.slash") { store.editColumn(c.id) { $0.hidden = true } }
            }
            ForEach(list.prefix(limit)) { t in card(t) }
            if list.count > limit {
                Button("Más (\(list.count - limit))") { shown[c.id] = limit + 50 }
                    .buttonStyle(.plain).foregroundStyle(Theme.blue).textRole(.meta).padding(4)
            }
            Color.clear.frame(height: list.isEmpty ? 90 : 24)
        }
        .padding(Gap.s)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(over == c.id ? Theme.selection : Color.secondary.opacity(0.07)))
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { items, _ in
            guard let id = items.first(where: { $0.hasPrefix("faena-task:") })?.dropFirst(11), let t = store.task(id: String(id)) else { return false }
            withAnimation(.snappy) { store.setColumn(t, c) }
            return true
        } isTargeted: { over = $0 ? c.id : over == c.id ? nil : over }
    }

    private func card(_ t: TaskItem) -> some View {
        let phrase = store.summary(for: t)?.text
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if let mark = PriorityMark(t.priority) {
                    Text(mark.text).foregroundStyle(mark.color).fontWeight(.bold)
                }
                Group { if let phrase { Text(phrase) } else { Text(t.attributedTitle) } }
                    .strikethrough(!t.isOpen, color: .secondary)
                    .foregroundStyle(t.isOpen ? .primary : .secondary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .textRole(.title)
            HStack(spacing: Gap.s) {
                Text(t.proj.flatMap { $0.isEmpty ? nil : store.projectName($0) } ?? t.note).lineLimit(1).truncationMode(.middle)
                if t.isOpen, let d = t.due {
                    let l = Day.dueLabel(d, today: store.today)
                    Text(l.text).foregroundStyle(l.urgent ? Theme.red : .secondary).lineLimit(1).layoutPriority(1)
                }
            }
            .textRole(.meta).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Self.cardFill))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.secondary.opacity(0.18)))
        .contentShape(Rectangle())
        .onTapGesture { open(t) }
        .contextMenu { TaskMenu(task: t) }
        .draggable("faena-task:" + t.id)
    }

    private static var cardFill: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }
}

/// «Columnas»: show, hide, rename, reorder and add. The same on every device.
struct BoardColumnsButton: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.fontScale) private var scale
    @State private var open = false
    @State private var newName = ""
    @State private var newStatus = " "

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 5) { Image(systemName: "rectangle.split.3x1"); Text("Columnas") }
                .textRole(.pill, weight: .medium).foregroundStyle(.secondary)
                .padding(.horizontal, 9).padding(.vertical, 3).contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Ocultar, ordenar o añadir columnas")
        .explains("board")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ScrollView { panel.padding(16) }
                #if os(macOS)
                .frame(width: 340 * scale, height: 430 * scale)
                #endif
                .presentationDetents([.medium, .large])
                .environment(store)
                .environment(\.fontScale, scale)
        }
    }

    private var panel: some View {
        let columns = store.board.value.columns
        return VStack(alignment: .leading, spacing: Gap.m) {
            ForEach(Array(columns.enumerated()), id: \.element.id) { i, c in
                HStack(spacing: Gap.s) {
                    Toggle(isOn: Binding(get: { !c.hidden }, set: { on in store.editColumn(c.id) { $0.hidden = !on } })) { EmptyView() }
                        .labelsHidden()
                        #if os(macOS)
                        .toggleStyle(.checkbox)
                        #endif
                        .accessibilityLabel(c.title)
                    TextField(c.title, text: Binding(get: { c.title }, set: { n in store.editColumn(c.id) { $0.name = n } }))
                        .textFieldStyle(.plain)
                    move("chevron.up", c.id, -1).disabled(i == 0)
                    move("chevron.down", c.id, 1).disabled(i == columns.count - 1)
                    Button { store.board.edit { $0.columns.removeAll { $0.id == c.id } } } label: { Image(systemName: "trash") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .opacity(c.isStandard ? 0 : 1).disabled(c.isStandard)
                        .help("Quitar la columna. Sus tareas vuelven a la que les toca por su estado")
                }
                .textRole(.title)
            }
            Divider()
            HStack(spacing: Gap.s) {
                TextField("Columna nueva", text: $newName).textFieldStyle(.roundedBorder).onSubmit(add)
                Button("Añadir", action: add).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .textRole(.title)
            Picker("En la nota", selection: $newStatus) {
                ForEach([" ", "/"], id: \.self) { Text(BoardColumn.statusLabel($0)).tag($0) }
            }
            .textRole(.meta)
            .help("Obsidian solo distingue pendiente, en marcha, hecha y cancelada: la columna nueva es una de las dos primeras")
        }
    }

    private func move(_ icon: String, _ id: String, _ step: Int) -> some View {
        Button {
            store.board.edit { b in
                guard let i = b.columns.firstIndex(where: { $0.id == id }), b.columns.indices.contains(i + step) else { return }
                b.columns.swapAt(i, i + step)
            }
        } label: { Image(systemName: icon).frame(width: 22, height: 22).contentShape(Rectangle()) }
        .buttonStyle(.plain).foregroundStyle(.secondary)
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let c = BoardColumn(id: "c-" + UUID().uuidString.prefix(8).lowercased(), name: name, status: newStatus)
        store.board.edit { b in b.columns.insert(c, at: b.columns.firstIndex { $0.id == "done" } ?? b.columns.count) }
        newName = ""
    }
}

extension TaskStore {
    func editColumn(_ id: String, _ change: @escaping (inout BoardColumn) -> Void) {
        board.edit { b in if let i = b.columns.firstIndex(where: { $0.id == id }) { change(&b.columns[i]) } }
    }
}

/// «Estado» in the task menu: the columns of the board.
struct ColumnMenu: View {
    let task: TaskItem
    @Environment(TaskStore.self) private var store

    var body: some View {
        let now = store.board.value.column(of: task).id
        Menu {
            ForEach(store.board.value.columns) { c in
                Button { store.setColumn(task, c) } label: {
                    Label(c.title, systemImage: c.id == now ? "checkmark" : c.icon)
                }
            }
        } label: { Label("Estado", systemImage: "rectangle.split.3x1") }
    }
}
