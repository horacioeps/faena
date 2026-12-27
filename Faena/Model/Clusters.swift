import Foundation

/// Groups by vault folders for «Por nota» and «En cualquier momento»: cluster (folder) › subcluster (subfolder) ›
/// sub-subcluster, and inside, each note with its tasks.
struct FolderCluster: Identifiable {
    var id: String            // folder path («Investigación/Grupo»)
    var name: String
    var depth: Int            // 0, 1 o 2
    var children: [FolderCluster] = []
    var notes: [TaskSection] = []
    var count: Int = 0
}

enum FolderClusters {
    /// Folder components that count as a level (the vault's root folder «@» doesn't count).
    static func levels(_ path: String) -> [String] {
        var parts = path.split(separator: "/").dropLast().map(String.init)
        if parts.first == "@" { parts.removeFirst() }
        if parts.isEmpty { return [tr("Raíz del vault")] }
        if parts.count > 3 { parts = Array(parts.prefix(2)) + [parts.dropFirst(2).joined(separator: " › ")] }
        return parts
    }

    /// Folder tree with the notes in place. `title` gives each note's name (the project, if it has one).
    static func build(_ tasks: [TaskItem], title: (TaskItem) -> String, sort: ([TaskItem]) -> [TaskItem]) -> [FolderCluster] {
        let byPath = Dictionary(grouping: tasks, by: \.path)
        var roots: [FolderCluster] = []

        func insert(_ section: TaskSection, _ parts: [String], into list: inout [FolderCluster], prefix: String, depth: Int) {
            let name = parts[0]
            let key = prefix.isEmpty ? name : prefix + "/" + name
            var i = list.firstIndex { $0.id == key }
            if i == nil { list.append(FolderCluster(id: key, name: name, depth: depth)); i = list.count - 1 }
            list[i!].count += section.tasks.count
            if parts.count == 1 {
                list[i!].notes.append(section)
            } else {
                insert(section, Array(parts.dropFirst()), into: &list[i!].children, prefix: key, depth: depth + 1)
            }
        }

        for (path, items) in byPath {
            let section = TaskSection(id: path, title: title(items[0]), subtitle: nil, tasks: sort(items))
            insert(section, levels(path), into: &roots, prefix: "", depth: 0)
        }

        func order(_ list: [FolderCluster]) -> [FolderCluster] {
            list.map { c in
                var c = c
                c.children = order(c.children)
                c.notes.sort { ($0.tasks.count, $1.title) > ($1.tasks.count, $0.title) }
                return c
            }
            .sorted { ($0.count, $1.name) > ($1.count, $0.name) }
        }
        return order(roots)
    }

    /// Rows to draw according to what's expanded.
    enum Row: Identifiable {
        case cluster(FolderCluster, expanded: Bool)
        case note(TaskSection, depth: Int)
        case task(TaskItem, depth: Int)

        var id: String {
            switch self {
            case .cluster(let c, _): "c:" + c.id
            case .note(let s, _): "n:" + s.id
            case .task(let t, _): "t:" + t.id
            }
        }
    }

    static func rows(_ clusters: [FolderCluster], expanded: Set<String>) -> [Row] {
        var out: [Row] = []
        func walk(_ list: [FolderCluster]) {
            for c in list {
                let open = expanded.contains(c.id)
                out.append(.cluster(c, expanded: open))
                guard open else { continue }
                walk(c.children)
                for s in c.notes {
                    out.append(.note(s, depth: c.depth + 1))
                    out += s.tasks.map { .task($0, depth: c.depth + 1) }
                }
            }
        }
        walk(clusters)
        return out
    }
}
