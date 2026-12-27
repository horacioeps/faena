import Foundation

/// The version and build date, to show them in the app. The date is written to Info.plist by the «Fecha de compilación»
/// phase in `project.yml`.
enum AppBuild {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    static var date: String {
        Bundle.main.object(forInfoDictionaryKey: "FaenaBuildDate") as? String ?? tr("sin fecha")
    }

    static var label: String { "v\(version) · \(date)" }
}
