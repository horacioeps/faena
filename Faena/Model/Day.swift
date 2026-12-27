import Foundation

/// Dates as the Tasks plugin stores them: «AAAA-MM-DD» in local time.
enum Day {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func string(_ date: Date) -> String { formatter.string(from: date) }
    static func date(_ s: String) -> Date? { formatter.date(from: s) }

    static var today: String { string(Date()) }

    static func offset(_ days: Int, from base: Date = Date()) -> String {
        string(Calendar.current.date(byAdding: .day, value: days, to: base)!)
    }

    /// Next Saturday (or today if it's already Saturday).
    static var weekend: String {
        let cal = Calendar.current
        let weekday = cal.component(.weekday, from: Date())  // 1 = Sunday, 7 = Saturday
        return offset((7 - weekday + 7) % 7)
    }

    /// Next Monday.
    static var nextWeek: String {
        let weekday = Calendar.current.component(.weekday, from: Date())
        let days = (9 - weekday) % 7
        return offset(days == 0 ? 7 : days)
    }

    /// «Hoy», «Mañana», «vie 31 oct»… for the row labels.
    static func label(_ s: String) -> String {
        if s == today { return tr("Hoy") }
        if s == offset(1) { return tr("Mañana") }
        if s == offset(-1) { return tr("Ayer") }
        guard let d = date(s) else { return s }
        let sameYear = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year)
        return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year(sameYear ? .omitted : .defaultDigits).locale(AppLanguage.locale))
    }

    /// Things-style deadline: «Vence hoy», «Quedan 3 días», «Venció hace 2 días» or the date.
    static func dueLabel(_ s: String, today: String) -> (text: String, urgent: Bool) {
        guard let d = date(s), let t = date(today) else { return (s, false) }
        let days = Calendar.current.dateComponents([.day], from: t, to: d).day ?? 0
        switch days {
        case ..<(-1): return (tr("Venció hace \(-days) días"), true)
        case -1: return (tr("Venció ayer"), true)
        case 0: return (tr("Vence hoy"), true)
        case 1: return (tr("Vence mañana"), true)
        case 2...7: return (tr("Quedan \(days) días"), true)
        default: return (label(s), false)
        }
    }

    /// «2026-11-02 09:30» → date (no time = 9:00).
    static func dateTime(_ s: String) -> Date? {
        let parts = s.split(separator: " ")
        guard let d = date(String(parts[0])) else { return nil }
        let hm = parts.count > 1 ? parts[1].split(separator: ":").compactMap { Int($0) } : [9, 0]
        return Calendar.current.date(bySettingHour: hm.first ?? 9, minute: hm.count > 1 ? hm[1] : 0, second: 0, of: d)
    }

    static func dateTimeString(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return string(d) + String(format: " %02d:%02d", c.hour ?? 9, c.minute ?? 0)
    }

    static func reminderLabel(_ s: String) -> String {
        let parts = s.split(separator: " ")
        return label(String(parts[0])) + (parts.count > 1 ? " " + parts[1] : "")
    }

    /// Long section title: «Viernes, 31 de octubre».
    static func sectionTitle(_ s: String) -> String {
        if s == today { return tr("Hoy") }
        if s == offset(1) { return tr("Mañana") }
        guard let d = date(s) else { return s }
        return d.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(AppLanguage.locale)).capitalized
    }
}
