import Foundation
import Security

/// Server address and vault name in UserDefaults; the token, in the Keychain.
enum AppSettings {
    private static let defaults = UserDefaults.standard

    /// In DEBUG, FAENA_SERVER and FAENA_TOKEN in the environment take precedence (for testing in the simulator).
    private static func debugOverride(_ key: String) -> String? {
        #if DEBUG
        return ProcessInfo.processInfo.environment[key]
        #else
        return nil
        #endif
    }

    /// Factory values from `Config/Local.xcconfig`, passed through Info.plist. Empty if that file doesn't exist.
    private static func builtIn(_ key: String) -> String {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    static var defaultServerURL: String { builtIn("FaenaServerURL") }

    /// About the user: what they do and what matters to them. It's included in what the AI is asked.
    static var profile: String {
        get { defaults.string(forKey: "perfil") ?? builtIn("FaenaProfile") }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "perfil") }
    }

    /// Does the AI work on its own (EL and classes)? In your copy, as set in Local.xcconfig; in the public one, off until
    /// turned on.
    static var aiByDefault: Bool { builtIn("FaenaAIAuto") == "YES" }

    static var serverURL: String {
        get {
            let stored = defaults.string(forKey: "serverURL") ?? ""
            return debugOverride("FAENA_SERVER") ?? (stored.isEmpty ? defaultServerURL : stored)
        }
        set {
            var url = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            while url.hasSuffix("/") { url.removeLast() }
            if !url.isEmpty, !url.contains("://") { url = "https://" + url }  // «faena.example.com» works too
            defaults.set(url, forKey: "serverURL")
        }
    }

    static var vaultName: String {
        get { defaults.string(forKey: "vaultName") ?? builtIn("FaenaVault") }
        set { defaults.set(newValue, forKey: "vaultName") }
    }

    /// Note where the server leaves new tasks if there's no daily note (FAENA_INBOX_FILE).
    static var inboxFile: String {
        get { defaults.string(forKey: "inboxFile") ?? "Inbox/Entrada Faena.md" }
        set { defaults.set(newValue, forKey: "inboxFile") }
    }

    /// Filter bar tags (without «#»).
    static var filterTags: [String] {
        get {
            let tags = defaults.stringArray(forKey: "filterTags") ?? ["personal", "work", "coding"]
            return tags
        }
        set { defaults.set(newValue, forKey: "filterTags") }
    }

    /// How often, in seconds, the app reloads while in the foreground (0 = manually only). Default: 2 min.
    static var refreshSeconds: Int {
        get { defaults.object(forKey: "refreshSeconds") as? Int ?? 120 }
        set { defaults.set(newValue, forKey: "refreshSeconds") }
    }

    /// Tag that sends a task to «Algún día» (without «#»).
    static var somedayTag: String {
        get { defaults.string(forKey: "somedayTag") ?? "someday" }
        set { defaults.set(newValue.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), forKey: "somedayTag") }
    }

    /// «Esta tarde» tag (without «#»). A Today task with this tag shows up in «Esta tarde».
    static var eveningTag: String {
        get { defaults.string(forKey: "eveningTag") ?? "tarde" }
        set { defaults.set(newValue.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), forKey: "eveningTag") }
    }

    /// Show calendar events at the top of Today.
    static var showCalendar: Bool {
        get { defaults.object(forKey: "showCalendar") as? Bool ?? false }  // off by default
        set { defaults.set(newValue, forKey: "showCalendar") }
    }

    /// Last calendar used when adding a task to Calendar.
    static var lastCalendarID: String? {
        get { defaults.string(forKey: "lastCalendarID") }
        set { defaults.set(newValue, forKey: "lastCalendarID") }
    }

    static var token: String {
        get { debugOverride("FAENA_TOKEN") ?? Keychain.read("token") ?? "" }
        set { lastKeychainStatus = Keychain.write("token", newValue.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// Result of the last token save (errSecSuccess if it went well).
    static var lastKeychainStatus: OSStatus = errSecSuccess

    /// What's missing to connect, in words; `nil` if everything is there.
    static var missingConfiguration: String? {
        if URL(string: serverURL)?.host == nil { return tr("La dirección del servidor no es válida: «\(serverURL)».") }
        if lastKeychainStatus != errSecSuccess { return tr("No se pudo guardar el token en el Llavero (error \(lastKeychainStatus)).") }
        if token.isEmpty { return tr("Falta el token.") }
        return nil
    }

    static var isConfigured: Bool { URL(string: serverURL)?.host != nil && !token.isEmpty }
}

enum Keychain {
    private static let service = "com.horacioeps.faena"

    static func read(_ key: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func write(_ key: String, _ value: String) -> OSStatus {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(q as CFDictionary)
        guard !value.isEmpty else { return errSecSuccess }
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil)
    }
}
