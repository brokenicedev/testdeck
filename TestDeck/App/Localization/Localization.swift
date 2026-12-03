// The whole app uses `tr("English text")` / `trCount` from DeckKit's DeckLocalization:
// the language is picked in Settings (English by default), the Italian strings are in
// ItalianStrings.swift. Exported once here so every file sees `tr` without importing it.
@_exported import DeckLocalization
import Foundation

enum AppLocalization {
    static let languageKey = "language"

    /// Language saved in Settings (English when never chosen).
    static var savedLanguage: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: languageKey) ?? "") ?? .english
    }

    /// Registers TestDeck's translations and applies the saved language. Call once at launch.
    static func start() {
        Localization.register(italianStrings, for: .italian)
        Localization.language = savedLanguage
    }
}
