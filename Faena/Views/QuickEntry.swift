#if os(macOS)
import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Quick entry from any app with ⌃⌥Space (Things uses ⌃Space, but on macOS that shortcut usually switches the keyboard
/// input source).
final class QuickEntry: NSObject, NSApplicationDelegate {
    var store: TaskStore?
    private var panel: NSPanel?
    private var hotKey: EventHotKeyRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Tooltips almost instantly when the mouse rests.
        UserDefaults.standard.set(250, forKey: "NSInitialToolTipDelay")
        // …and at the same size as the app font (follows A− / A+).
        QuickEntry.syncToolTipFont()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            QuickEntry.syncToolTipFont()
        }
        // Menus (right-click and dropdowns) follow the app font size.
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { n in
            guard let menu = n.object as? NSMenu else { return }
            MainActor.assumeIsolated { QuickEntry.scaleMenu(menu) }
        }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, data in
            guard let data else { return noErr }
            let qe = Unmanaged<QuickEntry>.fromOpaque(data).takeUnretainedValue()
            DispatchQueue.main.async { qe.show() }
            return noErr
        }, 1, &spec, me, nil)
        let id = EventHotKeyID(signature: OSType(0x46414E41), id: 1)  // «FANA»
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKey)
    }

    /// Tooltip font size: that of task titles (14 pt × the Faena scale).
    static func syncToolTipFont() {
        let stored = UserDefaults.standard.double(forKey: FontScale.key)
        let size = Int((14 * FontScale.clamp(stored == 0 ? 1 : stored)).rounded())
        if UserDefaults.standard.integer(forKey: "NSToolTipsFontSize") != size {
            UserDefaults.standard.set(size, forKey: "NSToolTipsFontSize")
        }
    }

    /// Sets the menu (and its submenus) to the system font multiplied by the Faena scale. The top menu bar is left alone.
    @MainActor static func scaleMenu(_ menu: NSMenu) {
        var root = menu
        while let up = root.supermenu { root = up }
        if root === NSApp.mainMenu { return }
        let stored = UserDefaults.standard.double(forKey: FontScale.key)
        let scale = FontScale.clamp(stored == 0 ? 1 : stored)
        let font = NSFont.menuFont(ofSize: 13 * scale)
        func apply(_ m: NSMenu) {
            if m.font.pointSize != font.pointSize { m.font = font }
            for item in m.items { if let sub = item.submenu { apply(sub) } }
        }
        apply(menu)
    }

    @MainActor func show() {
        guard let store else { return }
        panel?.close()
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
                        styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView:
            QuickAddView(onClose: { [weak p] in p?.close() })
                .environment(store)
                .environment(\.fontScale, FontScale.clamp(UserDefaults.standard.double(forKey: FontScale.key).nonZero ?? 1)))
        p.center()
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        panel = p
    }
}

private extension Double {
    var nonZero: Double? { self == 0 ? nil : self }
}
#endif
