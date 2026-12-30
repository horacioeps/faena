import SwiftUI

/// The short code of a task and those of its sessions.
struct CodeLine: View {
    let task: TaskItem
    @Environment(TaskStore.self) private var store
    @Environment(\.openURL) private var openURL

    var body: some View {
        FlowLayout(spacing: 6) {
            if let c = task.code {
                Button { ShortCode.copy(c); store.toast = tr("Copiado: \(c)") } label: { face(c, Theme.green) }
                    .help("El código de esta tarea. Clic: copiarlo")
            } else if task.isOpen {
                Button { store.apply(task, TaskChanges(uid: true)) } label: { face(tr("Dar código TF"), .secondary) }
                    .help("Escribe en la tarea un código corto, para nombrarla en Hypercoder o con Claude")
            }
            ForEach(task.sessions, id: \.self) { id in
                let c = ShortCode.session(id)
                Button {
                    #if os(macOS)
                    if let u = ShortCode.link(id), NSWorkspace.shared.urlForApplication(toOpen: u) != nil { openURL(u); return }
                    #endif
                    ShortCode.copy(c); store.toast = tr("Copiado: \(c)")
                } label: { face("▶ " + c, Theme.blue) }
                    .contextMenu { Button("Copiar \(c)") { ShortCode.copy(c) } }
                    #if os(macOS)
                    .help("Una sesión de esta tarea. Clic: abrirla en Hypercoder")
                    #endif
            }
        }
        .buttonStyle(.plain)
    }

    private func face(_ t: String, _ color: Color) -> some View {
        Text(verbatim: t).monospaced().textRole(.meta).lineLimit(1).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15))).overlay(Capsule().strokeBorder(color.opacity(0.45)))
            .contentShape(Capsule())
    }
}

extension View {
    /// faena://tf/<código>: opens that task, whatever page you are on.
    func opensCodes(_ code: Binding<String?>) -> some View { modifier(CodeSheet(code: code)) }
}

private struct CodeSheet: ViewModifier {
    @Binding var code: String?
    @Environment(TaskStore.self) private var store
    @Environment(\.fontScale) private var scale
    @State private var found: TaskItem?

    func body(content: Content) -> some View {
        content
            .task(id: code) {
                guard let c = code else { return }
                // On opening the app the tasks may still be on their way.
                for _ in 0..<20 {
                    if let t = (store.tasks + store.logbook).first(where: { $0.uid?.lowercased() == c.lowercased() }) { found = t; code = nil; return }
                    try? await Task.sleep(for: .milliseconds(400))
                    if Task.isCancelled { return }
                }
                code = nil
                store.toast = tr("No encuentro TF-\(c): puede que esté completada hace tiempo o borrada")
            }
            .sheet(item: $found) { t in
                NavigationStack { TaskDetailView(taskID: t.id) }.environment(\.fontScale, scale)
                    #if os(macOS)
                    .frame(minWidth: 460, minHeight: 520)
                    #endif
            }
    }
}
