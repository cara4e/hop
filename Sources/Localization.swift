import Foundation

enum AppLanguage: String, CaseIterable {
    case system = "system"
    case zhHans = "zh-Hans"
    case en = "en"

    static var current: AppLanguage {
        get {
            let raw = UserDefaults.standard.string(forKey: "appLanguage") ?? "system"
            return AppLanguage(rawValue: raw) ?? .system
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "appLanguage")
        }
    }

    var resolvedCode: String {
        switch self {
        case .zhHans:
            return "zh-Hans"
        case .en:
            return "en"
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            if preferred.hasPrefix("zh-Hant") || preferred.hasPrefix("zh-TW") || preferred.hasPrefix("zh-HK") {
                return "zh-Hant"
            }
            if preferred.hasPrefix("zh") {
                return "zh-Hans"
            }
            return "en"
        }
    }

    var bundle: Bundle {
        let code = resolvedCode
        if let path = Bundle.main.path(forResource: code, ofType: "lproj"),
           let bundle = Bundle(path: path)
        {
            return bundle
        }
        if let path = Bundle.main.path(forResource: "en", ofType: "lproj"),
           let bundle = Bundle(path: path)
        {
            return bundle
        }
        return .main
    }
}

func localized(_ key: String, _ arguments: CVarArg...) -> String {
    let text = AppLanguage.current.bundle.localizedString(forKey: key, value: nil, table: nil)
    return arguments.isEmpty ? text : String(format: text, locale: Locale.current, arguments: arguments)
}
