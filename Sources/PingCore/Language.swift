import Foundation

public enum Language: String, CaseIterable, Identifiable {
    case zh, en

    public static let storageKey = "language"

    /// Chinese if the system prefers it, otherwise English.
    public static var systemDefault: Language {
        Locale.preferredLanguages.first?.hasPrefix("zh") == true ? .zh : .en
    }

    /// The language currently chosen in the app (for code without access to the view's setting).
    public static var current: Language {
        UserDefaults.standard.string(forKey: storageKey).flatMap(Language.init(rawValue:)) ?? systemDefault
    }

    public var id: Self { self }

    /// Native name, so each option is recognizable whichever language is active.
    public var name: String {
        switch self {
        case .zh: return "中文"
        case .en: return "English"
        }
    }

    /// Picks the string for this language.
    public func pick(_ zh: String, _ en: String) -> String {
        self == .zh ? zh : en
    }
}
