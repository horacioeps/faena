import SwiftUI

/// Measurements shared by the header and rows of the column view.
enum ColumnMetrics {
    /// Space for the checkbox, to the left of all columns.
    static let check: CGFloat = 26
    /// Padding inside each cell.
    static let pad: CGFloat = 6
    static let titleMin: CGFloat = 140
}

extension View {
    /// Column view cell: «Tarea» takes up the remaining space; the others, their own width.
    func columnCell(_ c: TaskColumn, width: CGFloat, alignment: Alignment = .leading) -> some View {
        self
            .lineLimit(c == .title ? nil : 1)   // a long title takes two or more lines
            .padding(.horizontal, ColumnMetrics.pad)
            .frame(minWidth: c == .title ? ColumnMetrics.titleMin : width,
                   maxWidth: c == .title ? .infinity : width,
                   alignment: alignment)
            .clipped()
    }
}

#if os(macOS)
import AppKit

/// Column view header, as in Thunderbird:
/// - click a column: sorts by it (another click reverses the order);
/// - drag a column onto another: places it before it;
/// - drag the edge: changes the width;
/// - right-click: choose the visible columns.
struct ColumnHeader: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.fontScale) private var scale
    @State private var dropTarget: TaskColumn?
    @State private var dragStart: CGFloat?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: ColumnMetrics.check * scale, height: 1)
            ForEach(store.columns.visible) { c in cell(c) }
        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1) }
        .onHover { hovering = $0 }
        .contextMenu { columnsMenu }
    }

    private func cell(_ c: TaskColumn) -> some View {
        let sorted = c.sortKey != nil && store.sortKey == c.sortKey
        let after = store.columns.isAfterTitle(c)
        return HStack(spacing: 3) {
            Text(c.label)
                .textRole(.meta, weight: sorted ? .semibold : .medium)
                .foregroundStyle(sorted ? Color.primary : Color.secondary)
            if sorted {
                Image(systemName: store.sortAscending ? "chevron.up" : "chevron.down")
                    .textRole(.pill, weight: .semibold)
                    .foregroundStyle(.secondary)
            }
        }
        .columnCell(c, width: store.columns.width(c) * scale)
        .contentShape(Rectangle())
        .onTapGesture { if let k = c.sortKey { store.tapSort(k) } }
        .help(help(c, sorted: sorted))
        .draggable("faena-col:" + c.rawValue) {
            Text(c.label).textRole(.meta, weight: .semibold).padding(6)
        }
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first(where: { $0.hasPrefix("faena-col:") }),
                  let moved = TaskColumn(rawValue: String(raw.dropFirst(10))) else { return false }
            store.columns.move(moved, before: c)
            return true
        } isTargeted: { dropTarget = $0 ? c : (dropTarget == c ? nil : dropTarget) }
        .overlay(alignment: .leading) {
            if dropTarget == c { Rectangle().fill(Theme.blue).frame(width: 2) }
        }
        .overlay(alignment: after ? .leading : .trailing) {
            if c != .title { resizeHandle(c, growsLeft: after) }
        }
    }

    /// Edge for resizing. If the column is to the right of «Tarea», the edge is the left one.
    private func resizeHandle(_ c: TaskColumn, growsLeft: Bool) -> some View {
        ZStack {
            Rectangle().fill(Color.secondary.opacity(hovering ? 0.4 : 0)).frame(width: 1, height: 12)
        }
        .frame(width: 9)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .offset(x: growsLeft ? -4 : 4)
        .onHover { inside in
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    let start = dragStart ?? store.columns.width(c)
                    if dragStart == nil { dragStart = start }
                    let dx = (growsLeft ? -v.translation.width : v.translation.width) / scale
                    store.columns.setWidth(c, start + dx)
                }
                .onEnded { _ in dragStart = nil }
        )
        .help("Arrastrar para cambiar el ancho de «\(c.label)»")
    }

    private func help(_ c: TaskColumn, sorted: Bool) -> String {
        guard let k = c.sortKey else { return tr("Arrastrar para mover la columna. Clic derecho: elegir columnas") }
        let now = sorted ? tr("Ahora: \(k.directionLabel(ascending: store.sortAscending)). Clic: \(k.directionLabel(ascending: !store.sortAscending))")
                         : tr("Clic: ordenar por \(c.label.lowercased())")
        return now + tr(". Arrastrar para mover la columna. Clic derecho: elegir columnas")
    }

    @ViewBuilder private var columnsMenu: some View {
        Section("Columnas") {
            ForEach(TaskColumn.allCases.filter { $0 != .title }) { c in
                Toggle(c.menuLabel, isOn: Binding(
                    get: { !store.columns.hidden.contains(c) },
                    set: { store.columns.setHidden(c, !$0) }))
            }
        }
        Divider()
        if store.sortKey != .auto {
            Button("Quitar el orden (orden de la nota)") { store.sortKey = .auto }
        }
        Button("Restablecer las columnas") { store.columns = .standard }
        Button("Volver a la vista de lista") { store.columnsMode = false }
    }
}

/// Toolbar button: list (like Things) or columns (like Thunderbird).
struct ViewModePicker: View {
    @Environment(TaskStore.self) private var store

    var body: some View {
        Picker("Vista", selection: Binding(get: { store.columnsMode }, set: { store.columnsMode = $0 })) {
            Label("Lista", systemImage: "list.bullet").tag(false)
            Label("Columnas", systemImage: "rectangle.split.3x1").tag(true)
        }
        .pickerStyle(.segmented)
        .labelStyle(.iconOnly)
        .help("Vista de lista (como Things) o en columnas (como Thunderbird). Vale para todas las listas")
    }
}
#endif
