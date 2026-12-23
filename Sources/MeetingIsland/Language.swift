import Foundation

/// The app's own language, picked in Settings. Until then it follows macOS:
/// Swedish there gives Swedish, anything else English.
enum Language: String, CaseIterable, Identifiable {
    case sv, en

    var id: Self { self }
    var label: String { self == .sv ? "Svenska" : "English" }

    /// Read from UserDefaults every time, so L works off the main actor too.
    /// MeetingStore.language is what writes it.
    static var current: Language {
        Language(rawValue: UserDefaults.standard.string(forKey: "language") ?? "")
            ?? (Locale.preferredLanguages.first?.hasPrefix("sv") == true ? .sv : .en)
    }

    /// This language with the Mac's region, which decides 24-hour time.
    var locale: Locale {
        var components = Locale.Components(locale: .current)
        components.languageComponents.languageCode = Locale.LanguageCode(rawValue)
        return Locale(components: components)
    }
}

/// Text for the user, in Swedish and English side by side.
// ponytail: both languages inline, no .lproj for run.sh to bundle; move to a
// String Catalog if a third language turns up.
func L(_ sv: String, _ en: String) -> String {
    Language.current == .sv ? sv : en
}
