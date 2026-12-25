import Combine
import Foundation

// MARK: - Saved Mac Host Model

public struct SavedMacHost: Codable, Identifiable, Equatable, Sendable, Hashable {
    public let id: UUID
    public var hostName: String
    public var lanURL, bonjourURL, tsURL, macAddress: String?
    public var preferredZoomScale: Double?
    public var token: String
    public var lastConnectedAt: Date?

    public static let minPreferredZoomScale = 1.05
    public static let maxPreferredZoomScale = 4.0

    public static func normalizePreferredZoomScale(_ scale: Double?) -> Double? {
        scale.flatMap { $0 > minPreferredZoomScale ? min($0, maxPreferredZoomScale) : nil }
    }

    public init(
        id: UUID = UUID(), hostName: String, lanURL: String? = nil, bonjourURL: String? = nil,
        tsURL: String? = nil, macAddress: String? = nil, preferredZoomScale: Double? = nil,
        token: String, lastConnectedAt: Date? = nil
    ) {
        self.id = id; self.hostName = hostName
        self.lanURL = Self.normalizeBaseURL(lanURL); self.bonjourURL = Self.normalizeBaseURL(bonjourURL)
        self.tsURL = Self.normalizeBaseURL(tsURL); self.macAddress = WakeOnLAN.normalizeMACAddress(macAddress)
        self.preferredZoomScale = Self.normalizePreferredZoomScale(preferredZoomScale)
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines); self.lastConnectedAt = lastConnectedAt
    }

    public var primaryDisplayAddress: String {
        for raw in [lanURL, bonjourURL, tsURL].compactMap({ $0 }) {
            if let url = URL(string: raw), let host = url.host {
                return url.port.map { "\(host):\($0)" } ?? host
            }
        }
        return hostName
    }

    public struct ProbeCandidate: Equatable, Sendable {
        public let baseURL: String
        public let transport: TransportRoute
        public init(baseURL: String, transport: TransportRoute) { self.baseURL = baseURL; self.transport = transport }
    }

    public var probeCandidates: [ProbeCandidate] {
        var result: [ProbeCandidate] = [], seen = Set<String>()
        for (url, route): (String?, TransportRoute) in [(lanURL, .lan), (bonjourURL, .bonjour), (tsURL, .tailscale)] {
            guard let norm = Self.normalizeBaseURL(url), seen.insert(norm).inserted else { continue }
            result.append(ProbeCandidate(baseURL: norm, transport: route))
        }
        return result
    }

    public static func normalizeBaseURL(_ raw: String?) -> String? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("ws://") { trimmed = "http://" + trimmed.dropFirst(5) }
        else if trimmed.lowercased().hasPrefix("wss://") { trimmed = "https://" + trimmed.dropFirst(6) }
        else if !trimmed.contains("://") { trimmed = "http://" + trimmed }
        guard var comps = URLComponents(string: trimmed), let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = comps.host, !host.isEmpty else { return nil }
        comps.scheme = scheme; comps.path = ""; comps.query = nil; comps.fragment = nil
        return comps.string?.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

// MARK: - Quick Shortcuts & Edge Capsule / Touch Bar Actions

public enum QuickDockItemKind: Codable, Equatable, Hashable, Sendable {
    case shortcut(key: String, code: String, modifiers: [String])
}

public struct QuickDockItem: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public var title, symbol: String
    public var kind: QuickDockItemKind

    public init(id: String, title: String, symbol: String, kind: QuickDockItemKind) {
        self.id = id; self.title = title; self.symbol = symbol; self.kind = kind
    }

    public static let presetEsc = QuickDockItem(id: "preset.esc", title: "Esc", symbol: "escape", kind: .shortcut(key: "Escape", code: "Escape", modifiers: []))
    public static let presetCopy = QuickDockItem(id: "preset.copy", title: "⌘C", symbol: "doc.on.doc", kind: .shortcut(key: "c", code: "KeyC", modifiers: ["cmd"]))
    public static let presetPaste = QuickDockItem(id: "preset.paste", title: "⌘V", symbol: "doc.on.clipboard", kind: .shortcut(key: "v", code: "KeyV", modifiers: ["cmd"]))
    public static let presetUndo = QuickDockItem(id: "preset.undo", title: "⌘Z", symbol: "arrow.uturn.backward", kind: .shortcut(key: "z", code: "KeyZ", modifiers: ["cmd"]))
    public static let presetSave = QuickDockItem(id: "preset.save", title: "⌘S", symbol: "square.and.arrow.down", kind: .shortcut(key: "s", code: "KeyS", modifiers: ["cmd"]))
    public static let presetSpotlight = QuickDockItem(id: "preset.spotlight", title: "⌘Space", symbol: "magnifyingglass", kind: .shortcut(key: " ", code: "Space", modifiers: ["cmd"]))

    public static let presetCapsuleShortcuts: [QuickDockItem] = [.presetEsc, .presetCopy, .presetPaste, .presetUndo, .presetSave, .presetSpotlight]

    public func localizedTitle(in language: AppLanguage? = nil) -> String { title }

    private static let holdableModifierCodes: Set<String> = [
        "Fn", "Function", "AltRight", "MetaRight", "ControlRight", "ShiftRight", "AltLeft", "MetaLeft", "ControlLeft", "ShiftLeft"
    ]

    public var isHoldableModifierShortcut: Bool {
        if case .shortcut(_, let code, let mods) = kind { return mods.isEmpty && Self.holdableModifierCodes.contains(code) }
        return false
    }

    public static func customShortcut(id: String = "custom.\(UUID().uuidString)", title: String, symbol: String = "command",
                                      key: String, code: String, modifiers: [String]) -> QuickDockItem {
        QuickDockItem(id: id, title: title, symbol: symbol, kind: .shortcut(key: key, code: code, modifiers: modifiers))
    }
}

public enum CapsuleActionID: Codable, Hashable, Sendable, Identifiable {
    case voice, phoneMic, keyboard, paste, audio, connectionStatus, settings, disconnect
    case lockInput, sendFile, unlockMac, missionControl, launchpad, showDesktop, touchMode, windowFocusMode
    case shortcut(String)

    public var id: String {
        switch self {
        case .voice: return "voice"; case .phoneMic: return "phoneMic"; case .keyboard: return "keyboard"
        case .paste: return "paste"; case .audio: return "audio"; case .connectionStatus: return "connectionStatus"
        case .settings: return "settings"; case .disconnect: return "disconnect"; case .lockInput: return "lockInput"
        case .sendFile: return "sendFile"; case .unlockMac: return "unlockMac"; case .missionControl: return "missionControl"
        case .launchpad: return "launchpad"; case .showDesktop: return "showDesktop"; case .touchMode: return "touchMode"
        case .windowFocusMode: return "windowFocusMode"; case .shortcut(let k): return "shortcut:\(k)"
        }
    }

    public static let allBuiltIns: [CapsuleActionID] = [
        .voice, .phoneMic, .keyboard, .paste, .audio, .connectionStatus, .settings, .disconnect,
        .touchMode, .windowFocusMode, .lockInput, .sendFile, .unlockMac, .missionControl, .launchpad, .showDesktop
    ]

    public var isHideable: Bool { self != .settings }
    public var isDestructive: Bool { self == .disconnect }

    public func localizedTitle(in language: AppLanguage? = nil, shortcutLookup: ((String) -> QuickDockItem?)? = nil) -> String {
        switch self {
        case .voice: return L10n.tr("语音", "Voice", language: language)
        case .phoneMic: return L10n.tr("手机麦克风", "Phone Mic", language: language)
        case .keyboard: return L10n.tr("键盘", "Keyboard", language: language)
        case .paste: return L10n.tr("粘贴", "Paste", language: language)
        case .audio: return L10n.tr("声音", "Audio", language: language)
        case .connectionStatus: return L10n.tr("连接状态", "Connection", language: language)
        case .settings: return L10n.tr("设置", "Settings", language: language)
        case .disconnect: return L10n.tr("断开连接", "Disconnect", language: language)
        case .lockInput: return L10n.tr("锁定输入", "Lock Input", language: language)
        case .sendFile: return L10n.tr("发送文件", "Send File", language: language)
        case .unlockMac: return KeychainStore.currentBiometricKind().unlockTitle(in: language)
        case .missionControl: return L10n.tr("调度中心", "Mission Control", language: language)
        case .launchpad: return L10n.tr("启动台", "Launchpad", language: language)
        case .showDesktop: return L10n.tr("显示桌面", "Show Desktop", language: language)
        case .touchMode: return L10n.tr("触控方式", "Touch Input", language: language)
        case .windowFocusMode: return L10n.tr("单窗专注", "Window Focus", language: language)
        case .shortcut(let id): return shortcutLookup?(id)?.localizedTitle(in: language) ?? id
        }
    }

    public func systemImage(isActive: Bool = false) -> String {
        switch self {
        case .voice: return isActive ? "mic.fill" : "mic"
        case .phoneMic: return "waveform.and.mic"
        case .keyboard: return isActive ? "keyboard.chevron.compact.down" : "keyboard"
        case .paste: return "doc.on.clipboard"
        case .audio: return isActive ? "speaker.wave.2.fill" : "speaker.slash"
        case .connectionStatus: return "circle.fill"
        case .settings: return "gearshape"
        case .disconnect: return "rectangle.portrait.and.arrow.right"
        case .lockInput: return isActive ? "lock.fill" : "lock"
        case .sendFile: return "doc.badge.arrow.up"
        case .unlockMac: return KeychainStore.currentBiometricKind().systemImage
        case .missionControl: return "rectangle.3.group"
        case .launchpad: return "square.grid.3x3"
        case .showDesktop: return "menubar.dock.rectangle"
        case .touchMode: return isActive ? "hand.tap.fill" : "hand.point.up.left"
        case .windowFocusMode: return isActive ? "macwindow.badge.plus" : "macwindow"
        case .shortcut: return "command"
        }
    }
}

struct LossyCapsuleAction: Decodable {
    let value: CapsuleActionID?
    init(from decoder: Decoder) { value = try? CapsuleActionID(from: decoder) }
}

enum CapsuleActionListHelper {
    static func hiddenItems(active: Set<CapsuleActionID>, allShortcuts: [QuickDockItem]) -> [CapsuleActionID] {
        CapsuleActionID.allBuiltIns.filter { !active.contains($0) }
            + allShortcuts.map { CapsuleActionID.shortcut($0.id) }.filter { !active.contains($0) }
    }

    static func moveElements(in array: inout [CapsuleActionID], fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.sorted().compactMap { $0 >= 0 && $0 < array.count ? array[$0] : nil }
        guard !moving.isEmpty else { return }
        let removedBefore = source.filter { $0 < destination }.count
        for idx in source.sorted(by: >) where idx >= 0 && idx < array.count { array.remove(at: idx) }
        array.insert(contentsOf: moving, at: min(max(destination - removedBefore, 0), array.count))
    }

    static func insert(_ item: CapsuleActionID, into array: inout [CapsuleActionID], at index: Int?) {
        if let index { array.insert(item, at: min(max(index, 0), array.count)) } else { array.append(item) }
    }
}

public struct CapsuleLayoutConfig: Codable, Equatable, Sendable {
    public static let maxCollapsedCount = 4
    public var collapsedItems: [CapsuleActionID]
    public var expandedItems: [CapsuleActionID]
    public var backgroundTransparency: Double = 0

    public static let defaultLayout = CapsuleLayoutConfig(
        collapsedItems: [.keyboard, .connectionStatus],
        expandedItems: [.voice, .paste, .audio, .windowFocusMode, .settings]
    )

    public init(collapsedItems: [CapsuleActionID] = defaultLayout.collapsedItems, expandedItems: [CapsuleActionID] = defaultLayout.expandedItems) {
        self.collapsedItems = collapsedItems; self.expandedItems = expandedItems; normalizeInvariants()
    }

    enum CodingKeys: String, CodingKey { case collapsedItems, expandedItems, backgroundTransparency }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        backgroundTransparency = try c.decodeIfPresent(Double.self, forKey: .backgroundTransparency) ?? 0
        collapsedItems = (try c.decodeIfPresent([LossyCapsuleAction].self, forKey: .collapsedItems))?.compactMap(\.value) ?? Self.defaultLayout.collapsedItems
        expandedItems = (try c.decodeIfPresent([LossyCapsuleAction].self, forKey: .expandedItems))?.compactMap(\.value) ?? Self.defaultLayout.expandedItems
        normalizeInvariants()
    }

    public var canAddToCollapsed: Bool { collapsedItems.count < Self.maxCollapsedCount }
    public func contains(_ item: CapsuleActionID) -> Bool { collapsedItems.contains(item) || expandedItems.contains(item) }
    public func hiddenItems(allShortcuts: [QuickDockItem]) -> [CapsuleActionID] {
        CapsuleActionListHelper.hiddenItems(active: Set(collapsedItems).union(expandedItems), allShortcuts: allShortcuts)
    }

    @discardableResult
    public mutating func moveToCollapsed(_ item: CapsuleActionID, at index: Int? = nil) -> Bool {
        if let existing = collapsedItems.firstIndex(of: item) {
            if let index {
                let target = min(max(index, 0), max(collapsedItems.count - 1, 0))
                if target != existing { collapsedItems.remove(at: existing); collapsedItems.insert(item, at: target) }
            }
            normalizeInvariants(); return true
        }
        guard collapsedItems.count < Self.maxCollapsedCount else { return false }
        expandedItems.removeAll { $0 == item }
        CapsuleActionListHelper.insert(item, into: &collapsedItems, at: index)
        normalizeInvariants(); return true
    }

    public mutating func moveToExpanded(_ item: CapsuleActionID, at index: Int? = nil) {
        collapsedItems.removeAll { $0 == item }; expandedItems.removeAll { $0 == item }
        CapsuleActionListHelper.insert(item, into: &expandedItems, at: index)
        normalizeInvariants()
    }

    @discardableResult
    public mutating func hide(_ item: CapsuleActionID) -> Bool {
        guard item.isHideable else { return false }
        collapsedItems.removeAll { $0 == item }; expandedItems.removeAll { $0 == item }
        normalizeInvariants(); return true
    }

    public mutating func reorderCollapsed(fromOffsets source: IndexSet, toOffset destination: Int) {
        CapsuleActionListHelper.moveElements(in: &collapsedItems, fromOffsets: source, toOffset: destination); normalizeInvariants()
    }
    public mutating func reorderExpanded(fromOffsets source: IndexSet, toOffset destination: Int) {
        CapsuleActionListHelper.moveElements(in: &expandedItems, fromOffsets: source, toOffset: destination); normalizeInvariants()
    }
    public mutating func pruneDeletedShortcut(_ id: String) {
        let target = CapsuleActionID.shortcut(id)
        collapsedItems.removeAll { $0 == target }; expandedItems.removeAll { $0 == target }; normalizeInvariants()
    }
    public mutating func resetToDefault() { self = Self.defaultLayout }

    private mutating func normalizeInvariants() {
        var seen = Set<CapsuleActionID>(), cleanCollapsed: [CapsuleActionID] = [], overflow: [CapsuleActionID] = []
        for item in collapsedItems where seen.insert(item).inserted {
            if cleanCollapsed.count < Self.maxCollapsedCount { cleanCollapsed.append(item) } else { overflow.append(item) }
        }
        var cleanExpanded = overflow
        for item in expandedItems where seen.insert(item).inserted { cleanExpanded.append(item) }
        if !seen.contains(.settings) { cleanExpanded.append(.settings) }
        collapsedItems = cleanCollapsed; expandedItems = cleanExpanded
    }
}

public struct TouchBarLayoutConfig: Codable, Equatable, Sendable {
    public var items: [CapsuleActionID]
    public static let defaultLayout = TouchBarLayoutConfig(items: [.keyboard, .voice, .phoneMic, .paste, .sendFile, .missionControl, .audio, .settings])

    public init(items: [CapsuleActionID] = defaultLayout.items) { self.items = items; normalizeInvariants() }
    enum CodingKeys: String, CodingKey { case items }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try c.decodeIfPresent([LossyCapsuleAction].self, forKey: .items))?.compactMap(\.value) ?? Self.defaultLayout.items
        normalizeInvariants()
    }

    public func contains(_ item: CapsuleActionID) -> Bool { items.contains(item) }
    public func hiddenItems(allShortcuts: [QuickDockItem]) -> [CapsuleActionID] {
        CapsuleActionListHelper.hiddenItems(active: Set(items), allShortcuts: allShortcuts)
    }
    public mutating func add(_ item: CapsuleActionID, at index: Int? = nil) {
        items.removeAll { $0 == item }; CapsuleActionListHelper.insert(item, into: &items, at: index); normalizeInvariants()
    }
    @discardableResult
    public mutating func remove(_ item: CapsuleActionID) -> Bool {
        guard item.isHideable else { return false }; items.removeAll { $0 == item }; normalizeInvariants(); return true
    }
    public mutating func reorder(fromOffsets source: IndexSet, toOffset destination: Int) {
        CapsuleActionListHelper.moveElements(in: &items, fromOffsets: source, toOffset: destination); normalizeInvariants()
    }
    public mutating func pruneDeletedShortcut(_ id: String) { items.removeAll { $0 == .shortcut(id) }; normalizeInvariants() }
    public mutating func resetToDefault() { self = Self.defaultLayout }

    private mutating func normalizeInvariants() {
        var seen = Set<CapsuleActionID>(), clean: [CapsuleActionID] = []
        for item in items where seen.insert(item).inserted { clean.append(item) }
        if !seen.contains(.settings) { clean.append(.settings) }
        items = clean
    }
}

public enum TouchInputMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case trackpad, direct
    public var id: String { rawValue }
    public func displayName(in language: AppLanguage? = nil) -> String {
        self == .trackpad ? L10n.tr("触控板", "Trackpad", language: language) : L10n.tr("直触", "Direct Touch", language: language)
    }
    public func modeBadgeText(in language: AppLanguage? = nil) -> String {
        self == .trackpad ? L10n.tr("触控板模式", "Trackpad Mode", language: language) : L10n.tr("直触模式", "Direct Touch Mode", language: language)
    }
}

public enum ViewDisplayMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case fullDesktop, windowFocus
    public var id: String { rawValue }
    public func displayName(in language: AppLanguage? = nil) -> String {
        self == .fullDesktop ? L10n.tr("完整桌面", "Full Desktop", language: language) : L10n.tr("单窗专注", "Window Focus", language: language)
    }
    public func modeBadgeText(in language: AppLanguage? = nil) -> String { displayName(in: language) }
}

public struct UserPreferences: Codable, Equatable, Sendable {
    public static let minDisplayScaleFactor: Double = 0.50
    public static let maxDisplayScaleFactor: Double = 1.25

    public var trackpadSensitivity: Double
    public var naturalScroll: Bool
    public var customQuickItems: [QuickDockItem]
    public var capsuleLayout: CapsuleLayoutConfig
    public var touchBarLayout: TouchBarLayoutConfig
    public var language: AppLanguage
    public var audioMuted: Bool
    public var hoverKeyboardCollapsed: Bool
    public var displayScaleFactor: Double
    public var touchInputMode: TouchInputMode
    public var viewDisplayMode: ViewDisplayMode
    public var autoShowKeyboardOnTextFocus: Bool

    public init(
        trackpadSensitivity: Double = 1.25, naturalScroll: Bool = true, customQuickItems: [QuickDockItem] = [],
        capsuleLayout: CapsuleLayoutConfig = .defaultLayout, touchBarLayout: TouchBarLayoutConfig = .defaultLayout,
        language: AppLanguage = .system, audioMuted: Bool = true, hoverKeyboardCollapsed: Bool = false,
        displayScaleFactor: Double = 1.0, touchInputMode: TouchInputMode = .trackpad,
        viewDisplayMode: ViewDisplayMode = .fullDesktop, autoShowKeyboardOnTextFocus: Bool = true
    ) {
        self.trackpadSensitivity = min(max(trackpadSensitivity, 0.4), 2.5)
        self.naturalScroll = naturalScroll; self.customQuickItems = customQuickItems
        self.capsuleLayout = capsuleLayout; self.touchBarLayout = touchBarLayout
        self.language = language; self.audioMuted = audioMuted; self.hoverKeyboardCollapsed = hoverKeyboardCollapsed
        self.displayScaleFactor = min(max(displayScaleFactor, Self.minDisplayScaleFactor), Self.maxDisplayScaleFactor)
        self.touchInputMode = touchInputMode; self.viewDisplayMode = viewDisplayMode
        self.autoShowKeyboardOnTextFocus = autoShowKeyboardOnTextFocus
    }

    public var allCapsuleShortcuts: [QuickDockItem] { QuickDockItem.presetCapsuleShortcuts + customQuickItems }

    public func resolveCapsuleShortcut(id: String) -> QuickDockItem? {
        QuickDockItem.presetCapsuleShortcuts.first(where: { $0.id == id }) ?? customQuickItems.first(where: { $0.id == id })
    }

    private struct LossyQuickDockItem: Decodable {
        let value: QuickDockItem?
        init(from decoder: Decoder) { value = try? QuickDockItem(from: decoder) }
    }

    enum CodingKeys: String, CodingKey {
        case trackpadSensitivity, naturalScroll, customQuickItems, capsuleLayout, touchBarLayout
        case language, audioMuted, hoverKeyboardCollapsed, displayScaleFactor, touchInputMode, viewDisplayMode, autoShowKeyboardOnTextFocus
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trackpadSensitivity = min(max(try c.decodeIfPresent(Double.self, forKey: .trackpadSensitivity) ?? 1.25, 0.4), 2.5)
        naturalScroll = try c.decodeIfPresent(Bool.self, forKey: .naturalScroll) ?? true
        customQuickItems = (try c.decodeIfPresent([LossyQuickDockItem].self, forKey: .customQuickItems))?.compactMap(\.value) ?? []
        capsuleLayout = try c.decodeIfPresent(CapsuleLayoutConfig.self, forKey: .capsuleLayout) ?? .defaultLayout
        touchBarLayout = try c.decodeIfPresent(TouchBarLayoutConfig.self, forKey: .touchBarLayout) ?? .defaultLayout
        language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        audioMuted = try c.decodeIfPresent(Bool.self, forKey: .audioMuted) ?? true
        hoverKeyboardCollapsed = try c.decodeIfPresent(Bool.self, forKey: .hoverKeyboardCollapsed) ?? false
        displayScaleFactor = min(max(try c.decodeIfPresent(Double.self, forKey: .displayScaleFactor) ?? 1.0, Self.minDisplayScaleFactor), Self.maxDisplayScaleFactor)
        touchInputMode = try c.decodeIfPresent(TouchInputMode.self, forKey: .touchInputMode) ?? .trackpad
        viewDisplayMode = try c.decodeIfPresent(ViewDisplayMode.self, forKey: .viewDisplayMode) ?? .fullDesktop
        autoShowKeyboardOnTextFocus = try c.decodeIfPresent(Bool.self, forKey: .autoShowKeyboardOnTextFocus) ?? true
    }
}

// MARK: - Pairing URL Parser

public enum PairingURLParser {
    public static func parse(_ rawString: String) -> SavedMacHost? {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let comps = URLComponents(string: trimmed) else { return nil }
        let items = comps.queryItems ?? []
        func q(_ name: String) -> String? {
            items.first(where: { $0.name.lowercased() == name.lowercased() })?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let token = q("token"), !token.isEmpty else { return nil }
        var lanURL = SavedMacHost.normalizeBaseURL(q("lan"))
        var bonjourURL = SavedMacHost.normalizeBaseURL(q("bonjour"))
        var tsURL = SavedMacHost.normalizeBaseURL(q("ts")) ?? SavedMacHost.normalizeBaseURL(q("https"))

        let scheme = comps.scheme?.lowercased() ?? ""
        if ["http", "https", "ws", "wss"].contains(scheme) {
            if let origin = SavedMacHost.normalizeBaseURL(trimmed), let host = URL(string: origin)?.host?.lowercased() {
                if host.hasSuffix(".local") { bonjourURL = bonjourURL ?? origin }
                else if isTailscaleHost(host) { tsURL = tsURL ?? origin }
                else { lanURL = lanURL ?? origin }
            }
        } else if scheme != JustRemoteProtocol.urlScheme { return nil }
        guard lanURL != nil || bonjourURL != nil || tsURL != nil else { return nil }

        let fallback = [lanURL, bonjourURL, tsURL].compactMap { $0.flatMap(URL.init(string:))?.host }.first ?? "Mac"
        let hostName = q("host").flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        return SavedMacHost(hostName: hostName, lanURL: lanURL, bonjourURL: bonjourURL, tsURL: tsURL,
                            macAddress: WakeOnLAN.normalizeMACAddress(q("mac")), token: token)
    }

    public static func isTailscaleHost(_ host: String) -> Bool {
        if host.hasSuffix(".ts.net") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && parts[1] >= 64 && parts[1] <= 127
    }
}

// MARK: - HostStore

@MainActor
public final class HostStore: ObservableObject {
    @Published public private(set) var savedHosts: [SavedMacHost] = []
    @Published public private(set) var biometricHostIDs: Set<UUID> = []
    @Published public var preferences: UserPreferences {
        didSet { if oldValue != preferences { L10n.currentLanguage = preferences.language; persistPreferences() } }
    }

    private let userDefaults: UserDefaults
    private let keychain: TokenKeychain
    private let hostsKey, preferencesKey: String

    private struct StoredHostRecord: Codable {
        let id: UUID
        let hostName: String
        let lanURL, bonjourURL, tsURL, macAddress: String?
        let preferredZoomScale: Double?
        let lastConnectedAt: Date?
    }

    public init(userDefaults: UserDefaults = .standard, keychain: TokenKeychain = KeychainStore(),
                storageKeyPrefix: String = "com.sunwujie.justremote.ios.v2") {
        self.userDefaults = userDefaults; self.keychain = keychain
        self.hostsKey = "\(storageKeyPrefix).hosts"; self.preferencesKey = "\(storageKeyPrefix).preferences"
        self.preferences = userDefaults.data(forKey: preferencesKey).flatMap { try? JSONDecoder().decode(UserPreferences.self, from: $0) } ?? UserPreferences()
        L10n.currentLanguage = preferences.language

        if let data = userDefaults.data(forKey: hostsKey), let records = try? JSONDecoder().decode([StoredHostRecord].self, from: data) {
            let hydrated = records.map { r in
                SavedMacHost(id: r.id, hostName: r.hostName, lanURL: r.lanURL, bonjourURL: r.bonjourURL, tsURL: r.tsURL,
                             macAddress: r.macAddress, preferredZoomScale: r.preferredZoomScale,
                             token: keychain.load(account: r.id.uuidString) ?? "", lastConnectedAt: r.lastConnectedAt)
            }
            self.savedHosts = hydrated
            self.biometricHostIDs = Set(hydrated.compactMap { keychain.hasBiometricPassword(forHostID: $0.id) ? $0.id : nil })
        }
    }

    @discardableResult
    public func importPairingURL(_ urlString: String) -> SavedMacHost? { PairingURLParser.parse(urlString).map(upsertHost) }

    @discardableResult
    public func upsertHost(_ incoming: SavedMacHost) -> SavedMacHost {
        let result: SavedMacHost
        if let idx = savedHosts.firstIndex(where: { e in
            e.id == incoming.id || (!incoming.token.isEmpty && e.token == incoming.token)
                || (e.hostName == incoming.hostName && sharesAnyEndpoint(e, incoming))
        }) {
            var m = savedHosts.remove(at: idx)
            if !incoming.hostName.isEmpty { m.hostName = incoming.hostName }
            m.lanURL = incoming.lanURL ?? m.lanURL; m.bonjourURL = incoming.bonjourURL ?? m.bonjourURL
            m.tsURL = incoming.tsURL ?? m.tsURL; m.macAddress = incoming.macAddress ?? m.macAddress
            m.preferredZoomScale = incoming.preferredZoomScale ?? m.preferredZoomScale
            if !incoming.token.isEmpty { m.token = incoming.token }
            m.lastConnectedAt = incoming.lastConnectedAt ?? m.lastConnectedAt
            result = m
        } else {
            result = incoming
            if keychain.hasBiometricPassword(forHostID: incoming.id) { biometricHostIDs.insert(incoming.id) }
        }
        savedHosts.insert(result, at: 0)
        if !result.token.isEmpty { try? keychain.save(token: result.token, account: result.id.uuidString) }
        persistHosts()
        return result
    }

    public func updateHostMetadata(id: UUID, from hello: HelloMessage) {
        guard let idx = savedHosts.firstIndex(where: { $0.id == id }) else { return }
        var u = savedHosts[idx]
        if !hello.hostName.isEmpty { u.hostName = hello.hostName }
        if let lan = SavedMacHost.normalizeBaseURL(hello.lanUrl) { u.lanURL = lan }
        if let bonjour = SavedMacHost.normalizeBaseURL(hello.bonjourUrl) { u.bonjourURL = bonjour }
        if let ts = SavedMacHost.normalizeBaseURL(hello.tsUrl) { u.tsURL = ts }
        else if let tsIP = hello.tailscaleIP?.trimmingCharacters(in: .whitespacesAndNewlines), !tsIP.isEmpty {
            let port = [hello.lanUrl, u.lanURL, hello.bonjourUrl, u.bonjourURL, u.tsURL].compactMap { $0.flatMap(URL.init(string:))?.port }.first ?? Int(JustRemoteProtocol.defaultPort)
            let hostPart = tsIP.contains(":") ? "[\(tsIP)]" : tsIP
            if let synth = SavedMacHost.normalizeBaseURL("http://\(hostPart):\(port)") { u.tsURL = synth }
        }
        if let mac = WakeOnLAN.normalizeMACAddress(hello.macAddress) { u.macAddress = mac }
        u.lastConnectedAt = Date()
        savedHosts[idx] = u; persistHosts()
    }

    public func updatePreferredZoomScale(_ scale: Double?, for hostID: UUID) {
        guard let idx = savedHosts.firstIndex(where: { $0.id == hostID }) else { return }
        let norm = SavedMacHost.normalizePreferredZoomScale(scale)
        guard savedHosts[idx].preferredZoomScale != norm else { return }
        savedHosts[idx].preferredZoomScale = norm; persistHosts()
    }

    public func removeHost(id: UUID) {
        savedHosts.removeAll { $0.id == id }
        keychain.delete(account: id.uuidString); keychain.deleteBiometricPassword(forHostID: id)
        biometricHostIDs.remove(id); persistHosts()
    }

    public func hasBiometricPassword(for hostID: UUID) -> Bool { biometricHostIDs.contains(hostID) }
    public func saveBiometricPassword(_ password: String, for hostID: UUID) throws {
        try keychain.saveBiometricPassword(password, forHostID: hostID); biometricHostIDs.insert(hostID)
    }
    public func deleteBiometricPassword(for hostID: UUID) {
        keychain.deleteBiometricPassword(forHostID: hostID); biometricHostIDs.remove(hostID)
    }
    public func loadBiometricPassword(for hostID: UUID, reason: String) async throws -> String? {
        try await keychain.loadBiometricPassword(forHostID: hostID, reason: reason)
    }

    public func addCustomQuickItem(_ item: QuickDockItem) { preferences.customQuickItems.append(item) }
    public func removeCustomQuickItem(id: String) {
        preferences.customQuickItems.removeAll { $0.id == id }
        preferences.capsuleLayout.pruneDeletedShortcut(id); preferences.touchBarLayout.pruneDeletedShortcut(id)
    }
    public func updateCapsuleLayout(_ mutate: (inout CapsuleLayoutConfig) -> Void) { var n = preferences.capsuleLayout; mutate(&n); preferences.capsuleLayout = n }
    public func resetCapsuleLayout() { preferences.capsuleLayout = .defaultLayout }
    public func updateTouchBarLayout(_ mutate: (inout TouchBarLayoutConfig) -> Void) { var n = preferences.touchBarLayout; mutate(&n); preferences.touchBarLayout = n }
    public func resetTouchBarLayout() { preferences.touchBarLayout = .defaultLayout }

    private func sharesAnyEndpoint(_ a: SavedMacHost, _ b: SavedMacHost) -> Bool {
        !Set([a.lanURL, a.bonjourURL, a.tsURL].compactMap { $0 }).isDisjoint(with: Set([b.lanURL, b.bonjourURL, b.tsURL].compactMap { $0 }))
    }

    private func persistHosts() {
        let records = savedHosts.map {
            StoredHostRecord(id: $0.id, hostName: $0.hostName, lanURL: $0.lanURL, bonjourURL: $0.bonjourURL,
                             tsURL: $0.tsURL, macAddress: $0.macAddress, preferredZoomScale: $0.preferredZoomScale, lastConnectedAt: $0.lastConnectedAt)
        }
        if let data = try? JSONEncoder().encode(records) { userDefaults.set(data, forKey: hostsKey) }
    }

    private func persistPreferences() {
        if let data = try? JSONEncoder().encode(preferences) { userDefaults.set(data, forKey: preferencesKey) }
    }
}
