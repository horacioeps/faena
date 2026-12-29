import SwiftUI

struct SettingsView: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var url = AppSettings.serverURL
    @State private var token = AppSettings.token
    @State private var vault = AppSettings.vaultName
    @State private var inbox = AppSettings.inboxFile
    @State private var profile = AppSettings.profile
    @State private var result: String?
    @State private var testing = false
    @State private var newTag = ""
    @State private var refreshSeconds = AppSettings.refreshSeconds
    @State private var somedayTag = AppSettings.somedayTag
    @State private var eveningTag = AppSettings.eveningTag
    @State private var showCalendar = AppSettings.showCalendar
    @AppStorage(FontScale.key) private var fontScale = 1.0
    /// Open the task in a panel on the right (Mac and iPad). Off by default: it opens below, within the list.
    @AppStorage("tareas.panel") private var taskPanel = false
    /// Use Claude to calculate the EL of tasks that don't have one (Mac). Saved on the server.
    @AppStorage("tareas.elAuto") private var autoEL = AppSettings.aiByDefault
    /// Classify Today's tasks with Claude (tabs and related). Mac only.
    @AppStorage("tareas.clasesAuto") private var autoClasses = AppSettings.aiByDefault
    /// Show the AI's sentence under titles that are unclear.
    @AppStorage("tareas.resumenes") private var showSummaries = true
    /// Show task cover images (trial since 20-Dec-2026).
    @AppStorage("tareas.caratulas") private var showCovers = true
    @State private var coversRemoved = false
    @AppStorage("ayuda.tarjetas") private var cards = true

    var body: some View {
        Form {
            #if os(iOS)
            Section { NavigationLink("Manual y novedades") { HelpView() } }
            #endif
            Section {
                TextField("https://faena.example.com", text: $url)
                    .textContentType(.URL)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                SecureField("Token", text: $token)
            } header: {
                Text("Servidor")
            } footer: {
                Text("El servidor de Faena, que lee y escribe en el vault sincronizado.")
            }

            Section {
                ForEach(store.filterTags, id: \.self) { tag in
                    HStack {
                        Text("#\(tag)")
                        Spacer()
                        Button { store.filterTags.removeAll { $0 == tag } } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                        .help("Quitar de los filtros")
                    }
                }
                .onMove { store.filterTags.move(fromOffsets: $0, toOffset: $1) }
                HStack {
                    TextField("Nueva etiqueta (sin #)", text: $newTag)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .onSubmit { addTag(newTag) }
                    Button("Añadir") { addTag(newTag) }
                        .disabled(cleanTag(newTag).isEmpty)
                }
                let suggestions = store.tagCounts.filter { s in !store.filterTags.contains { $0.lowercased() == s.tag } }.prefix(12)
                if !suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Las más usadas en tus tareas (toca para añadir):").font(.footnote).foregroundStyle(.secondary)
                        FlowLayout(spacing: 6) {
                            ForEach(Array(suggestions), id: \.tag) { s in
                                Button { addTag(s.tag) } label: { Pill(text: "#\(s.tag) \(s.count)") }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
            } header: {
                Text("Etiquetas de los filtros")
            } footer: {
                Text("Salen arriba en todas las listas. Una etiqueta también encuentra sus subetiquetas: #work encuentra #work/uni.")
            }

            Section {
                Picker("Recargar", selection: $refreshSeconds) {
                    Text("Cada 30 s").tag(30)
                    Text("Cada minuto").tag(60)
                    Text("Cada 2 minutos").tag(120)
                    Text("Cada 5 minutos").tag(300)
                    Text("Cada 10 minutos").tag(600)
                    Text("Solo a mano").tag(0)
                }
                .onChange(of: refreshSeconds) { _, v in AppSettings.refreshSeconds = v }
            } header: {
                Text("Sincronización")
            } footer: {
                Text("Cada cambio que haces en la app se escribe en la nota al momento, y Obsidian lo recibe en unos segundos. La app además recarga al abrirla, 2 s después de cada cambio y con este intervalo, para traer lo que cambies en Obsidian.")
            }

            Section {
                TextField("Etiqueta de Esta tarde", text: $eveningTag)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onSubmit { AppSettings.eveningTag = eveningTag }
                Toggle("Eventos del calendario arriba de Hoy", isOn: $showCalendar)
                    .onChange(of: showCalendar) { _, v in AppSettings.showCalendar = v }
                Toggle("Abrir las tareas en un panel a la derecha (Mac e iPad)", isOn: $taskPanel)
                    .help("Apagado: la tarea se abre debajo, dentro de la lista, sin mover el ratón")
                Toggle("Enseñar el resumen de la IA bajo los títulos que no se entienden", isOn: $showSummaries)
                Toggle("Enseñar las carátulas de las tareas (prueba)", isOn: $showCovers)
                    .help("Dibujos hechos con IA. Apagado: no se ven en este aparato")
                Button(coversRemoved ? "Volver a poner las carátulas en todos los aparatos" : "Quitar las carátulas de todos los aparatos") {
                    let restore = coversRemoved
                    Task {
                        guard let api = APIClient.fromSettings() else { return }
                        do { try await api.removeCovers(restore: restore); coversRemoved.toggle() } catch {}
                    }
                }
                .help("Las quita (o las vuelve a poner) en el servidor. Las imágenes no se borran")
                #if os(macOS)
                Toggle("Calcular solo el EL de las tareas nuevas (con Claude)", isOn: $autoEL)
                    .help("Se guarda en el servidor, no en la nota de Obsidian")
                Toggle("Clasificar solas las tareas de Hoy y los bloques de las notas, y buscar relacionadas (con Claude)", isOn: $autoClasses)
                    .help("Para las pestañas de Hoy, «Notas diarias» e «Investigación diaria», y para «Relacionadas». Se guarda en el servidor, no en la nota")
                #endif
            } header: {
                Text("Hoy")
            } footer: {
                Text("«Esta tarde» pone la fecha de inicio de hoy y esta etiqueta (sin #). El calendario pide permiso la primera vez.")
            }

            Section {
                TextField("Etiqueta de Algún día", text: $somedayTag)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onSubmit { AppSettings.somedayTag = somedayTag }
            } header: {
                Text("Algún día")
            } footer: {
                Text("Las tareas con esta etiqueta (sin #) salen en «Algún día» y no en «En cualquier momento».")
            }

            Section {
                TextField("A qué te dedicas, con quién trabajas y qué te importa", text: $profile, axis: .vertical)
                    .lineLimit(2...6)
            } header: {
                Text("Sobre ti")
            } footer: {
                Text("La IA lo lee para que sus propuestas tengan sentido. Se guarda solo en este aparato.")
            }

            Section("Letra") {
                Stepper(value: $fontScale, in: FontScale.range, step: FontScale.step) {
                    Text("Tamaño: \(Int((fontScale * 100).rounded())) %")
                }
                if fontScale != 1 { Button("Volver al tamaño normal") { fontScale = 1 } }
            }

            #if os(macOS)
            Section("Ayuda") {
                Toggle("Explicar un botón al dejar quieto el ratón encima", isOn: $cards)
                    .help("A los 4 segundos sale una tarjeta con lo que dice el manual")
            }
            #endif

            Section {
                #if os(macOS)
                Button("Abrir la papelera…") { store.showingTrash = true }
                #else
                NavigationLink("Papelera") { TrashView() }
                #endif
            } footer: {
                Text("Lo borrado con «Borrar de la nota». Desde aquí se devuelve a su nota.")
            }

            Section("Obsidian") {
                TextField("Nombre del vault", text: $vault)
                TextField("Nota de entrada", text: $inbox)
            }

            Section {
                Button {
                    Task { await test() }
                } label: {
                    HStack {
                        Text("Guardar y probar conexión")
                        if testing { Spacer(); ProgressView().controlSize(.small) }
                    }
                }
                if let result { Text(result).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Ajustes")
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .confirmationAction) {
                Button("Cerrar") { save(); dismiss() }
            }
            #endif
        }
    }

    private func cleanTag(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .replacingOccurrences(of: " ", with: "-")
    }

    private func addTag(_ raw: String) {
        let tag = cleanTag(raw)
        guard !tag.isEmpty, !store.filterTags.contains(where: { $0.lowercased() == tag.lowercased() }) else { newTag = ""; return }
        store.filterTags.append(tag)
        newTag = ""
    }

    private func save() {
        AppSettings.somedayTag = somedayTag
        AppSettings.eveningTag = eveningTag
        AppSettings.serverURL = url
        AppSettings.profile = profile
        AppSettings.token = token
        AppSettings.vaultName = vault
        AppSettings.inboxFile = inbox
    }

    private func test() async {
        save()
        testing = true
        defer { testing = false }
        if let missing = AppSettings.missingConfiguration {
            result = missing
            return
        }
        guard let api = APIClient.fromSettings() else { return }
        do {
            try await api.health()
            result = tr("Conectado ✓")
            url = AppSettings.serverURL
            await store.refresh()
        } catch {
            result = tr("No conecta: \(error.localizedDescription)")
        }
    }
}
