import Foundation
import FoundationModels

/// What the AI proposes to do with a block of a daily note. Each block gets 1 to 3 options; the first is the best.
/// Nothing is applied without a click.
struct BlockSuggestion: Codable, Hashable, Identifiable {
    enum Action: String, Codable { case task, move, delete, keep }
    var action: Action
    var target: BlockTarget?
    /// Name of the new note, if the destination is a folder.
    var name: String?
    var reason: String

    var id: String { "\(action.rawValue)|\(target?.label ?? "")|\(name ?? "")" }

    var label: String {
        switch action {
        case .task: return tr("Tarea")
        case .delete: return tr("Borrar")
        case .keep: return tr("Dejar")
        case .move:
            switch target {
            case let .note(path, place, heading)?:
                let n = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                return place == "heading" ? "\(n) › \(heading ?? "")" : n
            case let .folder(path)?:
                return "\((path as NSString).lastPathComponent)/" + (name.map { " \($0)" } ?? "")
            case nil: return tr("Mover")
            }
        }
    }

    var icon: String {
        switch action {
        case .task: "checklist"
        case .delete: "trash"
        case .keep: "pin"
        case .move: target.map { if case .folder = $0 { "folder.badge.plus" } else { "arrow.right.doc.on.clipboard" } } ?? "folder"
        }
    }
}

/// Proposes destinations for the blocks: on the Mac with Claude (the `claude` CLI); on iPhone and iPad, with the device's
/// Apple model (small batches and only areas, projects and recents).
enum BlockAdvisor {
    /// A possible destination, with the name the AI sees.
    struct Candidate {
        var label: String
        var target: BlockTarget
    }

    static var system: String { """
    Ayudas al usuario a vaciar sus notas diarias de Obsidian. \(AIRunner.profile) Para cada bloque de texto propones qué hacer: convertirlo en tarea (si es algo \
    que hacer), moverlo a una nota o carpeta de su vault (si es una idea, información o referencia que \
    encaja en un sitio), borrarlo (si está vacío, repetido o ya no sirve) o dejarlo (si no está claro). \
    Usa solo los destinos de la lista, por su código (D1, D2…). Si el destino es una carpeta, propones \
    un nombre corto para la nota nueva. Das de 1 a 3 opciones por bloque, la mejor primero, y para cada \
    una un motivo de 3 a 10 palabras en español. Respondes solo con JSON válido, sin texto alrededor.
    """ }

    static func prompt(_ blocks: [DailyBlock], _ cands: [Candidate], textLimit: Int) -> String {
        var s = "DESTINOS:\n"
        for (i, c) in cands.enumerated() { s += "D\(i + 1): \(c.label)\n" }
        s += "\nBLOQUES:\n"
        for (i, b) in blocks.enumerated() {
            let t = b.text.replacingOccurrences(of: "\t", with: "  ")
            s += "B\(i + 1) (nota diaria \(b.note)):\n\(t.prefix(textLimit))\n\n"
        }
        s += """
        Responde con este JSON:
        {"bloques":[{"b":1,"opciones":[{"accion":"tarea|mover|borrar|dejar","destino":"D3","nombre":"solo si D es una carpeta","motivo":"..."}]}]}
        """
        return s
    }

    struct Raw: Decodable {
        struct Option: Decodable { var accion: String; var destino: String?; var nombre: String?; var motivo: String? }
        struct Block: Decodable { var b: Int; var opciones: [Option] }
        var bloques: [Block]
    }

    static func decode(_ text: String) throws -> Raw {
        guard let a = text.firstIndex(of: "{"), let z = text.lastIndex(of: "}"),
              let r = try? JSONDecoder().decode(Raw.self, from: Data(text[a...z].utf8)) else {
            throw AIClusterer.Failure(message: tr("La IA no devolvió propuestas que se puedan leer. Prueba otra vez."))
        }
        return r
    }

    static func suggestions(_ raw: Raw, _ blocks: [DailyBlock], _ cands: [Candidate]) -> [String: [BlockSuggestion]] {
        var out: [String: [BlockSuggestion]] = [:]
        for rb in raw.bloques {
            guard blocks.indices.contains(rb.b - 1) else { continue }
            var opts: [BlockSuggestion] = []
            for o in rb.opciones.prefix(3) {
                let reason = (o.motivo ?? "").trimmingCharacters(in: .whitespaces)
                switch o.accion.lowercased() {
                case "tarea": opts.append(BlockSuggestion(action: .task, reason: reason))
                case "borrar": opts.append(BlockSuggestion(action: .delete, reason: reason))
                case "dejar": opts.append(BlockSuggestion(action: .keep, reason: reason))
                case "mover":
                    guard let d = o.destino, let n = Int(d.drop { !$0.isNumber }), cands.indices.contains(n - 1) else { continue }
                    let t = cands[n - 1].target
                    var name: String?
                    if case .folder = t { name = o.nombre?.trimmingCharacters(in: .whitespaces).nilIfEmpty }
                    opts.append(BlockSuggestion(action: .move, target: t, name: name, reason: reason))
                default: continue
                }
            }
            var seen = Set<String>()
            opts = opts.filter { seen.insert($0.id).inserted }
            if !opts.isEmpty { out[blocks[rb.b - 1].id] = opts }
        }
        return out
    }

    /// Proposes for all blocks. Calls `progress` with each finished batch.
    static func suggest(_ blocks: [DailyBlock], _ cands: [Candidate], small: [Candidate],
                        progress: @MainActor @escaping ([String: [BlockSuggestion]]) -> Void) async throws {
        guard !blocks.isEmpty else { return }
        #if os(macOS)
        if let claude = AIClusterer.claudePath() {
            // Batches of 20 blocks, up to 8 at a time: results arrive gradually.
            let batches = stride(from: 0, to: blocks.count, by: 20).map { Array(blocks[$0..<min($0 + 20, blocks.count)]) }
            var firstError: Error?
            try await withThrowingTaskGroup(of: [String: [BlockSuggestion]].self) { group in
                var next = 0
                func add() {
                    guard next < batches.count else { return }
                    let batch = batches[next]
                    next += 1
                    group.addTask {
                        let text = try await AIClusterer.runClaude(claude, prompt: prompt(batch, cands, textLimit: 500), system: system)
                        return suggestions(try decode(text), batch, cands)
                    }
                }
                for _ in 0..<8 { add() }
                while let r = await group.nextResult() {
                    switch r {
                    case .success(let s): await progress(s)
                    case .failure(let e): firstError = firstError ?? e
                    }
                    add()
                }
            }
            if let firstError { throw firstError }
            return
        }
        #endif
        try await onDevice(blocks, small, progress: progress)
    }

    // MARK: - Apple's on-device model

    @Generable struct GenOption {
        @Guide(description: "tarea, mover, borrar o dejar") var accion: String
        @Guide(description: "Código del destino (D1, D2…) si la acción es mover; vacío si no") var destino: String
        @Guide(description: "Motivo en 3 a 10 palabras") var motivo: String
    }

    @Generable struct GenBlock {
        @Guide(description: "Número del bloque") var b: Int
        @Guide(description: "De 1 a 3 opciones, la mejor primero") var opciones: [GenOption]
    }

    @Generable struct GenResult { var bloques: [GenBlock] }

    static func onDevice(_ blocks: [DailyBlock], _ cands: [Candidate],
                         progress: @MainActor @escaping ([String: [BlockSuggestion]]) -> Void) async throws {
        switch SystemLanguageModel.default.availability {
        case .available: break
        case .unavailable(let why):
            throw AIClusterer.Failure(message: tr("El modelo de Apple Intelligence no está disponible en este aparato (\(why)). Pide las propuestas desde el Mac."))
        }
        // The on-device model has a small window: batches of 6 blocks with little text.
        for start in stride(from: 0, to: blocks.count, by: 6) {
            let batch = Array(blocks[start..<min(start + 6, blocks.count)])
            let session = LanguageModelSession(instructions: system)
            let r = try await session.respond(to: prompt(batch, cands, textLimit: 160), generating: GenResult.self)
            let raw = Raw(bloques: r.content.bloques.map { gb in
                Raw.Block(b: gb.b, opciones: gb.opciones.map { Raw.Option(accion: $0.accion, destino: $0.destino, nombre: nil, motivo: $0.motivo) })
            })
            await progress(suggestions(raw, batch, cands))
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
