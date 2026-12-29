import SwiftUI

/// How a project's page is seen.
enum ProjectMode: String, CaseIterable {
    case list, board, tree, calendar

    var label: String {
        switch self {
        case .list: tr("Lista")
        case .board: tr("Tablero")
        case .tree: tr("Árbol")
        case .calendar: tr("Calendario")
        }
    }

    var icon: String {
        switch self {
        case .list: "list.bullet"
        case .board: "rectangle.split.3x1"
        case .tree: "list.bullet.indent"
        case .calendar: "chart.bar.xaxis"
        }
    }
}

extension TaskItem {
    var inTree: TaskTree.Item { .init(id: id, uid: uid, waits: depends_on ?? [], parent: parent, start: whenDate, due: due) }
}

/// The tasks of a project in the order they can be done, as a tree or as a calendar. The order lives in the notes
/// (Model/TaskTree.swift), so Hypercoder and Obsidian show the same one.
struct PlanView: View {
    let project: String
    let calendar: Bool
    var open: (TaskItem) -> Void
    @Environment(TaskStore.self) private var store
    @Environment(\.fontScale) private var scale
    /// Task whose «espera a» is being chosen.
    @State private var linking: TaskItem?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var hSize
    #endif

    private var narrow: Bool {
        #if os(iOS)
        hSize != .regular
        #else
        false
        #endif
    }

    private struct Shown {
        let mine: [TaskItem]
        let tasks: [String: TaskItem]
        /// As they are written, and with the proposal on screen.
        let items: [TaskTree.Item], seen: [TaskTree.Item]
        let now: TaskTree, tree: TaskTree
        let proposal: PlanProposal?
        func title(_ id: String) -> String { tasks[id]?.title ?? "" }
    }

    private var shown: Shown {
        let mine = store.planTasks(project), p = store.planProposal?.project == project ? store.planProposal : nil
        let items = TaskTree.gather(mine.map(\.inTree), among: store.tasks.filter(\.isOpen).map(\.inTree))
        let seen = p.map { TreeIdea.applied($0.links, to: items) } ?? items
        return Shown(mine: mine, tasks: Dictionary(store.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }),
                     items: items, seen: seen, now: TaskTree(items), tree: TaskTree(seen), proposal: p)
    }

    var body: some View {
        let s = shown
        VStack(alignment: .leading, spacing: Gap.l) {
            top(s)
            if let p = s.proposal { proposal(s, p) }
            if calendar { bars(s) } else { tree(s) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(item: $linking) { t in
            NavigationStack { WaitPicker(task: t, options: others(s, t)) { o in store.savePlan([(t, [o], [])]) } }
                #if os(macOS)
                .frame(minWidth: 480, minHeight: 420)
                #endif
        }
    }

    private func top(_ s: Shown) -> some View {
        let waiting = s.mine.filter { s.now.before[$0.id] != nil }.count
        return VStack(alignment: .leading, spacing: Gap.s) {
            Text(waiting == 0 ? tr("\(s.mine.count) tareas abiertas. Ninguna espera a otra todavía.")
                 : tr("\(s.mine.count) tareas abiertas: \(s.mine.count - waiting) se pueden hacer ya y \(waiting) en espera."))
                .textRole(.meta).foregroundStyle(.secondary)
            if store.planAsking == project {
                HStack(spacing: Gap.s) {
                    ProgressView().controlSize(.small)
                    Text("Buscando qué va antes de qué… puede tardar un minuto").textRole(.meta).foregroundStyle(.secondary)
                }
            } else {
                Button { Task { await store.askPlan(project) } } label: {
                    Label("Proponer el orden", systemImage: "sparkles").textRole(.meta, weight: .medium).foregroundStyle(Theme.blue)
                }
                .buttonStyle(.plain)
                .disabled(s.mine.count < 2 || store.planAsking != nil)
                .help("La IA dice qué tareas esperan a otras y cuánto dura cada una. No se escribe nada hasta que aceptas.")
            }
        }
    }

    // MARK: - Proposal

    private func proposal(_ s: Shown, _ p: PlanProposal) -> some View {
        VStack(alignment: .leading, spacing: Gap.m) {
            Text("Orden propuesto").textRole(.header)
            Text("Quita lo que no te convenza. El dibujo de abajo ya lo enseña.").textRole(.meta).foregroundStyle(.secondary)
            ForEach(p.idea.links) { l in
                let on = !p.off.contains(l.id)
                check(on) { if on { store.planProposal?.off.insert(l.id) } else { store.planProposal?.off.remove(l.id) } } label: {
                    Text(s.title(l.task)).textRole(.title)
                    Text(tr("después de: \(s.title(l.before))")).textRole(.meta).foregroundStyle(.secondary)
                    if !l.why.isEmpty { Text(l.why).textRole(.meta).italic().foregroundStyle(.secondary) }
                }
            }
            if p.left > 0 { Text(tr("No se han mirado \(p.left) tareas: son demasiadas para una sola pregunta.")).textRole(.meta).foregroundStyle(.orange) }
            Divider()
            check(p.writesDates) { store.planProposal?.writesDates.toggle() } label: {
                Text("Escribir también las fechas").textRole(.title)
                Text("Inicio y límite del calendario, solo donde no hay. Una tarea que empieza más tarde no sale en Hoy hasta ese día.")
                    .textRole(.meta).foregroundStyle(.secondary)
            }
            HStack(spacing: Gap.m) {
                Button("Escribirlo en las notas") { store.acceptPlan(s.items) }
                    .buttonStyle(.borderedProminent).disabled(p.links.isEmpty || store.planSaving)
                Button("Descartar") { store.planProposal = nil }.buttonStyle(.bordered)
                if store.planSaving { ProgressView().controlSize(.small) }
            }
        }
        .padding(Gap.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.blue.opacity(0.08)))
    }

    private func check<C: View>(_ on: Bool, _ flip: @escaping () -> Void, @ViewBuilder label: () -> C) -> some View {
        Button(action: flip) {
            HStack(alignment: .firstTextBaseline, spacing: Gap.s) {
                Image(systemName: on ? "checkmark.square.fill" : "square").textRole(.title).foregroundStyle(on ? Theme.blue : .secondary)
                VStack(alignment: .leading, spacing: 2, content: label).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: - Tree

    private func tree(_ s: Shown) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(s.tree.rows) { row(s, $0) }
            if !s.tree.loose.isEmpty {
                if !s.tree.rows.isEmpty { Text("Sin enlaces").textRole(.header).foregroundStyle(.secondary).padding(.top, Gap.l).padding(.bottom, 4) }
                ForEach(s.tree.loose, id: \.self) { row(s, .init(id: $0, depth: 0, kind: .first)) }
            }
        }
    }

    @ViewBuilder private func row(_ s: Shown, _ r: TaskTree.Row) -> some View {
        if let t = s.tasks[r.id] {
            let waits = s.tree.before[r.id] != nil, new = s.proposal?.links.contains { $0.task == r.id } == true
            HStack(alignment: .firstTextBaseline, spacing: Gap.s) {
                if r.depth > 0 {
                    Image(systemName: r.kind == .part ? "circle.fill" : "arrow.turn.down.right")
                        .font(.system(size: (r.kind == .part ? 5 : 11) * scale)).foregroundStyle(new ? Theme.blue : .secondary).frame(width: 14 * scale)
                        .help(r.kind == .part ? "Subtarea de la de arriba" : "Va después de la tarea de la que cuelga")
                }
                Button { store.toggleComplete(t) } label: {
                    Image(systemName: !t.isOpen ? "checkmark.circle.fill" : waits ? "hourglass" : "circle").textRole(.title)
                        .foregroundStyle(!t.isOpen ? Theme.blue : waits ? .secondary : Color.green).frame(width: 20 * scale)
                }
                .buttonStyle(.plain)
                .help(waits ? "Espera a otra. Un clic la completa" : "Se puede hacer ya. Un clic la completa")
                Button { open(t) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).textRole(.title).foregroundStyle(waits ? .secondary : .primary)
                        if !r.also.isEmpty { Text(tr("También después de: \(r.also.map(s.title).joined(separator: " · "))")).textRole(.meta).foregroundStyle(.orange) }
                        if t.path != project { Text(t.note).textRole(.meta).foregroundStyle(.secondary) }
                    }
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if let d = t.due { Text(Day.label(d)).textRole(.meta).foregroundStyle(d < store.today ? .red : .secondary) }
                Menu { menu(s, t) } label: { ToolIcon("ellipsis").foregroundStyle(.secondary) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            .padding(.vertical, 6)
            .padding(.leading, CGFloat(min(r.depth, narrow ? 5 : 12)) * (narrow ? 14 : 24) * scale)
            .contextMenu { menu(s, t) }
        }
    }

    @ViewBuilder private func menu(_ s: Shown, _ t: TaskItem) -> some View {
        Button("Abrir la tarea", systemImage: "square.and.pencil") { open(t) }
        Divider()
        Button("Espera a…", systemImage: "hourglass") { linking = t }.disabled(s.proposal != nil || store.planSaving)
        if let b = s.now.before[t.id] {
            Menu("Ya no espera a") {
                ForEach(b, id: \.self) { id in
                    if let o = s.tasks[id], let uid = o.uid { Button(String(o.title.prefix(80))) { store.savePlan([(t, [], [uid])]) } }
                }
            }
            .disabled(s.proposal != nil || store.planSaving)
        }
    }

    private func others(_ s: Shown, _ t: TaskItem) -> [TaskItem] {
        s.mine.filter { $0.id != t.id && s.now.before[t.id]?.contains($0.id) != true && !s.now.makesLoop(t.id, waitingFor: $0.id) }
    }

    // MARK: - Calendar

    @ViewBuilder private func bars(_ s: Shown) -> some View {
        let dated = Set(s.seen.filter { $0.start != nil || $0.due != nil }.map(\.id)), loose = Set(s.tree.loose)
        let bars = s.tree.bars(s.seen, days: s.proposal?.idea.days ?? [:], today: store.today).filter { !loose.contains($0.id) || dated.contains($0.id) }
        let span = min(180, max(14, (bars.map(\.to).max() ?? 0) + 2)), h = 30 * scale
        VStack(alignment: .leading, spacing: Gap.m) {
            if bars.isEmpty {
                Text("Aún no hay nada que dibujar: enlaza tareas o ponles fechas.").textRole(.meta).foregroundStyle(.secondary)
            } else {
                HStack(alignment: .top, spacing: Gap.s) {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear.frame(width: 1, height: 24)
                        ForEach(bars) { b in
                            Button { if let t = s.tasks[b.id] { open(t) } } label: {
                                Text(s.title(b.id)).textRole(.meta).lineLimit(1).frame(width: (narrow ? 130 : 270) * scale, height: h, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help(s.title(b.id))
                        }
                    }
                    GeometryReader { g in
                        let w = g.size.width / CGFloat(span)
                        ZStack(alignment: .topLeading) {
                            ForEach(marks(span, narrow: narrow), id: \.self) { n in
                                Rectangle().fill(Color.primary.opacity(n == 0 ? 0.35 : 0.1)).frame(width: 1).offset(x: CGFloat(n) * w)
                                Text(name(n)).textRole(.meta).foregroundStyle(.secondary).fixedSize().offset(x: CGFloat(n) * w + 4, y: 2)
                            }
                            ForEach(Array(bars.enumerated()), id: \.element.id) { i, b in
                                bar(b, title: s.title(b.id), day: w, span: span, height: h)
                                    .offset(x: CGFloat(min(b.from, span - 1)) * w + 1, y: 24 + CGFloat(i) * h + 5)
                            }
                        }
                    }
                    .frame(height: 24 + CGFloat(bars.count) * h)
                }
                Text("Fuerte: tiene fecha límite. Claro: la duración es una suposición. Rojo: su fecha límite llega antes de que se pueda hacer.")
                    .textRole(.meta).foregroundStyle(.secondary)
            }
            let hidden = s.tree.loose.count - loose.intersection(dated).count
            if hidden > 0 { Text(tr("Sin enlaces ni fechas, y por eso fuera del calendario: \(hidden)")).textRole(.meta).foregroundStyle(.secondary) }
        }
    }

    private func bar(_ b: TaskTree.Bar, title: String, day w: CGFloat, span: Int, height h: CGFloat) -> some View {
        let days = CGFloat(min(b.to, span - 1) - min(b.from, span - 1) + 1)
        let color: Color = b.isLate ? .red : Theme.blue
        let when = b.to > b.from ? name(b.from) + " – " + name(b.to) : name(b.from)
        return RoundedRectangle(cornerRadius: 4).fill(color.opacity(b.isGuess ? 0.35 : 0.85))
            .frame(width: max(5, days * w - 2), height: h - 10)
            .help(title + "\n" + when)
    }

    /// A line every few days, so that the names fit.
    private func marks(_ span: Int, narrow: Bool) -> [Int] {
        let step = span <= 21 ? 3 : span <= 60 ? 7 : span <= 120 ? 14 : 28
        return Array(stride(from: 0, to: span, by: narrow ? step * 2 : step))
    }
    private func name(_ n: Int) -> String {
        guard n > 0, let d = Day.date(TaskTree.day(n, from: store.today)) else { return tr("Hoy") }
        return d.formatted(.dateTime.day().month(.abbreviated).locale(AppLanguage.locale))
    }
}

/// Chooses the task that has to be finished before.
private struct WaitPicker: View {
    let task: TaskItem
    let options: [TaskItem]
    let choose: (TaskItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        List {
            Text(tr("«\(task.title)» espera a:")).textRole(.meta).foregroundStyle(.secondary)
            ForEach(options.filter { search.isEmpty || $0.title.localizedStandardContains(search) }) { o in
                Button { choose(o); dismiss() } label: { Text(o.title).textRole(.title).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            }
        }
        .searchable(text: $search, prompt: "Busca una tarea")
        .navigationTitle("Espera a…")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } } }
    }
}
