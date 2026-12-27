import Foundation

/// Links inside a task's text: `[[nota|alias]]`, `[texto](url)` and bare web addresses.
struct TaskLink: Hashable, Identifiable {
    var title: String
    var url: URL
    var isObsidian: Bool { url.scheme == "obsidian" }
    var id: String { title + url.absoluteString }
}

enum ObsidianLink {
    /// `obsidian://open?vault=…&file=…`. `file` works as a path from the root or as a note name.
    static func url(file: String) -> URL {
        var name = file
        if name.hasSuffix(".md") { name.removeLast(3) }
        var c = URLComponents()
        c.scheme = "obsidian"
        c.host = "open"
        c.queryItems = [URLQueryItem(name: "vault", value: AppSettings.vaultName), URLQueryItem(name: "file", value: name)]
        return c.url!
    }

    static func url(for t: TaskItem) -> URL { url(file: t.path) }
}

enum TaskText {
    private static let pattern = try! NSRegularExpression(pattern:
        #"\[\[([^\]|]+)(?:\|([^\]]+))?\]\]"# +            // 1 target, 2 alias
        #"|\[([^\]]+)\]\(<?([^)>\s]+)>?\)"# +              // 3 text, 4 url
        #"|(https?://[^\s)\]>]*[^\s)\]>.,;:!?¿¡\"'])"#)  // 5 bare url (without the trailing period)
    private static let tagPattern = try! NSRegularExpression(pattern: #"(?:^|\s)#[\w/-]+"#)

    struct Piece {
        var text: String
        var link: TaskLink?
    }

    /// Text chunks (without tags), each with its link if it has one.
    static func pieces(_ text: String) -> [Piece] {
        let ns = text as NSString
        var out: [Piece] = []
        var cursor = 0
        for m in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if m.range.location > cursor {
                out.append(Piece(text: ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))))
            }
            cursor = m.range.location + m.range.length
            func group(_ i: Int) -> String? {
                let r = m.range(at: i)
                return r.location == NSNotFound ? nil : ns.substring(with: r)
            }
            let whole = ns.substring(with: m.range)
            if let target = group(1) {
                let file = target.split(separator: "#", maxSplits: 1).first.map(String.init) ?? target
                let title = group(2) ?? target.replacingOccurrences(of: "#", with: " › ")
                out.append(Piece(text: title, link: file.isEmpty ? nil : TaskLink(title: title, url: ObsidianLink.url(file: file))))
            } else if let title = group(3), let raw = group(4) {
                out.append(Piece(text: title, link: linkURL(raw).map { TaskLink(title: title, url: $0) }))
            } else if let raw = group(5) {
                out.append(Piece(text: raw, link: URL(string: raw).map { TaskLink(title: raw, url: $0) }))
            } else {
                out.append(Piece(text: whole))
            }
        }
        if cursor < ns.length { out.append(Piece(text: ns.substring(from: cursor))) }
        // Removes tags only from unlinked text (tags are shown separately).
        return out.map { p in
            guard p.link == nil else { return p }
            let s = p.text as NSString
            let clean = tagPattern.stringByReplacingMatches(in: p.text, range: NSRange(location: 0, length: s.length), withTemplate: "")
            return Piece(text: clean, link: nil)
        }
    }

    /// `[texto](destino)`: a url with a scheme is kept as is; without a scheme, it's a vault note.
    private static func linkURL(_ raw: String) -> URL? {
        if raw.contains("://") || raw.hasPrefix("mailto:") { return URL(string: raw) }
        let file = (raw.removingPercentEncoding ?? raw).split(separator: "#", maxSplits: 1).first.map(String.init) ?? raw
        return file.isEmpty ? nil : ObsidianLink.url(file: file)
    }

    static func links(_ text: String) -> [TaskLink] {
        var seen = Set<TaskLink>()
        return pieces(text).compactMap(\.link).filter { seen.insert($0).inserted }
    }

    /// Text for `Text`, with tappable links.
    static func attributed(_ text: String) -> AttributedString {
        var out = AttributedString()
        for p in pieces(text) {
            var a = AttributedString(p.text)
            if let link = p.link {
                a.link = link.url
                a.underlineStyle = .single
            }
            out += a
        }
        let trimmed = String(out.characters).trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return AttributedString(text) }
        // Trims leading and trailing spaces without losing the attributes.
        while let first = out.characters.first, first.isWhitespace { out.removeSubrange(out.startIndex..<out.index(afterCharacter: out.startIndex)) }
        while let last = out.characters.last, last.isWhitespace { out.removeSubrange(out.index(beforeCharacter: out.endIndex)..<out.endIndex) }
        return out
    }
}

extension TaskItem {
    var links: [TaskLink] { TaskText.links(text) }
    var attributedTitle: AttributedString { TaskText.attributed(textWithoutEL) }

    /// Exact tag or subtag (`work` also matches `work/uni`).
    func hasTag(_ tag: String) -> Bool {
        let t = tag.lowercased()
        return tags.contains { $0.lowercased() == t || $0.lowercased().hasPrefix(t + "/") }
    }
}
