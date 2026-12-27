import SwiftUI

/// Snooze, like Gmail's «B»: the same options for tasks and blocks.
enum SnoozeOption: CaseIterable, Identifiable {
    case tomorrow, weekend, nextWeek, twoWeeks, month

    var id: Self { self }

    var label: String {
        switch self {
        case .tomorrow: tr("Mañana")
        case .weekend: tr("Este fin de semana")
        case .nextWeek: tr("La semana que viene")
        case .twoWeeks: tr("En 2 semanas")
        case .month: tr("En 1 mes")
        }
    }

    var day: String {
        switch self {
        case .tomorrow: Day.offset(1)
        case .weekend: Day.weekend
        case .nextWeek: Day.nextWeek
        case .twoWeeks: Day.offset(14)
        case .month: Day.offset(30)
        }
    }
}

/// Entries of a «Posponer» menu.
struct SnoozeMenuItems: View {
    var apply: (String) -> Void

    var body: some View {
        ForEach(SnoozeOption.allCases) { o in
            Button("\(o.label) · \(Day.label(o.day))") { apply(o.day) }
        }
    }
}

/// How many times something is snoozed to «in N days». Saved in UserDefaults («posponer.usos», «2:5,4:3»).
enum SnoozeUsage {
    static let key = "posponer.usos"
    /// If there's little usage yet, these fill in (without a counter).
    static let defaults = [2, 3, 4, 7]

    static func parse(_ raw: String) -> [Int: Int] {
        var d: [Int: Int] = [:]
        for part in raw.split(separator: ",") {
            let kv = part.split(separator: ":").compactMap { Int($0) }
            if kv.count == 2, kv[0] > 0 { d[kv[0]] = kv[1] }
        }
        return d
    }

    static func encode(_ d: [Int: Int]) -> String {
        d.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
    }

    /// Days between today and `day` (nil if it's today or earlier).
    static func days(to day: String) -> Int? {
        guard let d = Day.date(day), let t = Day.date(Day.today) else { return nil }
        let n = Calendar.current.dateComponents([.day], from: t, to: d).day ?? 0
        return n > 0 ? n : nil
    }

    /// The `limit` most used (most frequent first); if short, those from `defaults`.
    static func top(_ raw: String, limit: Int = 4) -> [(days: Int, count: Int)] {
        var list = parse(raw).sorted { ($0.value, -$0.key) > ($1.value, -$1.key) }.map { (days: $0.key, count: $0.value) }
        for d in defaults where list.count < limit && !list.contains(where: { $0.days == d }) {
            list.append((days: d, count: 0))
        }
        return Array(list.prefix(limit))
    }
}

/// Window for the B key. On the left, the most used (6–9); in the center, the fixed options (1–5); on the right, the
/// calendar for this month and the next 2. A number, a click or a day in the calendar.
struct SnoozeSheet: View {
    let title: String
    var apply: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SnoozeUsage.key) private var usageRaw = ""
    @State private var other = Date()
    @FocusState private var focused: Bool

    private var frequent: [(days: Int, count: Int)] { SnoozeUsage.top(usageRaw) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Posponer").textRole(.header)
            Text(title).textRole(.meta).foregroundStyle(.secondary).lineLimit(2)
            #if os(macOS)
            wide.fixedSize()
            #else
            ViewThatFits(in: .horizontal) {
                wide
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        fixedOptions
                        Divider()
                        frequentOptions
                        Divider()
                        months
                    }
                }
            }
            #endif
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        #if os(macOS)
        .fixedSize()
        .padding(.horizontal, 22).padding(.vertical, 20)
        .fixedSize()
        .presentationSizing(.fitted)  // the sheet takes the width of the 3 columns
        #else
        .padding(18)
        .frame(minWidth: 340)
        #endif
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { press in
            guard let n = Int(press.characters), n >= 1 else { return .ignored }
            let fixed = SnoozeOption.allCases
            if n <= fixed.count { choose(fixed[n - 1].day); return .handled }
            let k = n - fixed.count - 1
            guard frequent.indices.contains(k) else { return .ignored }
            choose(Day.offset(frequent[k].days))
            return .handled
        }
    }

    /// The most used on the left, the usual ones in the center and the 3 months on the right.
    private var wide: some View {
        HStack(alignment: .top, spacing: 22) {
            frequentOptions.frame(width: 215)
            Divider()
            fixedOptions.frame(width: 285)
            Divider()
            HStack(alignment: .top, spacing: 18) { months }
        }
    }

    @ViewBuilder private var fixedOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(SnoozeOption.allCases.enumerated()), id: \.offset) { i, o in
                row(i + 1, o.label, o.day, count: nil)
            }
            Divider()
            HStack {
                Text("Otra fecha").fixedSize()
                DatePicker("Otra fecha", selection: $other, in: Date()..., displayedComponents: .date).labelsHidden()
                Button("Posponer") { choose(Day.string(other)) }
            }
            .textRole(.meta)
        }
    }

    @ViewBuilder private var frequentOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Más usadas").textRole(.meta).fontWeight(.semibold).foregroundStyle(.secondary)
            ForEach(Array(frequent.enumerated()), id: \.offset) { i, f in
                row(SnoozeOption.allCases.count + i + 1, f.days == 1 ? tr("En 1 día") : tr("En \(f.days) días"),
                    Day.offset(f.days), count: f.count)
            }
        }
    }

    private func row(_ n: Int, _ label: String, _ day: String, count: Int?) -> some View {
        Button { choose(day) } label: {
            HStack {
                Text("\(n)").monospacedDigit().foregroundStyle(.secondary).frame(width: 18)
                Text(label)
                if let count, count > 0 {
                    Text("×\(count)").monospacedDigit().foregroundStyle(.secondary).textRole(.meta)
                }
                Spacer()
                Text(Day.label(day)).foregroundStyle(.secondary)
            }
            .textRole(.title)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var months: some View {
        ForEach(0..<3, id: \.self) { i in
            MonthGrid(month: Calendar.current.date(byAdding: .month, value: i, to: Date())!) { choose($0) }
        }
    }

    private func choose(_ day: String) {
        if let n = SnoozeUsage.days(to: day) {
            var d = SnoozeUsage.parse(usageRaw)
            d[n, default: 0] += 1
            usageRaw = SnoozeUsage.encode(d)
        }
        apply(day)
        dismiss()
    }
}

/// A month, Monday to Sunday. Past days can't be chosen; today has a border.
struct MonthGrid: View {
    let month: Date
    var pick: (String) -> Void
    @State private var hover: String?

    private static let cell: CGFloat = 30
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.firstWeekday = 2; return c }

    private var title: String {
        let es = AppLanguage.locale
        return month.formatted(.dateTime.month(.wide).locale(es)).capitalized + " " + month.formatted(.dateTime.year().locale(es))
    }

    /// Gaps (nil) up to the first day and then the month's days as «AAAA-MM-DD».
    private var days: [String?] {
        let cal = self.cal
        guard let first = cal.date(from: cal.dateComponents([.year, .month], from: month)),
              let range = cal.range(of: .day, in: .month, for: first) else { return [] }
        let lead = (cal.component(.weekday, from: first) + 5) % 7  // Monday = 0
        return Array(repeating: nil, count: lead) + range.map { Day.string(cal.date(byAdding: .day, value: $0 - 1, to: first)!) }
    }

    var body: some View {
        let today = Day.today
        VStack(alignment: .leading, spacing: 6) {
            Text(title).textRole(.title).fontWeight(.semibold)
            // Regular Grid, not LazyVGrid: the Mac sheet measures its height using the ideal size.
            let cells = days + Array(repeating: nil, count: (7 - days.count % 7) % 7)
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                GridRow {
                    ForEach(["L", "M", "X", "J", "V", "S", "D"], id: \.self) { d in
                        Text(d).textRole(.meta).foregroundStyle(.secondary).frame(width: Self.cell)
                    }
                }
                ForEach(0..<(cells.count / 7), id: \.self) { r in
                    GridRow {
                        ForEach(0..<7, id: \.self) { c in dayCell(cells[r * 7 + c], today: today) }
                    }
                }
            }
        }
        .frame(width: Self.cell * 7 + 12, alignment: .leading)
    }

    @ViewBuilder private func dayCell(_ day: String?, today: String) -> some View {
        if let day {
            let past = day < today
            Button { pick(day) } label: {
                Text(String(Int(day.suffix(2)) ?? 0))
                    .textRole(.title).monospacedDigit()
                    .fontWeight(day == today ? .bold : .regular)
                    .foregroundStyle(past ? Color.secondary.opacity(0.5) : (hover == day ? Color.white : Color.primary))
                    .frame(width: Self.cell, height: Self.cell)
                    .background(Circle().fill(hover == day && !past ? Theme.blue : .clear))
                    .overlay(Circle().strokeBorder(day == today ? Theme.blue : .clear, lineWidth: 1.5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(past)
            .onHover { hover = $0 ? day : (hover == day ? nil : hover) }
            .help(Day.label(day))
        } else {
            Color.clear.frame(width: Self.cell, height: Self.cell)
        }
    }
}
