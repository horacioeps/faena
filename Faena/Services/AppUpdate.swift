#if os(macOS)
import AppKit
import Observation

// Notices that a newer Faena has been installed over the running one, and restarts it. The idea and most of the code come
// from Hypercoder.

/// Identity of the program on disk. When it changes, another build has been installed.
struct BundleStamp: Equatable {
    let inode: UInt64
    let size: Int64
    let modified: Int

    static func read(_ url: URL?) -> BundleStamp? {
        var s = stat()
        guard let path = url?.path, stat(path, &s) == 0 else { return nil }
        return BundleStamp(inode: s.st_ino, size: s.st_size, modified: s.st_mtimespec.tv_sec)
    }
}

/// Two equal readings in a row are needed, so a half-copied app doesn't count.
struct UpdateWatcher {
    let atLaunch: BundleStamp?
    private var previous: BundleStamp?
    private(set) var available = false

    init(atLaunch: BundleStamp?) { self.atLaunch = atLaunch; previous = atLaunch }

    mutating func check(_ now: BundleStamp?) {
        defer { previous = now }
        guard let atLaunch, let now else { return }
        available = now != atLaunch && now == previous
    }
}

enum Relauncher {
    /// Opens the app again as soon as this process ends (a small shell waits for it).
    static func openAfterExit() -> Bool {
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "n=0; while /bin/kill -0 \"$1\" 2>/dev/null && [ $n -lt 150 ]; do n=$((n+1)); sleep 0.2; done; exec /usr/bin/open \"$2\"",
                       "faena-relaunch", "\(getpid())", app.path]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        return (try? p.run()) != nil
    }
}

@MainActor @Observable
final class AppUpdate {
    static let shared = AppUpdate()
    /// Sent before closing: whoever holds something unsaved keeps it now.
    nonisolated static let willRestart = Notification.Name("faena.willRestart")

    private(set) var available = false
    /// The version waiting on disk («» if it can't be read).
    private(set) var version = ""
    private(set) var restarting = false
    @ObservationIgnored private var watcher = UpdateWatcher(atLaunch: BundleStamp.read(Bundle.main.executableURL))
    @ObservationIgnored private var timer: Timer?

    func start() {
        #if DEBUG
        // FAENA_UPDATE=9.9: shows the strip, to look at it.
        if let v = ProcessInfo.processInfo.environment["FAENA_UPDATE"] { version = v; available = true; return }
        #endif
        guard timer == nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in MainActor.assumeIsolated { AppUpdate.shared.check() } }
        // In the background the system may delay the timer: on coming back it looks at once.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppUpdate.shared.check() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { AppUpdate.shared.check() }
        }
    }

    private func check() {
        watcher.check(BundleStamp.read(Bundle.main.executableURL))
        guard watcher.available != available else { return }
        // Read from the file: `Bundle` remembers the values of the running version.
        let info = NSDictionary(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Info.plist"))
        version = info?["CFBundleShortVersionString"] as? String ?? ""
        available = watcher.available
    }

    /// Saves what is half written, waits for what is on its way to the server and opens the app again.
    func restart(after settle: @escaping @MainActor () async -> Void) {
        guard !restarting else { return }
        restarting = true
        NotificationCenter.default.post(name: Self.willRestart, object: nil)
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            await settle()
            guard Relauncher.openAfterExit() else { NSSound.beep(); restarting = false; return }
            NSApp.terminate(nil)
        }
    }
}
#endif
