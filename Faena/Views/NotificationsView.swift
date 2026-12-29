import SwiftUI

/// «Notificaciones › topic»: one notice per day with its proposed tasks, all unchecked. Check
/// the ones worth keeping and «Crear» moves them to the Inbox; the rest of the day is discarded. On the Mac: ↑ ↓ to move,
/// space to check, ⏎ to create. Double-click the text to fix it.
struct NotificationsView: View {
    let topic: String
    @Environment(TaskStore.self) private var store
    @State private var marked: Set<Key> = []
    @State private var edits: [Key: String] = [:]
    @State private var editing: Key?
    /// The proposal whose context is in view.
    @State private var opened: Key?
    @State private var focus: Key?
    @State private var busy = false
    /// What is collapsed: days («id») and, inside them, their groups («id|g») and subgroups («id|g|s»).
    @State private var folded: Set<String> = []
    @State private var hovering: Key?
    @FocusState private var fieldFocused: Bool
    @FocusState private var listFocused: Bool

    struct Key: Hashable { var n: String; var i: Int }

    private var emptyText: Text {
        return Text("Aquí llegan los avisos de \(topic).")
    }

    static func icon(_ topic: String) -> String {
        switch topic {
        default: return "bell"
        }
    }

    private var list: [FaenaNotification] { store.notifications(topic) }
    /// The visible proposals (excluding collapsed ones): the arrow keys move through these.
    private var keys: [Key] {
        list.flatMap { n in n.items.filter { isShown(n, $0) }.map { Key(n: n.id, i: $0.i) } }
    }

    private func groupKey(_ n: FaenaNotification, _ it: NotificationItem) -> String { n.id + "|" + it.g }
    private func subKey(_ n: FaenaNotification, _ it: NotificationItem) -> String { groupKey(n, it) + "|" + it.s }
    /// Is the content of its group visible? (the subgroups and the proposals without a subgroup)
    private func groupOpen(_ n: FaenaNotification, _ it: NotificationItem) -> Bool {
        !folded.contains(n.id) && (it.g.isEmpty || !folded.contains(groupKey(n, it)))
    }
    private func isShown(_ n: FaenaNotification, _ it: NotificationItem) -> Bool {
        groupOpen(n, it) && (it.s.isEmpty || !folded.contains(subKey(n, it)))
    }

    private var foldTree: FoldTree {
        FoldTree(nodes: list.map { n in
            var day = FoldNode(id: n.id)
            for it in n.items {
                let sub = it.s.isEmpty ? nil : FoldNode(id: subKey(n, it))
                if it.g.isEmpty {
                    if let sub, !day.children.contains(where: { $0.id == sub.id }) { day.children.append(sub) }
                    continue
                }
                let key = groupKey(n, it)
                let i = day.children.firstIndex { $0.id == key } ?? day.children.count
                if i == day.children.count { day.children.append(FoldNode(id: key)) }
                if let sub, !day.children[i].children.contains(where: { $0.id == sub.id }) { day.children[i].children.append(sub) }
            }
            return day
        }) { !folded.contains($0) }
    }

    /// Header that collapses with a click.
    private func foldable<L: View>(_ key: String, @ViewBuilder _ label: () -> L) -> some View {
        Button { withAnimation(.snappy) { folded.formSymmetricDifference([key]) } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                FoldChevron(open: !folded.contains(key)).textRole(.meta).frame(width: 12)
                label()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(folded.contains(key) ? "Desplegar" : "Plegar")
    }
    private func text(_ n: FaenaNotification, _ it: NotificationItem) -> String { edits[Key(n: n.id, i: it.i)] ?? it.t }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header.padding(.bottom, 12)
                    FoldButtons(tree: foldTree) { folded = folded.subtracting($0.open).union($0.close) }
                    if list.isEmpty && !store.notificationsLoading {
                        ContentUnavailableView("Nada que revisar", systemImage: Self.icon(topic),
                                               description: emptyText)
                            .padding(.top, 40)
                    }
                    ForEach(list) { n in day(n) }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            #if os(macOS)
            .onKeyPress(.downArrow) { move(1, proxy) }
            .onKeyPress(.upArrow) { move(-1, proxy) }
            .onKeyPress(.space) {
                guard editing == nil, let f = focus, keys.contains(f) else { return .ignored }
                toggle(f)
                return .handled
            }
            #endif
        }
        .safeAreaInset(edge: .bottom) { if !list.isEmpty { bar } }
        .navigationTitle(topic)
        #if os(macOS)
        .toolbar(removing: .title)
        #else
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem {
                Button { Task { await store.loadNotifications() } } label: {
                    if store.notificationsLoading { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                }
                .help("Volver a leer los avisos")
            }
        }
        .refreshable { await store.loadNotifications() }
        .task {
            await store.loadNotifications()
            listFocused = true
            #if DEBUG
            if ProcessInfo.processInfo.environment["FAENA_EXPAND"] != nil { opened = keys.first }
            #endif
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: Self.icon(topic)).foregroundStyle(Theme.red).textRole(.listTitle)
            Text(topic).textRole(.listTitle).lineLimit(1).fixedSize()
            let total = list.reduce(0) { $0 + $1.items.count }
            Text(list.isEmpty ? "" : "\(list.count) \(list.count == 1 ? tr("día") : tr("días")) sin revisar · \(total) tareas propuestas")
                .textRole(.meta).foregroundStyle(.secondary)
            Spacer()
        }
    }

    @ViewBuilder private func day(_ n: FaenaNotification) -> some View {
        let count = n.items.filter { marked.contains(Key(n: n.id, i: $0.i)) }.count
        Divider().padding(.top, 10)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            foldable(n.id) { Text(n.dayLabel.prefix(1).uppercased() + n.dayLabel.dropFirst()).textRole(.header) }
                .foldAllHere(list.count > 1, n.id, open: !folded.contains(n.id), tree: { foldTree }) { folded = folded.subtracting($0.open).union($0.close) }
            Text(tr("\(n.items.count) propuestas") + (count > 0 ? tr(" · \(count) marcadas") : ""))
                .textRole(.meta).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            Button("Descartar el día entero") {
                Task { busy = true; await store.resolve(n, chosen: []); busy = false; forget(n) }
            }
            .buttonStyle(.plain).foregroundStyle(Theme.blue).textRole(.meta)
            .disabled(busy)
            .help("Da el día por revisado sin crear ninguna tarea")
        }
        .padding(.vertical, 8)
        ForEach(Array(n.items.enumerated()), id: \.element.id) { idx, it in
            let prev = idx > 0 ? n.items[idx - 1] : nil
            if it.g != prev?.g, !it.g.isEmpty, !folded.contains(n.id) {
                foldable(groupKey(n, it)) { Text(it.g).textRole(.meta, weight: .bold).foregroundStyle(Theme.blue) }
                    .padding(.top, 10).padding(.bottom, 2)
            }
            if !it.s.isEmpty, it.s != prev?.s || it.g != prev?.g, groupOpen(n, it) {
                foldable(subKey(n, it)) { Text(it.s).textRole(.pill).foregroundStyle(.secondary) }
                    .padding(.leading, 20).padding(.top, 4)
            }
            if isShown(n, it) { row(n, it).id(Key(n: n.id, i: it.i)) }
        }
    }

    private func row(_ n: FaenaNotification, _ it: NotificationItem) -> some View {
        let k = Key(n: n.id, i: it.i)
        let on = marked.contains(k)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button { toggle(k); focus = k } label: {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .foregroundStyle(on ? Theme.blue : Color.secondary)
                    .textRole(.title)
                    .padding(6).contentShape(Rectangle()).padding(-6)
            }
            .buttonStyle(.plain)
            .help("Marcar para crear la tarea (Espacio)")
            Text(it.h).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)
            if editing == k {
                TextField("Tarea", text: Binding(get: { text(n, it) }, set: { edits[k] = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                    .onSubmit { editing = nil; marked.insert(k); listFocused = true }
                    .onAppear { fieldFocused = true }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text(n, it)).textRole(.title).fixedSize(horizontal: false, vertical: true)
                    if let c = it.c, !c.isEmpty {
                        Text(c).textRole(.meta).foregroundStyle(.secondary)
                            .lineLimit(opened == k ? nil : 1).fixedSize(horizontal: false, vertical: true)
                    }
                    if opened == k { original(n, it) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .background(on ? Theme.selection : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            if focus == k { RoundedRectangle(cornerRadius: 7).stroke(Theme.blue.opacity(0.35), lineWidth: 1.5) }
        }
        .contentShape(Rectangle())
        .onHover { if $0 { hovering = k } else if hovering == k { hovering = nil } }
        .onTapGesture(count: 2) { editing = k; focus = k }
        .onTapGesture {
            guard editing != k else { return }
            focus = k
            withAnimation(.snappy(duration: 0.2)) { opened = opened == k ? nil : k }
        }
        .contextMenu {
            Button(on ? "Desmarcar" : "Marcar", systemImage: "checkmark.square") { toggle(k); focus = k }
            Button("Corregir el texto", systemImage: "pencil") { editing = k; focus = k }
        }
    }


    /// The original text around the proposal (what was being said at that time), read when it's opened.
    @ViewBuilder private func original(_ n: FaenaNotification, _ it: NotificationItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let texts = store.notificationTexts[n.id] {
                if let x = texts[String(it.i)], !x.isEmpty {
                    Text("Lo que se dijo a esa hora").textRole(.meta, weight: .semibold)
                    ForEach(Array(x.split(separator: "\n").enumerated()), id: \.offset) { _, line in
                        let m = line.firstMatch(of: /^\[(\d\d:\d\d)\]\s/)
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(m.map { String($0.1) } ?? "").monospacedDigit()
                                .foregroundStyle(m.map { String($0.1) } == it.h ? Theme.blue : .secondary)
                            Text(m.map { String(line[$0.range.upperBound...]) } ?? String(line))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .textRole(.meta)
                    }
                } else {
                    Text("No hay más texto de esta propuesta.").textRole(.meta).foregroundStyle(.secondary)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.09)))
        .padding(.top, 6)
        .task { await store.loadContext(n) }
    }

    private var bar: some View {
        HStack(spacing: 12) {
            Text("\(marked.count) \(marked.count == 1 ? tr("marcada") : tr("marcadas"))").textRole(.title, weight: .semibold).monospacedDigit()
            Text("→ principio de «Investigación diaria», con #\(list.first?.tag ?? "")")
                .textRole(.meta).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if !marked.isEmpty {
                Button("Desmarcar todo") { marked = [] }.buttonStyle(.plain).foregroundStyle(Theme.blue).textRole(.meta)
            }
            Button(marked.isEmpty ? "Crear tareas" : "Crear \(marked.count) \(marked.count == 1 ? tr("tarea") : tr("tareas"))") { create() }
                .buttonStyle(.borderedProminent)
                .disabled(marked.isEmpty || busy)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    private func toggle(_ k: Key) {
        if marked.contains(k) { marked.remove(k) } else { marked.insert(k) }
    }

    #if os(macOS)
    private func move(_ d: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard editing == nil, !keys.isEmpty else { return .ignored }
        let i = focus.flatMap { keys.firstIndex(of: $0) } ?? (d > 0 ? -1 : keys.count)
        let k = keys[max(0, min(keys.count - 1, i + d))]
        focus = k
        withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(k, anchor: nil) }
        return .handled
    }
    #endif

    /// Creates the checked items of each day that has any; those days are marked as reviewed (the rest is discarded).
    private func create() {
        let days = list.filter { n in n.items.contains { marked.contains(Key(n: n.id, i: $0.i)) } }
        guard !days.isEmpty else { return }
        busy = true
        Task {
            for n in days {
                let chosen = n.items.filter { marked.contains(Key(n: n.id, i: $0.i)) }
                    .map { (text: text(n, $0), hour: $0.h, context: $0.c ?? "") }
                await store.resolve(n, chosen: chosen)
                forget(n)
            }
            busy = false
            focus = nil
        }
    }

    private func forget(_ n: FaenaNotification) {
        marked = marked.filter { $0.n != n.id }
        edits = edits.filter { $0.key.n != n.id }
    }
}
