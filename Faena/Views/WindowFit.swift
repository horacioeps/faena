#if os(macOS)
import AppKit

/// Si la ventana guardada no cabe en su pantalla (pasaba hasta la 0.26.0), se ajusta a ella.
enum WindowFit {
    @MainActor static func clamp() {
        for w in NSApp.windows where w.isVisible && w.styleMask.contains(.resizable) && !w.styleMask.contains(.fullScreen) {
            guard let area = (w.screen ?? NSScreen.main)?.visibleFrame, w.frame.width > area.width || w.frame.height > area.height else { continue }
            var f = w.frame
            f.size.width = min(f.width, area.width); f.size.height = min(f.height, area.height)
            f.origin.x = min(max(f.minX, area.minX), area.maxX - f.width)
            f.origin.y = min(max(f.minY, area.minY), area.maxY - f.height)
            w.setFrame(f, display: true)
        }
    }
}
#endif
