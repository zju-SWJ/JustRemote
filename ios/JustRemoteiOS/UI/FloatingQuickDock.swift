import SwiftUI

// MARK: - Single Unified Auto-Hiding Liquid Glass Floating Pill (Full-Screen Mode ONLY)

enum PillEdgeAnchor: String, Codable {
    case trailing
    case leading
    case top
}

struct UnifiedFloatingPill: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    @Binding var isNativeKeyboardActive: Bool
    @Binding var showingTelemetryHUD: Bool
    let canvasTouchSignal: Int
    var keyboardHeight: CGFloat = 0
    var isVoiceListening: Bool = false
    let onToggleVoiceDictation: () -> Void
    let onOpenControlSheet: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("com.sunwujie.justremote.ios.unifiedPill.edge.v1")
    private var anchorRaw: String = PillEdgeAnchor.trailing.rawValue
    @AppStorage("com.sunwujie.justremote.ios.unifiedPill.ratio.v1")
    private var normalizedRatio: Double = 0.5

    @State private var isExpanded: Bool = false
    @GestureState private var dragOffset: CGSize = .zero
    @State private var isDragging: Bool = false
    @State private var autoHideTask: Task<Void, Never>?

    private var lang: AppLanguage { hostStore.preferences.language }

    private var anchor: PillEdgeAnchor {
        get { PillEdgeAnchor(rawValue: anchorRaw) ?? .trailing }
        nonmutating set { anchorRaw = newValue.rawValue }
    }

    private var quickItems: [QuickDockItem] {
        let pinned = hostStore.preferences.pinnedQuickDockItems
            .filter { if case .promptComposer = $0.kind { return false }; return true }
        return pinned.isEmpty ? QuickDockItem.defaultPinned : pinned
    }

    private var statusDotColor: Color {
        switch client.connectionState {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .disconnected, .failed: return .red
        }
    }

    var body: some View {
        GeometryReader { geo in
            let usableHeight = max(geo.size.height - keyboardHeight, 96)
            let usableSize = CGSize(width: geo.size.width, height: usableHeight)
            let pos = snappedCenter(in: usableSize, safeArea: geo.safeAreaInsets)

            ZStack {
                pillOrSliver(containerSize: usableSize)
                    .gesture(pillGesture(containerSize: usableSize, safeArea: geo.safeAreaInsets))
                    .position(
                        x: clampedX(pos.x + dragOffset.width, in: usableSize.width, safeArea: geo.safeAreaInsets),
                        y: clampedY(pos.y + dragOffset.height, in: usableSize.height, safeArea: geo.safeAreaInsets)
                    )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.snappy(duration: 0.24), value: isExpanded)
            .animation(.snappy(duration: 0.26), value: anchorRaw)
            .animation(.snappy(duration: 0.24), value: normalizedRatio)
            .animation(isDragging ? nil : .snappy(duration: 0.22), value: dragOffset)
            .animation(.snappy(duration: 0.25), value: keyboardHeight)
            .onChange(of: geo.size) { _, _ in
                // Clear any transient drag flag immediately on orientation / fold layout transitions.
                isDragging = false
            }
        }
        .ignoresSafeArea(.container, edges: [.leading, .trailing, .bottom])
        .onAppear {
            if isExpanded {
                scheduleAutoHide()
            }
        }
        .onChange(of: client.connectionState.isConnected) { _, connected in
            if connected {
                isExpanded = false
            }
        }
        .onChange(of: client.isAdaptingDisplay) { _, adapting in
            if !adapting && isExpanded {
                scheduleAutoHide()
            }
        }
        .onDisappear {
            autoHideTask?.cancel()
        }
        .onChange(of: isExpanded) { _, expanded in
            if expanded {
                scheduleAutoHide()
            } else {
                autoHideTask?.cancel()
            }
        }
        .onChange(of: showingTelemetryHUD) { _, hudOpen in
            if hudOpen {
                autoHideTask?.cancel()
            } else if isExpanded {
                scheduleAutoHide()
            }
        }
        .onChange(of: canvasTouchSignal) { _, _ in
            // Auto-tuck immediately when user resumes interacting with the Mac screen (unless Telemetry HUD is open).
            if isExpanded && !showingTelemetryHUD && !isDragging {
                isExpanded = false
            }
        }
    }

    // MARK: - Expanded Generous 48pt Pill vs Whisper-Thin 5pt Edge Sliver

    @ViewBuilder
    private func pillOrSliver(containerSize: CGSize) -> some View {
        AdaptiveGlassContainer(spacing: 6) {
            if isExpanded {
                expandedPill(containerSize: containerSize)
                    .transition(.opacity.combined(with: .scale(scale: 0.88)))
            } else {
                tuckedEdgeSliver
                    .transition(.opacity.combined(with: .scale(scale: 0.82)))
            }
        }
    }

    /// Crisp, 3-zone 1-tap Liquid Glass edge tab (`34×126pt` vertical / `126×34pt` top, `4pt` outer edge inset, `42pt` per zone):
    /// - Zone 1 (`🎤`): 1-tap keyboard-free Voice-to-Text (zero Mac screen shrink!).
    /// - Zone 2 (`⌨️`): 1-tap native iOS keyboard toggle.
    /// - Zone 3 (`● <`) OR short inward flick: springs open the full `48pt` tool pill!
    private var tuckedEdgeSliver: some View {
        let isVertical = (anchor != .top)
        let chevronName: String = {
            switch anchor {
            case .trailing: return "chevron.left"
            case .leading: return "chevron.right"
            case .top: return "chevron.down"
            }
        }()

        let voiceButton = Button {
            onToggleVoiceDictation()
        } label: {
            Image(systemName: "mic.fill")
                .font(.system(size: 14.5, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isVoiceListening ? Color.red : Color.primary)
                .symbolEffect(.pulse, isActive: isVoiceListening)
                .frame(width: isVertical ? 44 : 42, height: isVertical ? 42 : 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isVoiceListening
                            ? L10n.tr("完成语音输入并填入", "Finish Voice Input & Insert", language: lang)
                            : L10n.tr("语音转文字", "Voice to Text", language: lang))

        let keyboardButton = Button {
            HapticFeedback.light()
            isNativeKeyboardActive.toggle()
        } label: {
            Image(systemName: isNativeKeyboardActive ? "keyboard.chevron.compact.down" : "keyboard")
                .font(.system(size: 14.5, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isNativeKeyboardActive ? Color.accentColor : Color.primary)
                .frame(width: isVertical ? 44 : 42, height: isVertical ? 42 : 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isNativeKeyboardActive
                            ? L10n.tr("收起系统键盘", "Hide Keyboard", language: lang)
                            : L10n.tr("打开系统键盘", "Show Keyboard", language: lang))

        let expandButton = Button {
            HapticFeedback.light()
            isExpanded = true
        } label: {
            Group {
                if isVertical {
                    VStack(spacing: 4) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 6.5, height: 6.5)
                        Image(systemName: chevronName)
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.primary.opacity(0.72))
                    }
                } else {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 6.5, height: 6.5)
                        Image(systemName: chevronName)
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.primary.opacity(0.72))
                    }
                }
            }
            .frame(width: isVertical ? 44 : 42, height: isVertical ? 42 : 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.tr("展开控制条", "Show Controls", language: lang))

        return ZStack {
            // Sleek 34×126pt / 126×34pt visual Liquid Glass capsule centered inside generous 44×130pt hit area!
            Capsule()
                .fill(.clear)
                .frame(width: isVertical ? 34 : 126, height: isVertical ? 126 : 34)
                .adaptiveGlass(in: Capsule(), interactive: true)
                .modifier(LegacyEdgeTabChrome(isDark: colorScheme == .dark))
                .allowsHitTesting(false)

            if isVertical {
                VStack(spacing: 0) {
                    voiceButton
                    Rectangle()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 16, height: 0.5)
                    keyboardButton
                    Rectangle()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 16, height: 0.5)
                    expandButton
                }
                .frame(width: 44, height: 127)
            } else {
                HStack(spacing: 0) {
                    voiceButton
                    Rectangle()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 0.5, height: 16)
                    keyboardButton
                    Rectangle()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 0.5, height: 16)
                    expandButton
                }
                .frame(width: 127, height: 44)
            }
        }
    }

    private var naturalExpandedLength: CGFloat {
        let count = 3 + quickItems.count // Status dot + Audio Mute + QuickItems + More (keyboard lives exclusively on tucked edge tab)
        return CGFloat(count) * 44 + CGFloat(max(count - 1, 0)) * 4 + 12
    }

    private func expandedLength(for containerSize: CGSize) -> CGFloat {
        let isHorizontal = (anchor == .top)
        let maxLen = isHorizontal
            ? max(min(containerSize.width * 0.78, containerSize.width - 20), 120)
            : max(min(containerSize.height * 0.78, containerSize.height - 20), 88)
        return min(naturalExpandedLength, maxLen)
    }

    /// Generous 48pt Apple HIG capsule with 44×44pt hit targets; shrink-wraps snugly to exact button count and scrolls cleanly only when overflowing!
    private func expandedPill(containerSize: CGSize) -> some View {
        let isHorizontal = (anchor == .top)
        let finalLen = expandedLength(for: containerSize)
        let needsScroll = naturalExpandedLength > finalLen + 0.5

        return Group {
            if isHorizontal {
                if needsScroll {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) { pillButtons }
                            .padding(.horizontal, 6)
                    }
                    .frame(width: finalLen, height: 48)
                } else {
                    HStack(spacing: 4) { pillButtons }
                        .padding(.horizontal, 6)
                        .frame(width: finalLen, height: 48)
                }
            } else {
                if needsScroll {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 4) { pillButtons }
                            .padding(.vertical, 6)
                    }
                    .frame(width: 48, height: finalLen)
                } else {
                    VStack(spacing: 4) { pillButtons }
                        .padding(.vertical, 6)
                        .frame(width: 48, height: finalLen)
                }
            }
        }
        .adaptiveGlass(in: Capsule(), interactive: true)
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.34 : 0.16), radius: 14, y: 4)
    }

    @ViewBuilder
    private var pillButtons: some View {
        // 1. Status dot (toggles quiet Telemetry HUD)
        Button {
            HapticFeedback.selection()
            showingTelemetryHUD.toggle()
            scheduleAutoHide()
        } label: {
            ZStack {
                if showingTelemetryHUD {
                    Circle()
                        .fill(statusDotColor.opacity(0.22))
                        .frame(width: 24, height: 24)
                }
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 10, height: 10)
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.tr("连接状态与性能详情", "Connection & Performance", language: lang))

        // 2. 1-tap instant iPhone Audio Mute toggle (keeps Mac speakers safely silent!)
        Button {
            HapticFeedback.selection()
            client.toggleAudioMute()
            scheduleAutoHide()
        } label: {
            Image(systemName: client.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 17, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(client.isAudioMuted ? Color.red.opacity(0.85) : Color.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(client.isAudioMuted
                            ? L10n.tr("取消静音", "Unmute Audio", language: lang)
                            : L10n.tr("静音", "Mute Audio", language: lang))

        // 4. Customizable High-Frequency Mac Actions (renders crisp combo labels like `⌘S` for custom shortcuts!)
        ForEach(quickItems) { item in
            Button {
                execute(item)
            } label: {
                Group {
                    if let badge = customShortcutBadge(for: item) {
                        Text(verbatim: badge)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                            .padding(.horizontal, 4)
                    } else {
                        Image(systemName: item.symbol)
                            .font(.system(size: 17.5, weight: .semibold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.primary)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.localizedTitle(in: lang))
        }

        // 4. More (`···` Control Center Sheet)
        Button {
            HapticFeedback.light()
            showingTelemetryHUD = false
            isExpanded = false
            onOpenControlSheet()
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 17.5, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.tr("更多控制", "More Controls", language: lang))
    }

    // MARK: - Action Execution & 3-Second Auto-Hide

    private func execute(_ item: QuickDockItem) {
        HapticFeedback.light()
        switch item.kind {
        case .hostAction(let action):
            client.sendAction(action)
            let isSpaceStep = (action == .spaceLeft || action == .spaceRight)
            if hostStore.preferences.quickDockAutoCollapse && !isSpaceStep && !showingTelemetryHUD {
                isExpanded = false
            } else {
                scheduleAutoHide()
            }
        case .shortcut(let key, let code, let modifiers):
            client.sendKeyCombo(key: key, code: code, modifiers: modifiers)
            if hostStore.preferences.quickDockAutoCollapse && !showingTelemetryHUD {
                isExpanded = false
            } else {
                scheduleAutoHide()
            }
        case .promptComposer:
            isNativeKeyboardActive = true
            isExpanded = false
        }
    }

    private func customShortcutBadge(for item: QuickDockItem) -> String? {
        guard item.id.hasPrefix("custom."), case .shortcut(let key, _, let modifiers) = item.kind else {
            return nil
        }
        var combo = ""
        if modifiers.contains("ctrl") { combo += "⌃" }
        if modifiers.contains("opt") { combo += "⌥" }
        if modifiers.contains("shift") { combo += "⇧" }
        if modifiers.contains("cmd") { combo += "⌘" }
        let keyGlyph: String = {
            switch key {
            case " ": return "␣"
            case "Tab": return "⇥"
            case "Escape": return "⎋"
            case "Enter": return "↵"
            default: return key.uppercased()
            }
        }()
        let result = combo + keyGlyph
        return result.isEmpty ? String(item.title.prefix(4)) : result
    }

    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        guard isExpanded, !showingTelemetryHUD, !isDragging, !client.isAdaptingDisplay else { return }
        autoHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled, !showingTelemetryHUD, !isDragging, !client.isAdaptingDisplay else { return }
            isExpanded = false
        }
    }

    // MARK: - Edge Drag, Inward Swipe-to-Wake & Outward Flick-to-Hide

    private func pillGesture(containerSize: CGSize, safeArea: EdgeInsets) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($dragOffset) { value, state, _ in
                state = value.translation
            }
            .onChanged { _ in
                if !isDragging {
                    isDragging = true
                    autoHideTask?.cancel()
                }
            }
            .onEnded { value in
                isDragging = false
                let predicted = value.predictedEndTranslation

                let current = snappedCenter(in: containerSize, safeArea: safeArea)
                let endX = current.x + value.translation.width
                let endY = current.y + value.translation.height
                let topThreshold = max(safeArea.top + 80, 80)

                // Short inward flick ONLY (`12pt < inwardDelta < 65pt` with orthogonal delta `< 24pt`) expands the full pill,
                // so vertical edge-sliding and cross-screen left/right/top repositioning NEVER get hijacked!
                if !isExpanded {
                    let inwardDelta: CGFloat = {
                        switch anchor {
                        case .trailing: return -value.translation.width
                        case .leading: return value.translation.width
                        case .top: return value.translation.height
                        }
                    }()
                    let orthogonalDelta: CGFloat = (anchor == .top)
                        ? abs(value.translation.width)
                        : abs(value.translation.height)
                    if inwardDelta > 12 && inwardDelta < 65 && orthogonalDelta < 24 {
                        HapticFeedback.light()
                        isExpanded = true
                        return
                    }
                } else {
                    // Pure outward flick toward the snapped edge tucks immediately!
                    let flickedOutward: Bool = {
                        switch anchor {
                        case .trailing: return predicted.width > 50 && abs(value.translation.height) < 40
                        case .leading: return predicted.width < -50 && abs(value.translation.height) < 40
                        case .top: return predicted.height < -45 && abs(value.translation.width) < 40
                        }
                    }()
                    if flickedOutward {
                        HapticFeedback.selection()
                        showingTelemetryHUD = false
                        isExpanded = false
                        return
                    }
                }

                // Smoothly reposition to Top, Left, or Right edge and persist `normalizedRatio` (`0.12...0.88`)!
                if endY < topThreshold {
                    anchor = .top
                    normalizedRatio = min(max(Double(endX / max(containerSize.width, 1)), 0.12), 0.88)
                } else {
                    let nextAnchor: PillEdgeAnchor = {
                        switch anchor {
                        case .trailing:
                            return (endX < containerSize.width * 0.5 || value.translation.width < -65) ? .leading : .trailing
                        case .leading:
                            return (endX > containerSize.width * 0.5 || value.translation.width > 65) ? .trailing : .leading
                        case .top:
                            return endX >= containerSize.width * 0.5 ? .trailing : .leading
                        }
                    }()
                    anchor = nextAnchor
                    normalizedRatio = min(max(Double(endY / max(containerSize.height, 1)), 0.12), 0.88)
                }
                HapticFeedback.selection()
                if isExpanded {
                    scheduleAutoHide()
                }
            }
    }

    private func hardwareEdgeInset(_ safeInset: CGFloat) -> CGFloat {
        // Respect real hardware cutouts (Dynamic Island / notch > 24pt in landscape),
        // while keeping zero-cutout physical edges (like iPhone Duo unfolded) flush at 4pt!
        safeInset > 24 ? (safeInset + 4) : 4
    }

    private func snappedCenter(in size: CGSize, safeArea: EdgeInsets) -> CGPoint {
        let leadingPad = hardwareEdgeInset(safeArea.leading)
        let trailingPad = hardwareEdgeInset(safeArea.trailing)
        let topPad = max(safeArea.top, 4)
        let clampedRatio = CGFloat(min(max(normalizedRatio, 0.12), 0.88))

        if isExpanded {
            let halfW: CGFloat = 24
            switch anchor {
            case .trailing:
                let y = clampedY(size.height * clampedRatio, in: size.height, safeArea: safeArea)
                return CGPoint(x: max(size.width - trailingPad - halfW, halfW), y: y)
            case .leading:
                let y = clampedY(size.height * clampedRatio, in: size.height, safeArea: safeArea)
                return CGPoint(x: leadingPad + halfW, y: y)
            case .top:
                let x = clampedX(size.width * clampedRatio, in: size.width, safeArea: safeArea)
                return CGPoint(x: x, y: topPad + 28)
            }
        } else {
            // Crisp 34×126pt / 126×34pt 3-zone Liquid Glass edge tab (strict 4pt physical edge inset!)
            let halfW: CGFloat = 17
            switch anchor {
            case .trailing:
                let y = clampedY(size.height * clampedRatio, in: size.height, safeArea: safeArea)
                return CGPoint(x: max(size.width - trailingPad - halfW, halfW), y: y)
            case .leading:
                let y = clampedY(size.height * clampedRatio, in: size.height, safeArea: safeArea)
                return CGPoint(x: leadingPad + halfW, y: y)
            case .top:
                let x = clampedX(size.width * clampedRatio, in: size.width, safeArea: safeArea)
                return CGPoint(x: x, y: topPad + 17)
            }
        }
    }

    private func clampedX(_ x: CGFloat, in width: CGFloat, safeArea: EdgeInsets) -> CGFloat {
        let leadingPad = hardwareEdgeInset(safeArea.leading)
        let trailingPad = hardwareEdgeInset(safeArea.trailing)
        let maxExpandedW = max(min(width * 0.78, width - 20), 120)
        let desiredHalfW: CGFloat = isExpanded
            ? (anchor == .top ? min(naturalExpandedLength, maxExpandedW) * 0.5 : 24)
            : (anchor == .top ? 63 : 17)
        let minX = min(leadingPad + desiredHalfW, width * 0.5)
        let maxX = max(width - trailingPad - desiredHalfW, width * 0.5)
        return min(max(x, minX), maxX)
    }

    private func clampedY(_ y: CGFloat, in height: CGFloat, safeArea: EdgeInsets) -> CGFloat {
        let topPad = max(safeArea.top, 4)
        let maxExpandedH = max(min(height * 0.78, height - 20), 88)
        let desiredHalfH: CGFloat = isExpanded
            ? (anchor == .top ? 24 : min(naturalExpandedLength, maxExpandedH) * 0.5)
            : (anchor == .top ? 17 : 63)
        let minY = min(topPad + desiredHalfH, height * 0.5)
        let maxY = max(height - desiredHalfH - 4, height * 0.5)
        return min(max(y, minY), maxY)
    }
}

// MARK: - Clean Native Quick Buttons Customization Sub-Page (1–3 Actions for Unified Pill)

struct QuickDockCustomizeView: View {
    @ObservedObject var hostStore: HostStore
    @State private var showingAddShortcut = false

    private var lang: AppLanguage { hostStore.preferences.language }

    private var pinnedItems: [QuickDockItem] {
        hostStore.preferences.pinnedQuickDockItems
    }

    var body: some View {
        List {
            Section {
                ForEach(pinnedItems) { item in
                    HStack(spacing: 12) {
                        Image(systemName: item.symbol)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 22)
                        Text(verbatim: item.localizedCatalogTitle(in: lang))
                        Spacer()
                    }
                    .deleteDisabled(pinnedItems.count <= 1)
                }
                .onMove { source, destination in
                    hostStore.preferences.pinnedQuickDockItems.move(fromOffsets: source, toOffset: destination)
                }
                .onDelete { offsets in
                    guard hostStore.preferences.pinnedQuickDockItems.count > offsets.count else { return }
                    hostStore.preferences.pinnedQuickDockItems.remove(atOffsets: offsets)
                }
            } header: {
                Text(verbatim: "\(L10n.tr("已固定", "Pinned", language: lang)) (\(pinnedItems.count))")
            }

            Section {
                Toggle(L10n.tr("点击后收起", "Auto-Hide After Tap", language: lang), isOn: $hostStore.preferences.quickDockAutoCollapse)
            }

            Section(L10n.tr("内置操作", "Built-In", language: lang)) {
                ForEach(QuickDockItem.builtInCatalog) { item in
                    let pinned = isPinned(item.id)
                    let disableUnpin = pinned && pinnedItems.count <= 1
                    Toggle(isOn: Binding(
                        get: { pinned },
                        set: { shouldPin in
                            HapticFeedback.selection()
                            setPinned(item, pinned: shouldPin)
                        }
                    )) {
                        HStack(spacing: 10) {
                            Image(systemName: item.symbol)
                                .foregroundStyle(.secondary)
                                .frame(width: 22)
                            Text(verbatim: item.localizedCatalogTitle(in: lang))
                        }
                    }
                    .disabled(disableUnpin)
                }
            }

            if !hostStore.preferences.customQuickItems.isEmpty {
                Section(L10n.tr("自定义组合键", "Custom Shortcuts", language: lang)) {
                    ForEach(hostStore.preferences.customQuickItems) { item in
                        let pinned = isPinned(item.id)
                        let disableUnpin = pinned && pinnedItems.count <= 1
                        Toggle(isOn: Binding(
                            get: { pinned },
                            set: { shouldPin in
                                HapticFeedback.selection()
                                setPinned(item, pinned: shouldPin)
                            }
                        )) {
                            HStack(spacing: 10) {
                                Image(systemName: item.symbol)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22)
                                Text(verbatim: item.title)
                            }
                        }
                        .disabled(disableUnpin)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                hostStore.removeCustomQuickItem(id: item.id)
                            } label: {
                                Label(L10n.tr("删除", "Delete", language: lang), systemImage: "trash")
                            }
                        }
                    }
                }
            }

            if pinnedItems != QuickDockItem.defaultPinned {
                Section {
                    Button(L10n.tr("恢复默认", "Reset to Default", language: lang)) {
                        HapticFeedback.selection()
                        hostStore.preferences.pinnedQuickDockItems = QuickDockItem.defaultPinned
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L10n.tr("快捷按钮", "Quick Buttons", language: lang))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                EditButton()
                Button {
                    showingAddShortcut = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(L10n.tr("添加自定义组合键", "Add Custom Shortcut", language: lang))
            }
        }
        .sheet(isPresented: $showingAddShortcut) {
            AddCustomShortcutSheet(language: lang) { newItem in
                hostStore.addCustomQuickItem(newItem)
                setPinned(newItem, pinned: true)
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
    }

    private func isPinned(_ id: String) -> Bool {
        hostStore.preferences.pinnedQuickDockItems.contains(where: { $0.id == id })
    }

    private func setPinned(_ item: QuickDockItem, pinned: Bool) {
        if pinned {
            if !isPinned(item.id) {
                hostStore.preferences.pinnedQuickDockItems.append(item)
            }
        } else {
            if hostStore.preferences.pinnedQuickDockItems.count > 1 {
                hostStore.preferences.pinnedQuickDockItems.removeAll { $0.id == item.id }
            }
        }
    }
}

private struct LegacyEdgeTabChrome: ViewModifier {
    let isDark: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            // Native Liquid Glass already provides specular refraction rim & soft elevation.
            content
        } else {
            content
                .overlay(
                    Capsule()
                        .stroke(Color.primary.opacity(0.22), lineWidth: 0.75)
                )
                .shadow(color: Color.black.opacity(isDark ? 0.28 : 0.14), radius: 6, y: 1.5)
        }
    }
}

private struct AddCustomShortcutSheet: View {
    let language: AppLanguage
    let onAdd: (QuickDockItem) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var label: String = ""
    @State private var keyChoice: String = "s"
    @State private var useCmd: Bool = true
    @State private var useCtrl: Bool = false
    @State private var useOpt: Bool = false
    @State private var useShift: Bool = false

    private let commonKeys: [(title: String, key: String, code: String)] = [
        ("Space", " ", "Space"),
        ("Tab", "Tab", "Tab"),
        ("Esc", "Escape", "Escape"),
        ("Enter", "Enter", "Enter"),
        ("A", "a", "KeyA"), ("C", "c", "KeyC"), ("F", "f", "KeyF"),
        ("K", "k", "KeyK"), ("L", "l", "KeyL"), ("N", "n", "KeyN"),
        ("P", "p", "KeyP"), ("Q", "q", "KeyQ"), ("R", "r", "KeyR"),
        ("S", "s", "KeyS"), ("T", "t", "KeyT"), ("V", "v", "KeyV"),
        ("W", "w", "KeyW"), ("X", "x", "KeyX"), ("Z", "z", "KeyZ"),
    ]

    private var selectedSpec: (title: String, key: String, code: String) {
        commonKeys.first(where: { $0.key == keyChoice }) ?? commonKeys[0]
    }

    private var previewSymbol: String {
        var s = ""
        if useCtrl { s += "⌃" }
        if useOpt { s += "⌥" }
        if useShift { s += "⇧" }
        if useCmd { s += "⌘" }
        s += selectedSpec.title
        return s
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.tr("按键与修饰键", "Key & Modifiers", language: language)) {
                    TextField(L10n.tr("名称", "Name", language: language), text: $label)

                    Picker(L10n.tr("按键", "Key", language: language), selection: $keyChoice) {
                        ForEach(commonKeys, id: \.key) { item in
                            Text(verbatim: item.title).tag(item.key)
                        }
                    }

                    Toggle("Command (⌘)", isOn: $useCmd)
                    Toggle("Control (⌃)", isOn: $useCtrl)
                    Toggle("Option (⌥)", isOn: $useOpt)
                    Toggle("Shift (⇧)", isOn: $useShift)
                }

                Section {
                    LabeledContent(L10n.tr("预览", "Preview", language: language), value: previewSymbol)
                }
            }
            .navigationTitle(L10n.tr("新增组合键", "New Shortcut", language: language))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("取消", "Cancel", language: language)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("添加", "Add", language: language)) {
                        var mods: [String] = []
                        if useCmd { mods.append("cmd") }
                        if useCtrl { mods.append("ctrl") }
                        if useOpt { mods.append("opt") }
                        if useShift { mods.append("shift") }
                        let cleanName = label.trimmingCharacters(in: .whitespacesAndNewlines)
                        let item = QuickDockItem.customShortcut(
                            title: cleanName.isEmpty ? previewSymbol : "\(cleanName) (\(previewSymbol))",
                            key: selectedSpec.key,
                            code: selectedSpec.code,
                            modifiers: mods
                        )
                        onAdd(item)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}
