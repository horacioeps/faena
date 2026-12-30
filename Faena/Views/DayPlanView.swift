import SwiftUI

/// «Plan del día»: numbered order, a maximum time for each task and a mode to do them one by one with the clock.
struct DayPlanView: View {
    @Binding var selection: Destination?
    @Environment(TaskStore.self) private var store
    @Environment(\.fontScale) private var scale
    @AppStorage("plan.horas") private var hours = 4
    @State private var detail: TaskItem?
    @State private var picking = false
    @State private var closing = false

    var body: some View {
        let whole = store.dayItems
        let items = whole.filter { !(store.task($0.ref).map(WorkView.hides) ?? false) }
        let left = items.filter { !store.isDone($0) }
        List {
            header(left).listRowSeparator(.hidden)
            if let r = store.dayRunning, let i = items.first(where: { $0.id == r.id }) {
                RunningCard(item: i, running: r, position: (items.firstIndex { $0.id == i.id } ?? 0) + 1, total: items.count)
                    .listRowSeparator(.hidden)
            }
            if !store.dayLeftovers.isEmpty {
                Button("Traer \(store.dayLeftovers.count) sin hacer del \(Day.label(store.day.value.date).lowercased())") { store.bringLeftovers() }
                    .buttonStyle(.plain).foregroundStyle(Theme.blue).textRole(.title)
                    .listRowSeparator(.hidden)
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { n, i in
                row(n + 1, i).listRowSeparator(.hidden)
            }
            // With some hidden, the positions on screen aren't those of the plan.
            .onMove { from, to in store.editDay { $0.items.move(fromOffsets: from, toOffset: to) } }
            .moveDisabled(items.count != whole.count)
            if items.isEmpty {
                ContentUnavailableView("Sin plan para hoy", systemImage: "list.number",
                                       description: Text("Añade tareas de Hoy, o deja que la IA proponga las que caben. También puedes añadirlas desde el menú de cualquier tarea."))
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Plan del día")
        #if os(macOS)
        .toolbar(removing: .title)
        #else
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .refreshable { await store.day.load() }
        .task { await store.day.load() }
        .sheet(item: $detail) { t in
            NavigationStack { TaskDetailView(taskID: t.id) }
                #if os(macOS)
                .frame(minWidth: 460, minHeight: 520)
                #endif
        }
        .sheet(isPresented: $closing) {
            DaySummaryView().environment(\.fontScale, scale)
                #if os(macOS)
                .frame(minWidth: 620, minHeight: 640)
                #endif
        }
        .sheet(isPresented: $picking) {
            DayPicker().environment(\.fontScale, scale)
                #if os(macOS)
                .frame(minWidth: 560, minHeight: 520)
                #endif
        }
    }

    private func header(_ left: [DayPlan.Item]) -> some View {
        let total = left.reduce(0) { $0 + $1.minutes }
        return VStack(alignment: .leading, spacing: Gap.m) {
            HStack(alignment: .firstTextBaseline, spacing: Gap.m) {
                Image(systemName: "list.number").foregroundStyle(Theme.blue).textRole(.listTitle, weight: .semibold)
                Text("Plan del día").textRole(.listTitle)
                Spacer(minLength: 0)
            }
            if !left.isEmpty {
                // Recalculated by itself: the end time moves while nothing is being done.
                TimelineView(.everyMinute) { c in
                    Text("Quedan \(left.count) · \(DayPlan.duration(total)) · acabas a las \(BlockDate.time(c.date.addingTimeInterval(Double(total * 60))))")
                        .textRole(.title).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            FlowLayout(spacing: Gap.m) {
                if !left.isEmpty, store.dayRunning == nil {
                    Button { store.runDay(store.nextInDay()) } label: { Label("Empezar", systemImage: "play.fill") }
                        .buttonStyle(.borderedProminent)
                        .help("Una tarea detrás de otra, con su cuenta atrás")
                        .explains("plan")
                }
                Button { picking = true } label: { Label("Añadir tareas", systemImage: "plus") }
                Menu {
                    ForEach([2, 3, 4, 6, 8], id: \.self) { h in
                        Button("\(h) horas") { hours = h; Task { await store.proposeDay(hours: h) } }
                    }
                } label: {
                    if store.planningDay { Label("Pensando…", systemImage: "sparkles") } else { Label("Proponer con IA", systemImage: "sparkles") }
                }
                .fixedSize()
                .disabled(store.planningDay)
                .help("Elige de Hoy lo que cabe en ese tiempo, lo ordena y pone un tiempo a cada tarea")
                Button { closing = true } label: { Label("Resumen del día", systemImage: "text.badge.checkmark") }
                    .help("Qué has hecho, qué ha quedado y qué pasa a mañana")
                    .explains("summary")
            }
            .labelStyle(SideBySideLabel())
            .textRole(.title)
        }
        .padding(.bottom, Gap.s)
    }

    private func row(_ n: Int, _ i: DayPlan.Item) -> some View {
        let t = store.task(i.ref), done = store.isDone(i)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").textRole(.header, weight: .bold).foregroundStyle(done ? .secondary : .primary).monospacedDigit()
                .frame(width: 26 * scale, alignment: .trailing)
            CheckBox(status: t?.status ?? "x", priority: t?.priority) { if let t { store.toggleComplete(t) } }
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            VStack(alignment: .leading, spacing: 2) {
                Text(t.flatMap { store.summary(for: $0)?.text } ?? t?.title ?? i.ref.title)
                    .textRole(.title).strikethrough(done, color: .secondary).foregroundStyle(done ? .secondary : .primary)
                    .lineLimit(2)
                if let t { Text(t.note).textRole(.meta).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            Menu {
                ForEach(DayPlan.choices, id: \.self) { m in Button(DayPlan.duration(m)) { edit(i) { $0.minutes = m } } }
            } label: {
                Text(DayPlan.duration(i.minutes)).textRole(.title).foregroundStyle(.primary).monospacedDigit()
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Tiempo máximo")
        }
        .padding(.vertical, TaskRow.rowPadding)
        .contentShape(Rectangle())
        .onTapGesture { detail = t }
        .contextMenu {
            if !done { Button("Empezar por esta", systemImage: "play") { store.runDay(i) } }
            Button("Ponerla la primera", systemImage: "arrow.up.to.line") {
                store.editDay { d in if let at = d.items.firstIndex(where: { $0.id == i.id }) { d.items.insert(d.items.remove(at: at), at: 0) } }
            }
            Button("Quitar del plan", systemImage: "minus.circle") { remove(i) }
        }
        .swipeActions(edge: .trailing) { Button("Quitar", role: .destructive) { remove(i) } }
    }

    private func edit(_ i: DayPlan.Item, _ change: @escaping (inout DayPlan.Item) -> Void) {
        store.editDay { d in if let at = d.items.firstIndex(where: { $0.id == i.id }) { change(&d.items[at]) } }
    }

    private func remove(_ i: DayPlan.Item) {
        if store.dayRunning?.id == i.id { store.runDay(nil) }
        store.editDay { $0.items.removeAll { $0.id == i.id } }
    }
}

/// The task being done now: its name, large, and the time it has left.
private struct RunningCard: View {
    let item: DayPlan.Item
    let running: DayPlan.Running
    let position: Int
    let total: Int
    @Environment(TaskStore.self) private var store
    @Environment(\.fontScale) private var scale

    var body: some View {
        let t = store.task(item.ref)
        VStack(alignment: .leading, spacing: Gap.m) {
            Text("Ahora · \(position) de \(total)").textRole(.meta, weight: .semibold).foregroundStyle(.secondary)
            Text(t?.title ?? item.ref.title).textRole(.listTitle, weight: .semibold).fixedSize(horizontal: false, vertical: true)
            TimelineView(.periodic(from: .now, by: 1)) { c in
                let left = running.remaining(c.date), over = left < 0
                VStack(alignment: .leading, spacing: Gap.s) {
                    HStack(alignment: .firstTextBaseline, spacing: Gap.m) {
                        Text((over ? "+" : "") + Self.clock(abs(left)))
                            .font(.system(size: 46 * scale, weight: .semibold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(over ? Theme.red : running.paused ? .secondary : .primary)
                        Text(over ? tr("Se acabó el tiempo") : running.paused ? tr("En pausa") : tr("de \(DayPlan.duration(item.minutes))"))
                            .textRole(.title).foregroundStyle(over ? Theme.red : .secondary)
                    }
                    ProgressView(value: min(1, max(0, 1 - left / Double(max(item.minutes, 1) * 60)))).tint(over ? Theme.red : Theme.blue)
                }
            }
            FlowLayout(spacing: Gap.m) {
                Button { store.finishRunning() } label: { Label("Hecha", systemImage: "checkmark") }.buttonStyle(.borderedProminent)
                Button { store.runDay(store.nextInDay(after: item.id)) } label: { Label("Pasar a la siguiente", systemImage: "forward.end") }
                    .help("Sin marcar esta como hecha")
                Button { store.pauseDay() } label: {
                    Label(running.paused ? "Seguir" : "Pausa", systemImage: running.paused ? "play" : "pause")
                }
                Button("+10 min") { store.extendDay(10) }
                Button("Salir") { store.runDay(nil) }
            }
            .labelStyle(SideBySideLabel())
            .textRole(.title)
        }
        .padding(Gap.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.secondary.opacity(0.09)))
        .padding(.bottom, Gap.m)
    }

    private static func clock(_ s: Double) -> String {
        let s = Int(s.rounded(.up))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Choose tasks for the plan: Hoy's or, by searching, any.
private struct DayPicker: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var chosen: [String] = []   // in the order they were tapped

    var body: some View {
        let q = search.trimmingCharacters(in: .whitespaces)
        let inPlan = Set(store.dayItems.map(\.id))
        let list = (q.isEmpty ? store.items(in: .today, filtered: false) : store.visible.filter { $0.isOpen && $0.text.localizedStandardContains(q) })
            .filter { $0.isOpen && !inPlan.contains($0.id) }.prefix(300)
        NavigationStack {
            List(list) { t in
                Button {
                    if let i = chosen.firstIndex(of: t.id) { chosen.remove(at: i) } else { chosen.append(t.id) }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: chosen.contains(t.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(chosen.contains(t.id) ? Theme.blue : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.summary(for: t)?.text ?? t.title).textRole(.title).foregroundStyle(.primary).lineLimit(2)
                            Text(t.note).textRole(.meta).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .searchable(text: $search, prompt: "Buscar en todas las tareas")
            .navigationTitle("Añadir al plan")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(chosen.isEmpty ? tr("Añadir") : tr("Añadir \(chosen.count)")) {
                        store.addToDay(chosen.compactMap { store.task(id: $0) })
                        dismiss()
                    }
                    .disabled(chosen.isEmpty)
                }
            }
        }
    }
}
