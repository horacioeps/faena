import SwiftUI

/// Eliminator JR elimination score. Since v0.18, tasks without an EL in the note have it on the server (el.json,
/// `el_srv`). The one from the 2-11-2026 pass goes in the title as «(EL=93%)» (before tags and dates) and, below the
/// task, an indented note «Eliminator JR (EL=93%): motivo». Faena extracts it from the title and shows it as a pill.
enum Eliminator {
    /// Pill in the row and in the card: red = very likely expendable.
    static func color(_ score: Int) -> Color {
        // The EL is a number, not an alarm: gray; only the highest band uses the text color.
        score >= 80 ? .primary : .secondary
    }

    private static let noteLine = /^\s*Eliminator JR \(EL=\d{1,3}%\):.*$/

    /// The notes without the «Eliminator JR (EL=NN%): …» line (that line belongs to Eliminator, not to the user).
    static func userNotes(_ notes: String?) -> String {
        (notes ?? "").split(separator: "\n", omittingEmptySubsequences: false)
            .filter { $0.wholeMatch(of: noteLine) == nil }
            .joined(separator: "\n")
            .trimmingCharacters(in: .newlines)
    }

    /// Joins the user's notes back with the Eliminator line (which goes first, the way it writes it).
    static func merge(user: String, original: String?) -> String {
        let el = (original ?? "").split(separator: "\n").first { $0.wholeMatch(of: noteLine) != nil }
            .map { String($0).trimmingCharacters(in: .whitespaces) }
        let u = user.trimmingCharacters(in: .newlines)
        guard let el else { return u }
        return u.isEmpty ? el : el + "\n" + u
    }

    static func help(_ t: TaskItem) -> String {
        guard let el = t.el else { return "" }
        var s = tr("Eliminator JR: \(el) % de probabilidad de que sobre")
        if let r = t.elReason { s += ". Motivo: \(r)" }
        return s
    }
}

extension TaskItem {
    /// 0–100, or nil if the task has no score. The one in the note wins; if there is none, the server's.
    var el: Int? { elInNote ?? el_srv }

    /// The «(EL=NN%)» written in the note's title.
    var elInNote: Int? {
        guard text.contains("(EL="), let m = text.firstMatch(of: /\(EL=(\d{1,3})%\)/) else { return nil }
        return Int(m.1)
    }

    /// The reason, from the «Eliminator JR (EL=NN%): motivo» note or from the server.
    var elReason: String? {
        if elInNote == nil, el_srv != nil { return el_why }
        guard let notes, notes.contains("Eliminator JR"),
              let m = notes.firstMatch(of: /Eliminator JR \(EL=\d{1,3}%\):\s*(.+)/) else { return nil }
        return String(m.1).trimmingCharacters(in: .whitespaces)
    }

    /// The text without «(EL=NN%)».
    var textWithoutEL: String {
        guard text.contains("(EL=") else { return text }
        return text.replacing(/\s*\(EL=\d{1,3}%\)/, with: "")
    }
}

/// Bands of the elimination filter (the same ones as in the Eliminator JR report).
enum ELBand: String, CaseIterable, Identifiable {
    case b90, b80, b60, b35, low, none

    var id: String { rawValue }

    var label: String {
        switch self {
        case .b90: "EL ≥90"
        case .b80: "80–89"
        case .b60: "60–79"
        case .b35: "35–59"
        case .low: "<35"
        case .none: tr("Sin EL")
        }
    }

    var help: String {
        switch self {
        case .b90: tr("Ver solo las tareas con un score de eliminación del 90 % o más (casi seguro que sobran)")
        case .b80: tr("Ver solo las tareas con score de eliminación entre 80 y 89 %")
        case .b60: tr("Ver solo las tareas con score de eliminación entre 60 y 79 %")
        case .b35: tr("Ver solo las tareas con score de eliminación entre 35 y 59 % (dudosas)")
        case .low: tr("Ver solo las tareas con score de eliminación por debajo del 35 % (se quedan)")
        case .none: tr("Ver solo las tareas sin score de eliminación (por ejemplo, las nuevas)")
        }
    }

    var color: Color? {
        switch self {
        case .b90: Eliminator.color(95)
        case .b80: Eliminator.color(85)
        case .b60: Eliminator.color(70)
        case .low: Eliminator.color(0)
        default: nil
        }
    }

    static func of(_ score: Int?) -> ELBand {
        guard let s = score else { return .none }
        switch s {
        case 90...: return .b90
        case 80..<90: return .b80
        case 60..<80: return .b60
        case 35..<60: return .b35
        default: return .low
        }
    }
}

/// The row's «EL 93 %» pill.
struct ELPill: View {
    let task: TaskItem

    var body: some View {
        if let el = task.el {
            Text("EL \(el)%")
                .textRole(.pill, weight: .semibold)
                .lineLimit(1)
                .foregroundStyle(Eliminator.color(el))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(Eliminator.color(el).opacity(0.12)))
                .fixedSize()
                .help(Eliminator.help(task))
        }
    }
}

/// What was deleted from Faena (`GET /trash`): it can be restored to its note.
struct TrashEntry: Codable, Identifiable, Hashable {
    var id: String
    var at: String
    var path: String
    var line: Int
    var lines: [String]

    /// Task text without «- [ ] » or metadata.
    var title: String {
        let first = lines.first ?? ""
        let body = first.replacing(#/^\s*(?:[-*+]|\d+[.)]) \[.\] /#, with: "")
        let cut = body.firstRange(of: /[📅⏳🛫➕✅❌🔺⏫🔼🔽⏬🔁🆔⛔🏁⏰]/).map { String(body[..<$0.lowerBound]) } ?? body
        let t = cut.replacing(/\s*\(EL=\d{1,3}%\)/, with: "").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? first : t
    }

    var note: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

    /// «2026-11-02 13:40».
    var when: String { at.replacingOccurrences(of: "T", with: " ").prefix(16).description }
}
