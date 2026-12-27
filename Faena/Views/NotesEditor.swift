import SwiftUI

/// Task notes as in Obsidian: shown with bullets and indentation, and a click edits them. On the Mac, while editing:
/// Return on a «- …» line starts another bullet; Return on an empty bullet ends it; Tab indents the line one level and
/// ⇧Tab outdents it; Esc finishes. They are saved indented below the task, in its note.
struct NotesEditor: View {
    @Binding var text: String
    /// Called when editing ends (on leaving the field or with Esc).
    var commit: () -> Void = {}
    /// Gray text when empty.
    var placeholder = tr("Notas")
    @State private var editing = false
    @Environment(\.fontScale) private var scale

    var body: some View {
        if editing {
            editor
                .frame(height: editorHeight)
                .help("Notas en Markdown, como en Obsidian. Intro sigue la viñeta; Tab / ⇧Tab cambian el nivel; Esc termina")
        } else {
            rendered
                .contentShape(Rectangle())
                .onTapGesture { editing = true }
                .help("Notas de la tarea (debajo de ella, en su nota de Obsidian). Clic para editarlas")
        }
    }

    private var fontSize: CGFloat { TextRole.meta.size * scale }
    private var lineHeight: CGFloat { fontSize * 1.45 }

    private var editorHeight: CGFloat {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        return CGFloat(max(3, lines + 1)) * lineHeight
    }

    private func finish() {
        guard editing else { return }
        editing = false
        commit()
    }

    @ViewBuilder private var editor: some View {
        #if os(macOS)
        NotesTextView(text: $text, fontSize: fontSize, onFinish: finish)
        #else
        TextEditor(text: $text)
            .scrollContentBackground(.hidden)
            .textRole(.meta)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Hecho") { finish() }
                }
            }
        #endif
    }

    // MARK: - Bulleted view

    private struct Line: Identifiable {
        var id: Int
        var level: Int
        var bullet: String?      // «•», «☐», «☑» or nil (paragraph)
        var body: String
    }

    private var lines: [Line] {
        let raw = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let widths = raw.map(Self.indentWidth)
        let levels = Array(Set(zip(raw, widths).filter { !$0.0.trimmingCharacters(in: .whitespaces).isEmpty }.map(\.1))).sorted()
        return raw.enumerated().map { i, l in
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return Line(id: i, level: 0, bullet: nil, body: "") }
            let level = levels.firstIndex(of: widths[i]) ?? 0
            if let m = t.firstMatch(of: /^[-*+] \[([ xX])\] (.*)$/) {
                return Line(id: i, level: level, bullet: m.1 == " " ? "☐" : "☑", body: String(m.2))
            }
            if let m = t.firstMatch(of: /^[-*+]\s+(.*)$/) {
                return Line(id: i, level: level, bullet: "•", body: String(m.1))
            }
            if t == "-" || t == "*" || t == "+" { return Line(id: i, level: level, bullet: "•", body: " ") }
            return Line(id: i, level: level, bullet: nil, body: t)
        }
    }

    @ViewBuilder private var rendered: some View {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // No notes: a single line; clicking it opens the editor, with room to type.
            Text(placeholder).textRole(.meta).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: lineHeight, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(lines) { l in
                    if l.body.isEmpty {
                        Color.clear.frame(height: 4)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if let b = l.bullet { Text(b).foregroundStyle(.secondary) }
                            Text(Self.inline(l.body)).foregroundStyle(.primary.opacity(0.85)).tint(Theme.blue)
                        }
                        .padding(.leading, CGFloat(l.level) * 18 * scale)
                    }
                }
            }
            .textRole(.meta)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func indentWidth(_ s: String) -> Int {
        var w = 0
        for c in s {
            if c == " " { w += 1 } else if c == "\t" { w += 4 } else { break }
        }
        return w
    }

    /// Bold, italics, `code` and links (also Obsidian [[note]]), as in the note.
    static func inline(_ s: String) -> AttributedString {
        let wiki = s.replacing(/\[\[([^\]|#]+)(?:#[^\]|]*)?(?:\|([^\]]+))?\]\]/) { m in
            let label = String(m.2 ?? m.1)
            let url = ObsidianLink.url(file: String(m.1)).absoluteString
            return "[\(label)](\(url))"
        }
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: wiki, options: opts)) ?? AttributedString(s)
    }
}

#if os(macOS)
import AppKit

/// AppKit text editor (fast, with a reliable cursor) with automatic bullets and Tab / ⇧Tab.
struct NotesTextView: NSViewRepresentable {
    @Binding var text: String
    var fontSize: CGFloat
    var onFinish: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.borderType = .noBorder
        let tv = scroll.documentView as! NSTextView
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.textContainerInset = NSSize(width: 0, height: 2)
        tv.textContainer?.lineFragmentPadding = 0
        tv.font = .systemFont(ofSize: fontSize)
        tv.textColor = .labelColor
        tv.insertionPointColor = .controlAccentColor
        tv.string = text
        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        if tv.string != text { tv.string = text }   // only if it changed externally: the cursor doesn't jump
        if tv.font?.pointSize != fontSize { tv.font = .systemFont(ofSize: fontSize) }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NotesTextView
        init(_ p: NotesTextView) { parent = p }

        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            parent.text = tv.string
        }

        func textDidEndEditing(_ n: Notification) { parent.onFinish() }

        func textView(_ tv: NSTextView, doCommandBy sel: Selector) -> Bool {
            switch sel {
            case #selector(NSResponder.insertNewline(_:)): return newline(tv)
            case #selector(NSResponder.insertTab(_:)): indent(tv, 1); return true
            case #selector(NSResponder.insertBacktab(_:)): indent(tv, -1); return true
            case #selector(NSResponder.cancelOperation(_:)):
                tv.window?.makeFirstResponder(nil)   // ends editing (and saves)
                return true
            default: return false
            }
        }

        /// Range of the cursor's line.
        private func currentLine(_ tv: NSTextView) -> NSRange {
            let s = tv.string as NSString
            return s.lineRange(for: NSRange(location: tv.selectedRange().location, length: 0))
        }

        private func newline(_ tv: NSTextView) -> Bool {
            let s = tv.string as NSString
            let r = currentLine(tv)
            var line = s.substring(with: r)
            if line.hasSuffix("\n") { line.removeLast() }
            guard let m = line.firstMatch(of: /^(\s*)([-*+]) (\[[ xX]\] )?(.*)$/) else { return false }
            if String(m.4).trimmingCharacters(in: .whitespaces).isEmpty {
                // empty bullet: remove the marker and leave the list
                let markLen = (line as NSString).length
                tv.insertText("", replacementRange: NSRange(location: r.location, length: markLen))
                return true
            }
            let add = "\n" + String(m.1) + String(m.2) + " " + (m.3 != nil ? "[ ] " : "")
            tv.insertText(add, replacementRange: tv.selectedRange())
            return true
        }

        /// Tab indents the line one level (one tab, like Obsidian); ⇧Tab outdents it.
        private func indent(_ tv: NSTextView, _ dir: Int) {
            let r = currentLine(tv)
            let sel = tv.selectedRange()
            if dir > 0 {
                tv.insertText("\t", replacementRange: NSRange(location: r.location, length: 0))
                tv.setSelectedRange(NSRange(location: sel.location + 1, length: 0))
            } else {
                let s = tv.string as NSString
                let line = s.substring(with: r)
                let n = line.hasPrefix("\t") ? 1 : min(4, line.prefix { $0 == " " }.count)
                guard n > 0 else { return }
                tv.insertText("", replacementRange: NSRange(location: r.location, length: n))
                tv.setSelectedRange(NSRange(location: max(r.location, sel.location - n), length: 0))
            }
        }
    }
}
#endif
