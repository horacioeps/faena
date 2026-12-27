import Foundation

/// A bookmark's text, ready to read. The first ones were saved on a single line: here the paragraphs, lists and numbering
/// they had come back. The note doesn't change.
struct BookmarkText: Hashable {
    var paragraphs: [String]
    /// «Name (@user) · date».
    var author: String?
    /// The post, on its network.
    var link: URL?
    var network: String?

    init(_ lines: [String]) {
        var lines = lines
        if let last = lines.last, last.hasPrefix("— ") { author = String(last.dropFirst(2)); lines.removeLast() }
        guard var first = lines.first else { paragraphs = []; return }
        if let m = first.firstMatch(of: /\s*\[(X|LinkedIn)\]\((https?:[^)\s]+)\)/) {
            network = String(m.1)
            link = URL(string: String(m.2))
            first.removeSubrange(m.range)
        }
        lines[0] = first
        // «start… / …rest»: the cut made so that the first line works as a task.
        if lines.count > 1, first.hasSuffix("…"), lines[1].hasPrefix("…") {
            lines[0] = first.dropLast() + " " + lines[1].dropFirst()
            lines.remove(at: 1)
        }
        lines = lines.map { $0.hasPrefix("\\") ? String($0.dropFirst()) : $0 }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        paragraphs = lines.count == 1 ? Self.split(lines[0]) : lines
    }

    /// Splits text saved on a single line: numbered lists (only if they go 1, 2, 3…), bullets and long paragraphs.
    static func split(_ text: String) -> [String] {
        var cuts: [String.Index] = []
        var next = 1
        for m in text.matches(of: /(?:^|\s)(\d{1,2})(?:[.)\/]|\s?[\u{FF5C}\u{7C}])\s*(?=[^\s\d])/) {
            guard Int(m.1) == next else { continue }
            cuts.append(m.1.startIndex)
            next += 1
        }
        if cuts.count < 2 { cuts = [] }
        cuts += text.matches(of: /\s([•▪●◦‣→➡✅❌🔹🔸👉↳✔☑])/).map { $0.1.startIndex }
        cuts = Array(Set(cuts)).sorted()
        var parts: [String] = []
        var from = text.startIndex
        for c in cuts + [text.endIndex] where c > from || c == text.endIndex {
            parts.append(String(text[from..<c]).trimmingCharacters(in: .whitespaces))
            from = c
        }
        return parts.filter { !$0.isEmpty }.flatMap(sentences)
    }

    /// Paragraphs of about 300 characters, cut at the end of a sentence.
    private static func sentences(_ p: String) -> [String] {
        guard p.count > 420 else { return [p] }
        var out: [String] = [], now = ""
        p.enumerateSubstrings(in: p.startIndex..., options: .bySentences) { s, _, _, _ in
            guard let s else { return }
            if !now.isEmpty, now.count + s.count > 340 { out.append(now.trimmingCharacters(in: .whitespaces)); now = "" }
            now += s
        }
        if !now.trimmingCharacters(in: .whitespaces).isEmpty { out.append(now.trimmingCharacters(in: .whitespaces)) }
        return out
    }
}
