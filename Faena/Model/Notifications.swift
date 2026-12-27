import Foundation

/// A notification from a script of yours that used to arrive by email. The server stores it outside the vault
/// (`GET /notifications`); only the chosen tasks go into the vault.
struct FaenaNotification: Codable, Identifiable, Hashable {
    var id: String
    var topic: String
    var title: String
    var date: String
    var source: String
    var tag: String
    var items: [NotificationItem]
}

/// A task proposed within a notification: text, time (if any), group and subgroup.
struct NotificationItem: Codable, Identifiable, Hashable {
    var i: Int
    var t: String
    var h: String
    var g: String
    var s: String
    /// What it's about, if the script sent it: goes below the text and into the task's notes.
    var c: String?
    var id: Int { i }
}

extension FaenaNotification {
    /// «viernes 14 nov», for the header and for the created task.
    var dayLabel: String {
        let p = date.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3,
              let d = Calendar(identifier: .gregorian).date(from: DateComponents(year: p[0], month: p[1], day: p[2])) else { return date }
        if AppLanguage.isEnglish {
            return d.formatted(.dateTime.weekday(.wide).locale(AppLanguage.locale)) + " \(p[2]) " + d.formatted(.dateTime.month(.abbreviated).locale(AppLanguage.locale))
        }
        let dias = ["domingo", "lunes", "martes", "miércoles", "jueves", "viernes", "sábado"]
        let meses = ["ene", "feb", "mar", "abr", "may", "jun", "jul", "ago", "sep", "oct", "nov", "dic"]
        let w = Calendar(identifier: .gregorian).component(.weekday, from: d)
        return "\(dias[w - 1]) \(p[2]) \(meses[p[1] - 1])"
    }

    /// The task line, without dates (the server adds them): «Comprar piña (Reuniones, viernes 14 nov ~19:05) #compras».
    func taskText(_ text: String, hour: String) -> String {
        let when = hour.isEmpty ? dayLabel : "\(dayLabel) ~\(hour)"
        let tag = tag.isEmpty ? "" : " #\(tag)"
        return "\(text) (\(source), \(when))\(tag)"
    }
}
