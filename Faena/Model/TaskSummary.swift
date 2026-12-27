import Foundation

/// "What needs doing" sentence shown under a title that's hard to understand. The AI writes it, it lives on the server
/// (resumenes.json, outside the vault) and doesn't change the note.
struct TaskSummary: Codable, Hashable {
    var text: String
    var path: String?
    /// Path + text without the EL, lowercased: to find it if the task id changes (e.g. because of the EL).
    var match: String?
    var by: String?
    var at: String?

    static func match(for t: TaskItem) -> String {
        t.path + "\n" + t.textWithoutEL.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}
