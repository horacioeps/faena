import SwiftUI

// MARK: - What do I do now?

/// GTD in the moment: based on energy, time and where you are, the AI picks 3 tasks and says why.
struct WhatNowView: View {
    @Binding var selection: Destination?
    @Environment(TaskStore.self) private var store
    @AppStorage("whatNowEnergy") private var energy = "media"
    @AppStorage("whatNowTime") private var time = "1 hora"
    @AppStorage("whatNowPlace") private var place = "despacho"
    @State private var note = ""

    var body: some View {
        List {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "sparkle.magnifyingglass").foregroundStyle(Theme.blue).textRole(.listTitle)
                Text("¿Qué hago ahora?").textRole(.listTitle)
            }
            .listRowSeparator(.hidden)

            VStack(alignment: .leading, spacing: 10) {
                choice(tr("Energía"), $energy, ["baja", "media", "alta"])
                choice(tr("Tiempo"), $time, ["15 min", "1 hora", "2 horas o más"])
                choice(tr("Dónde"), $place, ["despacho", "casa", "fuera"])
                TextField("Algo más (opcional): «tengo la cabeza en la reunión de las 12»", text: $note, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .textRole(.title)
                HStack {
                    Button {
                        Task { await store.whatNow(energy: energy, time: time, place: place, note: note) }
                    } label: {
                        if store.whatNowBusy { ProgressView().controlSize(.small) } else { Label("Dime qué hacer", systemImage: "sparkles") }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.whatNowBusy)
                    Text("Mira Hoy, En marcha, Prioritarias, lo que has terminado esta semana y lo que te propuso antes y no hiciste.")
                        .textRole(.meta).foregroundStyle(.secondary)
                }
            }
            .listRowSeparator(.hidden)
            .padding(.bottom, 8)

            ForEach(store.whatNowPicks) { p in
                pickRow(p)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .navigationTitle("¿Qué hago ahora?")
        #if os(macOS)
        .toolbar(removing: .title)
        #else
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func choice(_ title: String, _ value: Binding<String>, _ options: [String]) -> some View {
        Picker(title, selection: value) {
            ForEach(options, id: \.self) { Text(trName($0)).tag($0) }
        }
        .pickerStyle(.segmented)
        .textRole(.meta)
    }

    @ViewBuilder private func pickRow(_ p: TaskPick) -> some View {
        let t = store.task(id: p.taskID)
        VStack(alignment: .leading, spacing: 4) {
            Text(NotesEditor.inline(t?.title ?? p.title)).textRole(.title, weight: .medium).tint(Theme.blue)
                .fixedSize(horizontal: false, vertical: true)
            Text(p.why).textRole(.meta).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                if let t {
                    Button(t.isInProgress ? "Ya está en marcha" : "Empezar", systemImage: "play.circle") {
                        if !t.isInProgress { store.apply(t, TaskChanges(status: "/")) }
                        store.dropPick(p)
                    }
                    Menu("Posponer", systemImage: "clock") { SnoozeMenuItems { store.setWhen(t, $0); store.dropPick(p) } }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                }
                Button("Ahora no", systemImage: "xmark") { store.dropPick(p) }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.blue)
            .textRole(.meta)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Project and Someday review

struct ReviewView: View {
    @Binding var selection: Destination?
    @Environment(TaskStore.self) private var store

    private var scheduled: [StructureNode] {
        store.structure.flattened.filter { n in n.completed == nil && n.paused != true && (n.review.map { $0 > store.today } ?? false) }
            .sorted { ($0.review ?? "") < ($1.review ?? "") }
    }
    private var paused: [StructureNode] { store.structure.flattened.filter { $0.paused == true && $0.completed == nil } }

    /// Collapsed sections, by title.
    @State private var folded: Set<String> = []

    var body: some View {
        List {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "binoculars.fill").foregroundStyle(Theme.indigo).textRole(.listTitle)
                Text("Revisión").textRole(.listTitle)
            }
            .listRowSeparator(.hidden)

            FoldButtons(tree: foldTree) { folded = folded.subtracting($0.open).union($0.close) }
                .listRowSeparator(.hidden)

            section(tr("Toca revisar"), store.reviewDue, empty: tr("Ningún proyecto pide revisión hoy. Pon una fecha en Proyectos, con clic derecho en uno fijado → Revisar.")) { n in
                Text("Tocaba \(Day.label(n.review ?? ""))").textRole(.meta).foregroundStyle(Theme.red)
                reviewMenu(n, title: tr("Revisado, volver…"))
                pauseButton(n)
            }
            section(tr("Ocultos hasta su revisión"), scheduled, empty: nil) { n in
                Text(Day.label(n.review ?? "")).textRole(.meta).foregroundStyle(.secondary)
                Button("Que vuelva ya") { Task { await store.setReview(n, nil) } }
                pauseButton(n)
            }
            section(tr("En revisión (parados)"), paused, empty: nil) { n in
                Button("Relanzar") { Task { await store.setPaused(n, false) } }
                reviewMenu(n, title: tr("Revisar…"))
            }

            Section {
                if folded.contains(Self.somedayTitle) {
                    EmptyView()
                } else {
                if store.somedayBusy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Repasando Algún día…").textRole(.meta).foregroundStyle(.secondary)
                    }
                    .listRowSeparator(.hidden)
                } else if store.somedayPicks.isEmpty {
                    Text("Nada que traer por ahora.").textRole(.meta).foregroundStyle(.secondary).listRowSeparator(.hidden)
                }
                ForEach(store.somedayPicks) { p in
                    let t = store.task(id: p.taskID)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(NotesEditor.inline(t?.title ?? p.title)).textRole(.title).tint(Theme.blue)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(p.why).textRole(.meta).foregroundStyle(.secondary)
                        HStack(spacing: 14) {
                            if let t {
                                Button("Traer a Hoy", systemImage: "star") { store.setWhen(t, store.today); store.dropSomedayPick(p) }
                            }
                            Button("Dejar en Algún día", systemImage: "xmark") { store.dropSomedayPick(p) }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.blue)
                        .textRole(.meta)
                    }
                    .padding(.vertical, 4)
                    .listRowSeparator(.hidden)
                }
                }
            } header: {
                HStack {
                    foldHeader(Self.somedayTitle)
                    Spacer()
                    Button("Repasar ahora", systemImage: "sparkles") { Task { await store.reviewSomeday(force: true) } }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.blue)
                        .textRole(.pill)
                        .disabled(store.somedayBusy)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Revisión")
        #if os(macOS)
        .toolbar(removing: .title)
        #else
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await store.reviewSomeday(force: false) }
    }

    private static let somedayTitle = tr("Algún día: qué traer a la actualidad")

    private var foldTree: FoldTree {
        var titles = [tr("Toca revisar")]
        if !scheduled.isEmpty { titles.append(tr("Ocultos hasta su revisión")) }
        if !paused.isEmpty { titles.append(tr("En revisión (parados)")) }
        return FoldTree(nodes: (titles + [Self.somedayTitle]).map { FoldNode(id: $0) }) { !folded.contains($0) }
    }

    private func foldHeader(_ title: String) -> some View {
        Button { withAnimation(.snappy) { folded.formSymmetricDifference([title]) } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                FoldChevron(open: !folded.contains(title)).textRole(.meta).frame(width: 12)
                Text(title).textRole(.header).foregroundStyle(Theme.blue)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(folded.contains(title) ? "Desplegar" : "Plegar")
    }

    @ViewBuilder private func section<Extra: View>(_ title: String, _ nodes: [StructureNode], empty: String?,
                                                   @ViewBuilder extra: @escaping (StructureNode) -> Extra) -> some View {
        if !nodes.isEmpty || empty != nil {
            Section {
                if nodes.isEmpty, let empty, !folded.contains(title) {
                    Text(empty).textRole(.meta).foregroundStyle(.secondary).listRowSeparator(.hidden)
                }
                ForEach(folded.contains(title) ? [] : nodes) { n in
                    HStack(spacing: 12) {
                        Button { selection = .node(n.key) } label: {
                            Label { Text(n.name).textRole(.title) } icon: { NodeIcon(node: n) }
                        }
                        .buttonStyle(.plain)
                        Text("\(n.open ?? 0)").textRole(.meta).foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        extra(n)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.blue)
                    .textRole(.meta)
                    .listRowSeparator(.hidden)
                }
            } header: {
                foldHeader(title)
            }
        }
    }

    private func reviewMenu(_ n: StructureNode, title: String) -> some View {
        Menu(title) { ReviewMenuItems(node: n) }
            .menuStyle(.borderlessButton)
            .fixedSize()
    }

    private func pauseButton(_ n: StructureNode) -> some View {
        Button("Parar") { Task { await store.setPaused(n, true) } }
    }
}

/// «Revisar el…»: the project disappears from the lists until that day.
struct ReviewMenuItems: View {
    let node: StructureNode
    @Environment(TaskStore.self) private var store

    var body: some View {
        ForEach([(tr("En 1 semana"), 7), (tr("En 2 semanas"), 14), (tr("En 1 mes"), 30), (tr("En 3 meses"), 90)], id: \.1) { label, days in
            Button("\(label) · \(Day.label(Day.offset(days)))") { Task { await store.setReview(node, Day.offset(days)) } }
        }
        if node.review != nil {
            Divider()
            Button("Sin revisión") { Task { await store.setReview(node, nil) } }
        }
    }
}

// MARK: - Analyze a task

/// In the card: the AI suggests priority, urgency, dates, resources and who to delegate to. One click applies each.
struct TaskAdviceBox: View {
    let task: TaskItem
    var inset: CGFloat = 26
    @Environment(TaskStore.self) private var store

    private func keep(_ change: (inout TaskAdvice) -> Void) {
        guard var a = store.advice(task) else { return }
        change(&a)
        store.setAdvice(a, for: task)
    }

    private func chip(_ text: String, _ only: TaskAdvice, clear: @escaping (inout TaskAdvice) -> Void) -> some View {
        Button {
            store.applyAdvice(only, to: task)
            keep(clear)
        } label: {
            Text(text).textRole(.pill)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Capsule().fill(Theme.blue.opacity(0.12)))
                .foregroundStyle(Theme.blue)
                .fixedSize()
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        let busy = store.advising.contains(store.adviceKey(task))
        VStack(alignment: .leading, spacing: 5) {
            if let a = store.advice(task) {
                FlowLayout(spacing: 5) {
                    if let p = a.priority { chip(tr("Prioridad: \(p.label)"), TaskAdvice(priority: p, why: "")) { $0.priority = nil } }
                    if let d = a.start { chip(tr("Inicio: \(Day.label(d))"), TaskAdvice(start: d, why: "")) { $0.start = nil } }
                    if let d = a.due { chip(tr("Límite: \(Day.label(d))"), TaskAdvice(due: d, why: "")) { $0.due = nil } }
                    if let u = a.urgency { chip(tr("Urgencia: \(u)"), TaskAdvice(urgency: u, why: "")) { $0.urgency = nil } }
                    if let r = a.resources { chip(tr("Recursos: \(r)"), TaskAdvice(resources: r, why: "")) { $0.resources = nil } }
                    if let d = a.delegate { chip(tr("Delegar en \(d)"), TaskAdvice(delegate: d, why: "")) { $0.delegate = nil } }
                    if a.parallel == true { chip(tr("En paralelo"), TaskAdvice(parallel: true, why: "")) { $0.parallel = nil } }
                    if a.firstHour == true { chip(tr("A primera hora"), TaskAdvice(firstHour: true, why: "")) { $0.firstHour = nil } }
                }
                HStack(spacing: 12) {
                    if !a.why.isEmpty { Text(a.why).foregroundStyle(.secondary) }
                    Button("Aplicar todo") { store.applyAdvice(a, to: task); store.setAdvice(nil, for: task) }
                    Button("Descartar") { store.setAdvice(nil, for: task) }
                }
                .buttonStyle(.plain)
                .textRole(.meta)
            }
            Button {
                Task { await store.advise([task]) }
            } label: {
                if busy {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Analizando…") }
                } else {
                    Label("Analizar con IA", systemImage: "sparkles")
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .textRole(.meta)
            .disabled(busy)
            .help("La IA propone prioridad, urgencia, fechas, recursos, a quién delegar y si va en paralelo. Nada cambia hasta que haces clic")
        }
        .padding(.leading, inset)
    }
}

// MARK: - Agent sessions

/// In the Mac's «Agentes» list: the Claude Code and Cursor sessions waiting for you.
struct AgentBox: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.openURL) private var openURL

    var body: some View {
        let list = store.agentSessions
        VStack(alignment: .leading, spacing: 4) {
            if !list.isEmpty {
                Text("Sesiones ahora").textRole(.header).foregroundStyle(Theme.blue)
            }
            ForEach(list.prefix(25)) { s in
                HStack(spacing: 8) {
                    Image(systemName: s.state == "permission" ? "exclamationmark.circle.fill" : s.state == "waiting" ? "pause.circle" : "play.circle")
                        .foregroundStyle(s.state == "permission" ? Theme.red : s.state == "waiting" ? Theme.orange : Theme.green)
                    Text(s.title).textRole(.title).lineLimit(1)
                    Spacer()
                    Text(s.project).textRole(.meta).foregroundStyle(.secondary).lineLimit(1)
                }
                .contentShape(Rectangle())
                .onTapGesture { if let u = s.openURL { openURL(u) } }
                .help(s.state == "permission" ? "Pide permiso. Clic: abrir la sesión" : s.state == "waiting" ? "Te espera. Clic: abrir la sesión" : "Trabajando. Clic: abrir la sesión")
            }
        }
        .task {
            while !Task.isCancelled {
                store.agentSessions = AgentPanel.load()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }
}

// MARK: - Multiple selection bar

struct SelectionBar: View {
    let tasks: [TaskItem]
    var move: () -> Void
    var clear: () -> Void
    @Environment(TaskStore.self) private var store

    /// Bottom to top: this way changing one line doesn't shift the following ones.
    private func each(_ f: (TaskItem) -> Void) {
        tasks.sorted { ($0.path, $0.line) > ($1.path, $1.line) }.forEach(f)
        clear()
    }

    var body: some View {
        HStack(spacing: 12) {
            // On the left: on iOS, on the right it ends up under the floating «+» button.
            Button("Quitar la selección", systemImage: "xmark", action: clear).labelStyle(.iconOnly)
            Text("\(tasks.count) seleccionadas").textRole(.meta, weight: .semibold).fixedSize()
            ScrollView(.horizontal, showsIndicators: false) { actions }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.blue)
        .textRole(.meta)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1) }
    }

    /// Fits on Mac. On iPhone and iPad in portrait, the row scrolls sideways.
    private var actions: some View {
        HStack(spacing: 16) {
            Button("Completar", systemImage: "checkmark.square") { each { if $0.isOpen { store.toggleComplete($0) } } }
            Button("Hoy", systemImage: "star") { each { store.setWhen($0, store.today) } }
            Menu("Posponer", systemImage: "clock") { SnoozeMenuItems { d in each { store.setWhen($0, d) } } }
                .menuStyle(.borderlessButton).fixedSize()
            Menu("Prioridad", systemImage: "flag") {
                ForEach(Priority.allCases) { p in Button("\(p.emoji) \(p.label)") { each { store.setPriority($0, p) } } }
                Divider()
                Button("Sin prioridad") { each { store.setPriority($0, nil) } }
            }
            .menuStyle(.borderlessButton).fixedSize()
            Menu("Etiqueta", systemImage: "tag") {
                ForEach(store.filterTags, id: \.self) { tag in Button("#\(tag)") { each { store.setTag($0, tag, on: true) } } }
                Divider()
                Button("#\(TaskItem.parallelTag)") { each { store.setTag($0, TaskItem.parallelTag, on: true) } }
                Button("#\(TaskItem.firstHourTag)") { each { store.setTag($0, TaskItem.firstHourTag, on: true) } }
            }
            .menuStyle(.borderlessButton).fixedSize()
            Button("Algún día", systemImage: "archivebox") { each { store.setSomeday($0, true) } }
            Button("Mover", systemImage: "arrow.right", action: move)
            Button("Analizar", systemImage: "sparkles") {
                let list = tasks
                clear()
                Task { await store.advise(list); store.toast = tr("Propuestas listas: abre cada tarea para verlas.") }
            }
        }
        .lineLimit(1)
        #if os(iOS)
        .padding(.trailing, 72)
        #endif
    }
}
