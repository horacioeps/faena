import Foundation
import SwiftUI

/// Columns of the column list view (Mac), as in Thunderbird.
enum TaskColumn: String, Codable, CaseIterable, Identifiable {
    case title, el, priority, due, start, scheduled, created, note, tags

    var id: String { rawValue }

    /// Header text.
    var label: String {
        switch self {
        case .title: tr("Tarea")
        case .el: "EL"
        case .priority: tr("Prioridad")
        case .due: tr("Vence")
        case .start: tr("Inicio")
        case .scheduled: tr("Programada")
        case .created: tr("Creada")
        case .note: tr("Nota o proyecto")
        case .tags: tr("Etiquetas")
        }
    }

    /// Column menu text.
    var menuLabel: String {
        switch self {
        case .title: tr("Tarea")
        case .el: tr("EL (eliminación)")
        case .priority: tr("Prioridad")
        case .due: tr("📅 Fecha límite")
        case .start: tr("🛫 Fecha de inicio")
        case .scheduled: tr("⏳ Fecha programada")
        case .created: tr("➕ Fecha de creación")
        case .note: tr("Nota o proyecto")
        case .tags: tr("Etiquetas")
        }
    }

    /// Sort criterion when the header is clicked.
    var sortKey: SortKey? {
        switch self {
        case .title: .title
        case .el: .el
        case .priority: .priority
        case .due: .due
        case .start: .start
        case .scheduled: .scheduled
        case .created: .created
        case .note: .note
        case .tags: nil
        }
    }

    /// Starting width, in points at normal font size. «Tarea» takes up the remaining space.
    var defaultWidth: CGFloat {
        switch self {
        case .title: 0
        case .el: 58
        case .priority: 76
        case .due, .start, .scheduled, .created: 104
        case .note: 170
        case .tags: 150
        }
    }

    /// Width range it can be resized within: dates always fit in full and a number doesn't take up half the window.
    var widthRange: ClosedRange<CGFloat> {
        switch self {
        case .title: 0...0
        case .el: 52...72
        case .priority: 76...96
        case .due, .start, .scheduled, .created: 92...130
        case .note: 90...230
        case .tags: 90...260
        }
    }
}

/// Order, widths and visible columns. A single one for all lists: what you change in one folder applies to the others.
struct ColumnLayout: Codable, Equatable {
    var order: [TaskColumn]
    var hidden: Set<TaskColumn>
    /// Manually changed widths (key: `TaskColumn.rawValue`).
    var widths: [String: CGFloat] = [:]

    static let standard = ColumnLayout(
        order: [.title, .el, .priority, .due, .note, .start, .scheduled, .created, .tags],
        hidden: [.start, .scheduled, .created, .tags])

    var visible: [TaskColumn] { order.filter { $0 == .title || !hidden.contains($0) } }

    func width(_ c: TaskColumn) -> CGFloat {
        let r = c.widthRange
        return min(r.upperBound, max(r.lowerBound, widths[c.rawValue] ?? c.defaultWidth))
    }

    mutating func setWidth(_ c: TaskColumn, _ w: CGFloat) {
        widths[c.rawValue] = min(c.widthRange.upperBound, max(c.widthRange.lowerBound, w.rounded()))
    }

    mutating func setHidden(_ c: TaskColumn, _ hide: Bool) {
        guard c != .title else { return }
        if hide { hidden.insert(c) } else { hidden.remove(c) }
    }

    /// Places `c` just before `target` (or at the end if `target` is nil).
    mutating func move(_ c: TaskColumn, before target: TaskColumn?) {
        guard c != target else { return }
        order.removeAll { $0 == c }
        if let target, let i = order.firstIndex(of: target) { order.insert(c, at: i) } else { order.append(c) }
    }

    /// Is the column to the right of «Tarea»? (if so, it's widened by dragging its left edge).
    func isAfterTitle(_ c: TaskColumn) -> Bool {
        let v = visible
        return (v.firstIndex(of: c) ?? 0) > (v.firstIndex(of: .title) ?? 0)
    }

    // MARK: - Save

    private static let key = "columnLayout"

    static func load() -> ColumnLayout {
        guard let data = UserDefaults.standard.data(forKey: key),
              var l = try? JSONDecoder().decode(ColumnLayout.self, from: data) else { return .standard }
        // New columns from future versions: at the end and hidden.
        for c in TaskColumn.allCases where !l.order.contains(c) { l.order.append(c); l.hidden.insert(c) }
        return l
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
