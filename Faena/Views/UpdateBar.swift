import SwiftUI

extension View {
    /// The «new version» strip above (Mac). A stack and not an inset: with an inset, the strip covers the title of the list.
    @ViewBuilder func updateBar() -> some View {
        #if os(macOS)
        VStack(spacing: 0) { UpdateBar(); self }
        #else
        self
        #endif
    }
}

#if os(macOS)

/// «New version» strip, on top of the window: a click restarts the app.
struct UpdateBar: View {
    @Environment(TaskStore.self) private var store
    private var update: AppUpdate { .shared }

    var body: some View {
        if update.available {
            HStack(spacing: Gap.m) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.blue)
                Text(update.version.isEmpty || update.version == AppBuild.version ? tr("Hay una versión nueva de Faena") : tr("Faena \(update.version) está lista"))
                    .fontWeight(.medium).lineLimit(1)
                Button { update.restart { await store.settle() } } label: {
                    Text(update.restarting ? tr("Reiniciando…") : tr("Reiniciar")).fontWeight(.semibold).foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.blue))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(update.restarting)
                .explains("update")
                .help(tr("Cierra Faena y la abre otra vez en el mismo sitio"))
            }
            .textRole(.title)
            .padding(.vertical, 8).padding(.horizontal, Gap.m)
            .frame(maxWidth: .infinity)
            .background(Theme.blue.opacity(0.14))
            Divider()
        }
    }
}
#endif
