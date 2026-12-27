import EventKit
import SwiftUI

/// The day's calendar events, for the box at the top of «Hoy» (as in Things).
@MainActor @Observable
final class CalendarService {
    struct Event: Identifiable {
        var id: String
        var title: String
        var time: String?      // nil = all day
        var color: Color
    }

    private(set) var events: [Event] = []
    private(set) var denied = false
    private let store = EKEventStore()

    func load(day: Date = Date()) async {
        guard AppSettings.showCalendar else { events = []; return }
        let status = EKEventStore.authorizationStatus(for: .event)
        if status == .notDetermined {
            let granted = (try? await store.requestFullAccessToEvents()) ?? false
            if !granted { denied = true; return }
        } else if status != .fullAccess {
            denied = true
            return
        }
        denied = false
        let start = Calendar.current.startOfDay(for: day)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start)!
        let found = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
        let fmt = Date.FormatStyle(date: .omitted, time: .shortened).locale(Locale(identifier: "es_ES"))
        events = found
            .sorted { ($0.isAllDay ? 0 : 1, $0.startDate) < ($1.isAllDay ? 0 : 1, $1.startDate) }
            .map { e in
                Event(id: e.eventIdentifier ?? UUID().uuidString, title: e.title ?? "",
                      time: e.isAllDay ? nil : e.startDate.formatted(fmt),
                      color: Color(cgColor: e.calendar.cgColor))
            }
    }
}
