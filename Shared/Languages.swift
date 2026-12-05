import Foundation

/// Languages offered in the picker. Whisper knows many more; these are the common ones.
enum Languages {
    static let codes = [
        "ar", "cs", "da", "de", "el", "en", "es", "fi", "fr", "he", "hi", "hu", "it", "ja",
        "ko", "nl", "no", "pl", "pt", "ro", "ru", "sv", "tr", "uk", "zh",
    ]

    /// Codes with their names in the user's language, sorted by name.
    static var all: [(code: String, name: String)] {
        codes.map { (code: $0, name: name($0)) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func name(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }
}
