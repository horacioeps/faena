import Foundation

/// A block from a daily note: a chunk of text separated by blank lines (without the tasks, which already show in the
/// lists). The server provides it via `GET /daily`.
struct DailyBlock: Codable, Identifiable, Hashable {
    var id: String
    var path: String
    var line: Int
    var lines: [String]
    var title: String
    /// Elimination score (0-100) and its reason, if Eliminator has already scored it.
    var el: Int?
    var elReason: String?
    /// «Investigación diaria»: the note heading it's under.
    var heading: String?
    /// Classes assigned by the AI (tabs) and related tasks.
    var cls: TaskClass?
    /// When it appeared in the note (seconds), according to the Obsidian Sync history. `addedBefore`: that day or earlier
    /// (nothing more is known). `grown`: last time something was added to it, if on another day.
    var added: Int?
    var addedBefore: Bool?
    var grown: Int?
    /// Bookmarks: `added` is the day the post was published.
    var posted: Bool?
    /// Bookmarks: what it's about, written after reading its links.
    var digest: BlockDigest?

    var addedDate: Date? { added.map { Date(timeIntervalSince1970: TimeInterval($0)) } }

    /// «14 mar», «14 mar 2025» if from another year; «hasta el 18 dic 2025» if nothing more is known.
    var addedLabel: String? {
        guard let d = addedDate else { return nil }
        return (addedBefore == true ? tr("hasta el ") : "") + BlockDate.day(d)
    }

    /// The full date, with the time and what was added later.
    var addedDetail: String? {
        guard let d = addedDate else { return nil }
        var s = posted == true ? tr("Publicado el \(BlockDate.day(d))")
            : addedBefore == true ? tr("Escrito el \(BlockDate.day(d)) o antes") : tr("Escrito el \(BlockDate.full(d))")
        if let g = grown { s += tr(" · ampliado el \(BlockDate.full(Date(timeIntervalSince1970: TimeInterval(g))))") }
        return s
    }

    var text: String { lines.joined(separator: "\n") }
    var note: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    /// The lines following the first one, for the preview.
    var rest: [String] { Array(lines.dropFirst()) }
}

struct BlockDigest: Codable, Hashable {
    var title: String?
    var text: String?
    /// The page read to write it, if any.
    var link: String?
}

enum BlockDate {
    private static let locale = AppLanguage.locale

    static func day(_ d: Date) -> String {
        let sameYear = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year)
        let f = Date.FormatStyle(locale: locale).day().month(.abbreviated)
        return d.formatted(sameYear ? f : f.year())
    }
    static func time(_ d: Date) -> String { d.formatted(Date.FormatStyle(locale: locale).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) }
    /// Exactly 12:00 UTC means only the day is known.
    static func full(_ d: Date) -> String {
        d.timeIntervalSince1970.truncatingRemainder(dividingBy: 86400) == 43200 ? day(d) : "\(day(d)), \(time(d))"
    }
    static func month(_ d: Date) -> String {
        let s = d.formatted(Date.FormatStyle(locale: locale).month(.wide).year())
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}

struct BlockScore: Hashable {
    var el: Int
    var why: String
}

/// A block hidden until a date (the note doesn't change; the server remembers it).
struct SnoozedBlock: Codable, Identifiable, Hashable {
    var id: String
    var path: String
    var until: String
    var title: String
}

/// Where blocks come from: the daily notes, the «Investigación diaria» note or the X and LinkedIn bookmarks.
enum BlockSource: String, Hashable {
    case daily, diary, bookmarks
}

struct DailyNote: Codable, Identifiable, Hashable {
    var path: String
    var date: String
    var blocks: [DailyBlock]
    var id: String { path }
}

struct NoteHeading: Codable, Hashable {
    var level: Int
    var text: String
}

/// Where a block is moved to: another note (at the top, at the bottom or under a heading) or a new note inside a folder.
enum BlockTarget: Codable, Hashable {
    case note(path: String, place: String, heading: String?)
    case folder(path: String)

    var payload: [String: Any] {
        switch self {
        case let .note(path, place, heading):
            var d: [String: Any] = ["dest": path, "where": place]
            if let heading { d["heading"] = heading }
            return d
        case let .folder(path):
            return ["folder": path]
        }
    }

    var label: String {
        switch self {
        case let .note(path, place, heading):
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            switch place {
            case "start": return tr("«\(name)», al principio")
            case "heading": return "«\(name)» › \(heading ?? "")"
            default: return tr("«\(name)», al final")
            }
        case let .folder(path):
            return tr("Nota nueva en 📁 \(path.isEmpty ? tr("la raíz") : path)")
        }
    }
}

extension TaskStore {
    func source(of b: DailyBlock) -> BlockSource {
        diaryNotes.contains { $0.path == b.path } ? .diary : bookmarkNotes.contains { $0.path == b.path } ? .bookmarks : .daily
    }
}
