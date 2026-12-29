import Foundation

/// The manual, from a Markdown file of the app: chapters (`##`) and sections (`### Title {#id}`). The first paragraph of a
/// section is also what its card says (`explains`).
struct ManualBook {
    struct Section: Identifiable, Hashable {
        var id: String
        var title: String
        var body: String
        var summary: String { body.components(separatedBy: "\n\n").first ?? body }
    }
    struct Chapter: Identifiable { var title: String; var sections: [Section]; var id: String { title } }

    static let shared = ManualBook(file("Manual." + (AppLanguage.isEnglish ? "en" : "es")))
    let chapters: [Chapter]

    init(_ text: String) {
        var out: [Chapter] = []
        func close() {
            guard let c = out.indices.last, let s = out[c].sections.indices.last else { return }
            out[c].sections[s].body = out[c].sections[s].body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for l in text.components(separatedBy: "\n") {
            if l.hasPrefix("# ") { continue }   // marks for the public copy
            if l.hasPrefix("## ") { close(); out.append(Chapter(title: String(l.dropFirst(3)), sections: [])) }
            else if let m = l.wholeMatch(of: /### (.+?) \{#([\w-]+)\}/), !out.isEmpty {
                close()
                out[out.count - 1].sections.append(Section(id: String(m.2), title: String(m.1), body: ""))
            } else if let c = out.indices.last, let s = out[c].sections.indices.last { out[c].sections[s].body += l + "\n" }
        }
        close()
        chapters = out
    }

    func section(_ id: String) -> Section? { chapters.lazy.flatMap(\.sections).first { $0.id == id } }

    func found(_ query: String) -> [Chapter] {
        let words = query.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return chapters }
        return chapters.compactMap { c in
            let s = c.sections.filter { s in words.allSatisfy { (s.title + " " + s.body).localizedStandardContains($0) } }
            return s.isEmpty ? nil : Chapter(title: c.title, sections: s)
        }
    }

    static func file(_ name: String) -> String {
        #if DEBUG
        if let folder = ProcessInfo.processInfo.environment["FAENA_HELP"], let s = try? String(contentsOfFile: folder + "/" + name + ".md", encoding: .utf8) { return s }
        #endif
        return Bundle.main.url(forResource: name, withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    /// What is new in each version, the latest first. The Spanish file is only in some copies.
    static let news: String = {
        let own = AppLanguage.isEnglish ? "" : file("News.es")
        return own.isEmpty ? file("CHANGELOG") : own
    }()
}

/// Every keyboard shortcut (Mac). If one changes in the menus, change it here too.
enum Shortcuts {
    struct Group: Identifiable { var title: String; var rows: [(keys: String, what: String)]; var id: String { title } }

    static var all: [Group] {
        var task: [(keys: String, what: String)] = [
            ("⌘K", tr("Completar o reabrir")), ("⌘T", tr("Hoy")), ("⌘E", tr("Esta tarde")), ("⌘R", tr("En cualquier momento")), ("⌘O", tr("Algún día")),
            ("⌘S", tr("Elegir cuándo: abre la tarea")), (tr("⌘B o B"), tr("Posponer")), ("⇧⌘M", tr("Mover a otra nota")), ("⇧⌘K", tr("Añadir a Calendario")),
            ("⇧⌘O", tr("Abrir en Obsidian")), ("⌥⌘⌫", tr("Borrar de la nota")),
        ]
        return [
            Group(title: tr("En cualquier app"), rows: [(tr("⌃⌥Espacio"), tr("Escribir una tarea nueva"))]),
            Group(title: tr("En una lista"), rows: [
                (tr("Espacio o ⌘N"), tr("Tarea nueva")), ("↑ ↓", tr("Cambiar de tarea")), (tr("Intro"), tr("Abrir o cerrar la tarea")), ("Esc", tr("Cerrar o quitar la selección")),
                (tr("⇧clic o ⌘clic"), tr("Elegir varias")), ("⌘A", tr("Elegir todas las que se ven")), ("⌘F", tr("Buscar en todo")), ("⇧⌘R", tr("Recargar"))]),
            Group(title: tr("Con la tarea elegida"), rows: task),
            Group(title: tr("Posponer"), rows: [("1 – 9", tr("Elegir una opción"))]),
            Group(title: tr("Filtros"), rows: [("⌃1 – ⌃9", tr("Etiqueta")), ("⌥1 – ⌥5", tr("Prioridad, de la máxima a la mínima")), ("⌥6", tr("Sin prioridad")), ("⌥0", tr("Quitar los filtros"))]),
            Group(title: tr("Ventana"), rows: [("⌘+  ⌘−  ⌘0", tr("Letra más grande, más pequeña, normal")), ("⇧⌘L", tr("Lista o columnas")), (tr("⌘coma"), tr("Ajustes")), ("⌘/", tr("Esta lista de atajos"))]),
        ]
    }
}
