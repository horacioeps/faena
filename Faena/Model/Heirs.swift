import Foundation

/// A task's id comes from its note and its text. If the line changes outside the app (in Obsidian, or Claude does it), the task
/// comes back with another id: this finds which one it is now, so the selection, the open card and its chat follow it.
enum Heirs {
    /// Old id → the task it is now. Only the clear cases: one that has simply been deleted has no heir.
    static func find(old: [TaskItem], new: [TaskItem]) -> [(old: String, new: TaskItem)] {
        let now = Set(new.map(\.id)), before = Set(old.map(\.id))
        let lost = old.filter { !now.contains($0.id) && !$0.isRecurring }
        var fresh = new.filter { !before.contains($0.id) }
        guard !lost.isEmpty, !fresh.isEmpty, lost.count <= 200, fresh.count <= 200 else { return [] }
        var out: [(old: String, new: TaskItem)] = []
        for t in lost {
            let words = Self.words(t.text)
            let best = fresh.enumerated().map { (at: $0.offset, score: score(t, words, $0.element)) }.max { $0.score < $1.score }
            guard let best, best.score >= 0.5 else { continue }
            out.append((t.id, fresh.remove(at: best.at)))
        }
        return out
    }

    /// From 0 to 1: how much of the text is the same. In another note only the same text counts; on the same line, less is enough.
    private static func score(_ a: TaskItem, _ words: Set<String>, _ b: TaskItem) -> Double {
        if a.text == b.text { return a.path == b.path ? 1 : 0.95 }
        guard a.path == b.path, !words.isEmpty else { return 0 }
        let other = Self.words(b.text)
        // A text that has only grown or shrunk keeps the shorter one inside the longer one.
        let same = Double(words.intersection(other).count)
        let part = same / Double(max(1, min(words.count, other.count))), whole = same / Double(max(1, words.union(other).count))
        return min(0.9, (part + whole) / 2 + (a.line == b.line ? 0.15 : 0))
    }

    private static func words(_ s: String) -> Set<String> {
        Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 || $0.first!.isNumber })
    }
}
