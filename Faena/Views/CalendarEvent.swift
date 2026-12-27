import EventKit
import SwiftUI

/// Crear un evento de Calendario (iCal) a partir de una tarea.
enum TaskCalendar {
    static let store = EKEventStore()

    static func access() async -> Bool {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .writeOnly: return true
        case .notDetermined: return (try? await store.requestFullAccessToEvents()) ?? false
        default: return false
        }
    }

    static var calendars: [EKCalendar] {
        store.calendars(for: .event).filter(\.allowsContentModifications).sorted { $0.title < $1.title }
    }

    static func add(title: String, start: Date, minutes: Int, allDay: Bool, calendar: EKCalendar?,
                    alertMinutes: Int?, task: TaskItem) throws {
        let e = EKEvent(eventStore: store)
        e.title = title
        e.isAllDay = allDay
        e.startDate = start
        e.endDate = allDay ? start : start.addingTimeInterval(Double(minutes) * 60)
        e.calendar = calendar ?? store.defaultCalendarForNewEvents
        e.url = ObsidianLink.url(for: task)
        var notes = "Tarea de Faena · nota de Obsidian: \(task.note)"
        if let n = task.notes, !n.isEmpty { notes += "\n\n" + n }
        e.notes = notes
        if let alertMinutes { e.addAlarm(EKAlarm(relativeOffset: -Double(alertMinutes) * 60)) }
        try store.save(e, span: .thisEvent)
    }
}

/// Hoja para poner la tarea en Calendario (iCal): día, hora, duración, calendario y aviso.
struct CalendarEventSheet: View {
    let task: TaskItem
    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var start = Date()
    @State private var minutes = 30
    @State private var allDay = false
    @State private var calendarID = ""
    @State private var alert = 10
    @State private var setStart = false
    @State private var calendars: [EKCalendar] = []
    @State private var denied = false
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                if denied {
                    Text("Faena no tiene permiso para Calendario. Dalo en Ajustes del Sistema → Privacidad → Calendarios.")
                        .foregroundStyle(.red)
                }
                TextField("Título", text: $title)
                Toggle("Todo el día", isOn: $allDay)
                DatePicker("Empieza", selection: $start, displayedComponents: allDay ? [.date] : [.date, .hourAndMinute])
                    .environment(\.locale, Locale(identifier: "es_ES"))
                if !allDay {
                    Picker("Duración", selection: $minutes) {
                        ForEach([15, 30, 45, 60, 90, 120, 180], id: \.self) { m in
                            Text(m < 60 ? "\(m) min" : m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60)").tag(m)
                        }
                    }
                }
                Picker("Calendario", selection: $calendarID) {
                    ForEach(calendars, id: \.calendarIdentifier) { c in
                        Label { Text(c.title) } icon: { Image(systemName: "circle.fill").foregroundStyle(Color(cgColor: c.cgColor)) }
                            .tag(c.calendarIdentifier)
                    }
                }
                Picker("Aviso", selection: $alert) {
                    Text("Sin aviso").tag(-1)
                    Text("A la hora").tag(0)
                    Text("5 min antes").tag(5)
                    Text("10 min antes").tag(10)
                    Text("30 min antes").tag(30)
                    Text("1 h antes").tag(60)
                }
                Toggle("Poner también la fecha de inicio de la tarea en ese día", isOn: $setStart)
                Text("El evento lleva un enlace a la nota de Obsidian de la tarea.").font(.footnote).foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .navigationTitle("Añadir a Calendario")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Añadir") { save() }
                        .disabled(saving || denied || title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .task {
                title = task.title
                start = Self.defaultStart(task)
                guard await TaskCalendar.access() else { denied = true; return }
                calendars = TaskCalendar.calendars
                let def = TaskCalendar.store.defaultCalendarForNewEvents?.calendarIdentifier
                calendarID = AppSettings.lastCalendarID.flatMap { id in calendars.first { $0.calendarIdentifier == id }?.calendarIdentifier }
                    ?? def ?? calendars.first?.calendarIdentifier ?? ""
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 460)
        #endif
    }

    /// El día de la tarea (o hoy) a la siguiente media hora en punto; otro día, a las 9:00.
    static func defaultStart(_ t: TaskItem) -> Date {
        let cal = Calendar.current
        let now = Date()
        if let d = t.whenDate.flatMap(Day.date), d > cal.startOfDay(for: now), !cal.isDateInToday(d) {
            return cal.date(bySettingHour: 9, minute: 0, second: 0, of: d)!
        }
        var c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        let m = c.minute ?? 0
        c.minute = m < 30 ? 30 : 0
        if m >= 30 { c.hour = (c.hour ?? 0) + 1 }
        c.second = 0
        return cal.date(from: c) ?? now
    }

    private func save() {
        saving = true
        let cal = calendars.first { $0.calendarIdentifier == calendarID }
        do {
            try TaskCalendar.add(title: title, start: start, minutes: minutes, allDay: allDay, calendar: cal,
                                 alertMinutes: alert >= 0 ? alert : nil, task: task)
            AppSettings.lastCalendarID = calendarID
            if setStart { store.setWhen(task, Day.string(start)) }
            let fmt = start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute().locale(Locale(identifier: "es_ES")))
            store.toast = "Añadida a Calendario: \(allDay ? Day.label(Day.string(start)) : fmt)"
            dismiss()
        } catch {
            store.message = "No se pudo crear el evento: \(error.localizedDescription)"
            saving = false
        }
    }
}
