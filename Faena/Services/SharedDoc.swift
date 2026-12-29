import Foundation
import Observation

/// A small document that all the devices share (`/docs/<name>` on the server, outside the vault): the board's columns, the
/// day's plan. It shows at once what changes here and keeps a copy to open without a connection.
@MainActor @Observable
final class SharedDoc<Value: Codable & Equatable> {
    private(set) var value: Value
    @ObservationIgnored private let name: String
    @ObservationIgnored private var rev: Int?
    /// Changes the server doesn't have yet, in order: if another device saved first, they are made again on its version.
    @ObservationIgnored private var waiting: [(inout Value) -> Void] = []
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored var onError: ((Error) -> Void)?

    private var cacheKey: String { "doc." + name }

    init(_ name: String, _ empty: Value) {
        self.name = name
        value = UserDefaults.standard.data(forKey: "doc." + name).flatMap { try? JSONDecoder().decode(Value.self, from: $0) } ?? empty
    }

    /// Reads it again. With changes on their way, nothing: they will bring the latest version.
    func load() async {
        guard waiting.isEmpty, let api = APIClient.fromSettings() else { return }
        guard let d = try? await api.doc(name, as: Value.self), waiting.isEmpty else { return }
        rev = d.rev
        if let v = d.data, v != value { value = v; cache() }
    }

    func edit(_ change: @escaping (inout Value) -> Void) {
        change(&value)
        cache()
        waiting.append(change)
        guard sending == nil else { return }
        sending = Task { await send(); sending = nil }
    }

    private func send() async {
        guard let api = APIClient.fromSettings() else { waiting = []; return }
        var tries = 0
        while !waiting.isEmpty {
            let n = waiting.count
            do {
                if rev == nil {
                    let d = try await api.doc(name, as: Value.self)
                    rev = d.rev
                    if var v = d.data { for c in waiting { c(&v) }; value = v }
                }
                rev = try await api.saveDoc(name, value, rev: rev ?? 0)
                waiting.removeFirst(n)
                tries = 0
            } catch let e as APIError where e.status == 409 && tries < 3 {
                rev = nil   // another device was first: read it and repeat the changes on top
                tries += 1
            } catch {
                tries += 1
                if (error as? APIError)?.isPermanent == true || tries > 5 {
                    waiting = []
                    rev = nil
                    onError?(error)
                    return
                }
                try? await Task.sleep(for: .seconds(Double(tries * 4)))
            }
        }
        cache()
    }

    private func cache() {
        if let d = try? JSONEncoder().encode(value) { UserDefaults.standard.set(d, forKey: cacheKey) }
    }
}

/// A task as a document remembers it: its id changes when its text does, so its note and text go too.
struct TaskRef: Codable, Hashable, Identifiable {
    var id: String
    var match: String
    var title: String

    init(_ t: TaskItem) {
        id = t.id
        match = TaskSummary.match(for: t)
        title = t.title
    }
}

extension TaskStore {
    func task(_ r: TaskRef) -> TaskItem? {
        task(id: r.id) ?? tasks.first { TaskSummary.match(for: $0) == r.match }
    }
}
