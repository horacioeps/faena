import Foundation

/// The order the AI proposes for a project, while the user looks at it.
struct PlanProposal: Equatable {
    var project: String
    var idea: TreeIdea
    /// Links taken off.
    var off: Set<String> = []
    var writesDates = false
    /// Tasks that didn't fit in the question.
    var left = 0

    var links: [TreeIdea.Link] { idea.links.filter { !off.contains($0.id) } }
}

/// What changes in a task: those it will wait for, the 🆔 it no longer waits for, and dates.
struct PlanChange {
    var task: TaskItem
    var add: [TaskItem] = []
    var remove: [String] = []
    var start: String?
    var due: String?

    /// `latest`: the task as it is now, with the line the server knows.
    func json(_ latest: (TaskItem) -> TaskItem) -> [String: Any] {
        func ref(_ t: TaskItem) -> [String: Any] { let t = latest(t); return ["path": t.path, "line": t.line, "raw": t.raw] }
        var d = ref(task)
        if !add.isEmpty { d["add"] = add.map(ref) }
        if !remove.isEmpty { d["remove"] = remove }
        if let start { d["start"] = start }
        if let due { d["due"] = due }
        return d
    }
}
