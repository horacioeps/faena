import Foundation
import Observation

/// Nothing is hidden in this copy.
@MainActor enum WorkView {
    static func hides(_ t: TaskItem) -> Bool { false }
    static func hides(path: String?) -> Bool { false }
    static func hides(_ b: DailyBlock) -> Bool { false }
}

extension TaskStore {
    /// The tasks that can be shown. What works on its own (the AI, the reminders) goes through `tasks`, which has them all.
    var visible: [TaskItem] { tasks.filter { !WorkView.hides($0) } }
}
