import Foundation
import JustRemoteCore

/// User-selectable app language with automatic system-locale default.
enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case zhHans = "zh-Hans"
    case en

    var id: String { rawValue }

    static let storageKey = "JustRemote.appLanguage"

    static var current: AppLanguage {
        let raw = UserDefaults.standard.string(forKey: storageKey) ?? AppLanguage.system.rawValue
        return AppLanguage(rawValue: raw) ?? .system
    }

    var brandName: String {
        t("轻远控", "JustRemote")
    }

    var isChinese: Bool {
        switch self {
        case .zhHans:
            return true
        case .en:
            return false
        case .system:
            return Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? true
        }
    }

    func t(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }

    func menuLabel(in current: AppLanguage) -> String {
        switch self {
        case .system:
            return current.t("跟随系统", "System")
        case .zhHans:
            return "中文"
        case .en:
            return "English"
        }
    }

    func statusSummary(isRunning: Bool, isPaused: Bool, clientCount: Int) -> String {
        if !isRunning {
            return isPaused ? t("已暂停", "Paused") : t("未启动", "Stopped")
        }
        if clientCount == 0 {
            return t("等待连接", "Ready")
        }
        if isChinese {
            return "已连接 \(clientCount) 台"
        }
        return clientCount == 1 ? "1 Connected" : "\(clientCount) Connected"
    }

    func transportLabel(_ transport: ClientTransport) -> String {
        switch transport {
        case .lan:
            return t("局域网", "LAN")
        case .tailscale:
            return "Tailscale"
        case .loopback:
            return t("本机", "Local")
        case .unknown:
            return t("未知", "Unknown")
        }
    }

    func displayName(_ display: DisplayInfo) -> String {
        if display.name.contains("JustRemote") || display.name.contains("轻远控") {
            return t("虚拟显示器", "Virtual Display")
        }
        guard !isChinese else { return display.name }
        if display.name == "内建显示器" {
            return "Built-in Display"
        }
        if display.name.hasPrefix("外接显示器 · ") {
            let suffix = display.name.dropFirst("外接显示器 · ".count)
            return "External · \(suffix)"
        }
        if display.name.hasPrefix("外接显示器") {
            return display.name.replacingOccurrences(of: "外接显示器", with: "External Display")
        }
        return display.name
    }

    func activeTargetLabel(
        target: ActiveTarget,
        displays: [DisplayInfo],
        windows: [WindowInfo]
    ) -> String {
        switch target.type {
        case .display:
            if let display = displays.first(where: { $0.id == target.id }) {
                return displayName(display)
            }
            return isChinese ? "显示器 #\(target.id)" : "Display #\(target.id)"
        case .window:
            if let win = windows.first(where: { $0.id == target.id }) {
                if win.title.hasPrefix(win.appName) {
                    return win.title
                }
                return "\(win.appName) · \(win.title)"
            }
            return isChinese ? "窗口 #\(target.id)" : "Window #\(target.id)"
        }
    }
}
