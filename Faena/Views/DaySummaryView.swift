import SwiftUI

/// «Resumen del día»: what was done, what is left and what goes to tomorrow. The previous days can be read too.
struct DaySummaryView: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Days back from today.
    @State private var back = 0
    @State private var done: [String: [TaskItem]] = [:]
    @State private var writing = false
    @State private var error: String?
    @State private var openWork: Set<String> = []
    /// Ticked or unticked by hand; otherwise, those of the plan are ticked.
    @State private var ticks: [String: Bool] = [:]

    private var day: String { back == 0 ? store.today : Day.offset(-back, from: Day.date(store.today) ?? Date()) }

    var body: some View {
        let s = store.summaryDoc.value.days[day] ?? DaySummary(), list = done[day]
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Gap.l) {
                    header
                    words(s, list ?? [])
                    section(tr("Hecho"), count: list?.count) {
                        if let list {
                            if list.isEmpty { note(tr("Ninguna tarea completada.")) }
                            ForEach(list) { line($0, icon: "checkmark.circle.fill", color: Theme.green) }
                        } else if error == nil { ProgressView().controlSize(.small) }
                    }
                    if !s.work.isEmpty { section(tr("Proyectos"), count: s.work.count) { ForEach(s.work, id: \.name, content: project) } }
                    if back == 0 { left; tomorrow }
                }
                .padding(Gap.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("Resumen del día")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } } }
        }
        .task(id: day) {
            error = nil
            await store.summaryDoc.load()
            do { done[day] = try await store.finished(on: day) } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private var header: some View {
        HStack(spacing: Gap.m) {
            Button { back += 1 } label: { Image(systemName: "chevron.left").frame(width: 28, height: 28).contentShape(Rectangle()) }
                .disabled(back >= DaySummaries.kept - 1).help("El día anterior")
            Text(Day.label(day)).textRole(.listTitle)
            Button { back -= 1 } label: { Image(systemName: "chevron.right").frame(width: 28, height: 28).contentShape(Rectangle()) }
                .disabled(back == 0).help("El día siguiente")
        }
        .buttonStyle(.plain)
        .textRole(.title, weight: .semibold)
    }

    @ViewBuilder private func words(_ s: DaySummary, _ list: [TaskItem]) -> some View {
        VStack(alignment: .leading, spacing: Gap.s) {
            if !s.text.isEmpty { Text(s.text).textRole(.title).lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            if let error { Text(error).textRole(.meta).foregroundStyle(Theme.red).textSelection(.enabled) }
            if writing {
                HStack(spacing: Gap.s) { ProgressView().controlSize(.small); Text("Escribiendo…").foregroundStyle(.secondary) }.textRole(.title)
            } else if !list.isEmpty || !s.work.isEmpty {
                Button { write(list) } label: { Label(s.text.isEmpty ? "Escribir el resumen con IA" : "Escribirlo otra vez", systemImage: "sparkles").labelStyle(SideBySideLabel()) }
                    .buttonStyle(.plain).foregroundStyle(Theme.blue).textRole(.title)
            }
        }
    }

    private func write(_ list: [TaskItem]) {
        let day = day
        writing = true
        error = nil
        Task {
            do { try await store.writeSummary(of: day, done: list) } catch { self.error = error.localizedDescription }
            writing = false
        }
    }

    // MARK: - Sections

    private func section(_ title: String, count: Int?, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Gap.s) {
            HStack(alignment: .firstTextBaseline, spacing: Gap.s) {
                Text(title).textRole(.header, weight: .bold)
                if let count, count > 0 { Text("\(count)").textRole(.meta).foregroundStyle(.secondary).monospacedDigit() }
            }
            content()
        }
    }

    private func note(_ s: String) -> some View { Text(s).textRole(.title).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    private func line(_ t: TaskItem, icon: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Gap.s) {
            Image(systemName: icon).foregroundStyle(color)
            Text(store.summary(for: t)?.text ?? t.title).fixedSize(horizontal: false, vertical: true)
        }
        .textRole(.title)
    }

    private func project(_ w: DaySummary.Work) -> some View {
        let open = openWork.contains(w.name)
        return VStack(alignment: .leading, spacing: 5) {
            Button { withAnimation(.snappy) { openWork.formSymmetricDifference([w.name]) } } label: {
                HStack(alignment: .firstTextBaseline, spacing: Gap.s) {
                    FoldChevron(open: open).textRole(.meta).frame(width: 14)
                    Text(w.name).textRole(.title).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(w.done, id: \.self) { Label($0, systemImage: "checkmark") }
                    ForEach(w.left, id: \.self) { Label($0, systemImage: "circle").foregroundStyle(.secondary) }
                }
                .labelStyle(SideBySideLabel()).textRole(.title).padding(.leading, 22)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var left: some View {
        let l = store.leftToday, inPlan = Set(l.plan.map(\.id)), all = l.plan + l.doing
        let chosen = all.filter { ticks[$0.id] ?? inPlan.contains($0.id) }
        section(tr("Sin hacer"), count: all.count) {
            if all.isEmpty { note(tr("Nada: ni en el plan del día ni en marcha.")) }
            ForEach(all) { t in
                let on = ticks[t.id] ?? inPlan.contains(t.id)
                Button { ticks[t.id] = !on } label: {
                    HStack(alignment: .firstTextBaseline, spacing: Gap.s) {
                        Image(systemName: on ? "checkmark.square.fill" : "square").foregroundStyle(on ? Theme.blue : .secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(store.summary(for: t)?.text ?? t.title).textRole(.title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            if !inPlan.contains(t.id) { Text("En marcha").textRole(.meta).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                    }
                    .textRole(.title)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !all.isEmpty {
                Button("Pasar \(chosen.count) a mañana") { store.moveToTomorrow(chosen); ticks = [:] }
                    .buttonStyle(.borderedProminent).textRole(.title).disabled(chosen.isEmpty)
                    .help("Cambia su fecha de inicio a mañana. La fecha límite no cambia")
            }
        }
    }

    @ViewBuilder private var tomorrow: some View {
        let list = store.forTomorrow
        section(tr("Mañana"), count: list.count) {
            if list.isEmpty { note(tr("Nada con fecha de mañana.")) }
            ForEach(list.prefix(12)) { line($0, icon: "circle", color: .secondary) }
            if list.count > 12 { note(tr("Y \(list.count - 12) más, en Próximo.")) }
        }
    }
}
