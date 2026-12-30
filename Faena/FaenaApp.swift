import SwiftUI

@main
struct FaenaApp: App {
    @State private var store = TaskStore()
    #if os(macOS)
    @NSApplicationDelegateAdaptor(QuickEntry.self) private var quickEntry
    #endif
    @AppStorage(FontScale.key) private var fontScale = 1.0

    var body: some Scene {
        #if os(macOS)
        WindowGroup {
            RootView()
                .environment(store)
                .onAppear {
                    quickEntry.store = store
                    Explainer.shared.start()
                    AppUpdate.shared.start()
                    Task { try? await Task.sleep(for: .milliseconds(300)); WindowFit.clamp() }
                }
        }
        .defaultSize(width: 1000, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Recargar") { Task { await store.refresh() } }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
            }
            CommandGroup(after: .appSettings) {
                Button("Reiniciar Faena") { AppUpdate.shared.restart { await store.settle() } }
            }
            CommandGroup(after: .toolbar) {
                Button("Letra más grande") { fontScale = FontScale.bigger(fontScale) }
                    .keyboardShortcut("+")
                Button("Letra más pequeña") { fontScale = FontScale.smaller(fontScale) }
                    .keyboardShortcut("-")
                Button("Tamaño de letra normal") { fontScale = 1 }
                    .keyboardShortcut("0")
                Divider()
                Toggle("Vista en columnas", isOn: Binding(get: { store.columnsMode }, set: { store.columnsMode = $0 }))
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                Divider()
            }
            TaskCommands()
            HelpCommands()
            CommandMenu("Filtros") {
                ForEach(Array(store.filterTags.prefix(9).enumerated()), id: \.offset) { i, tag in
                    Toggle("#\(tag)", isOn: Binding(get: { store.tagFilter == tag }, set: { store.tagFilter = $0 ? tag : nil }))
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .control)
                }
                Toggle("Sin etiqueta", isOn: Binding(get: { store.tagFilter == TaskStore.untagged },
                                                     set: { store.tagFilter = $0 ? TaskStore.untagged : nil }))
                Divider()
                ForEach(Array(Priority.allCases.enumerated()), id: \.offset) { i, p in
                    Toggle("\(p.emoji) \(p.label)", isOn: Binding(get: { store.priorityFilter.contains(p) }, set: { _ in store.togglePriorityFilter(p) }))
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .option)
                }
                Toggle("Sin prioridad", isOn: Binding(get: { store.noPriorityFilter }, set: { store.noPriorityFilter = $0 }))
                    .keyboardShortcut("6", modifiers: .option)
                Divider()
                Menu("Eliminación (EL)") {
                    ForEach(ELBand.allCases) { b in
                        Toggle(b.label, isOn: Binding(get: { store.elFilter.contains(b) }, set: { _ in store.toggleELFilter(b) }))
                    }
                }
                Divider()
                Picker("Ordenar por", selection: Binding(get: { store.sort(in: store.frontView).key }, set: { store.tapSort($0, in: store.frontView) })) {
                    ForEach(SortKey.allCases) { Text($0.label).tag($0) }
                }
                let sort = store.sort(in: store.frontView)
                Button(sort.ascending ? "Invertir orden (ahora ↑)" : "Invertir orden (ahora ↓)") { store.tapSort(sort.key, in: store.frontView) }
                    .disabled(sort.key == .auto)
                Toggle("Mostrar la fecha de creación", isOn: Binding(get: { store.showCreated }, set: { store.showCreated = $0 }))
                Divider()
                Button("Quitar filtros") { store.clearFilters() }
                    .keyboardShortcut("0", modifiers: .option)
                    .disabled(!store.isFiltering)
            }
        }

        Window("Ayuda de Faena", id: HelpCenter.window) {
            HelpView().environment(\.fontScale, FontScale.clamp(fontScale)).frame(minWidth: 700, minHeight: 420)
        }
        .defaultSize(width: 980, height: 720)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Settings {
            SettingsView()
                .environment(store)
                .environment(\.fontScale, FontScale.clamp(fontScale))
                .frame(width: 480)
        }
        #else
        WindowGroup {
            RootView()
                .environment(store)
        }
        #endif
    }
}
