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
            .explains("fold")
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

/// In the header of a section: a button that folds or unfolds all of them, and the same in its menu. There's no need to go
/// back to the top of a long list.
private struct FoldAllHere: ViewModifier {
    let id: String
    let open: Bool
    /// Only asked for on click: working it out for every header would be slow.
    let tree: () -> FoldTree
    let apply: (FoldTree.Change) -> Void

    func body(content: Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            content
            Button { run(open ? tree().foldAll : tree().unfoldAll) } label: {
                Image(systemName: open ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
                    .textRole(.meta)
                    .foregroundStyle(.secondary)
                    #if os(iOS)
                    .frame(width: 40, height: 32)
                    #else
                    .frame(width: 26, height: 20)
                    #endif
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(open ? tr("Plegar todas las secciones") : tr("Desplegar todas las secciones"))
            .help(open ? tr("Plegar todas las secciones") : tr("Desplegar todas las secciones"))
        }
        .contextMenu {
            Button("Plegar todo", systemImage: "rectangle.compress.vertical") { run(tree().foldAll) }
            Button("Desplegar todo", systemImage: "rectangle.expand.vertical") { run(tree().unfoldAll) }
            Button("Dejar abierta solo esta", systemImage: "scope") { run(tree().only(id)) }
        }
    }

    private func run(_ c: FoldTree.Change) { withAnimation(.snappy) { apply(c) } }
}

extension View {
    @ViewBuilder func foldAllHere(_ on: Bool, _ id: String, open: Bool, tree: @escaping () -> FoldTree,
                                  apply: @escaping (FoldTree.Change) -> Void) -> some View {
        if on { modifier(FoldAllHere(id: id, open: open, tree: tree, apply: apply)) } else { self }
    }
}
