import Foundation

struct APIError: LocalizedError {
    var status: Int
    var message: String
    var code: String?
    var errorDescription: String? { message }

    /// The task is no longer as we saw it: a reload is needed, retrying won't help.
    var isPermanent: Bool { [400, 403, 409, 422].contains(status) }
}

/// Client for the Faena server API (server/faena_server.py).
struct APIClient {
    var baseURL: URL
    var token: String

    static func fromSettings() -> APIClient? {
        guard AppSettings.isConfigured, let url = URL(string: AppSettings.serverURL) else { return nil }
        return APIClient(baseURL: url, token: AppSettings.token)
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    private func request(_ path: String, method: String = "GET", body: Data? = nil, query: [URLQueryItem] = []) -> URLRequest {
        var comps = URLComponents(url: baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var r = URLRequest(url: comps.url!)
        r.httpMethod = method
        r.httpBody = body
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(AppLanguage.isEnglish ? "en" : "es", forHTTPHeaderField: "X-Faena-Language")   // for the error messages
        return r
    }

    private func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, resp) = try await Self.session.data(for: r)
        let http = resp as! HTTPURLResponse
        guard (200..<300).contains(http.statusCode) || http.statusCode == 304 else {
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw APIError(status: http.statusCode, message: obj?["error"] as? String ?? "Error \(http.statusCode)", code: obj?["code"] as? String)
        }
        return (data, http)
    }

    /// A cover image (JPEG) from `GET /covers/<fichero>`.
    func cover(_ file: String) async throws -> Data {
        try await send(request("covers/" + file)).0
    }

    /// Removes all covers (or puts them back). The images stay on the server.
    func removeCovers(restore: Bool = false) async throws {
        _ = try await send(request(restore ? "covers/restore" : "covers/remove", method: "POST", body: Data("{}".utf8)))
    }

    func health() async throws {
        _ = try await send(request("health"))
        _ = try await send(request("tasks", query: [URLQueryItem(name: "status", value: "none")]))
    }

    /// `nil` if there are no changes since the given `etag`.
    func tasks(status: String = "open", doneSince: String? = nil, etag: String? = nil) async throws -> (TaskList, String?)? {
        var q = [URLQueryItem(name: "status", value: status)]
        if let doneSince { q.append(URLQueryItem(name: "done_since", value: doneSince)) }
        var r = request("tasks", query: q)
        if let etag { r.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, http) = try await send(r)
        if http.statusCode == 304 { return nil }
        return (try JSONDecoder().decode(TaskList.self, from: data), http.value(forHTTPHeaderField: "ETag"))
    }

    func update(_ t: TaskItem, _ changes: TaskChanges) async throws -> TaskItem {
        try await update(t, changesJSON: JSONEncoder().encode(changes))
    }

    /// Version with the changes already serialized (used by the pending queue).
    func update(_ t: TaskItem, changesJSON: Data) async throws -> TaskItem {
        let obj: [String: Any] = [
            "path": t.path, "line": t.line, "raw": t.raw,
            "changes": try JSONSerialization.jsonObject(with: changesJSON),
        ]
        let body = try JSONSerialization.data(withJSONObject: obj)
        let (data, _) = try await send(request("tasks/\(t.id)", method: "PATCH", body: body))
        return try JSONDecoder().decode(TaskItem.self, from: data)
    }

    /// Moves the task (with notes and subtasks) to `dest`, above `before` or to the end of the note.
    func move(_ t: TaskItem, to dest: String, before: TaskItem?) async throws -> TaskItem {
        var obj: [String: Any] = ["path": t.path, "line": t.line, "raw": t.raw, "dest": dest]
        if let before { obj["before"] = ["line": before.line, "raw": before.raw] }
        let body = try JSONSerialization.data(withJSONObject: obj)
        let (data, _) = try await send(request("tasks/move", method: "POST", body: body))
        return try JSONDecoder().decode(TaskItem.self, from: data)
    }

    struct BulkResult: Decodable {
        struct Failure: Decodable { var raw: String?; var error: String }
        var tasks: [TaskItem]
        var errors: [Failure]
    }

    func bulk(_ tasks: [TaskItem], _ changes: TaskChanges) async throws -> BulkResult {
        let obj: [String: Any] = [
            "tasks": tasks.map { ["path": $0.path, "line": $0.line, "raw": $0.raw] },
            "changes": try JSONSerialization.jsonObject(with: JSONEncoder().encode(changes)),
        ]
        let body = try JSONSerialization.data(withJSONObject: obj)
        let (data, _) = try await send(request("tasks/bulk", method: "POST", body: body))
        return try JSONDecoder().decode(BulkResult.self, from: data)
    }

    /// What waits for what, and dates (`start`, `due`): the server writes all of it or nothing.
    func plan(_ items: [[String: Any]]) async throws -> [TaskItem] {
        struct Saved: Decodable { var tasks: [TaskItem] }
        let body = try JSONSerialization.data(withJSONObject: ["items": items])
        let (data, _) = try await send(request("tasks/plan", method: "POST", body: body))
        return try JSONDecoder().decode(Saved.self, from: data).tasks
    }

    // MARK: - Delete and trash

    /// Removes the task line and its notes from the note (and its subtasks if `subtasks`). Without `subtasks`, if the
    /// task has subtasks the server replies 422 with code «subtasks».
    func delete(_ t: TaskItem, subtasks: Bool) async throws -> TrashEntry {
        let obj: [String: Any] = ["path": t.path, "line": t.line, "raw": t.raw, "subtasks": subtasks]
        let body = try JSONSerialization.data(withJSONObject: obj)
        let (data, _) = try await send(request("tasks/delete", method: "POST", body: body))
        return try JSONDecoder().decode(TrashEntry.self, from: data)
    }

    private struct TrashList: Decodable { var items: [TrashEntry] }

    func trash() async throws -> [TrashEntry] {
        let (data, _) = try await send(request("trash"))
        return try JSONDecoder().decode(TrashList.self, from: data).items
    }

    /// `nil` if what was restored was a text block (from a daily note), not a task.
    func restore(_ entry: TrashEntry) async throws -> TaskItem? {
        let body = try JSONSerialization.data(withJSONObject: ["id": entry.id])
        let (data, _) = try await send(request("trash/restore", method: "POST", body: body))
        return try? JSONDecoder().decode(TaskItem.self, from: data)
    }

    // MARK: - Daily notes

    struct DailyList: Decodable {
        var notes: [DailyNote]
        var snoozed: [SnoozedBlock]?
        /// `GET /diary` only: the note that tasks taken from it go to.
        var done: String?
    }

    /// The «Investigación diaria» note, by blocks.
    func diary() async throws -> DailyList {
        let (data, _) = try await send(request("diary"))
        return try JSONDecoder().decode(DailyList.self, from: data)
    }

    func daily(days: Int = 14) async throws -> DailyList {
        let (data, _) = try await send(request("daily", query: [URLQueryItem(name: "days", value: String(days))]))
        return try JSONDecoder().decode(DailyList.self, from: data)
    }

    func unsnooze(_ id: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["id": id, "op": "unsnooze"])
        _ = try await send(request("daily/block", method: "POST", body: body))
    }

    func saveScores(_ scores: [String: BlockScore]) async throws {
        let obj = scores.mapValues { ["el": $0.el, "why": $0.why] as [String: Any] }
        let body = try JSONSerialization.data(withJSONObject: ["scores": obj])
        _ = try await send(request("daily/scores", method: "POST", body: body))
    }

    struct NotificationList: Decodable { var notifications: [FaenaNotification] }

    func notifications() async throws -> [FaenaNotification] {
        let (data, _) = try await send(request("notifications"))
        return try JSONDecoder().decode(NotificationList.self, from: data).notifications
    }

    /// Subgroups of an alert's proposed tasks: position → subgroup.
    func groupNotification(_ id: String, _ subs: [Int: String]) async throws -> FaenaNotification {
        let s = Dictionary(uniqueKeysWithValues: subs.map { (String($0.key), $0.value) })
        let body = try JSONSerialization.data(withJSONObject: ["id": id, "s": s] as [String: Any])
        let (data, _) = try await send(request("notifications/groups", method: "POST", body: body))
        return try JSONDecoder().decode(FaenaNotification.self, from: data)
    }

    /// The original text around each proposed task: position → text.
    func notificationContext(_ id: String) async throws -> [String: String] {
        struct Reply: Decodable { var items: [String: String] }
        let (data, _) = try await send(request("notifications/context", query: [URLQueryItem(name: "id", value: id)]))
        return try JSONDecoder().decode(Reply.self, from: data).items
    }

    struct Resolved: Decodable {
        struct Done: Decodable { var made: Int; var dropped: Int }
        var done: Done
    }

    /// Creates the chosen tasks from an alert (or dismisses it, with empty `tasks`).
    func resolveNotification(_ id: String, tasks: [String], notes: [String]) async throws -> Resolved {
        let body = try JSONSerialization.data(withJSONObject: ["id": id, "tasks": tasks, "notes": notes] as [String: Any])
        let (data, _) = try await send(request("notifications/resolve", method: "POST", body: body))
        return try JSONDecoder().decode(Resolved.self, from: data)
    }

    /// EL for tasks that don't have it in the note: saved on the server (el.json), not in the vault.
    func saveTaskScores(_ scores: [String: BlockScore], by: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "by": by, "scores": scores.mapValues { ["el": $0.el, "why": $0.why] as [String: Any] }])
        _ = try await send(request("tasks/el", method: "POST", body: body))
    }

    /// Task classes (Today tabs and related tasks): the server's clases.json.
    func saveClasses(_ items: [String: TaskClass], by: String) async throws {
        struct Body: Encodable { var by: String; var items: [String: TaskClass] }
        _ = try await send(request("tasks/class", method: "POST", body: try JSONEncoder().encode(Body(by: by, items: items))))
    }

    func projects() async throws -> ProjectPrefs {
        try JSONDecoder().decode(ProjectPrefs.self, from: try await send(request("projects")).0)
    }

    /// Only the fields given change. An empty name goes back to the note's.
    func setProject(_ path: String, pinned: Bool?, hidden: Bool?, name: String?) async throws -> ProjectPrefs {
        var b: [String: Any] = ["path": path]
        if let pinned { b["pinned"] = pinned }
        if let hidden { b["hidden"] = hidden }
        if let name { b["name"] = name }
        let (data, _) = try await send(request("projects", method: "POST", body: try JSONSerialization.data(withJSONObject: b)))
        return try JSONDecoder().decode(ProjectPrefs.self, from: data)
    }

    /// Loose task id → note of its project (empty = none).
    func saveTaskProjects(_ items: [String: String], by: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["items": items, "by": by])
        _ = try await send(request("tasks/project", method: "POST", body: body))
    }

    /// Board columns: task id → column and the status it was chosen for.
    func saveColumn(_ id: String, column: String, status: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["items": [id: ["column": column, "status": status]]])
        _ = try await send(request("tasks/board", method: "POST", body: body))
    }

    /// Documents shared by the devices (`SharedDoc`).
    struct Doc<T: Decodable>: Decodable { var data: T?; var rev: Int }
    private struct DocBody<T: Encodable>: Encodable { var data: T; var rev: Int }
    private struct DocSaved: Decodable { var rev: Int }

    func doc<T: Decodable>(_ name: String, as: T.Type) async throws -> Doc<T> {
        try JSONDecoder().decode(Doc<T>.self, from: try await send(request("docs/" + name)).0)
    }

    /// Returns the new revision; 409 if another device saved after `rev`.
    func saveDoc<T: Encodable>(_ name: String, _ value: T, rev: Int) async throws -> Int {
        let (data, _) = try await send(request("docs/" + name, method: "PUT", body: try JSONEncoder().encode(DocBody(data: value, rev: rev))))
        return try JSONDecoder().decode(DocSaved.self, from: data).rev
    }

    /// Classes of the note blocks: the server's bloques.json.
    func saveBlockClasses(_ items: [String: TaskClass]) async throws {
        struct Body: Encodable { var items: [String: TaskClass] }
        _ = try await send(request("daily/class", method: "POST", body: try JSONEncoder().encode(Body(items: items))))
    }

    // MARK: - Task summaries (outside the vault, in the server's resumenes.json)

    private struct SummaryList: Decodable { var items: [String: TaskSummary] }

    func summaries() async throws -> [String: TaskSummary] {
        let (data, _) = try await send(request("summaries"))
        return try JSONDecoder().decode(SummaryList.self, from: data).items
    }

    func saveSummary(id: String, text: String, path: String, match: String, by: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["id": id, "text": text, "path": path, "match": match, "by": by])
        _ = try await send(request("summaries", method: "POST", body: body))
    }

    /// `restore`: puts back the last summary removed from that task.
    func removeSummary(id: String, restore: Bool = false) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["id": id])
        _ = try await send(request(restore ? "summaries/restore" : "summaries/remove", method: "POST", body: body))
    }

    func bookmarks() async throws -> DailyList {
        let (data, _) = try await send(request("bookmarks"))
        return try JSONDecoder().decode(DailyList.self, from: data)
    }

    struct BlockResult: Decodable {
        var op: String
        var task: TaskItem?
        var trash: TrashEntry?
        var dest: String?
    }

    /// `op`: edit (with `text`), task, delete or move (with the destination from `BlockTarget.payload`).
    func blockOp(_ b: DailyBlock, op: String, extra: [String: Any] = [:]) async throws -> BlockResult {
        var obj: [String: Any] = ["id": b.id, "path": b.path, "line": b.line, "lines": b.lines, "op": op]
        obj.merge(extra) { _, new in new }
        let body = try JSONSerialization.data(withJSONObject: obj)
        let (data, _) = try await send(request("daily/block", method: "POST", body: body))
        return try JSONDecoder().decode(BlockResult.self, from: data)
    }

    private struct HeadingList: Decodable { var headings: [NoteHeading] }

    private struct NoteText: Decodable { var text: String }

    /// Full text of a note (`GET /note`), to show a task's context.
    func noteText(_ path: String) async throws -> String {
        let (data, _) = try await send(request("note", query: [URLQueryItem(name: "path", value: path)]))
        return try JSONDecoder().decode(NoteText.self, from: data).text
    }

    func headings(_ path: String) async throws -> [NoteHeading] {
        let (data, _) = try await send(request("headings", query: [URLQueryItem(name: "path", value: path)]))
        return try JSONDecoder().decode(HeadingList.self, from: data).headings
    }

    // MARK: - Areas and projects

    func structure() async throws -> Structure {
        let (data, _) = try await send(request("structure"))
        return try JSONDecoder().decode(Structure.self, from: data)
    }

    /// Saves the tree. `mtime` is the note's value when it was read: if it changed in Obsidian, the server returns 409.
    func saveStructure(_ items: [StructureNode], mtime: Double?) async throws -> Structure {
        let obj: [String: Any] = ["items": items.map(\.payload), "mtime": mtime ?? NSNull()]
        let body = try JSONSerialization.data(withJSONObject: obj)
        let (data, _) = try await send(request("structure", method: "PUT", body: body))
        return try JSONDecoder().decode(Structure.self, from: data)
    }

    struct NoteList: Decodable { var notes: [String]; var folders: [String] }

    func notes() async throws -> NoteList {
        let (data, _) = try await send(request("notes"))
        return try JSONDecoder().decode(NoteList.self, from: data)
    }

    func create(text: String, start: String?, due: String?, priority: Priority?, path: String? = nil) async throws -> TaskItem {
        var obj: [String: Any] = ["text": text]
        if let path { obj["path"] = path }
        if let start { obj["start"] = start }
        if let due { obj["due"] = due }
        if let priority { obj["priority"] = priority.rawValue }
        let body = try JSONSerialization.data(withJSONObject: obj)
        let (data, _) = try await send(request("tasks", method: "POST", body: body))
        return try JSONDecoder().decode(TaskItem.self, from: data)
    }
}
