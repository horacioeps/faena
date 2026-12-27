import Foundation
import FoundationModels

/// Criterion the AI uses to group the list's tasks.
enum ClusterCriterion: Hashable, Identifiable {
    case topic, action, person, effort, impact, custom(String)

    static let presets: [ClusterCriterion] = [.topic, .action, .person, .effort, .impact]

    var id: String { label }

    var label: String {
        switch self {
        case .topic: tr("Por tema")
        case .action: tr("Por tipo de acción")
        case .person: tr("Por persona u organización")
        case .effort: tr("Por esfuerzo")
        case .impact: tr("Por impacto")
        case .custom(let s): s
        }
    }

    var icon: String {
        switch self {
        case .topic: "circle.hexagongrid"
        case .action: "hammer"
        case .person: "person.2"
        case .effort: "hourglass"
        case .impact: "chart.line.uptrend.xyaxis"
        case .custom: "text.cursor"
        }
    }

    /// What the AI is asked to do.
    var instruction: String {
        switch self {
        case .topic: "por tema o asunto (agrupación semántica: de qué trata cada tarea)"
        case .action: "por el tipo de acción que pide (escribir, revisar, contactar o responder, decidir, organizar, aprender, comprar, programar…)"
        case .person: "por la persona, grupo u organización con la que tiene que ver cada tarea (si no hay ninguna, en «Sin persona»)"
        case .effort: "por el esfuerzo que parece pedir: menos de 15 minutos, una sesión de 1–2 horas, varios días, o no está claro"
        case .impact: "por su impacto probable en los objetivos de investigación y personales: alto, medio, bajo"
        case .custom(let s): "con este criterio: \(s)"
        }
    }
}

/// A virtual group (not written to any note). It can have subgroups.
struct AIGroup: Identifiable, Hashable, Codable {
    var id: String
    var title: String
    var taskIDs: [String]
    var children: [AIGroup] = []

    var allTaskIDs: [String] { taskIDs + children.flatMap(\.allTaskIDs) }
}

enum AIClusterer {
    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// Groups the tasks. On the Mac it uses Claude (the `claude` CLI, with the user's account); if it's not there, and on
    /// iPhone and iPad, Apple's on-device model.
    static func cluster(_ tasks: [TaskItem], by criterion: ClusterCriterion) async throws -> [AIGroup] {
        guard !tasks.isEmpty else { return [] }
        #if os(macOS)
        if let claude = claudePath() {
            guard tasks.count <= 1500 else { throw Failure(message: tr("Son \(tasks.count) tareas; filtra la lista a menos de 1500 para agrupar.")) }
            let json = try await runClaude(claude, prompt: prompt(tasks, criterion, titleLimit: 160))
            let made = groups(from: try decode(json), tasks: tasks)
            return await Subgroups.refine(made, text: Dictionary(tasks.map { ($0.id, $0.title + " [nota: \($0.note)]") }, uniquingKeysWith: { a, _ in a }))
        }
        #endif
        return try await onDevice(tasks, criterion)
    }

    // MARK: - What gets sent to it

    static var system: String { """
    Eres un asistente que ordena listas de tareas en español. Respondes solo con JSON válido, sin texto \
    alrededor y sin bloques de código.\(AppLanguage.prompt)
    """ }

    static func prompt(_ tasks: [TaskItem], _ criterion: ClusterCriterion, titleLimit: Int) -> String {
        let lines = tasks.enumerated().map { i, t in
            var s = "\(i + 1). " + String(t.title.prefix(titleLimit))
            if !t.tags.isEmpty { s += " " + t.tags.map { "#" + $0 }.joined(separator: " ") }
            s += " [nota: \(t.note.prefix(60))]"
            return s
        }
        let maxGroups = tasks.count < 12 ? 4 : tasks.count < 60 ? 8 : 12
        return """
        Agrupa estas \(tasks.count) tareas \(criterion.instruction).

        Reglas:
        - Entre 2 y \(maxGroups) grupos, con títulos cortos (2–5 palabras) y concretos en español.
        - Si un grupo tiene más de 10 tareas, divídelo en 2–5 subgrupos. Si tiene más de 30, divide otra vez sus subgrupos de más de 5 («subgrupos» dentro del subgrupo).
        - Cada tarea va exactamente en un sitio (en «tareas» del grupo o en uno de sus subgrupos).
        - Usa los números de la lista.
        - Ordena los grupos de más a menos tareas.

        Formato: {"grupos":[{"titulo":"…","tareas":[1,2],"subgrupos":[{"titulo":"…","tareas":[3,4]}]}]}

        Tareas:
        \(lines.joined(separator: "\n"))
        """
    }

    // MARK: - What comes back

    struct Raw: Decodable {
        struct Group: Decodable {
            var titulo: String
            var tareas: [Int]?
            var subgrupos: [Group]?
        }
        var grupos: [Group]
    }

    static func decode(_ text: String) throws -> Raw {
        guard let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}"), a < b,
              let r = try? JSONDecoder().decode(Raw.self, from: Data(text[a...b].utf8)) else {
            throw Failure(message: tr("La IA no devolvió grupos que se puedan leer. Prueba otra vez."))
        }
        return r
    }

    /// Numbers → tasks. Each task only once; those the AI didn't place go to «Otras».
    static func groups(from raw: Raw, tasks: [TaskItem]) -> [AIGroup] { groups(from: raw, ids: tasks.map(\.id), key: "", rest: "Otras") }

    static func groups(from raw: Raw, ids all: [String], key prefix: String, rest restTitle: String) -> [AIGroup] {
        var used = Set<Int>()
        func ids(_ nums: [Int]?) -> [String] {
            (nums ?? []).compactMap { n in
                guard n >= 1, n <= all.count, used.insert(n).inserted else { return nil }
                return all[n - 1]
            }
        }
        func make(_ g: Raw.Group, _ key: String) -> AIGroup? {
            let own = ids(g.tareas)
            let kids = (g.subgrupos ?? []).enumerated().compactMap { make($1, key + "/" + String($0)) }
            if own.isEmpty && kids.isEmpty { return nil }
            // A single subgroup adds nothing: it's merged into the group.
            if kids.count == 1 { return AIGroup(id: key, title: g.titulo, taskIDs: own + kids[0].allTaskIDs) }
            return AIGroup(id: key, title: g.titulo, taskIDs: own, children: kids)
        }
        var out = raw.grupos.enumerated().compactMap { make($1, prefix + String($0)) }
        let rest = all.indices.filter { !used.contains($0 + 1) }.map { all[$0] }
        if !rest.isEmpty {
            if let i = out.firstIndex(where: { $0.title == restTitle && $0.children.isEmpty }) { out[i].taskIDs += rest }
            else { out.append(AIGroup(id: prefix + "otras", title: restTitle, taskIDs: rest)) }
        }
        return out
    }

    // MARK: - Claude on the Mac

    #if os(macOS)
    static func claudePath() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [home + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", home + "/.claude/local/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func runClaude(_ path: String, prompt: String, system: String = AIClusterer.system) async throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        // No tools, no settings (or hooks), no MCP and without saving the session: just answer.
        p.arguments = ["-p", "--model", "sonnet", "--output-format", "json", "--setting-sources", "",
                       "--tools", "", "--strict-mcp-config", "--disable-slash-commands", "--no-session-persistence",
                       "--system-prompt", system]
        p.currentDirectoryURL = FileManager.default.temporaryDirectory
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (env["PATH"].map { $0 + ":" } ?? "") + "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        p.environment = env
        let input = Pipe(), out = Pipe(), err = Pipe()
        p.standardInput = input
        p.standardOutput = out
        p.standardError = err
        return try await withCheckedThrowingContinuation { cont in
            p.terminationHandler = { proc in
                let data = out.fileHandleForReading.readDataToEndOfFile()
                let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                struct Reply: Decodable { var result: String?; var is_error: Bool? }
                if let r = try? JSONDecoder().decode(Reply.self, from: data), let text = r.result, r.is_error != true {
                    cont.resume(returning: text)
                } else {
                    let raw = String(data: data, encoding: .utf8) ?? ""
                    let why = [errText, raw].first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? "salida \(proc.terminationStatus)"
                    cont.resume(throwing: Failure(message: tr("Claude no pudo responder: \(why.prefix(300))")))
                }
            }
            do {
                try p.run()
                input.fileHandleForWriting.write(Data(prompt.utf8))
                try? input.fileHandleForWriting.close()
            } catch {
                cont.resume(throwing: Failure(message: tr("No pude lanzar Claude: \(error.localizedDescription)")))
            }
        }
    }
    #endif

    // MARK: - Rewrite a note block

    static let rewriteSystem = """
    Reescribes notas personales, en el idioma en que están escritas. Corriges erratas, ortografía y puntuación, y haces las \
    frases claras y cortas. Mantienes el sentido, los nombres, los enlaces [[...]] y el formato Markdown \
    (viñetas «- », sangrías con tabulador, casillas). No añades ideas ni comentarios. Respondes solo con \
    el texto reescrito, sin comillas ni explicaciones.
    """

    /// Rewrites a block. On the Mac, with Claude; on iPhone and iPad, with the on-device model.
    static func rewrite(_ text: String) async throws -> String {
        #if os(macOS)
        if let claude = claudePath() {
            return try await runClaude(claude, prompt: text, system: rewriteSystem)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #endif
        switch SystemLanguageModel.default.availability {
        case .available: break
        case .unavailable(let why):
            throw Failure(message: tr("El modelo de Apple Intelligence no está disponible en este aparato (\(why))."))
        }
        let session = LanguageModelSession(instructions: rewriteSystem)
        return try await session.respond(to: text).content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Apple's on-device model

    @Generable struct GenSub {
        var titulo: String
        @Guide(description: "Números de las tareas de este subgrupo") var tareas: [Int]
    }

    @Generable struct GenGroup {
        @Guide(description: "Título corto del grupo, 2 a 5 palabras") var titulo: String
        @Guide(description: "Números de las tareas que van directamente en el grupo") var tareas: [Int]
        @Guide(description: "Subgrupos, solo si el grupo tiene más de 10 tareas") var subgrupos: [GenSub]
    }

    @Generable struct GenResult {
        var grupos: [GenGroup]
    }

    static func onDevice(_ tasks: [TaskItem], _ criterion: ClusterCriterion) async throws -> [AIGroup] {
        switch SystemLanguageModel.default.availability {
        case .available: break
        case .unavailable(let why):
            throw Failure(message: tr("El modelo de Apple Intelligence no está disponible en este aparato (\(why))."))
        }
        // The on-device model has a small window: short titles and fairly short lists.
        guard tasks.count <= 90 else {
            throw Failure(message: tr("Son \(tasks.count) tareas: en este aparato se agrupan hasta 90. Filtra la lista o agrupa desde el Mac."))
        }
        let session = LanguageModelSession(instructions: system)
        let r = try await session.respond(to: prompt(tasks, criterion, titleLimit: 70), generating: GenResult.self)
        func conv(_ s: GenSub) -> Raw.Group { Raw.Group(titulo: s.titulo, tareas: s.tareas, subgrupos: nil) }
        let raw = Raw(grupos: r.content.grupos.map { Raw.Group(titulo: $0.titulo, tareas: $0.tareas, subgrupos: $0.subgrupos.map(conv)) })
        return groups(from: raw, tasks: tasks)
    }
}
