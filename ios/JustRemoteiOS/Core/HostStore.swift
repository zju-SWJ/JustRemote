import Combine
import Foundation

// MARK: - Saved Mac Host Model

public struct SavedMacHost: Codable, Identifiable, Equatable, Sendable, Hashable {
    public let id: UUID
    public var hostName: String
    public var lanURL: String?
    public var bonjourURL: String?
    public var tsURL: String?
    public var macAddress: String?
    public var preferredZoomScale: Double?
    public var token: String
    public var lastConnectedAt: Date?

    public init(
        id: UUID = UUID(),
        hostName: String,
        lanURL: String? = nil,
        bonjourURL: String? = nil,
        tsURL: String? = nil,
        macAddress: String? = nil,
        preferredZoomScale: Double? = nil,
        token: String,
        lastConnectedAt: Date? = nil
    ) {
        self.id = id
        self.hostName = hostName
        self.lanURL = Self.normalizeBaseURL(lanURL)
        self.bonjourURL = Self.normalizeBaseURL(bonjourURL)
        self.tsURL = Self.normalizeBaseURL(tsURL)
        self.macAddress = WakeOnLAN.normalizeMACAddress(macAddress)
        self.preferredZoomScale = preferredZoomScale.flatMap { $0 > 1.05 ? min($0, 4.0) : nil }
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lastConnectedAt = lastConnectedAt
    }

    public var primaryDisplayAddress: String {
        for candidate in [lanURL, bonjourURL, tsURL] {
            if let raw = candidate, let url = URL(string: raw), let host = url.host {
                if let port = url.port {
                    return "\(host):\(port)"
                }
                return host
            }
        }
        return hostName
    }

    public struct ProbeCandidate: Equatable, Sendable {
        public let baseURL: String
        public let transport: TransportRoute

        public init(baseURL: String, transport: TransportRoute) {
            self.baseURL = baseURL
            self.transport = transport
        }
    }

    /// Ordered LAN-first -> Bonjour -> Tailscale candidates, deduplicated cleanly.
    public var probeCandidates: [ProbeCandidate] {
        var result: [ProbeCandidate] = []
        var seen = Set<String>()

        func append(_ url: String?, _ transport: TransportRoute) {
            guard let normalized = Self.normalizeBaseURL(url), !seen.contains(normalized) else { return }
            seen.insert(normalized)
            result.append(ProbeCandidate(baseURL: normalized, transport: transport))
        }

        append(lanURL, .lan)
        append(bonjourURL, .bonjour)
        append(tsURL, .tailscale)
        return result
    }

    public static func normalizeBaseURL(_ raw: String?) -> String? {
        guard var trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }

        if trimmed.lowercased().hasPrefix("ws://") {
            trimmed = "http://" + trimmed.dropFirst(5)
        } else if trimmed.lowercased().hasPrefix("wss://") {
            trimmed = "https://" + trimmed.dropFirst(6)
        } else if !trimmed.contains("://") {
            trimmed = "http://" + trimmed
        }

        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            return nil
        }

        components.scheme = scheme
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.string?.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

// MARK: - User Preferences & Unified Quick Actions

public enum GestureSlot: String, Codable, CaseIterable, Sendable, Identifiable {
    case threeFingerSwipeUp
    case threeFingerSwipeDown
    case threeFingerSwipeLeft
    case threeFingerSwipeRight
    case fourFingerPinch
    case fourFingerSpread

    public var id: String { rawValue }
}

public struct GestureActionMapping: Codable, Equatable, Sendable {
    public var threeFingerSwipeUp: HostAction
    public var threeFingerSwipeDown: HostAction
    public var threeFingerSwipeLeft: HostAction
    public var threeFingerSwipeRight: HostAction
    public var fourFingerPinch: HostAction
    public var fourFingerSpread: HostAction

    public init(
        threeFingerSwipeUp: HostAction = .missionControl,
        threeFingerSwipeDown: HostAction = .appExpose,
        threeFingerSwipeLeft: HostAction = .spaceRight,
        threeFingerSwipeRight: HostAction = .spaceLeft,
        fourFingerPinch: HostAction = .launchpad,
        fourFingerSpread: HostAction = .showDesktop
    ) {
        self.threeFingerSwipeUp = threeFingerSwipeUp
        self.threeFingerSwipeDown = threeFingerSwipeDown
        self.threeFingerSwipeLeft = threeFingerSwipeLeft
        self.threeFingerSwipeRight = threeFingerSwipeRight
        self.fourFingerPinch = fourFingerPinch
        self.fourFingerSpread = fourFingerSpread
    }

    public static let macDefault = GestureActionMapping()
}

public enum QuickDockItemKind: Codable, Equatable, Hashable, Sendable {
    case hostAction(HostAction)
    case shortcut(key: String, code: String, modifiers: [String])
    /// Legacy case retained solely for decoding migration of older persisted UserDefaults.
    case promptComposer
}

public struct QuickDockItem: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var symbol: String
    public var kind: QuickDockItemKind

    public init(id: String, title: String, symbol: String, kind: QuickDockItemKind) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.kind = kind
    }

    public static let missionControl = QuickDockItem(
        id: "builtin.missionControl",
        title: "调度中心",
        symbol: "rectangle.3.group",
        kind: .hostAction(.missionControl)
    )
    public static let appExpose = QuickDockItem(
        id: "builtin.appExpose",
        title: "应用窗口",
        symbol: "square.stack.3d.down.right",
        kind: .hostAction(.appExpose)
    )
    public static let spaceLeft = QuickDockItem(
        id: "builtin.spaceLeft",
        title: "左桌面",
        symbol: "chevron.left.square",
        kind: .hostAction(.spaceLeft)
    )
    public static let spaceRight = QuickDockItem(
        id: "builtin.spaceRight",
        title: "右桌面",
        symbol: "chevron.right.square",
        kind: .hostAction(.spaceRight)
    )
    public static let showDesktop = QuickDockItem(
        id: "builtin.showDesktop",
        title: "显示桌面",
        symbol: "menubar.dock.rectangle",
        kind: .hostAction(.showDesktop)
    )
    public static let launchpad = QuickDockItem(
        id: "builtin.launchpad",
        title: "启动台",
        symbol: "square.grid.3x3",
        kind: .hostAction(.launchpad)
    )
    public static let spotlight = QuickDockItem(
        id: "builtin.spotlight",
        title: "⌘Space",
        symbol: "magnifyingglass",
        kind: .shortcut(key: " ", code: "Space", modifiers: ["cmd"])
    )
    public static let appSwitcher = QuickDockItem(
        id: "builtin.appSwitcher",
        title: "⌘Tab",
        symbol: "square.on.square",
        kind: .shortcut(key: "Tab", code: "Tab", modifiers: ["cmd"])
    )
    public static let copy = QuickDockItem(
        id: "builtin.copy",
        title: "⌘C",
        symbol: "doc.on.doc",
        kind: .shortcut(key: "c", code: "KeyC", modifiers: ["cmd"])
    )
    public static let paste = QuickDockItem(
        id: "builtin.paste",
        title: "⌘V",
        symbol: "doc.on.clipboard",
        kind: .shortcut(key: "v", code: "KeyV", modifiers: ["cmd"])
    )
    public static let interrupt = QuickDockItem(
        id: "builtin.interrupt",
        title: "⌃C",
        symbol: "stop.circle",
        kind: .shortcut(key: "c", code: "KeyC", modifiers: ["ctrl"])
    )

    // Preset shortcut catalog available inside the customizable 2-layer Edge Capsule
    public static let presetEsc = QuickDockItem(
        id: "preset.esc",
        title: "Esc",
        symbol: "escape",
        kind: .shortcut(key: "Escape", code: "Escape", modifiers: [])
    )
    public static let presetCopy = QuickDockItem(
        id: "preset.copy",
        title: "⌘C",
        symbol: "doc.on.doc",
        kind: .shortcut(key: "c", code: "KeyC", modifiers: ["cmd"])
    )
    public static let presetPaste = QuickDockItem(
        id: "preset.paste",
        title: "⌘V",
        symbol: "doc.on.clipboard",
        kind: .shortcut(key: "v", code: "KeyV", modifiers: ["cmd"])
    )
    public static let presetUndo = QuickDockItem(
        id: "preset.undo",
        title: "⌘Z",
        symbol: "arrow.uturn.backward",
        kind: .shortcut(key: "z", code: "KeyZ", modifiers: ["cmd"])
    )
    public static let presetSave = QuickDockItem(
        id: "preset.save",
        title: "⌘S",
        symbol: "square.and.arrow.down",
        kind: .shortcut(key: "s", code: "KeyS", modifiers: ["cmd"])
    )
    public static let presetSpotlight = QuickDockItem(
        id: "preset.spotlight",
        title: "⌘Space",
        symbol: "magnifyingglass",
        kind: .shortcut(key: " ", code: "Space", modifiers: ["cmd"])
    )

    public static let presetCapsuleShortcuts: [QuickDockItem] = [
        .presetEsc,
        .presetCopy,
        .presetPaste,
        .presetUndo,
        .presetSave,
        .presetSpotlight
    ]

    public static let defaultPinned: [QuickDockItem] = [
        .missionControl,
        .showDesktop
    ]

    public static let builtInCatalog: [QuickDockItem] = [
        .missionControl,
        .showDesktop,
        .appExpose,
        .spaceLeft,
        .spaceRight,
        .launchpad,
        .spotlight,
        .appSwitcher,
        .copy,
        .paste,
        .interrupt
    ]

    public func localizedTitle(in language: AppLanguage? = nil) -> String {
        switch id {
        case "builtin.missionControl": return L10n.tr("调度中心", "Mission Control", language: language)
        case "builtin.appExpose": return L10n.tr("应用窗口", "App Exposé", language: language)
        case "builtin.spaceLeft": return L10n.tr("左桌面", "Left Space", language: language)
        case "builtin.spaceRight": return L10n.tr("右桌面", "Right Space", language: language)
        case "builtin.showDesktop": return L10n.tr("显示桌面", "Show Desktop", language: language)
        case "builtin.launchpad": return L10n.tr("启动台", "Launchpad", language: language)
        default: return title
        }
    }

    public func localizedCatalogTitle(in language: AppLanguage? = nil) -> String {
        localizedTitle(in: language)
    }

    /// Creates a user-defined custom shortcut item for the unified floating pill.
    public static func customShortcut(
        id: String = "custom.\(UUID().uuidString)",
        title: String,
        symbol: String = "command",
        key: String,
        code: String,
        modifiers: [String]
    ) -> QuickDockItem {
        QuickDockItem(
            id: id,
            title: title,
            symbol: symbol,
            kind: .shortcut(key: key, code: code, modifiers: modifiers)
        )
    }
}

// MARK: - 2-Layer Highly Customizable Edge Capsule Configuration

public enum CapsuleActionID: Codable, Hashable, Sendable, Identifiable {
    case voice
    case keyboard
    case paste
    case audio
    case settings
    case disconnect
    case lockInput
    case privacy
    case pip
    case sendFile
    case unlockMac
    case missionControl
    case showDesktop
    case shortcut(String)

    public var id: String {
        switch self {
        case .voice: return "voice"
        case .keyboard: return "keyboard"
        case .paste: return "paste"
        case .audio: return "audio"
        case .settings: return "settings"
        case .disconnect: return "disconnect"
        case .lockInput: return "lockInput"
        case .privacy: return "privacy"
        case .pip: return "pip"
        case .sendFile: return "sendFile"
        case .unlockMac: return "unlockMac"
        case .missionControl: return "missionControl"
        case .showDesktop: return "showDesktop"
        case .shortcut(let key): return "shortcut:\(key)"
        }
    }

    public static let allBuiltIns: [CapsuleActionID] = [
        .voice,
        .keyboard,
        .paste,
        .audio,
        .settings,
        .disconnect,
        .lockInput,
        .sendFile,
        .unlockMac,
        .missionControl,
        .showDesktop
    ]

    /// `.settings` is movable anywhere across collapsed/expanded layers, but can never be hidden.
    public var isHideable: Bool {
        self != .settings
    }

    public var isDestructive: Bool {
        self == .disconnect
    }

    public func localizedTitle(
        in language: AppLanguage? = nil,
        shortcutLookup: ((String) -> QuickDockItem?)? = nil
    ) -> String {
        switch self {
        case .voice: return L10n.tr("语音", "Voice", language: language)
        case .keyboard: return L10n.tr("键盘", "Keyboard", language: language)
        case .paste: return L10n.tr("粘贴", "Paste", language: language)
        case .audio: return L10n.tr("声音", "Audio", language: language)
        case .settings: return L10n.tr("设置", "Settings", language: language)
        case .disconnect: return L10n.tr("断开连接", "Disconnect", language: language)
        case .lockInput: return L10n.tr("锁定输入", "Lock Input", language: language)
        case .privacy: return L10n.tr("隐私屏", "Privacy Screen", language: language)
        case .pip: return L10n.tr("画中画", "Picture in Picture", language: language)
        case .sendFile: return L10n.tr("发送文件", "Send File", language: language)
        case .unlockMac: return KeychainStore.currentBiometricKind().unlockTitle(in: language)
        case .missionControl: return L10n.tr("调度中心", "Mission Control", language: language)
        case .showDesktop: return L10n.tr("显示桌面", "Show Desktop", language: language)
        case .shortcut(let shortcutID):
            return shortcutLookup?(shortcutID)?.localizedTitle(in: language) ?? shortcutID
        }
    }

    public func systemImage(isActive: Bool = false) -> String {
        switch self {
        case .voice: return isActive ? "mic.fill" : "mic"
        case .keyboard: return isActive ? "keyboard.chevron.compact.down" : "keyboard"
        case .paste: return "doc.on.clipboard"
        case .audio: return isActive ? "speaker.wave.2.fill" : "speaker.slash"
        case .settings: return "gearshape"
        case .disconnect: return "xmark.circle"
        case .lockInput: return isActive ? "lock.fill" : "lock"
        case .privacy: return isActive ? "eye.slash.fill" : "eye.slash"
        case .pip: return isActive ? "pip.exit" : "pip.enter"
        case .sendFile: return "doc.badge.arrow.up"
        case .unlockMac: return KeychainStore.currentBiometricKind().systemImage
        case .missionControl: return "rectangle.3.group"
        case .showDesktop: return "menubar.dock.rectangle"
        case .shortcut: return "command"
        }
    }
}

public struct CapsuleLayoutConfig: Codable, Equatable, Sendable {
    public static let maxCollapsedCount: Int = 4

    public var collapsedItems: [CapsuleActionID]
    public var expandedItems: [CapsuleActionID]

    public static let defaultLayout = CapsuleLayoutConfig(
        collapsedItems: [.voice, .keyboard],
        expandedItems: [.paste, .audio, .settings]
    )

    public init(
        collapsedItems: [CapsuleActionID] = defaultLayout.collapsedItems,
        expandedItems: [CapsuleActionID] = defaultLayout.expandedItems
    ) {
        self.collapsedItems = collapsedItems
        self.expandedItems = expandedItems
        normalizeInvariants()
    }

    enum CodingKeys: String, CodingKey {
        case collapsedItems
        case expandedItems
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.collapsedItems = try c.decodeIfPresent([CapsuleActionID].self, forKey: .collapsedItems)
            ?? Self.defaultLayout.collapsedItems
        self.expandedItems = try c.decodeIfPresent([CapsuleActionID].self, forKey: .expandedItems)
            ?? Self.defaultLayout.expandedItems
        normalizeInvariants()
    }

    public var canAddToCollapsed: Bool {
        collapsedItems.count < Self.maxCollapsedCount
    }

    public func contains(_ item: CapsuleActionID) -> Bool {
        collapsedItems.contains(item) || expandedItems.contains(item)
    }

    /// Returns all available built-ins + shortcuts that are currently hidden from both layers.
    public func hiddenItems(allShortcuts: [QuickDockItem]) -> [CapsuleActionID] {
        let active = Set(collapsedItems).union(expandedItems)
        let builtIns = CapsuleActionID.allBuiltIns.filter { !active.contains($0) }
        let shortcuts = allShortcuts.map { CapsuleActionID.shortcut($0.id) }.filter { !active.contains($0) }
        return builtIns + shortcuts
    }

    /// Moves `item` into the high-frequency collapsed layer (max 3 items).
    /// Automatically removes `item` from `expandedItems` to maintain zero duplicates.
    @discardableResult
    public mutating func moveToCollapsed(_ item: CapsuleActionID, at index: Int? = nil) -> Bool {
        if let existingIdx = collapsedItems.firstIndex(of: item) {
            if let index {
                let clamped = min(max(index, 0), max(collapsedItems.count - 1, 0))
                if clamped != existingIdx {
                    collapsedItems.remove(at: existingIdx)
                    collapsedItems.insert(item, at: clamped)
                }
            }
            normalizeInvariants()
            return true
        }
        guard collapsedItems.count < Self.maxCollapsedCount else {
            return false
        }
        expandedItems.removeAll { $0 == item }
        if let index {
            let clamped = min(max(index, 0), collapsedItems.count)
            collapsedItems.insert(item, at: clamped)
        } else {
            collapsedItems.append(item)
        }
        normalizeInvariants()
        return true
    }

    /// Moves `item` into the mid-frequency expanded layer (automatically removing it from `collapsedItems`).
    public mutating func moveToExpanded(_ item: CapsuleActionID, at index: Int? = nil) {
        collapsedItems.removeAll { $0 == item }
        expandedItems.removeAll { $0 == item }
        if let index {
            let clamped = min(max(index, 0), expandedItems.count)
            expandedItems.insert(item, at: clamped)
        } else {
            expandedItems.append(item)
        }
        normalizeInvariants()
    }

    /// Hides `item` from both layers. `.settings` can never be hidden (returns `false`).
    @discardableResult
    public mutating func hide(_ item: CapsuleActionID) -> Bool {
        guard item.isHideable else { return false }
        collapsedItems.removeAll { $0 == item }
        expandedItems.removeAll { $0 == item }
        normalizeInvariants()
        return true
    }

    public mutating func reorderCollapsed(fromOffsets source: IndexSet, toOffset destination: Int) {
        Self.moveElements(in: &collapsedItems, fromOffsets: source, toOffset: destination)
        normalizeInvariants()
    }

    public mutating func reorderExpanded(fromOffsets source: IndexSet, toOffset destination: Int) {
        Self.moveElements(in: &expandedItems, fromOffsets: source, toOffset: destination)
        normalizeInvariants()
    }

    public mutating func pruneDeletedShortcut(_ shortcutID: String) {
        let target = CapsuleActionID.shortcut(shortcutID)
        collapsedItems.removeAll { $0 == target }
        expandedItems.removeAll { $0 == target }
        normalizeInvariants()
    }

    public mutating func resetToDefault() {
        self = Self.defaultLayout
    }

    private mutating func normalizeInvariants() {
        let retired: Set<CapsuleActionID> = [.privacy, .pip]
        var seen = Set<CapsuleActionID>()
        var cleanCollapsed: [CapsuleActionID] = []
        var overflow: [CapsuleActionID] = []

        for item in collapsedItems where !retired.contains(item) && !seen.contains(item) {
            seen.insert(item)
            if cleanCollapsed.count < Self.maxCollapsedCount {
                cleanCollapsed.append(item)
            } else {
                overflow.append(item)
            }
        }

        var cleanExpanded: [CapsuleActionID] = overflow
        for item in expandedItems where !retired.contains(item) && !seen.contains(item) {
            seen.insert(item)
            cleanExpanded.append(item)
        }

        // Invariant: `.settings` is movable anywhere, but NEVER hidden.
        if !seen.contains(.settings) {
            cleanExpanded.append(.settings)
        }

        collapsedItems = cleanCollapsed
        expandedItems = cleanExpanded
    }

    private static func moveElements(
        in array: inout [CapsuleActionID],
        fromOffsets source: IndexSet,
        toOffset destination: Int
    ) {
        let moving = source.sorted().compactMap { idx -> CapsuleActionID? in
            guard idx >= 0 && idx < array.count else { return nil }
            return array[idx]
        }
        guard !moving.isEmpty else { return }
        let removedBeforeDest = source.filter { $0 < destination }.count
        for idx in source.sorted(by: >) where idx >= 0 && idx < array.count {
            array.remove(at: idx)
        }
        let targetIndex = min(max(destination - removedBeforeDest, 0), array.count)
        array.insert(contentsOf: moving, at: targetIndex)
    }
}

public struct UserPreferences: Codable, Equatable, Sendable {
    public var trackpadSensitivity: Double
    public var naturalScroll: Bool
    public var threeFingerDragEnabled: Bool
    public var hapticsEnabled: Bool
    public var gestureMappings: GestureActionMapping
    public var pinnedQuickDockItems: [QuickDockItem]
    public var customQuickItems: [QuickDockItem]
    public var capsuleLayout: CapsuleLayoutConfig
    public var quickDockAutoCollapse: Bool
    public var language: AppLanguage
    public var audioMuted: Bool
    public var hoverKeyboardCollapsed: Bool

    public init(
        trackpadSensitivity: Double = 1.25,
        naturalScroll: Bool = true,
        threeFingerDragEnabled: Bool = true,
        hapticsEnabled: Bool = true,
        gestureMappings: GestureActionMapping = .macDefault,
        pinnedQuickDockItems: [QuickDockItem] = QuickDockItem.defaultPinned,
        customQuickItems: [QuickDockItem] = [],
        capsuleLayout: CapsuleLayoutConfig = .defaultLayout,
        quickDockAutoCollapse: Bool = true,
        language: AppLanguage = .system,
        audioMuted: Bool = true,
        hoverKeyboardCollapsed: Bool = false
    ) {
        self.trackpadSensitivity = min(max(trackpadSensitivity, 0.4), 2.5)
        self.naturalScroll = naturalScroll
        self.threeFingerDragEnabled = threeFingerDragEnabled
        self.hapticsEnabled = hapticsEnabled
        self.gestureMappings = gestureMappings
        self.pinnedQuickDockItems = pinnedQuickDockItems
        self.customQuickItems = customQuickItems
        self.capsuleLayout = capsuleLayout
        self.quickDockAutoCollapse = quickDockAutoCollapse
        self.language = language
        self.audioMuted = audioMuted
        self.hoverKeyboardCollapsed = hoverKeyboardCollapsed
    }

    /// Full shortcut pool (preset Mac shortcuts + user-created custom shortcuts) for the customizable Edge Capsule.
    public var allCapsuleShortcuts: [QuickDockItem] {
        QuickDockItem.presetCapsuleShortcuts + customQuickItems
    }

    public func resolveCapsuleShortcut(id: String) -> QuickDockItem? {
        if let preset = QuickDockItem.presetCapsuleShortcuts.first(where: { $0.id == id }) {
            return preset
        }
        return customQuickItems.first(where: { $0.id == id })
    }

    private struct LegacyShortcutMacro: Decodable {
        let id: UUID
        let label: String
        let symbol: String
        let key: String
        let code: String
        let modifiers: [String]
    }

    enum CodingKeys: String, CodingKey {
        case trackpadSensitivity
        case naturalScroll
        case threeFingerDragEnabled
        case hapticsEnabled
        case gestureMappings
        case pinnedQuickDockItems
        case customQuickItems
        case capsuleLayout
        case customShortcuts // legacy decode-only migration
        case quickDockAutoCollapse
        case language
        case audioMuted
        case hoverKeyboardCollapsed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.trackpadSensitivity = min(max(try c.decodeIfPresent(Double.self, forKey: .trackpadSensitivity) ?? 1.25, 0.4), 2.5)
        self.naturalScroll = try c.decodeIfPresent(Bool.self, forKey: .naturalScroll) ?? true
        self.threeFingerDragEnabled = try c.decodeIfPresent(Bool.self, forKey: .threeFingerDragEnabled) ?? true
        self.hapticsEnabled = try c.decodeIfPresent(Bool.self, forKey: .hapticsEnabled) ?? true
        self.gestureMappings = try c.decodeIfPresent(GestureActionMapping.self, forKey: .gestureMappings) ?? .macDefault

        let rawPinned = try c.decodeIfPresent([QuickDockItem].self, forKey: .pinnedQuickDockItems) ?? QuickDockItem.defaultPinned
        let filteredPinned = rawPinned.filter { $0.id != "builtin.prompt" && $0.kind != .promptComposer }
        let hadLegacyPrompt = rawPinned.contains { $0.id == "builtin.prompt" || $0.kind == .promptComposer }
        if filteredPinned.isEmpty || (hadLegacyPrompt && rawPinned.count == 6) {
            self.pinnedQuickDockItems = QuickDockItem.defaultPinned
        } else {
            self.pinnedQuickDockItems = filteredPinned
        }

        if let savedCustom = try c.decodeIfPresent([QuickDockItem].self, forKey: .customQuickItems) {
            self.customQuickItems = savedCustom
        } else if let legacy = try c.decodeIfPresent([LegacyShortcutMacro].self, forKey: .customShortcuts) {
            // Migrate only non-built-in user-created shortcuts
            let builtInSymbols = Set(["⌘C", "⌘V", "⌘Z", "⌘Space", "⌘Tab", "⌃C", "⌘S", "⌘W"])
            self.customQuickItems = legacy
                .filter { !builtInSymbols.contains($0.symbol) }
                .map { macro in
                    QuickDockItem.customShortcut(
                        id: "custom.\(macro.id.uuidString)",
                        title: macro.symbol.isEmpty ? macro.label : macro.symbol,
                        key: macro.key,
                        code: macro.code,
                        modifiers: macro.modifiers
                    )
                }
        } else {
            self.customQuickItems = []
        }

        self.capsuleLayout = try c.decodeIfPresent(CapsuleLayoutConfig.self, forKey: .capsuleLayout) ?? .defaultLayout
        self.quickDockAutoCollapse = try c.decodeIfPresent(Bool.self, forKey: .quickDockAutoCollapse) ?? true
        self.language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        self.audioMuted = try c.decodeIfPresent(Bool.self, forKey: .audioMuted) ?? true
        self.hoverKeyboardCollapsed = try c.decodeIfPresent(Bool.self, forKey: .hoverKeyboardCollapsed) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(trackpadSensitivity, forKey: .trackpadSensitivity)
        try c.encode(naturalScroll, forKey: .naturalScroll)
        try c.encode(threeFingerDragEnabled, forKey: .threeFingerDragEnabled)
        try c.encode(hapticsEnabled, forKey: .hapticsEnabled)
        try c.encode(gestureMappings, forKey: .gestureMappings)
        try c.encode(pinnedQuickDockItems, forKey: .pinnedQuickDockItems)
        try c.encode(customQuickItems, forKey: .customQuickItems)
        try c.encode(capsuleLayout, forKey: .capsuleLayout)
        try c.encode(quickDockAutoCollapse, forKey: .quickDockAutoCollapse)
        try c.encode(language, forKey: .language)
        try c.encode(audioMuted, forKey: .audioMuted)
        try c.encode(hoverKeyboardCollapsed, forKey: .hoverKeyboardCollapsed)
    }
}

// MARK: - Pairing URL Parser (`justremote://pair?...` and `http(s)://.../?token=...`)

public enum PairingURLParser {
    public static func parse(_ rawString: String) -> SavedMacHost? {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let components = URLComponents(string: trimmed) else {
            return nil
        }

        let queryItems = components.queryItems ?? []
        func queryValue(_ name: String) -> String? {
            queryItems.first(where: { $0.name.lowercased() == name.lowercased() })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard let token = queryValue("token"), !token.isEmpty else {
            return nil
        }

        var lanURL = SavedMacHost.normalizeBaseURL(queryValue("lan"))
        var bonjourURL = SavedMacHost.normalizeBaseURL(queryValue("bonjour"))
        var tsURL = SavedMacHost.normalizeBaseURL(queryValue("ts"))
            ?? SavedMacHost.normalizeBaseURL(queryValue("https"))

        let scheme = components.scheme?.lowercased() ?? ""
        if scheme == "http" || scheme == "https" || scheme == "ws" || scheme == "wss" {
            if let origin = SavedMacHost.normalizeBaseURL(trimmed),
               let originURL = URL(string: origin),
               let host = originURL.host {
                classify(
                    baseURL: origin,
                    host: host,
                    lanURL: &lanURL,
                    bonjourURL: &bonjourURL,
                    tsURL: &tsURL
                )
            }
        } else if scheme != JustRemoteProtocol.urlScheme {
            return nil
        }

        guard lanURL != nil || bonjourURL != nil || tsURL != nil else {
            return nil
        }

        let rawHostName = queryValue("host")
        let fallbackName: String = {
            for candidate in [lanURL, bonjourURL, tsURL] {
                if let str = candidate, let h = URL(string: str)?.host {
                    return h
                }
            }
            return "Mac"
        }()

        let hostName = (rawHostName?.isEmpty == false) ? rawHostName! : fallbackName

        let macAddress = WakeOnLAN.normalizeMACAddress(queryValue("mac"))

        return SavedMacHost(
            hostName: hostName,
            lanURL: lanURL,
            bonjourURL: bonjourURL,
            tsURL: tsURL,
            macAddress: macAddress,
            token: token
        )
    }

    private static func classify(
        baseURL: String,
        host: String,
        lanURL: inout String?,
        bonjourURL: inout String?,
        tsURL: inout String?
    ) {
        let lowerHost = host.lowercased()
        if lowerHost.hasSuffix(".local") {
            if bonjourURL == nil { bonjourURL = baseURL }
        } else if isTailscaleHost(lowerHost) {
            if tsURL == nil { tsURL = baseURL }
        } else {
            if lanURL == nil { lanURL = baseURL }
        }
    }

    public static func isTailscaleHost(_ host: String) -> Bool {
        if host.hasSuffix(".ts.net") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        // Tailscale CGNAT range: 100.64.0.0/10 (100.64.x.x - 100.127.x.x)
        return parts[0] == 100 && parts[1] >= 64 && parts[1] <= 127
    }
}

// MARK: - HostStore

@MainActor
public final class HostStore: ObservableObject {
    @Published public private(set) var savedHosts: [SavedMacHost] = []
    /// Incremented whenever a per-host Face ID unlock password is saved or deleted so UI refreshes immediately.
    @Published public private(set) var biometricPasswordRevision: Int = 0
    @Published public var preferences: UserPreferences {
        didSet {
            if oldValue != preferences {
                HapticFeedback.isEnabled = preferences.hapticsEnabled
                L10n.currentLanguage = preferences.language
                persistPreferences()
            }
        }
    }

    private let userDefaults: UserDefaults
    private let keychain: TokenKeychain
    private let hostsKey: String
    private let preferencesKey: String

    /// Disk representation persisted in `UserDefaults` — strips `token` (stored securely in iOS Keychain).
    private struct StoredHostRecord: Codable {
        let id: UUID
        let hostName: String
        let lanURL: String?
        let bonjourURL: String?
        let tsURL: String?
        let macAddress: String?
        let preferredZoomScale: Double?
        let lastConnectedAt: Date?
        /// Legacy field only decoded during one-time migration from pre-v2.1 `UserDefaults` storage.
        let token: String?

        enum CodingKeys: String, CodingKey {
            case id, hostName, lanURL, bonjourURL, tsURL, macAddress, preferredZoomScale, lastConnectedAt, token
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(hostName, forKey: .hostName)
            try c.encodeIfPresent(lanURL, forKey: .lanURL)
            try c.encodeIfPresent(bonjourURL, forKey: .bonjourURL)
            try c.encodeIfPresent(tsURL, forKey: .tsURL)
            try c.encodeIfPresent(macAddress, forKey: .macAddress)
            try c.encodeIfPresent(preferredZoomScale, forKey: .preferredZoomScale)
            try c.encodeIfPresent(lastConnectedAt, forKey: .lastConnectedAt)
        }
    }

    public init(
        userDefaults: UserDefaults = .standard,
        keychain: TokenKeychain = KeychainStore(),
        storageKeyPrefix: String = "com.sunwujie.justremote.ios.v2"
    ) {
        self.userDefaults = userDefaults
        self.keychain = keychain
        self.hostsKey = "\(storageKeyPrefix).hosts"
        self.preferencesKey = "\(storageKeyPrefix).preferences"

        if let prefData = userDefaults.data(forKey: self.preferencesKey),
           let decodedPrefs = try? JSONDecoder().decode(UserPreferences.self, from: prefData) {
            self.preferences = decodedPrefs
        } else {
            self.preferences = UserPreferences()
        }
        L10n.currentLanguage = self.preferences.language

        if let hostData = userDefaults.data(forKey: self.hostsKey),
           let records = try? JSONDecoder().decode([StoredHostRecord].self, from: hostData) {
            var didMigrateLegacyToken = false
            var hydrated: [SavedMacHost] = []
            hydrated.reserveCapacity(records.count)

            for record in records {
                let account = record.id.uuidString
                var resolvedToken = keychain.load(account: account) ?? ""
                if let legacyToken = record.token, !legacyToken.isEmpty {
                    if resolvedToken.isEmpty {
                        resolvedToken = legacyToken
                        try? keychain.save(token: legacyToken, account: account)
                    }
                    didMigrateLegacyToken = true
                }
                hydrated.append(SavedMacHost(
                    id: record.id,
                    hostName: record.hostName,
                    lanURL: record.lanURL,
                    bonjourURL: record.bonjourURL,
                    tsURL: record.tsURL,
                    macAddress: record.macAddress,
                    preferredZoomScale: record.preferredZoomScale,
                    token: resolvedToken,
                    lastConnectedAt: record.lastConnectedAt
                ))
            }

            self.savedHosts = hydrated
            if didMigrateLegacyToken {
                persistHosts()
            }
        }
    }

    @discardableResult
    public func importPairingURL(_ urlString: String) -> SavedMacHost? {
        guard let parsed = PairingURLParser.parse(urlString) else { return nil }
        return upsertHost(parsed)
    }

    @discardableResult
    public func upsertHost(_ incoming: SavedMacHost) -> SavedMacHost {
        if let idx = savedHosts.firstIndex(where: { existing in
            existing.id == incoming.id
                || (!incoming.token.isEmpty && existing.token == incoming.token)
                || (existing.hostName == incoming.hostName && sharesAnyEndpoint(existing, incoming))
        }) {
            var merged = savedHosts[idx]
            merged.hostName = incoming.hostName.isEmpty ? merged.hostName : incoming.hostName
            merged.lanURL = incoming.lanURL ?? merged.lanURL
            merged.bonjourURL = incoming.bonjourURL ?? merged.bonjourURL
            merged.tsURL = incoming.tsURL ?? merged.tsURL
            merged.macAddress = incoming.macAddress ?? merged.macAddress
            merged.preferredZoomScale = incoming.preferredZoomScale ?? merged.preferredZoomScale
            merged.token = incoming.token.isEmpty ? merged.token : incoming.token
            merged.lastConnectedAt = incoming.lastConnectedAt ?? merged.lastConnectedAt
            savedHosts.remove(at: idx)
            savedHosts.insert(merged, at: 0)
            if !merged.token.isEmpty {
                try? keychain.save(token: merged.token, account: merged.id.uuidString)
            }
            persistHosts()
            return merged
        } else {
            savedHosts.insert(incoming, at: 0)
            if !incoming.token.isEmpty {
                try? keychain.save(token: incoming.token, account: incoming.id.uuidString)
            }
            persistHosts()
            return incoming
        }
    }

    public func updateHostMetadata(id: UUID, from hello: HelloMessage) {
        guard let idx = savedHosts.firstIndex(where: { $0.id == id }) else { return }
        var updated = savedHosts[idx]
        if !hello.hostName.isEmpty {
            updated.hostName = hello.hostName
        }
        if let lan = SavedMacHost.normalizeBaseURL(hello.lanUrl) {
            updated.lanURL = lan
        }
        if let bonjour = SavedMacHost.normalizeBaseURL(hello.bonjourUrl) {
            updated.bonjourURL = bonjour
        }
        if let ts = SavedMacHost.normalizeBaseURL(hello.tsUrl) {
            updated.tsURL = ts
        } else if let tsIP = hello.tailscaleIP?.trimmingCharacters(in: .whitespacesAndNewlines), !tsIP.isEmpty {
            let port = Self.extractPort(from: [hello.lanUrl, updated.lanURL, hello.bonjourUrl, updated.bonjourURL, updated.tsURL])
                ?? Int(JustRemoteProtocol.defaultPort)
            let hostPart = tsIP.contains(":") ? "[\(tsIP)]" : tsIP
            if let synthesized = SavedMacHost.normalizeBaseURL("http://\(hostPart):\(port)") {
                updated.tsURL = synthesized
            }
        }
        if let normalizedMAC = WakeOnLAN.normalizeMACAddress(hello.macAddress) {
            updated.macAddress = normalizedMAC
        }
        updated.lastConnectedAt = Date()
        savedHosts[idx] = updated
        persistHosts()
    }

    /// Persists the user's settled reading zoom scale per Mac host (`nil` when back at `1.0×`).
    public func updatePreferredZoomScale(_ scale: Double?, for hostID: UUID) {
        guard let idx = savedHosts.firstIndex(where: { $0.id == hostID }) else { return }
        let normalized: Double? = scale.flatMap { $0 > 1.05 ? min($0, 4.0) : nil }
        guard savedHosts[idx].preferredZoomScale != normalized else { return }
        savedHosts[idx].preferredZoomScale = normalized
        persistHosts()
    }

    public func removeHost(id: UUID) {
        savedHosts.removeAll { $0.id == id }
        keychain.delete(account: id.uuidString)
        keychain.deleteBiometricPassword(forHostID: id)
        biometricPasswordRevision &+= 1
        persistHosts()
    }

    // MARK: - Per-Host Face ID / Touch ID Unlock Password Helpers

    public func hasBiometricPassword(for hostID: UUID) -> Bool {
        keychain.hasBiometricPassword(forHostID: hostID)
    }

    public func saveBiometricPassword(_ password: String, for hostID: UUID) throws {
        try keychain.saveBiometricPassword(password, forHostID: hostID)
        biometricPasswordRevision &+= 1
    }

    public func deleteBiometricPassword(for hostID: UUID) {
        keychain.deleteBiometricPassword(forHostID: hostID)
        biometricPasswordRevision &+= 1
    }

    public func loadBiometricPassword(for hostID: UUID, reason: String) async throws -> String? {
        try await keychain.loadBiometricPassword(forHostID: hostID, reason: reason)
    }

    private static func extractPort(from urls: [String?]) -> Int? {
        for candidate in urls {
            if let str = candidate, let port = URL(string: str)?.port {
                return port
            }
        }
        return nil
    }

    public func addCustomQuickItem(_ item: QuickDockItem) {
        preferences.customQuickItems.append(item)
    }

    public func removeCustomQuickItem(id: String) {
        preferences.customQuickItems.removeAll { $0.id == id }
        preferences.pinnedQuickDockItems.removeAll { $0.id == id }
        preferences.capsuleLayout.pruneDeletedShortcut(id)
    }

    public func updateCapsuleLayout(_ mutate: (inout CapsuleLayoutConfig) -> Void) {
        var next = preferences.capsuleLayout
        mutate(&next)
        preferences.capsuleLayout = next
    }

    public func resetCapsuleLayout() {
        preferences.capsuleLayout = .defaultLayout
    }

    public func resetPreferencesToDefault() {
        preferences = UserPreferences()
    }

    private func sharesAnyEndpoint(_ a: SavedMacHost, _ b: SavedMacHost) -> Bool {
        let aSet = Set([a.lanURL, a.bonjourURL, a.tsURL].compactMap { $0 })
        let bSet = Set([b.lanURL, b.bonjourURL, b.tsURL].compactMap { $0 })
        return !aSet.isDisjoint(with: bSet)
    }

    private func persistHosts() {
        let records = savedHosts.map { host in
            StoredHostRecord(
                id: host.id,
                hostName: host.hostName,
                lanURL: host.lanURL,
                bonjourURL: host.bonjourURL,
                tsURL: host.tsURL,
                macAddress: host.macAddress,
                preferredZoomScale: host.preferredZoomScale,
                lastConnectedAt: host.lastConnectedAt,
                token: nil
            )
        }
        if let encoded = try? JSONEncoder().encode(records) {
            userDefaults.set(encoded, forKey: hostsKey)
        }
    }

    private func persistPreferences() {
        if let encoded = try? JSONEncoder().encode(preferences) {
            userDefaults.set(encoded, forKey: preferencesKey)
        }
    }
}
