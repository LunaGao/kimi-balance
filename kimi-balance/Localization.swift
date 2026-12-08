import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case chinese = "zh-Hans"
    case english = "en"

    static let storageKey = "appLanguage"

    static var preferred: AppLanguage {
        Locale.preferredLanguages.first?.hasPrefix("zh") == true ? .chinese : .english
    }

    static var current: AppLanguage {
        guard let rawValue = UserDefaults.standard.string(forKey: storageKey),
              let language = AppLanguage(rawValue: rawValue) else { return preferred }
        return language
    }

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .chinese: "中文"
        case .english: "English"
        }
    }

    fileprivate var bundle: Bundle {
        if let path = Bundle.main.path(forResource: rawValue, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            return bundle
        }
        if let path = Bundle.main.path(forResource: AppLanguage.english.rawValue, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            return bundle
        }
        return .main
    }
}

func localized(_ key: String, _ arguments: CVarArg...) -> String {
    let format = NSLocalizedString(
        key,
        tableName: nil,
        bundle: AppLanguage.current.bundle,
        value: key,
        comment: ""
    )
    return arguments.isEmpty ? format : String(format: format, arguments: arguments)
}

func localizedExpirationTime(_ expirationTime: String) -> String {
    var text = expirationTime.trimmingCharacters(in: .whitespacesAndNewlines)
    let prefixes = [
        "有效期至", "有效期", "截止日期", "截止时间", "截止至", "截止于", "截至",
        "到期时间", "到期日", "到期", "截止",
        "Expires on", "Expires at", "Expires", "Expiry date", "Valid until"
    ]
    for prefix in prefixes {
        guard text.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil else { continue }
        text = String(text.dropFirst(prefix.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: " :："))
        break
    }
    for suffix in ["到期", "截止"] where text.hasSuffix(suffix) {
        text = String(text.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        break
    }
    return text
}

func localizedResetTime(_ resetTime: String) -> String {
    let text = resetTime.trimmingCharacters(in: .whitespacesAndNewlines)
    switch AppLanguage.current {
    case .english:
        let suffix = "后重置"
        guard text.hasSuffix(suffix) else { return resetTime }
        let time = text.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
        return localized("usage.reset_after", time)
    case .chinese:
        for prefix in ["Reset after ", "Resets after "] {
            guard text.range(of: prefix, options: [.anchored, .caseInsensitive]) != nil else {
                continue
            }
            let time = text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            return localized("usage.reset_after", time)
        }
        return resetTime
    }
}
