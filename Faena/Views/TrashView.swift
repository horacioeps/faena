import SwiftUI

/// Trash: what was deleted from Faena with «Borrar de la nota». It lives on the server (not in the vault, so it doesn't
/// show up again in Obsidian) and each entry can be returned to its note.
struct TrashView: View {
    /// In its own sheet the «Cerrar» button is needed; inside Settings, it isn't.
    var closable = false
    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var restoring: String?

    var body: some View {
        List {
            if store.trashItems.isEmpty && !store.trashLoading {
                ContentUnavailableView("La papelera está vacía", systemImage: "trash",
                                       description: Text("Aquí sale lo que borres con «Borrar de la nota» (clic derecho o pulsación larga en una tarea)."))
                    .listRowSeparator(.hidden)
            }
            ForEach(store.trashItems) { e in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "trash").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.title).textRole(.title).lineLimit(2)
                        Text(tr("\(e.note) · línea \(e.line) · \(e.when)") + (e.lines.count > 1 ? tr(" · \(e.lines.count) líneas") : ""))
                            .textRole(.meta).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .help(e.lines.joined(separator: "\n"))
                    Spacer()
                    if restoring == e.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Restaurar") {
                            restoring = e.id
                            Task { await store.restore(e); restoring = nil }
                        }
                        .buttonStyle(.borderless)
                        .help("Volver a poner estas líneas en «\(e.note)», en su sitio")
                    }
                }
                .padding(.vertical, 3)
            }
        }
        .overlay { if store.trashLoading && store.trashItems.isEmpty { ProgressView() } }
        .navigationTitle("Papelera")
        .toolbar {
            if closable {
                ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } }
            }
            ToolbarItem(placement: .automatic) {
                Button { Task { await store.loadTrash() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Recargar la papelera")
            }
        }
        .task { await store.loadTrash() }
    }
}
