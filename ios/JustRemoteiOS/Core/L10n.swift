import Foundation
import os

// MARK: - Live Bilingual Localization (`zh-Hans` + `en`, default `.system`)

public enum AppLanguage: String, CaseIterable, Codable, Sendable, Identifiable, Hashable {
    case system
    case zhHans
    case en

    public var id: String { rawValue }

    /// Resolves whether the effective display language is Simplified Chinese.
    public var isChinese: Bool {
        switch self {
        case .zhHans:
            return true
        case .en:
            return false
        case .system:
            return Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
        }
    }

    public func displayName(in language: AppLanguage? = nil) -> String {
        switch self {
        case .system:
            return L10n.tr("跟随系统", "System", language: language)
        case .zhHans:
            return "中文"
        case .en:
            return "English"
        }
    }
}

public enum L10n {
    private static let lock = OSAllocatedUnfairLock(initialState: AppLanguage.system)

    public static var currentLanguage: AppLanguage {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }

    public static var isChinese: Bool {
        currentLanguage.isChinese
    }

    static func hostMessage(_ message: String, language: AppLanguage? = nil) -> String {
        HostNotice.localized(message, isChinese: (language ?? currentLanguage).isChinese)
    }

    static func serverError(_ error: ServerErrorMessage, language: AppLanguage? = nil) -> String {
        switch error.code {
        case "unauthorized":
            return tr("配对令牌已失效，请重新扫描 Mac 二维码", "Pairing expired. Scan the QR code on your Mac again.", language: language)
        case "rate_limited":
            return tr("验证失败过多，请稍后重试", "Too many failed attempts. Try again later.", language: language)
        default:
            return hostMessage(error.message, language: language)
        }
    }

    public static func tr(_ zh: String, _ en: String, language: AppLanguage? = nil) -> String {
        (language ?? currentLanguage).isChinese ? zh : en
    }
}
