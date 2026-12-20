import Foundation

let prefersRussian =
    Bundle.preferredLocalizations(
        from: ["en", "ru"], forPreferences: Locale.preferredLanguages
    ).first == "ru"

func localized(_ russian: String, _ english: String) -> String {
    prefersRussian ? russian : english
}
