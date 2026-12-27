import SwiftUI

/// «Plegar» and «Desplegar», the same in every section. Each click changes one level; right-click (or long press) does
/// everything at once. If there's nothing to fold, they don't appear.
struct FoldButtons: View {
    let tree: FoldTree
    let apply: (FoldTree.Change) -> Void

    var body: some View {
        if !tree.isEmpty {
            let several = tree.levels > 1
            HStack(spacing: 2) {
                button(tr("Plegar"), "rectangle.compress.vertical", tree.foldLevel,
                       help: several ? tr("Plegar un nivel. Clic derecho: plegar todo") : tr("Plegar todo"))
                button(tr("Desplegar"), "rectangle.expand.vertical", tree.unfoldLevel,
                       help: several ? tr("Desplegar un nivel. Clic derecho: desplegar todo") : tr("Desplegar todo"))
            }
            .fixedSize()
            .contextMenu {
                Button("Plegar todo", systemImage: "rectangle.compress.vertical") { run(tree.foldAll) }
                Button("Desplegar todo", systemImage: "rectangle.expand.vertical") { run(tree.unfoldAll) }
            }
            #if DEBUG
            // FAENA_FOLD=«--+»: folds (-) and unfolds (+) on its own, one level per sign, for test screenshots.
            .task {
                for c in ProcessInfo.processInfo.environment["FAENA_FOLD"] ?? "" {
                    try? await Task.sleep(for: .seconds(1))
                    if let change = c == "-" ? tree.foldLevel : tree.unfoldLevel { run(change) }
                }
            }
            #endif
        }
    }

    private func run(_ c: FoldTree.Change) { withAnimation(.snappy) { apply(c) } }

    private func button(_ title: String, _ icon: String, _ change: FoldTree.Change?, help: String) -> some View {
        Button { if let change { run(change) } } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                Text(title)
            }
            .textRole(.pill, weight: .medium)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(change == nil)
        .help(help)
    }
}

/// The arrow for anything collapsible, the same everywhere.
struct FoldChevron: View {
    let open: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .rotationEffect(.degrees(open ? 90 : 0))
            .foregroundStyle(.secondary)
    }
}
