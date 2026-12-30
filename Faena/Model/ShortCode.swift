import CryptoKit
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Short names: TF-ab12cd is one task (its 🆔 of the Tasks plugin) and SH-k7m2pq one session of Hypercoder. The session's
/// comes out of its id, the same way as in Hypercoder (ShortCode.swift) and in `faena_mcp.py`.
enum ShortCode {
    private static let letters = Array("23456789abcdefghjkmnpqrstuvwxyz")

    static func full(_ session: String) -> String {
        var n = SHA256.hash(data: Data(session.lowercased().utf8)).prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        var out = ""
        for _ in 0..<12 { out.append(letters[Int(n % 31)]); n /= 31 }
        return out
    }
    static func session(_ id: String) -> String { "SH-" + full(id).prefix(6) }
    static func link(_ session: String) -> URL? { URL(string: "hypercoder://session/" + session) }

    /// Tasks that a typed code stands for; nil: it isn't a code.
    static func test(_ typed: String) -> ((TaskItem) -> Bool)? {
        guard let m = typed.trimmingCharacters(in: .whitespaces).lowercased().wholeMatch(of: /(tf|sh)[-– ]([a-z0-9_-]{4,})/) else { return nil }
        let code = String(m.2)
        return m.1 == "tf" ? { $0.uid?.lowercased() == code } : { $0.sessions.contains { full($0).hasPrefix(code) } }
    }

    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

extension TaskItem {
    /// Its links without those of its sessions, which `CodeLine` shows.
    var otherLinks: [TaskLink] { links.filter { !$0.title.hasPrefix("▶ ") } }
    var code: String? { uid.map { "TF-" + $0 } }
    /// Ids of the sessions it is linked to: the new links open in Hypercoder; the older ones, in Cursor.
    var sessions: [String] {
        guard raw.contains("[▶ ") else { return [] }
        return raw.matches(of: /\[▶ [^\]]*\]\((?:hypercoder:\/\/session\/|(?:cursor|vscode):\/\/anthropic\.claude-code\/open\?session=)([0-9a-f-]+)\)/).map { String($0.1) }
    }
}
