import SwiftUI
import UniformTypeIdentifiers

// MARK: - 2-Layer Highly Customizable Edge Capsule (Full-Screen Mode ONLY)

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
    let onExecuteAction: (CapsuleActionID) -> Void
    let onPasteProviders: ([NSItemProvider]) -> Void
    let onOpenCapsuleCustomizer: () -> Void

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
    private var layout: CapsuleLayoutConfig { hostStore.preferences.capsuleLayout }

    private var anchor: PillEdgeAnchor {
        get { PillEdgeAnchor(rawValue: anchorRaw) ?? .trailing }
        nonmutating set { anchorRaw = newValue.rawValue }
    }

    private var statusDotColor: Color {
        switch client.connectionState {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .disconnected, .failed: return .red
        }
    }

    private var collapsedSlotCount: Int {
        layout.collapsedItems.count + 1 // 0...3 user items + fixed expand anchor (`● <`)
    }

    private var collapsedVisualLength: CGFloat {
        max(CGFloat(collapsedSlotCount) * 42, 44)
    }

    private var naturalExpandedLength: CGFloat {
        let count = layout.expandedItems.count + 1 // user-ordered items + fixed `×` collapse button
        return CGFloat(count) * 44 + CGFloat(max(count - 1, 0)) * 4 + 12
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
            if isExpanded && !showingTelemetryHUD && !isDragging {
                isExpanded = false
            }
        }
    }

    // MARK: - Collapsed High-Frequency Layer vs Expanded Mid-Frequency Layer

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

    /// Sleek `34pt`-wide Liquid Glass edge capsule rendering `collapsedItems` (0–3 user-ordered items) + fixed expand anchor (`● <`),
    /// backed by generous `44×42pt` Apple HIG tap targets and strict `4pt` physical edge flush.
    private var tuckedEdgeSliver: some View {
        let isVertical = (anchor != .top)
        let visualLen = collapsedVisualLength
        let chevronName: String = {
            switch anchor {
            case .trailing: return "chevron.left"
            case .leading: return "chevron.right"
            case .top: return "chevron.down"
            }
        }()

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
        .contextMenu { capsuleContextMenu }

        return ZStack {
            Capsule()
                .fill(.clear)
                .frame(width: isVertical ? 34 : visualLen, height: isVertical ? visualLen : 34)
                .adaptiveGlass(in: Capsule(), interactive: true)
                .modifier(LegacyEdgeTabChrome(isDark: colorScheme == .dark))
                .allowsHitTesting(false)

            if isVertical {
                VStack(spacing: 0) {
                    ForEach(layout.collapsedItems) { action in
                        capsuleActionButton(action, compact: true, isVertical: true)
                        Rectangle()
                            .fill(Color.primary.opacity(0.14))
                            .frame(width: 16, height: 0.5)
                    }
                    expandButton
                }
                .frame(width: 44, height: visualLen)
            } else {
                HStack(spacing: 0) {
                    ForEach(layout.collapsedItems) { action in
                        capsuleActionButton(action, compact: true, isVertical: false)
                        Rectangle()
                            .fill(Color.primary.opacity(0.14))
                            .frame(width: 0.5, height: 16)
                    }
                    expandButton
                }
                .frame(width: visualLen, height: 44)
            }
        }
    }

    private func expandedLength(for containerSize: CGSize) -> CGFloat {
        let isHorizontal = (anchor == .top)
        let maxLen = isHorizontal
            ? max(min(containerSize.width * 0.78, containerSize.width - 20), 120)
            : max(min(containerSize.height * 0.78, containerSize.height - 20), 88)
        return min(naturalExpandedLength, maxLen)
    }

    /// Snug `48pt` Liquid Glass capsule rendering `expandedItems` in exact user order + fixed `×` collapse button;
    /// scrolls cleanly only when user pins more items than fit on screen.
    private func expandedPill(containerSize: CGSize) -> some View {
        let isHorizontal = (anchor == .top)
        let finalLen = expandedLength(for: containerSize)
        let needsScroll = naturalExpandedLength > finalLen + 0.5

        return Group {
            if isHorizontal {
                if needsScroll {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) { expandedButtons }
                            .padding(.horizontal, 6)
                    }
                    .frame(width: finalLen, height: 48)
                } else {
                    HStack(spacing: 4) { expandedButtons }
                        .padding(.horizontal, 6)
                        .frame(width: finalLen, height: 48)
                }
            } else {
                if needsScroll {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 4) { expandedButtons }
                            .padding(.vertical, 6)
                    }
                    .frame(width: 48, height: finalLen)
                } else {
                    VStack(spacing: 4) { expandedButtons }
                        .padding(.vertical, 6)
                        .frame(width: 48, height: finalLen)
                }
            }
        }
        .adaptiveGlass(in: Capsule(), interactive: true)
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.34 : 0.16), radius: 14, y: 4)
    }

    @ViewBuilder
    private var expandedButtons: some View {
        ForEach(layout.expandedItems) { action in
            capsuleActionButton(action, compact: false, isVertical: anchor != .top)
        }

        // Fixed collapse button (`×`) + long-press quick menu
        Button {
            HapticFeedback.selection()
            showingTelemetryHUD = false
            isExpanded = false
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.tr("收起控制条", "Hide Controls", language: lang))
        .contextMenu { capsuleContextMenu }
    }

    @ViewBuilder
    private var capsuleContextMenu: some View {
        Button {
            HapticFeedback.selection()
            showingTelemetryHUD.toggle()
        } label: {
            Label(
                showingTelemetryHUD
                    ? L10n.tr("隐藏性能详情", "Hide Performance Details", language: lang)
                    : L10n.tr("连接状态与性能详情", "Connection & Performance", language: lang),
                systemImage: "waveform.path.ecg"
            )
        }

        Button {
            HapticFeedback.light()
            showingTelemetryHUD = false
            isExpanded = false
            onOpenCapsuleCustomizer()
        } label: {
            Label(L10n.tr("自定义边缘胶囊", "Customize Edge Capsule", language: lang), systemImage: "slider.horizontal.3")
        }

        Button {
            HapticFeedback.selection()
            anchor = .trailing
            normalizedRatio = 0.5
        } label: {
            Label(L10n.tr("重置边缘位置", "Reset Edge Position", language: lang), systemImage: "arrow.counterclockwise")
        }
    }

    // MARK: - Dynamic Capsule Action Button Rendering

    @ViewBuilder
    private func capsuleActionButton(_ action: CapsuleActionID, compact: Bool, isVertical: Bool) -> some View {
        let hitW: CGFloat = compact ? (isVertical ? 44 : 42) : 44
        let hitH: CGFloat = compact ? (isVertical ? 42 : 44) : 44
        let title = action.localizedTitle(in: lang) { hostStore.preferences.resolveCapsuleShortcut(id: $0) }

        if case .paste = action {
            // Real native zero-popup `PasteButton` in BOTH collapsed & expanded layers!
            PasteButton(supportedContentTypes: [.image, .utf8PlainText]) { providers in
                onPasteProviders(providers)
                if !compact && hostStore.preferences.quickDockAutoCollapse && !showingTelemetryHUD {
                    isExpanded = false
                } else if !compact {
                    scheduleAutoHide()
                }
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .controlSize(compact ? .mini : .small)
            .tint(.secondary)
            .frame(width: hitW, height: hitH)
            .accessibilityLabel(title)
        } else {
            Button {
                trigger(action, fromExpanded: !compact)
            } label: {
                actionIconContent(for: action, compact: compact)
                    .frame(width: hitW, height: hitH)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
        }
    }

    @ViewBuilder
    private func actionIconContent(for action: CapsuleActionID, compact: Bool) -> some View {
        let iconSize: CGFloat = compact ? 14.5 : 17.5

        switch action {
        case .voice:
            Image(systemName: action.systemImage(isActive: isVoiceListening))
                .font(.system(size: iconSize, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isVoiceListening ? Color.red : Color.primary)
                .symbolEffect(.pulse, isActive: isVoiceListening)

        case .keyboard:
            Image(systemName: action.systemImage(isActive: isNativeKeyboardActive))
                .font(.system(size: iconSize, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isNativeKeyboardActive ? Color.accentColor : Color.primary)

        case .audio:
            Image(systemName: action.systemImage(isActive: !client.isAudioMuted))
                .font(.system(size: compact ? 14 : 17, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(client.isAudioMuted ? Color.red.opacity(0.85) : Color.primary)

        case .disconnect:
            Image(systemName: action.systemImage())
                .font(.system(size: iconSize, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.red.opacity(0.9))

        case .lockInput:
            Image(systemName: action.systemImage(isActive: client.isObserveOnly))
                .font(.system(size: iconSize, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(client.isObserveOnly ? Color.orange : Color.primary)

        case .privacy:
            Image(systemName: action.systemImage(isActive: client.privacyModeEnabled))
                .font(.system(size: iconSize, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(client.privacyModeEnabled ? Color.orange : Color.primary)

        case .pip:
            Image(systemName: action.systemImage(isActive: client.isPiPActive))
                .font(.system(size: iconSize, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(client.isPiPActive ? Color.accentColor : Color.primary)

        case .shortcut(let shortcutID):
            Text(verbatim: shortcutBadge(for: shortcutID))
                .font(.system(size: compact ? 10.5 : 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 3)

        default:
            Image(systemName: action.systemImage())
                .font(.system(size: iconSize, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.primary)
        }
    }

    private func shortcutBadge(for shortcutID: String) -> String {
        guard let item = hostStore.preferences.resolveCapsuleShortcut(id: shortcutID) else {
            return "⌘"
        }
        if case .shortcut(let key, _, let modifiers) = item.kind {
            var combo = ""
            if modifiers.contains("ctrl") { combo += "⌃" }
            if modifiers.contains("opt") { combo += "⌥" }
            if modifiers.contains("shift") { combo += "⇧" }
            if modifiers.contains("cmd") { combo += "⌘" }
            let keyGlyph: String = {
                switch key {
                case " ": return "␣"
                case "Tab": return "⇥"
                case "Escape": return "Esc"
                case "Enter": return "↵"
                default: return key.uppercased()
                }
            }()
            let result = combo + keyGlyph
            if !result.isEmpty { return result }
        }
        return String(item.title.prefix(4))
    }

    private func trigger(_ action: CapsuleActionID, fromExpanded: Bool) {
        onExecuteAction(action)
        guard fromExpanded else { return }
        let shouldCollapseImmediately: Bool = {
            switch action {
            case .settings, .disconnect, .sendFile, .pip:
                return true
            case .audio, .lockInput, .privacy:
                return false
            default:
                return hostStore.preferences.quickDockAutoCollapse && !showingTelemetryHUD
            }
        }()
        if shouldCollapseImmediately {
            isExpanded = false
        } else {
            scheduleAutoHide()
        }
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

    // MARK: - Free Edge Drag (Left / Right / Top) + Short Inward Flick Expand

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
            : (anchor == .top ? collapsedVisualLength * 0.5 : 17)
        let minX = min(leadingPad + desiredHalfW, width * 0.5)
        let maxX = max(width - trailingPad - desiredHalfW, width * 0.5)
        return min(max(x, minX), maxX)
    }

    private func clampedY(_ y: CGFloat, in height: CGFloat, safeArea: EdgeInsets) -> CGFloat {
        let topPad = max(safeArea.top, 4)
        let maxExpandedH = max(min(height * 0.78, height - 20), 88)
        let desiredHalfH: CGFloat = isExpanded
            ? (anchor == .top ? 24 : min(naturalExpandedLength, maxExpandedH) * 0.5)
            : (anchor == .top ? 17 : collapsedVisualLength * 0.5)
        let minY = min(topPad + desiredHalfH, height * 0.5)
        let maxY = max(height - desiredHalfH - 4, height * 0.5)
        return min(max(y, minY), maxY)
    }
}

// MARK: - Apple-Native 2-Layer Edge Capsule Customizer (`边缘胶囊`)

struct CustomizeCapsuleView: View {
    @ObservedObject var hostStore: HostStore
    @State private var showingAddShortcut = false

    private var lang: AppLanguage { hostStore.preferences.language }
    private var layout: CapsuleLayoutConfig { hostStore.preferences.capsuleLayout }

    private var hiddenItems: [CapsuleActionID] {
        layout.hiddenItems(allShortcuts: hostStore.preferences.allCapsuleShortcuts)
    }

    var body: some View {
        List {
            previewSection
            collapsedSection
            expandedSection
            behaviorSection
            hiddenPoolSection
            actionsSection
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L10n.tr("边缘胶囊", "Edge Capsule", language: lang))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                EditButton()
                Button {
                    showingAddShortcut = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(L10n.tr("新建自定义组合键", "New Custom Shortcut", language: lang))
            }
        }
        .sheet(isPresented: $showingAddShortcut) {
            AddCustomShortcutSheet(language: lang) { newItem in
                hostStore.addCustomQuickItem(newItem)
                hostStore.updateCapsuleLayout { cfg in
                    cfg.moveToExpanded(.shortcut(newItem.id))
                }
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Live Compact Dual-Layer Visual Preview

    private var previewSection: some View {
        Section {
            HStack(spacing: 24) {
                VStack(spacing: 8) {
                    Text(L10n.tr("收起常显", "Collapsed", language: lang))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    VStack(spacing: 0) {
                        ForEach(layout.collapsedItems) { action in
                            previewGlyph(for: action, compact: true)
                                .frame(width: 30, height: 28)
                            Rectangle()
                                .fill(Color.primary.opacity(0.12))
                                .frame(width: 14, height: 0.5)
                        }
                        VStack(spacing: 2) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 5, height: 5)
                            Image(systemName: "chevron.left")
                                .font(.system(size: 7, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 30, height: 26)
                    }
                    .padding(.vertical, 3)
                    .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                    .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 0.75))
                }
                .frame(maxWidth: .infinity)

                Divider()
                    .frame(height: 100)

                VStack(spacing: 8) {
                    Text(L10n.tr("展开显示", "Expanded", language: lang))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(layout.expandedItems) { action in
                                previewGlyph(for: action, compact: false)
                                    .frame(width: 32, height: 32)
                            }
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 32)
                        }
                        .padding(.horizontal, 6)
                    }
                    .frame(height: 36)
                    .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                    .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 0.75))
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private func previewGlyph(for action: CapsuleActionID, compact: Bool) -> some View {
        if case .shortcut(let id) = action {
            Text(verbatim: previewShortcutLabel(for: id))
                .font(.system(size: compact ? 8.5 : 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        } else {
            Image(systemName: action.systemImage(isActive: false))
                .font(.system(size: compact ? 11.5 : 13.5, weight: .semibold))
                .foregroundStyle(action.isDestructive ? Color.red.opacity(0.85) : Color.primary)
        }
    }

    // MARK: - Section 1: Collapsed (High-Frequency, 0–3)

    private var collapsedSection: some View {
        Section {
            if layout.collapsedItems.isEmpty {
                Text(L10n.tr("仅显示展开按钮（● <）", "Expand button only (● <)", language: lang))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(layout.collapsedItems) { action in
                    HStack(spacing: 12) {
                        rowIcon(for: action)
                        Text(verbatim: displayTitle(for: action))
                            .foregroundStyle(action.isDestructive ? Color.red : Color.primary)
                        Spacer(minLength: 8)

                        Button {
                            HapticFeedback.selection()
                            hostStore.updateCapsuleLayout { $0.moveToExpanded(action) }
                        } label: {
                            Image(systemName: "arrow.down.circle")
                                .font(.body)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("移至展开层", "Move to Expanded", language: lang))

                        if action.isHideable {
                            Button {
                                HapticFeedback.selection()
                                hostStore.updateCapsuleLayout { _ = $0.hide(action) }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.body)
                                    .foregroundStyle(.red.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.tr("隐藏按钮", "Hide Button", language: lang))
                        }
                    }
                    .deleteDisabled(!action.isHideable)
                }
                .onMove { source, destination in
                    hostStore.updateCapsuleLayout { $0.reorderCollapsed(fromOffsets: source, toOffset: destination) }
                }
                .onDelete { offsets in
                    let items = offsets.map { layout.collapsedItems[$0] }
                    hostStore.updateCapsuleLayout { cfg in
                        for item in items { _ = cfg.hide(item) }
                    }
                }
            }
        } header: {
            Text(verbatim: L10n.tr(
                "收起时常显（高频，\(layout.collapsedItems.count)/\(CapsuleLayoutConfig.maxCollapsedCount)）",
                "Collapsed — Frequent (\(layout.collapsedItems.count)/\(CapsuleLayoutConfig.maxCollapsedCount))",
                language: lang
            ))
        } footer: {
            Text(L10n.tr(
                "始终停靠屏幕边缘，1 击直达；拖动调整顺序，或随时移至展开层。",
                "Always docked at the screen edge for 1-tap access. Drag to reorder or move between layers.",
                language: lang
            ))
        }
    }

    // MARK: - Section 2: Expanded (Mid-Frequency)

    private var expandedSection: some View {
        Section {
            if layout.expandedItems.isEmpty {
                Text(L10n.tr("暂无展开按钮", "No expanded buttons", language: lang))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(layout.expandedItems) { action in
                    HStack(spacing: 12) {
                        rowIcon(for: action)
                        Text(verbatim: displayTitle(for: action))
                            .foregroundStyle(action.isDestructive ? Color.red : Color.primary)
                        Spacer(minLength: 8)

                        if layout.canAddToCollapsed {
                            Button {
                                HapticFeedback.selection()
                                hostStore.updateCapsuleLayout { _ = $0.moveToCollapsed(action) }
                            } label: {
                                Image(systemName: "arrow.up.circle")
                                    .font(.body)
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.tr("置入收起常显", "Pin to Collapsed", language: lang))
                        }

                        if action.isHideable {
                            Button {
                                HapticFeedback.selection()
                                hostStore.updateCapsuleLayout { _ = $0.hide(action) }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .font(.body)
                                    .foregroundStyle(.red.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.tr("隐藏按钮", "Hide Button", language: lang))
                        }
                    }
                    .deleteDisabled(!action.isHideable)
                }
                .onMove { source, destination in
                    hostStore.updateCapsuleLayout { $0.reorderExpanded(fromOffsets: source, toOffset: destination) }
                }
                .onDelete { offsets in
                    let items = offsets.map { layout.expandedItems[$0] }
                    hostStore.updateCapsuleLayout { cfg in
                        for item in items { _ = cfg.hide(item) }
                    }
                }
            }
        } header: {
            Text(L10n.tr("展开时显示（中频）", "Expanded — Mid-Frequency", language: lang))
        }
    }

    // MARK: - Section 3: Behavior

    private var behaviorSection: some View {
        Section {
            Toggle(L10n.tr("点击后收起", "Auto-Hide After Tap", language: lang), isOn: $hostStore.preferences.quickDockAutoCollapse)
        }
    }

    // MARK: - Section 4: Hidden Action Pool (Built-Ins + Preset & Custom Shortcuts)

    private var hiddenPoolSection: some View {
        Section(L10n.tr("更多按钮", "More Buttons", language: lang)) {
            ForEach(hiddenItems) { action in
                HStack(spacing: 10) {
                    rowIcon(for: action)
                    Text(verbatim: displayTitle(for: action))
                        .lineLimit(1)
                    Spacer(minLength: 6)

                    Button(L10n.tr("收起", "Dock", language: lang)) {
                        HapticFeedback.selection()
                        hostStore.updateCapsuleLayout { _ = $0.moveToCollapsed(action) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!layout.canAddToCollapsed)

                    Button(L10n.tr("展开", "Menu", language: lang)) {
                        HapticFeedback.selection()
                        hostStore.updateCapsuleLayout { $0.moveToExpanded(action) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if case .shortcut(let id) = action,
                       hostStore.preferences.customQuickItems.contains(where: { $0.id == id }) {
                        Button(role: .destructive) {
                            hostStore.removeCustomQuickItem(id: id)
                        } label: {
                            Label(L10n.tr("删除", "Delete", language: lang), systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Section 5: Add Custom Shortcut & Reset

    private var actionsSection: some View {
        Section {
            Button {
                showingAddShortcut = true
            } label: {
                Label(L10n.tr("新建自定义组合键", "New Custom Shortcut", language: lang), systemImage: "plus.circle")
            }

            if layout != .defaultLayout {
                Button(role: .destructive) {
                    HapticFeedback.selection()
                    hostStore.resetCapsuleLayout()
                } label: {
                    Text(L10n.tr("恢复默认布局", "Reset to Default Layout", language: lang))
                }
            }
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private func rowIcon(for action: CapsuleActionID) -> some View {
        if case .shortcut(let id) = action {
            Text(verbatim: previewShortcutLabel(for: id))
                .font(.caption.weight(.semibold).monospaced())
                .foregroundStyle(Color.accentColor)
                .frame(minWidth: 28, alignment: .center)
        } else {
            Image(systemName: action.systemImage(isActive: false))
                .foregroundStyle(action.isDestructive ? Color.red : Color.accentColor)
                .frame(width: 24)
        }
    }

    private func displayTitle(for action: CapsuleActionID) -> String {
        action.localizedTitle(in: lang) { hostStore.preferences.resolveCapsuleShortcut(id: $0) }
    }

    private func previewShortcutLabel(for shortcutID: String) -> String {
        guard let item = hostStore.preferences.resolveCapsuleShortcut(id: shortcutID) else {
            return "⌘"
        }
        if case .shortcut(let key, _, let modifiers) = item.kind {
            var combo = ""
            if modifiers.contains("ctrl") { combo += "⌃" }
            if modifiers.contains("opt") { combo += "⌥" }
            if modifiers.contains("shift") { combo += "⇧" }
            if modifiers.contains("cmd") { combo += "⌘" }
            let glyph: String = {
                switch key {
                case " ": return "␣"
                case "Tab": return "⇥"
                case "Escape": return "Esc"
                case "Enter": return "↵"
                default: return key.uppercased()
                }
            }()
            return combo + glyph
        }
        return String(item.title.prefix(4))
    }
}

private struct LegacyEdgeTabChrome: ViewModifier {
    let isDark: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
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
