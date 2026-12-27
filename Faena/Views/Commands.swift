import SwiftUI

/// What the «Tarea» menu shortcuts can do with the selected (or open) task.
struct TaskActions {
    var task: TaskItem?
    var store: TaskStore
    var expand: () -> Void
    var move: () -> Void
    var calendar: () -> Void
    var snooze: () -> Void = {}
    var findAll: () -> Void
    var newTask: () -> Void
}

extension FocusedValues {
    @Entry var taskActions: TaskActions?
}

/// «Tarea» menu with the Things shortcuts.
struct TaskCommands: Commands {
    @FocusedValue(\.taskActions) private var actions

    var body: some Commands {
        CommandMenu("Tarea") {
            let t = actions?.task
            let store = actions?.store
            Button("Nueva tarea (también Espacio)") { actions?.newTask() }
                .keyboardShortcut("n")
                .disabled(actions == nil)
            Divider()
            Button(t?.isOpen == false ? "Reabrir" : "Completar") { if let t { store?.toggleComplete(t) } }
                .keyboardShortcut("k")
                .disabled(t == nil)
            Divider()
            Button("Hoy") { if let t { store?.setWhen(t, Day.today) } }
                .keyboardShortcut("t")
                .disabled(t == nil)
            Button("Esta tarde") { if let t { store?.setEvening(t) } }
                .keyboardShortcut("e")
                .disabled(t == nil)
            Button("En cualquier momento") { if let t { store?.setAnytime(t) } }
                .keyboardShortcut("r")
                .disabled(t == nil)
            Button("Algún día") { if let t { store?.setSomeday(t, true) } }
                .keyboardShortcut("o")
                .disabled(t == nil)
            Button("Cuándo… / Abrir la tarjeta") { actions?.expand() }
                .keyboardShortcut("s")
                .disabled(t == nil)
            Button("Posponer… (también B)") { actions?.snooze() }
                .keyboardShortcut("b")
                .disabled(t == nil)
            Button("Mover a…") { actions?.move() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(t == nil)
            Button("Añadir a Calendario…") { actions?.calendar() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(t == nil)
            Divider()
            Button("Borrar de la nota…") { if let t { store?.deleteRequest = t } }
                .keyboardShortcut(.delete, modifiers: [.command, .option])
                .disabled(t == nil)
            Button("Papelera…") { store?.showingTrash = true }
                .disabled(actions == nil)
            Divider()
            Button("Abrir en Obsidian") {
                if let t { NSWorkspaceOpener.open(ObsidianLink.url(for: t)) }
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(t == nil)
            Divider()
            Button("Buscar en todo") { actions?.findAll() }
                .keyboardShortcut("f")
                .disabled(actions == nil)
        }
    }
}

enum NSWorkspaceOpener {
    static func open(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }
}
