import SwiftUI

// A card that explains a button (Mac): leave the mouse still on it for a few seconds and a card says what it is, in the words
// of the manual; a click on the card opens that section. The system's tag (`.help`) comes out first and makes way for it. The
// card takes neither the keyboard nor the clicks of what is under it. The idea and most of the code come from Hypercoder.

extension View {
    /// `topic`: section of the manual that explains this. On iPhone and iPad it does nothing.
    @ViewBuilder func explains(_ topic: String) -> some View {
        #if os(macOS)
        background(ExplainedArea(topic: topic))
        #else
        self
        #endif
    }
}

#if os(macOS)
import AppKit

/// Marks where the button is; the smallest area under the mouse is the one explained.
private struct ExplainedArea: NSViewRepresentable {
    let topic: String
    func makeNSView(context: Context) -> Area { let v = Area(); v.topic = topic; return v }
    func updateNSView(_ v: Area, context: Context) { v.topic = topic }

    final class Area: NSView {
        var topic = ""
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { Explainer.shared.areas.add(self) } else { Explainer.shared.areas.remove(self) }
        }
        /// On the screen, without the part scrolled out of sight.
        var frameOnScreen: CGRect? {
            guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor else { return nil }
            let seen = visibleRect.intersection(bounds)
            return seen.isEmpty ? nil : window.convertToScreen(convert(seen, to: nil))
        }
    }
}

@MainActor final class Explainer {
    static let shared = Explainer()
    static let key = "ayuda.tarjetas"
    static let delay = 4.0
    /// Time to go from the button to the card.
    private static let grace = 0.5

    fileprivate let areas = NSHashTable<ExplainedArea.Area>.weakObjects()
    private var started = false
    private var at = CGPoint(x: -1, y: -1), since = 0.0
    /// Already shown, or there was a click or a key: nothing more until the mouse moves.
    private var spent = true
    private var panel: NSPanel?
    private(set) var shown: String?
    private var around = CGRect.zero, lastInside = 0.0
    /// The button just clicked: nothing more about it until the mouse leaves.
    private var done: CGRect?
    /// Tests put the mouse where they want, with a card that can't be seen.
    var testMouse: CGPoint?
    var testCard: NSView? { panel?.contentView }
    func topic(at p: CGPoint) -> String? { testMouse = p; defer { testMouse = nil }; return area(at: p)?.topic }
    private var mouse: CGPoint { testMouse ?? NSEvent.mouseLocation }

    func start() {
        guard !started else { return }
        started = true
        let t = Timer(timeInterval: 0.25, repeats: true) { _ in MainActor.assumeIsolated { Explainer.shared.tick() } }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { e in
            MainActor.assumeIsolated { Explainer.shared.passes(e) } ? e : nil
        }
    }

    private func passes(_ e: NSEvent) -> Bool {
        let topic = shown, onCard = e.type == .leftMouseDown && panel != nil && e.window === panel
        spent = true
        hide()
        if onCard { HelpCenter.shared.open(.manual, section: topic); return false }
        if e.type != .scrollWheel, e.type != .keyDown { done = area(at: mouse)?.frame }
        return true
    }

    private func tick() {
        let active = NSApp.isActive || testMouse != nil
        guard active || shown != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime, p = mouse
        if shown != nil {
            if around.insetBy(dx: -4, dy: -4).contains(p) || panel?.frame.insetBy(dx: -4, dy: -4).contains(p) == true { lastInside = now }
            if now - lastInside > Self.grace || !active { hide() }
            return
        }
        if let d = done, !d.contains(p) { done = nil }
        if hypot(p.x - at.x, p.y - at.y) > 2 { at = p; since = now; spent = false; return }
        guard !spent, now - since >= Self.delay else { return }
        spent = true
        guard UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true, done == nil, NSEvent.pressedMouseButtons == 0,
              let a = area(at: p), let s = ManualBook.shared.section(a.topic) else { return }
        show(s, by: a, mouse: p)
        lastInside = now
    }

    /// The smallest one under the mouse, unless another window covers it.
    private func area(at p: CGPoint) -> (topic: String, frame: CGRect, window: NSWindow)? {
        let front = testMouse == nil ? NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: 0) : nil
        return areas.allObjects.compactMap { a -> (topic: String, frame: CGRect, window: NSWindow)? in
            guard let w = a.window, w.attachedSheet == nil, front == nil || w.windowNumber == front, let f = a.frameOnScreen, f.contains(p) else { return nil }
            return (a.topic, f, w)
        }
        .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    private func hide() {
        guard shown != nil else { return }
        shown = nil
        panel?.orderOut(nil)
    }

    private func show(_ s: ManualBook.Section, by a: (topic: String, frame: CGRect, window: NSWindow), mouse p: CGPoint) {
        let panel = panel ?? Self.makePanel()
        self.panel = panel
        let scale = FontScale.clamp(UserDefaults.standard.object(forKey: FontScale.key) as? Double ?? 1)
        let host = NSHostingView(rootView: ExplanationCard(section: s).environment(\.fontScale, scale))
        panel.contentView = host
        panel.appearance = a.window.effectiveAppearance
        let size = host.fittingSize
        let screen = (a.window.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        panel.setFrame(NSRect(origin: Self.place(size, by: a.frame, mouse: p, in: screen), size: size), display: true)
        // The system's tag says less and would be on top.
        for w in NSApp.windows where w.isVisible && String(describing: type(of: w)).contains("ToolTip") { w.orderOut(nil) }
        if testMouse != nil { panel.alphaValue = 0; panel.ignoresMouseEvents = true }
        panel.orderFrontRegardless()
        shown = s.id
        around = a.frame
    }

    /// Under the button, or over it if there is no room; next to the mouse when the button is a tall area. Never off the screen.
    nonisolated static func place(_ size: CGSize, by button: CGRect, mouse: CGPoint, in screen: CGRect) -> CGPoint {
        let tall = button.height > 60
        let top = tall ? mouse.y - 14 : button.minY - 6, bottom = tall ? mouse.y + 14 : button.maxY + 6
        let x = max(screen.minX + 6, min(mouse.x - 24, screen.maxX - size.width - 6))
        let y = top - size.height >= screen.minY + 6 ? top - size.height : min(bottom, screen.maxY - size.height - 6)
        return CGPoint(x: x, y: y)
    }

    private static func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
        return p
    }
}

private struct ExplanationCard: View {
    let section: ManualBook.Section
    @Environment(\.fontScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(section.title).textRole(.title, weight: .semibold)
            Text(NotesEditor.inline(section.summary)).textRole(.title).lineSpacing(2)
            Text("Leer más en el manual ›").textRole(.meta, weight: .medium).foregroundStyle(Theme.blue)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 310 * scale, alignment: .leading)
        .padding(Gap.m)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
    }
}
#endif
