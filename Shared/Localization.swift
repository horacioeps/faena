import Foundation

/// The interface is written in Spanish and translated in Localization/Localizable.xcstrings. SwiftUI looks up the literals
/// it receives by itself; `tr` is for the text that goes through a `String`.
func tr(_ key: String.LocalizationValue) -> String { String(localized: key) }

/// For names that are also data (group titles such as «Otros» or «Escribir»): translated only when they are drawn.
func trName(_ name: String) -> String { NSLocalizedString(name, comment: "") }

enum AppLanguage {
    static let isEnglish = Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true
    /// British English: 24-hour times and day before month, like the rest of the layout expects.
    static let locale = Locale(identifier: isEnglish ? "en_GB" : "es_ES")
    /// For the AI, whose instructions are in Spanish.
    static let prompt = isEnglish
        ? " Escribe en inglés todo texto libre que vaya a leer el usuario (motivos, títulos, temas, frases); las claves del JSON y los valores fijos que se te dan se quedan igual." : ""
}
