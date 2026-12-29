import Foundation
import UserNotifications

/// The plan of the day: what to do, in which order and with how much time at most. The same on every device.
struct DayPlan: Codable, Equatable {
    struct Item: Codable, Hashable, Identifiable {
        var ref: TaskRef
        var minutes: Int
        var id: String { ref.id }
    }

    /// The task being done now. `ends`: when its time is up; `left`: seconds left, if paused.
    struct Running: Codable, Equatable {
        var id: String
        var ends: Double?
        var left: Double?

        func remaining(_ now: Date) -> Double { left ?? (ends ?? 0) - now.timeIntervalSince1970 }
        var paused: Bool { left != nil }
    }

    var date = ""
    var items: [Item] = []
    var running: Running?
    /// Moved to tomorrow, when they are offered again.
    var next: [Item]?

    static let choices = [10, 15, 25, 30, 45, 60, 90, 120, 180]

    static func duration(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) min" : minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// Before anyone says otherwise, by the effort the AI gave it.
    static func minutes(for t: TaskItem) -> Int {
        switch t.cls?.effort {
        case "rapida": 15
        case "sesion": 60
        case "dias": 90
        default: 30
        }
    }
}

extension TaskStore {
    /// Today's items; another day's don't count.
    var dayItems: [DayPlan.Item] { day.value.date == today ? day.value.items : [] }
    var dayRunning: DayPlan.Running? { day.value.date == today ? day.value.running : nil }

    /// Finished, or no longer in the notes.
    func isDone(_ i: DayPlan.Item) -> Bool { !(task(i.ref)?.isOpen ?? false) }

    /// What was left undone in the last plan, if it's from another day.
    var dayLeftovers: [DayPlan.Item] {
        day.value.date == today ? [] : (day.value.items + (day.value.next ?? [])).filter { !isDone($0) }
    }

    func editDay(_ change: @escaping (inout DayPlan) -> Void) {
        let today = today
        day.edit { d in
            if d.date != today { d = DayPlan(date: today) }
            change(&d)
        }
    }

    func addToDay(_ list: [TaskItem]) {
        let new = list.filter(\.isOpen).map { DayPlan.Item(ref: TaskRef($0), minutes: DayPlan.minutes(for: $0)) }
        editDay { d in for i in new where !d.items.contains(where: { $0.id == i.id || $0.ref.match == i.ref.match }) { d.items.append(i) } }
        toast = tr("Añadida al plan del día.")
    }

    func bringLeftovers() {
        let left = dayLeftovers
        editDay { d in d.items = left + d.items.filter { i in !left.contains { $0.id == i.id } } }
    }

    // MARK: - Doing it

    func runDay(_ i: DayPlan.Item?) {
        let next = i.map { DayPlan.Running(id: $0.id, ends: Date().timeIntervalSince1970 + Double($0.minutes * 60)) }
        editDay { $0.running = next }
        announceEnd(next)
    }

    /// The first one still to be done after `id`, and otherwise the first one of all.
    func nextInDay(after id: String? = nil) -> DayPlan.Item? {
        let left = dayItems.filter { !isDone($0) && $0.id != id }
        guard let id, let at = dayItems.firstIndex(where: { $0.id == id }) else { return left.first }
        return dayItems[at...].first { i in left.contains { $0.id == i.id } } ?? left.first
    }

    func finishRunning() {
        guard let r = dayRunning, let i = dayItems.first(where: { $0.id == r.id }) else { return }
        let next = nextInDay(after: r.id)
        if let t = task(i.ref), t.isOpen {
            if t.isRecurring { toggleComplete(t); return }   // it says why it can't be done from here
            toggleComplete(t)
        }
        runDay(next)
        if next == nil { toast = tr("Has terminado el plan del día.") }
    }

    func pauseDay() {
        guard var r = dayRunning else { return }
        let now = Date()
        r = r.paused ? .init(id: r.id, ends: now.timeIntervalSince1970 + r.remaining(now)) : .init(id: r.id, left: r.remaining(now))
        let new = r
        editDay { $0.running = new }
        announceEnd(new)
    }

    /// More time for the current one: from now, if its time was already up.
    func extendDay(_ minutes: Int) {
        guard var r = dayRunning else { return }
        let now = Date(), left = max(0, r.remaining(now)) + Double(minutes * 60)
        if r.paused { r.left = left } else { r.ends = now.timeIntervalSince1970 + left }
        let new = r
        editDay { $0.running = new }
        announceEnd(new)
    }

    /// Notice when the time is up, on the device where it was started.
    private func announceEnd(_ r: DayPlan.Running?) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["FAENA_SERVER"] != nil { return }
        #endif
        let title = r.flatMap { r in dayItems.first { $0.id == r.id } }.map { task($0.ref)?.title ?? $0.ref.title } ?? ""
        Task {
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: ["plan.fin"])
            guard let r, !r.paused, r.remaining(Date()) > 1 else { return }
            if await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            let c = UNMutableNotificationContent()
            c.title = tr("Se acabó el tiempo")
            c.body = title
            c.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "plan.fin", content: c,
                                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: r.remaining(Date()), repeats: false)))
        }
    }

    // MARK: - Proposed by the AI

    /// Chooses from Hoy what fits in `hours`, orders it and gives each one a time.
    func proposeDay(hours: Int) async {
        guard !planningDay else { return }
        planningDay = true
        defer { planningDay = false }
        let list = Array(items(in: .today, filtered: false).filter(\.isOpen)
            .sorted { ($0.priority?.rank ?? 2, $0.el ?? 50) < ($1.priority?.rank ?? 2, $1.el ?? 50) }.prefix(AIRunner.onDevice ? 20 : 80))
        guard !list.isEmpty else { message = tr("No hay tareas en Hoy."); return }
        do {
            let raw = try AIRunner.decode(DayPlanner.Raw.self, try await AIRunner.ask(
                DayPlanner.prompt(list, hours: hours, today: today) { summary(for: $0)?.text }, system: DayPlanner.system))
            let new = DayPlanner.parse(raw, list)
            guard !new.isEmpty else { throw AIClusterer.Failure(message: tr("La IA no devolvió una respuesta que se pueda leer. Prueba otra vez.")) }
            // What was already in the plan stays first.
            editDay { d in for i in new where !d.items.contains(where: { $0.id == i.id }) { d.items.append(i) } }
        } catch {
            message = error.localizedDescription
        }
    }
}

enum DayPlanner {
    static var system: String { """
    Preparas el plan de un día de trabajo realista. \(AIRunner.profile) Respondes solo con JSON válido, sin texto alrededor.
    """ }

    struct Raw: Decodable {
        struct Item: Decodable { var n: Int; var min: Int? }
        var plan: [Item]
    }

    static func prompt(_ tasks: [TaskItem], hours: Int, today: String, phrase: (TaskItem) -> String?) -> String {
        let lines = tasks.enumerated().map { i, t -> String in
            var s = "\(i + 1). \((phrase(t) ?? t.textWithoutEL).prefix(AIRunner.onDevice ? 70 : 160))"
            if let p = t.priority { s += " [\(p.label)]" }
            if let d = t.due { s += " [límite \(d)]" }
            if let e = t.cls?.effort { s += " [esfuerzo: \(e)]" }
            if t.isFirstHour { s += " [primera hora]" }
            return s
        }
        return """
        Hoy es \(today). Elige las tareas que caben en \(hours) horas y ponlas en el orden en que conviene hacerlas.

        Reglas:
        - Primero lo que vence y lo que más cabeza pide; lo rápido, junto.
        - A cada una, un tiempo máximo en minutos, de 10 a 120. Si es de varios días, solo un primer paso de 60 o 90.
        - La suma no pasa de \(hours * 60) minutos. Mejor pocas y posibles.

        TAREAS:
        \(lines.joined(separator: "\n"))

        Responde con este JSON: {"plan":[{"n":3,"min":45}]}
        """
    }

    static func parse(_ raw: Raw, _ tasks: [TaskItem]) -> [DayPlan.Item] {
        var seen = Set<Int>()
        return raw.plan.compactMap { it in
            guard tasks.indices.contains(it.n - 1), seen.insert(it.n).inserted else { return nil }
            let t = tasks[it.n - 1]
            return .init(ref: TaskRef(t), minutes: min(180, max(5, it.min ?? DayPlan.minutes(for: t))))
        }
    }
}
