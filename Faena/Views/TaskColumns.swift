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
    @Environment(\.viewKey) private var viewKey
    @Environment(\.columnLayout) private var layout
    @State private var dropTarget: TaskColumn?
    @State private var dragStart: CGFloat?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: ColumnMetrics.check * scale, height: 1)
            ForEach(layout.visible) { c in cell(c) }
        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1) }
        .onHover { hovering = $0 }
        .contextMenu { columnsMenu }
    }

    private func cell(_ c: TaskColumn) -> some View {
        let sort = store.sort(in: viewKey)
        let sorted = c.sortKey != nil && sort.key == c.sortKey
        let after = layout.isAfterTitle(c)
        return HStack(spacing: 3) {
            Text(c.label)
                .textRole(.meta, weight: sorted ? .semibold : .medium)
                .foregroundStyle(sorted ? Color.primary : Color.secondary)
            if sorted {
                Image(systemName: sort.ascending ? "chevron.up" : "chevron.down")
                    .textRole(.pill, weight: .semibold)
                    .foregroundStyle(.secondary)
            }
        }
        .columnCell(c, width: layout.width(c) * scale)
        .contentShape(Rectangle())
        .onTapGesture { if let k = c.sortKey { store.tapSort(k, in: viewKey) } }
        .help(help(c, sorted: sorted))
        .draggable("faena-col:" + c.rawValue) {
            Text(c.label).textRole(.meta, weight: .semibold).padding(6)
        }
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first(where: { $0.hasPrefix("faena-col:") }),
                  let moved = TaskColumn(rawValue: String(raw.dropFirst(10))) else { return false }
            store.editColumns(in: viewKey) { $0.move(moved, before: c) }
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
                    let start = dragStart ?? layout.width(c)
                    if dragStart == nil { dragStart = start }
                    let dx = (growsLeft ? -v.translation.width : v.translation.width) / scale
                    store.editColumns(in: viewKey) { $0.setWidth(c, start + dx) }
                }
                .onEnded { _ in dragStart = nil }
        )
        .help("Arrastrar para cambiar el ancho de «\(c.label)»")
    }

    private func help(_ c: TaskColumn, sorted: Bool) -> String {
        guard let k = c.sortKey else { return tr("Arrastrar para mover la columna. Clic derecho: elegir columnas") }
        let now = sorted ? tr("Ahora: \(k.directionLabel(ascending: store.sort(in: viewKey).ascending)). Clic: \(k.directionLabel(ascending: !store.sort(in: viewKey).ascending))")
                         : tr("Clic: ordenar por \(c.label.lowercased())")
        return now + tr(". Arrastrar para mover la columna. Clic derecho: elegir columnas")
    }

    @ViewBuilder private var columnsMenu: some View {
        Section("Columnas") {
            ForEach(TaskColumn.allCases.filter { $0 != .title }) { c in
                Toggle(c.menuLabel, isOn: Binding(
                    get: { !store.columns(in: viewKey).hidden.contains(c) },
                    set: { on in store.editColumns(in: viewKey) { $0.setHidden(c, !on) } }))
            }
        }
        Divider()
        if store.sort(in: viewKey).key != .auto, viewKey != SmartList.all.rawValue {
            Button("Quitar el orden (orden de la nota)") { store.setSort(.init(key: .auto, ascending: true), in: viewKey) }
        }
        Button("Usar estas columnas en todas las listas") { store.useColumnsEverywhere(viewKey) }
        Button("Volver a las columnas generales") { store.resetColumns(in: viewKey) }.disabled(store.columnsByView[viewKey] == nil)
        Button("Volver a la vista de lista") { store.columnsMode = false }
    }
}

/// «Columnas»: which ones show in this list, or plain rows. Next to the filter, always in view.
struct ColumnsButton: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.viewKey) private var viewKey
    @Environment(\.fontScale) private var scale
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "rectangle.split.3x1")
                Text("Columnas")
            }
            .textRole(.pill, weight: .medium)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Elegir las columnas de esta lista")
        .explains("columns")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ColumnOptions(viewKey: viewKey).environment(store).environment(\.fontScale, scale)
        }
    }
}

struct ColumnOptions: View {
    let viewKey: String
    @Environment(TaskStore.self) private var store
    @Environment(\.fontScale) private var scale

    var body: some View {
        let layout = store.columns(in: viewKey)
        VStack(alignment: .leading, spacing: Gap.m) {
            Picker("Vista", selection: Binding(get: { store.columnsMode }, set: { store.columnsMode = $0 })) {
                Text("Columnas").tag(true)
                Text("Lista").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if store.columnsMode {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(layout.order.filter { $0 != .title }) { c in row(c, on: !layout.hidden.contains(c)) }
                }
                Text("Arrastra una cabecera para mover la columna, o su borde para ensancharla.")
                    .textRole(.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                VStack(alignment: .leading, spacing: Gap.s) {
                    Button("Usar estas columnas en todas las listas") { store.useColumnsEverywhere(viewKey) }
                    if store.columnsByView[viewKey] != nil {
                        Button("Volver a las columnas generales") { store.resetColumns(in: viewKey) }
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.blue)
                .textRole(.meta, weight: .medium)
            } else {
                Toggle("Mostrar la fecha de creación", isOn: Binding(get: { store.showCreated }, set: { store.showCreated = $0 }))
                    .textRole(.title)
            }
        }
        .padding(16)
        .frame(width: 270 * scale)
    }

    private func row(_ c: TaskColumn, on: Bool) -> some View {
        Button { store.editColumns(in: viewKey) { $0.setHidden(c, on) } } label: {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(on ? Theme.blue : .secondary)
                Text(c.menuLabel).foregroundStyle(on ? .primary : .secondary)
                Spacer(minLength: 0)
            }
            .textRole(.title)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
#endif
