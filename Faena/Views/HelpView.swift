import SwiftUI

/// Help: the manual, the shortcuts and what is new. A window on the Mac; on iPhone and iPad, inside Ajustes.
@MainActor @Observable
final class HelpCenter {
    enum Tab: String, CaseIterable {
        case manual, shortcuts, news
        var label: String {
            switch self {
            case .manual: tr("Manual")
            case .shortcuts: tr("Atajos")
            case .news: tr("Novedades")
            }
        }
        static var shown: [Tab] {
            #if os(macOS)
            allCases
            #else
            [.manual, .news]
            #endif
        }
    }
    static let shared = HelpCenter()
    static let window = "ayuda"
    static let newsKey = "novedades.vista"

    var tab = Tab.manual
    var section: String?
    /// Opens the window; set by the views, which are the ones that can.
    @ObservationIgnored var openWindow: (() -> Void)?

    func open(_ tab: Tab, section: String? = nil) {
        self.tab = tab
        if let section { self.section = section }
        openWindow?()
    }
}

struct HelpView: View {
    @Bindable private var help = HelpCenter.shared
    @State private var search = ""
    @AppStorage(HelpCenter.newsKey) private var newsSeen = ""

    var body: some View {
        VStack(spacing: 0) {
            Picker("Ayuda", selection: $help.tab) { ForEach(HelpCenter.Tab.shown, id: \.self) { Text($0.label).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize().padding(Gap.m)
            Divider()
            switch help.tab {
            case .manual: manual
            case .shortcuts: shortcuts
            case .news:
                ScrollView { HelpText(text: ManualBook.news).padding(Gap.l).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity) }
                    .onAppear { newsSeen = AppBuild.version }
            }
        }
        .navigationTitle("Ayuda de Faena")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    // MARK: - Manual

    @ViewBuilder private var manual: some View {
        let chapters = ManualBook.shared.found(search)
        #if os(macOS)
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                TextField("Buscar en el manual", text: $search).textFieldStyle(.roundedBorder).textRole(.title).padding(Gap.m)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(chapters) { c in
                            Text(c.title).textRole(.meta, weight: .semibold).foregroundStyle(.secondary).padding(.top, Gap.m).padding(.leading, Gap.s)
                            ForEach(c.sections) { s in
                                Button { help.section = s.id } label: {
                                    Text(s.title).textRole(.title).multilineTextAlignment(.leading)
                                        .padding(.horizontal, Gap.s).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(RoundedRectangle(cornerRadius: 6).fill(s.id == current(chapters)?.id ? Theme.selection : .clear))
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, Gap.s).padding(.bottom, Gap.m)
                }
            }
            .frame(width: 270)
            Divider()
            ScrollView {
                if let s = current(chapters) {
                    VStack(alignment: .leading, spacing: Gap.m) {
                        Text(s.title).textRole(.listTitle)
                        HelpText(text: s.body)
                    }
                    .padding(Gap.l).frame(maxWidth: 680, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
                } else { Text("Nada con esas palabras.").textRole(.title).foregroundStyle(.secondary).padding(Gap.l) }
            }
        }
        #else
        List {
            ForEach(chapters) { c in
                Section(c.title) {
                    ForEach(c.sections) { s in
                        NavigationLink {
                            ScrollView { HelpText(text: s.body).padding(Gap.l).frame(maxWidth: .infinity, alignment: .leading) }
                                .navigationTitle(s.title)
                        } label: { Text(s.title).textRole(.title) }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Buscar en el manual")
        #endif
    }

    /// The chosen one if it's in sight; otherwise, the first.
    private func current(_ chapters: [ManualBook.Chapter]) -> ManualBook.Section? {
        let all = chapters.flatMap(\.sections)
        return all.first { $0.id == help.section } ?? all.first
    }

    // MARK: - Shortcuts

    private var shortcuts: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Gap.l) {
                ForEach(Shortcuts.all) { g in
                    VStack(alignment: .leading, spacing: Gap.s) {
                        Text(g.title).textRole(.header, weight: .bold)
                        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Gap.l, verticalSpacing: Gap.s) {
                            ForEach(g.rows, id: \.what) { r in
                                GridRow {
                                    Text(r.keys).textRole(.title, weight: .semibold).monospacedDigit().frame(minWidth: 170, alignment: .leading)
                                    Text(r.what).textRole(.title)
                                }
                            }
                        }
                    }
                }
            }
            .padding(Gap.l).frame(maxWidth: 680, alignment: .leading).frame(maxWidth: .infinity)
        }
    }
}

/// The little Markdown that the manual and the news use: headings, lists and paragraphs.
struct HelpText: View {
    let text: String

    var body: some View {
        let lines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("# ") }
        LazyVStack(alignment: .leading, spacing: Gap.s) {
            ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                if l.hasPrefix("## ") || l.hasPrefix("### ") {
                    Text(NotesEditor.inline(l.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces))).textRole(.header, weight: .bold).padding(.top, i == 0 ? 0 : Gap.l)
                } else if let m = l.wholeMatch(of: /(\s*)- (.*)/) {
                    HStack(alignment: .firstTextBaseline, spacing: Gap.s) { Text("•").foregroundStyle(.secondary); prose(String(m.2)) }
                        .textRole(.title).padding(.leading, m.1.isEmpty ? 0 : 18)
                } else { prose(l) }
            }
        }
        .textSelection(.enabled)
    }

    private func prose(_ s: String) -> some View {
        Text(NotesEditor.inline(s)).textRole(.title).tint(Theme.blue).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }
}

#if os(macOS)
/// «Ayuda» menu.
struct HelpCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("Manual de Faena") { open(.manual) }.keyboardShortcut("?")
            Button("Atajos de teclado") { open(.shortcuts) }.keyboardShortcut("/")
            Button("Novedades") { open(.news) }
        }
    }

    private func open(_ t: HelpCenter.Tab) {
        HelpCenter.shared.tab = t
        openWindow(id: HelpCenter.window)
    }
}
#endif
