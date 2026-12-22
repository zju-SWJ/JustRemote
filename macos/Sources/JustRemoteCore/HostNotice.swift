import Foundation

/// Both targets compile this catalog. The raw values are the existing v1 wire messages.
/// Keep them stable so newer clients also recognize notifications from older hosts.
public enum HostNotice: String, CaseIterable, Sendable {
    case invalidTransferID = "无效的传输标识"
    case tooManyTransfers = "并发文件传输过多，请稍后再试"
    case fileTooLarge = "文件超过 50 MB 上限"
    case transferNotFound = "文件传输不存在或已取消"
    case invalidChunkIndex = "文件分片顺序无效"
    case invalidBase64 = "文件数据解码失败"
    case emptyFile = "文件内容为空"
    case integrityMismatch = "文件传输不完整或校验失败，请重试"
    case saveFailed = "保存文件失败，请检查 Mac 下载文件夹的权限和可用空间"
    case temporaryFile = "无法创建临时文件"
    case expiredOffer = "文件已失效，请在 Mac 上重新复制"
    case unavailableFile = "文件不可用或超过 50 MB 限制"
    case changedAfterCopy = "文件在复制后发生变化，请在 Mac 上重新复制"
    case sendTimeout = "网络拥塞导致文件发送超时，请重试"
    case changedDuringTransfer = "文件在传输过程中发生变化，请重试"
    case readFailed = "无法读取文件，请检查 Mac 上的文件权限"
    case privacyDisabled = "已在 Mac 本机退出隐私模式"
    case captureFailed = "无法启动屏幕捕获：请检查屏幕录制权限"
    case invalidMessage = "无法解析控制消息"
    case keyboardPermission = "需要开启辅助功能权限以注入键盘和文本"
    case passwordPermission = "需要开启辅助功能权限以直接输入密码"
    case appSwitchFailed = "无法切换到该应用"
    case targetNotFound = "目标不存在或已关闭"
    case wakeFailed = "唤醒请求失败"
    case accessibilityPermission = "请在系统设置中开启辅助功能权限"
    case unsupportedAction = "不支持的操作"
    case virtualDisplayFailed = "无法创建虚拟屏"
    case virtualDisplayUnavailable = "当前系统无法创建虚拟显示器，已保持原显示器"
    case virtualDisplayTimeout = "虚拟显示器注册超时，已回退原显示器"
    case waitingForPermission = "等待屏幕录制权限以获取显示器列表"
    case switchFailed = "无法切换目标"
    case streamInterrupted = "捕获流中断且无法恢复"
    case micDriverNotInstalled = "请先在 Mac 菜单栏轻远控中安装虚拟麦克风"
    case micStartFailed = "无法启动虚拟麦克风，请重试"

    public var english: String {
        switch self {
        case .invalidTransferID: return "Invalid transfer ID."
        case .tooManyTransfers: return "Too many transfers are in progress. Try again shortly."
        case .fileTooLarge: return "The file exceeds the 50 MB limit."
        case .transferNotFound: return "This transfer was canceled or no longer exists."
        case .invalidChunkIndex: return "File chunks arrived out of order. Try sending the file again."
        case .invalidBase64: return "Couldn’t decode the file data."
        case .emptyFile: return "The file is empty."
        case .integrityMismatch: return "The transfer was incomplete or failed verification. Try again."
        case .saveFailed: return "Couldn’t save the file. Check free space and access to Downloads on your Mac."
        case .temporaryFile: return "Couldn’t create a temporary file on your Mac."
        case .expiredOffer: return "This file is no longer available. Copy it again on your Mac."
        case .unavailableFile: return "The file is unavailable or exceeds the 50 MB limit."
        case .changedAfterCopy: return "The file has changed. Copy it again on your Mac."
        case .sendTimeout: return "The transfer timed out. Check your connection and try again."
        case .changedDuringTransfer: return "The file changed during the transfer. Try again."
        case .readFailed: return "Couldn’t read the file. Check its permissions on your Mac."
        case .privacyDisabled: return "Privacy mode was turned off on your Mac."
        case .captureFailed: return "Can’t capture the screen. Check Screen Recording permission on your Mac."
        case .invalidMessage: return "Your Mac couldn’t read the control message."
        case .keyboardPermission: return "Allow Accessibility access on your Mac to send keystrokes and text."
        case .passwordPermission: return "Allow Accessibility access on your Mac to type passwords."
        case .appSwitchFailed: return "Couldn’t switch to this app."
        case .targetNotFound: return "The selected display or window is no longer available."
        case .wakeFailed: return "Couldn’t wake the display."
        case .accessibilityPermission: return "Allow Accessibility access in System Settings on your Mac."
        case .unsupportedAction: return "Unsupported action"
        case .virtualDisplayFailed: return "Couldn’t create a virtual display."
        case .virtualDisplayUnavailable: return "Virtual displays are unavailable. Keeping the original display."
        case .virtualDisplayTimeout: return "The virtual display timed out. Switched back to the original display."
        case .waitingForPermission: return "Allow Screen Recording to see the list of displays."
        case .switchFailed: return "Couldn’t switch the display or window"
        case .streamInterrupted: return "Couldn’t resume screen capture"
        case .micDriverNotInstalled: return "Install the Virtual Microphone from the JustRemote menu bar on your Mac first."
        case .micStartFailed: return "Couldn’t start the virtual microphone. Try again."
        }
    }

    /// Only translate host-generated notices. Never apply this to user text or filenames.
    public static func localized(_ message: String, isChinese: Bool) -> String {
        guard !isChinese else { return message }
        if let notice = Self(rawValue: message) { return notice.english }
        for prefix in [Self.unsupportedAction, .switchFailed, .streamInterrupted] {
            let marker = prefix.rawValue + "："
            if message.hasPrefix(marker) {
                return prefix.english + ": " + message.dropFirst(marker.count)
            }
        }
        // Older hosts embedded an OS-localized error (sometimes with a path) in this notice.
        if message.hasPrefix("保存文件失败：") {
            return message == "保存文件失败：" + temporaryFile.rawValue ? temporaryFile.english : saveFailed.english
        }
        return message
    }

    public static func displayName(_ name: String, isChinese: Bool) -> String {
        if name.contains("JustRemote") || name.contains("轻远控") {
            return isChinese ? "虚拟显示器" : "Virtual Display"
        }
        if name == "内建显示器" || name == "Built-in Display" {
            return isChinese ? "内建显示器" : "Built-in Display"
        }
        guard !isChinese else { return name }
        let external = "外接显示器"
        if name == external { return "External Display" }
        if name.hasPrefix(external + " ") {
            return "External Display" + name.dropFirst(external.count)
        }
        return name
    }
}

#if os(macOS)
public enum HostLanguage {
    public static func isChinese(
        storedLanguage: String? = UserDefaults.standard.string(forKey: "JustRemote.appLanguage"),
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> Bool {
        switch storedLanguage {
        case "zh-Hans": return true
        case "en": return false
        default: return preferredLanguages.first?.lowercased().hasPrefix("zh") ?? true
        }
    }

    static func text(_ zh: String, _ en: String) -> String {
        isChinese() ? zh : en
    }
}
#endif
