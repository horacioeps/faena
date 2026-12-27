import Foundation
import Security

/// What the app, the widget and the «Compartir» extension (iOS) share: the server, the token and the offline queue of
/// shared tasks. It lives in a Keychain group (`keychain-access-groups`), which works with the current development
/// profile (without an app group).
enum AppGroup {
    /// Apple team and app identifier, from `Config/*.xcconfig`.
    static let keychainGroup = Bundle.main.object(forInfoDictionaryKey: "FaenaKeychainGroup") as? String ?? ""
    private static let service = "com.horacioeps.faena.shared"

    private static func base(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: keychainGroup,
        ]
    }

    static func write(_ account: String, _ value: String?) {
        SecItemDelete(base(account) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var q = base(account)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }

    static func read(_ account: String) -> String? {
        var q = base(account)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static var serverURL: String? {
        get { read("serverURL") }
        set { write("serverURL", newValue) }
    }

    static func token() -> String? { read("token") }
    static func saveToken(_ token: String) { write("token", token) }

    static var eveningTag: String {
        get { read("eveningTag") ?? "tarde" }
        set { write("eveningTag", newValue) }
    }

    // MARK: - Offline queue of shared tasks (the app creates them when opened)

    private static var pending: [String] {
        get { read("pendientes").flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? [] }
        set { write("pendientes", newValue.isEmpty ? nil : String(data: (try? JSONEncoder().encode(newValue)) ?? Data(), encoding: .utf8)) }
    }

    static func enqueue(_ text: String) { pending.append(text) }

    static func takePending() -> [String] {
        let list = pending
        if !list.isEmpty { pending = [] }
        return list
    }

    // MARK: - Server

    private static func request(_ path: String, query: [URLQueryItem] = []) -> URLRequest? {
        guard let base = serverURL.flatMap(URL.init(string:)), let token = token() else { return nil }
        var comps = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var r = URLRequest(url: comps.url!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.timeoutInterval = 20
        return r
    }

    /// Creates a task on the server (it goes to today's daily note or the inbox note).
    static func createTask(_ text: String) async -> Bool {
        guard var r = request("tasks") else { return false }
        r.httpMethod = "POST"
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["text": text])
        guard let (_, resp) = try? await URLSession.shared.data(for: r) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 201
    }

    // MARK: - «Hoy» for the widget

    struct TodayItem: Hashable {
        var title: String
        var priority: String?
        var evening: Bool
        var overdue: Bool
    }

    private struct WireTask: Decodable {
        var status: String
        var text: String
        var tags: [String]
        var priority: String?
        var due: String?
        var scheduled: String?
        var start: String?
    }

    private struct WireList: Decodable {
        var today: String
        var tasks: [WireTask]
    }

    /// Fetches the open tasks and keeps those in Hoy (start, scheduled or due ≤ today), by priority.
    static func fetchToday() async -> [TodayItem]? {
        guard let r = request("tasks", query: [URLQueryItem(name: "status", value: "open")]),
              let (data, resp) = try? await URLSession.shared.data(for: r),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONDecoder().decode(WireList.self, from: data) else { return nil }
        let today = list.today
        let evening = eveningTag.lowercased()
        let rank = ["highest": 0, "high": 1, "medium": 2, "low": 3, "lowest": 4]
        return list.tasks
            .filter { t in [t.start, t.scheduled, t.due].contains { $0.map { $0 <= today } ?? false } }
            .map { t in
                TodayItem(title: cleanTitle(t.text), priority: t.priority,
                          evening: t.tags.contains { $0.lowercased() == evening },
                          overdue: t.due.map { $0 < today } ?? false)
            }
            .sorted { (rank[$0.priority ?? ""] ?? 9, $0.evening ? 1 : 0) < (rank[$1.priority ?? ""] ?? 9, $1.evening ? 1 : 0) }
    }

    /// Title without tags or link syntax.
    static func cleanTitle(_ text: String) -> String {
        var s = text
        s = s.replacingOccurrences(of: #"\[\[(?:[^\]|]*\|)?([^\]]+)\]\]"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(^|\s)#[\w/-]+"#, with: "", options: .regularExpression)
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? text : t
    }
}
