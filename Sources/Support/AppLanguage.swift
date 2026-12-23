import Foundation
import SwiftUI

/// The interface language, chosen in the app rather than taken from the television.
///
/// Ships all 38 languages supported by NuvioTV Android (English, French, and the 36 additional
/// locales including right-to-left Arabic and Hebrew). Selecting a language swaps the lookup
/// bundle, locale, and layout direction in place without requiring a relaunch.
enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system = ""
    case arabic = "ar"
    case bulgarian = "bg"
    case bengali = "bn"
    case bosnian = "bs"
    case czech = "cs"
    case danish = "da"
    case german = "de"
    case greek = "el"
    case english = "en"
    case spanish = "es"
    case spanishLatinAmerica = "es-419"
    case french = "fr"
    case hebrew = "he"
    case hindi = "hi"
    case croatian = "hr"
    case hungarian = "hu"
    case indonesian = "id"
    case italian = "it"
    case japanese = "ja"
    case lithuanian = "lt"
    case norwegian = "nb"
    case dutch = "nl"
    case polish = "pl"
    case portugueseBrazil = "pt-BR"
    case portuguesePortugal = "pt-PT"
    case romanian = "ro"
    case russian = "ru"
    case slovak = "sk"
    case slovenian = "sl"
    case albanian = "sq"
    case serbianLatin = "sr-Latn"
    case swedish = "sv"
    case tamil = "ta"
    case turkish = "tr"
    case ukrainian = "uk"
    case vietnamese = "vi"
    case chineseSimplified = "zh-Hans"
    case chineseTraditional = "zh-Hant"

    var id: String { rawValue }

    /// Named in its own language, matching upstream's `ThemeSettingsScreen` language dialog.
    var displayName: String {
        switch self {
        case .system: return L10n.text("settings.language.system", fallback: "System")
        case .arabic: return "العربية"
        case .bulgarian: return "Български"
        case .bengali: return "বাংলা"
        case .bosnian: return "Bosanski"
        case .czech: return "Čeština"
        case .danish: return "Dansk"
        case .german: return "Deutsch"
        case .greek: return "Ελληνικά"
        case .english: return "English"
        case .spanish: return "Español"
        case .spanishLatinAmerica: return "Español (Latinoamérica)"
        case .french: return "Français"
        case .hebrew: return "עברית"
        case .hindi: return "हिन्दी"
        case .croatian: return "Hrvatski"
        case .hungarian: return "Magyar"
        case .indonesian: return "Bahasa Indonesia"
        case .italian: return "Italiano"
        case .japanese: return "日本語"
        case .lithuanian: return "Lietuvių"
        case .norwegian: return "Norsk bokmål"
        case .dutch: return "Nederlands"
        case .polish: return "Polski"
        case .portugueseBrazil: return "Português (Brasil)"
        case .portuguesePortugal: return "Português (Portugal)"
        case .romanian: return "Română"
        case .russian: return "Русский"
        case .slovak: return "Slovenčina"
        case .slovenian: return "Slovenščina"
        case .albanian: return "Shqip"
        case .serbianLatin: return "Srpski (latinica)"
        case .swedish: return "Svenska"
        case .tamil: return "தமிழ்"
        case .turkish: return "Türkçe"
        case .ukrainian: return "Українська"
        case .vietnamese: return "Tiếng Việt"
        case .chineseSimplified: return "中文 (简体)"
        case .chineseTraditional: return "中文 (繁體)"
        }
    }

    /// System first, then every shipped language sorted by its native display name.
    static var pickerOrder: [AppLanguage] {
        let shipped = allCases.filter { $0 != .system }.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
        return [.system] + shipped
    }

    /// Whether this language reads right-to-left (Arabic, Hebrew, or a system RTL locale).
    var isRTL: Bool {
        switch self {
        case .arabic, .hebrew:
            return true
        case .system:
            let preferred = Locale.preferredLanguages.first ?? Locale.current.identifier
            return Locale.Language(identifier: preferred).characterDirection == .rightToLeft
        default:
            return false
        }
    }

    var layoutDirection: LayoutDirection {
        isRTL ? .rightToLeft : .leftToRight
    }

    var locale: Locale {
        self == .system ? .autoupdatingCurrent : Locale(identifier: rawValue)
    }

    /// Accepts both Apple BCP-47 tags and upstream Android tags (`in`, `iw`, `no`, `zh-CN`, `zh-TW`).
    static func from(_ raw: String?) -> AppLanguage {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let exact = AppLanguage(rawValue: trimmed) { return exact }
        switch trimmed.lowercased() {
        case "in", "id-id": return .indonesian
        case "iw", "he-il": return .hebrew
        case "no", "nb-no", "nn", "nn-no": return .norwegian
        case "zh-cn", "zh-sg", "zh-hans-cn": return .chineseSimplified
        case "zh-tw", "zh-hk", "zh-mo", "zh-hant-tw": return .chineseTraditional
        case "pt-br": return .portugueseBrazil
        case "pt-pt", "pt": return .portuguesePortugal
        case "es-419", "es-mx", "es-ar", "es-co", "es-cl": return .spanishLatinAmerica
        case "sr", "sr-latn", "sr-rs": return .serbianLatin
        default:
            let base = trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)?.lowercased() ?? ""
            return allCases.first { $0.rawValue.lowercased() == base } ?? .system
        }
    }
}

extension L10n {
    /// The table lookups resolve against, replaced when the viewer picks a language.
    ///
    /// Upstream overrides `AppleLanguages` and restarts the activity. A tvOS app cannot restart
    /// itself, so the bundle is swapped instead and the view tree is rebuilt on the setting —
    /// which changes the language in place, with no relaunch to explain to anybody.
    nonisolated(unsafe) private static var table: Bundle = .main
    nonisolated(unsafe) private static var activeLocale: Locale = .autoupdatingCurrent

    static func use(_ language: AppLanguage) {
        activeLocale = language.locale
        guard language != .system,
              let path = Bundle.main.path(forResource: language.rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path)
        else {
            table = .main
            return
        }
        table = bundle
    }

    static func text(_ key: String, fallback: String? = nil) -> String {
        NSLocalizedString(key, bundle: table, value: fallback ?? key, comment: "")
    }

    /// A localised string with values substituted into it.
    ///
    /// **`String` rather than `CVarArg`, and that is the whole point of this signature.** With
    /// `CVarArg` the compiler accepts an `Int` for a `%@`, and `String(format:)` then reads the
    /// integer as an object pointer and crashes — which is what the in-player Episodes panel did
    /// for every series, from the day it shipped, because it passed a season number to
    /// `"Season %@"`. Requiring `String` turns that into a compile error.
    ///
    /// The tables therefore use `%@` and nothing else, which is also the kinder contract for a
    /// translator: one specifier to recognise, and no way to reorder it into a type mismatch.
    static func format(_ key: String, fallback: String, _ arguments: String...) -> String {
        String(format: text(key, fallback: fallback), locale: activeLocale, arguments: arguments)
    }
}
