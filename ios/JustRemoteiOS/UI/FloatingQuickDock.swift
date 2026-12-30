import SwiftUI
import UniformTypeIdentifiers

enum PillEdgeAnchor: String, Codable { case trailing, leading, top }

enum PillSnapSlot: String, Codable, CaseIterable {
    case topLeading, centerLeading, bottomLeading, topCenter, topTrailing, centerTrailing, bottomTrailing

    var edgeAnchor: PillEdgeAnchor {
        switch self {
        case .topLeading, .centerLeading, .bottomLeading: .leading
        case .topCenter: .top
        case .topTrailing, .centerTrailing, .bottomTrailing: .trailing
        }
    }
}

struct UnifiedFloatingPill: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    @Binding var isNativeKeyboardActive: Bool
    let canvasTouchSignal: Int
    var keyboardHeight: CGFloat = 0
    var topSafeArea: CGFloat = 0
    var isVoiceListening: Bool = false
    let onExecuteAction: (CapsuleActionID) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("com.sunwujie.justremote.ios.unifiedPill.slot.v2")
    private var slotRaw: String = PillSnapSlot.centerTrailing.rawValue
    @State private var isExpanded = false
    @State private var presentedApps: [SwitchableApp] = []
    @GestureState private var dragOffset: CGSize = .zero
    @State private var isDragging = false

    private var lang: AppLanguage { hostStore.preferences.language }
    private var layout: CapsuleLayoutConfig { hostStore.preferences.capsuleLayout }
    private var snapSlot: PillSnapSlot {
        get { PillSnapSlot(rawValue: slotRaw) ?? .centerTrailing }
        nonmutating set { slotRaw = newValue.rawValue }
    }
    private var anchor: PillEdgeAnchor { snapSlot.edgeAnchor }
    private var hasExpandableItems: Bool { !layout.expandedItems.isEmpty || (client.canSwitchApps && !client.switchableApps.isEmpty) }
    private var collapsedVisualLength: CGFloat { Self.collapsedLength(slotCount: layout.collapsedItems.count + (hasExpandableItems ? 1 : 0)) }
    private var naturalExpandedLength: CGFloat { Self.expandedLength(buttonCount: layout.expandedItems.count + 1) }

    static func collapsedLength(slotCount: Int) -> CGFloat {
        let count = max(slotCount, 1)
        return max(CGFloat(count) * 42 + CGFloat(max(count - 1, 0)) * 0.5 + 8, 44)
    }

    static func expandedLength(buttonCount: Int) -> CGFloat {
        let count = max(buttonCount, 1)
        return CGFloat(count) * 44 + CGFloat(max(count - 1, 0)) * 4 + 16
    }

    static func mainLength(naturalLength: CGFloat, expanded: Bool, isVertical: Bool, in containerSize: CGSize) -> CGFloat {
        let axisBound = isVertical ? containerSize.height : containerSize.width
        let safeBound = max(axisBound - 12, 44)
        if expanded {
            let minLen = min(isVertical ? 88 : 120, safeBound)
            let edgeMargin: CGFloat = axisBound > 520 ? 24 : 16
            return min(naturalLength, min(max(axisBound - edgeMargin, minLen), safeBound))
        }
        return min(naturalLength, min(max(axisBound - 16, 44), safeBound))
    }

    var body: some View {
        GeometryReader { geo in
            let usableSize = CGSize(width: geo.size.width, height: max(geo.size.height - keyboardHeight, 96))
            let pos = center(for: snapSlot, in: usableSize)

            ZStack {
                if isExpanded && client.canSwitchApps && !presentedApps.isEmpty && !isDragging {
                    appPanel(in: usableSize, beside: pos)
                }
                pillOrSliver(containerSize: usableSize)
                    .gesture(pillGesture(containerSize: usableSize))
                    .position(clampedPosition(CGPoint(x: pos.x + dragOffset.width, y: pos.y + dragOffset.height), in: usableSize))
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .animation(.snappy, value: isExpanded)
            .animation(.snappy, value: slotRaw)
            .animation(isDragging ? nil : .snappy, value: dragOffset)
            .animation(.snappy, value: keyboardHeight)
            .onChange(of: geo.size) { _, _ in isDragging = false }
        }
        .ignoresSafeArea(.all)
        .onChange(of: client.connectionState.isConnected) { _, connected in if connected { isExpanded = false } }
        .onChange(of: isExpanded && client.canSwitchApps && !client.switchableApps.isEmpty) { _, showing in
            presentedApps = showing ? client.switchableApps : []
        }
        .onChange(of: hasExpandableItems) { _, available in if !available { isExpanded = false } }
        .onChange(of: canvasTouchSignal) { _, _ in if isExpanded && !isDragging { isExpanded = false } }
    }

    private func appPanel(in size: CGSize, beside center: CGPoint) -> some View {
        let top = anchor == .top
        let apps = presentedApps
        let columns = min(apps.count, top || size.width > size.height ? 3 : 2)
        let rows = min(3, (apps.count + columns - 1) / columns)
        let width = CGFloat(columns) * 66 + 14
        let height = min(CGFloat(rows) * 64 + 12, size.height - (top ? 68 : 12))
        let x = top ? center.x : center.x + (anchor == .leading ? 1 : -1) * (32 + width / 2)
        let y = top ? 62 + height / 2 : min(max(center.y, height / 2 + 6), size.height - height / 2 - 6)

        return ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(64), spacing: 2), count: columns), spacing: 4) {
                ForEach(apps) { app in
                    Button {
                        HapticFeedback.selection()
                        client.sendAction(.activateApp, params: ["id": String(app.id)])
                        isExpanded = false
                    } label: {
                        VStack(spacing: 2) {
                            if let icon = client.appIcons[app.id] {
                                Image(uiImage: icon).resizable().frame(width: 40, height: 40)
                            } else {
                                Image(systemName: "app.fill").font(.title).frame(width: 40, height: 40)
                            }
                            Text(verbatim: app.name).font(.caption2).lineLimit(1)
                        }
                        .frame(width: 64, height: 60).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: app.name))
                }
            }
            .padding(8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: width, height: height)
        .background {
            Color.clear.adaptiveGlass(in: RoundedRectangle(cornerRadius: 23, style: .continuous))
                .opacity(1 - layout.backgroundTransparency)
        }
        .position(x: x, y: y)
    }

    @ViewBuilder
    private func pillOrSliver(containerSize: CGSize) -> some View {
        if isExpanded {
            expandedPill(containerSize: containerSize).transition(.opacity.combined(with: .scale(scale: 0.88)))
        } else {
            tuckedEdgeSliver(containerSize: containerSize).transition(.opacity.combined(with: .scale(scale: 0.82)))
        }
    }

    private func pillSize(for edge: PillEdgeAnchor, expanded: Bool, in containerSize: CGSize) -> CGSize {
        let isVertical = edge != .top
        let thickness: CGFloat = expanded ? 48 : 38
        let mainLen = Self.mainLength(
            naturalLength: expanded ? naturalExpandedLength : collapsedVisualLength,
            expanded: expanded, isVertical: isVertical, in: containerSize
        )
        return isVertical ? CGSize(width: thickness, height: mainLen) : CGSize(width: mainLen, height: thickness)
    }

    @ViewBuilder
    private func capsuleAxisContainer<Content: View>(
        isVertical: Bool, spacing: CGFloat, axisPadding: CGFloat, frameSize: CGSize, needsScroll: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let axisLayout = isVertical ? AnyLayout(VStackLayout(spacing: spacing)) : AnyLayout(HStackLayout(spacing: spacing))
        let stack = axisLayout { content() }.padding(isVertical ? .vertical : .horizontal, axisPadding)
        if needsScroll {
            ScrollView(isVertical ? .vertical : .horizontal, showsIndicators: false) {
                stack.frame(minWidth: isVertical ? frameSize.width : nil, minHeight: isVertical ? nil : frameSize.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: frameSize.width, height: frameSize.height)
            .clipShape(Capsule())
        } else {
            stack.frame(width: frameSize.width, height: frameSize.height)
        }
    }

    private func tuckedEdgeSliver(containerSize: CGSize) -> some View {
        let isVertical = anchor != .top
        let frameSize = pillSize(for: anchor, expanded: false, in: containerSize)
        let needsScroll = collapsedVisualLength > (isVertical ? frameSize.height : frameSize.width) + 0.5
        let chevronName: String = switch anchor {
        case .trailing: "chevron.left"
        case .leading: "chevron.right"
        case .top: "chevron.down"
        }

        return capsuleAxisContainer(isVertical: isVertical, spacing: 0, axisPadding: 4, frameSize: frameSize, needsScroll: needsScroll) {
            ForEach(Array(layout.collapsedItems.enumerated()), id: \.element.id) { idx, action in
                capsuleActionButton(action, compact: true, isVertical: isVertical)
                if idx < layout.collapsedItems.count - 1 || hasExpandableItems {
                    Rectangle().fill(Color.primary.opacity(0.16)).frame(width: isVertical ? 18 : 0.5, height: isVertical ? 0.5 : 18)
                }
            }
            if hasExpandableItems {
                Button { HapticFeedback.light(); isExpanded = true } label: {
                    Image(systemName: chevronName).font(.subheadline.weight(.semibold)).foregroundStyle(.primary.opacity(0.75))
                        .frame(width: isVertical ? 38 : 42, height: isVertical ? 42 : 38).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("展开边缘胶囊", "Expand Edge Capsule", language: lang))
            }
        }
        .contentShape(Capsule())
        .background {
            Color.clear.adaptiveGlass(in: Capsule(), interactive: true)
                .modifier(LegacyEdgeTabChrome(isDark: colorScheme == .dark))
                .opacity(1 - layout.backgroundTransparency)
        }
    }

    private func expandedPill(containerSize: CGSize) -> some View {
        let isVertical = anchor != .top
        let frameSize = pillSize(for: anchor, expanded: true, in: containerSize)
        let needsScroll = naturalExpandedLength > (isVertical ? frameSize.height : frameSize.width) + 0.5

        return capsuleAxisContainer(isVertical: isVertical, spacing: 4, axisPadding: 8, frameSize: frameSize, needsScroll: needsScroll) {
            ForEach(layout.expandedItems) { capsuleActionButton($0, compact: false, isVertical: isVertical) }
            Button { HapticFeedback.selection(); isExpanded = false } label: {
                Image(systemName: "xmark").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(width: JustUI.touchTarget, height: JustUI.touchTarget).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("收起边缘胶囊", "Collapse Edge Capsule", language: lang))
        }
        .contentShape(Capsule())
        .background {
            Color.clear.adaptiveGlass(in: Capsule(), interactive: true)
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.34 : 0.16), radius: 14, y: 4)
                .opacity(1 - layout.backgroundTransparency)
        }
    }

    enum ConnectionHealth: Equatable {
        case good, fair, poor, unknown
        var color: Color {
            switch self {
            case .good: .green
            case .fair: .orange
            case .poor: .red
            case .unknown: .secondary
            }
        }
    }

    static func connectionHealth(isConnected: Bool, rttMs: Int?, isLowQualityLink: Bool = false) -> ConnectionHealth {
        guard isConnected else { return .poor }
        guard let rtt = rttMs else { return .unknown }
        if rtt <= 60 { return isLowQualityLink ? .fair : .good }
        return rtt <= 180 ? .fair : .poor
    }

    static func isLowQualityLink(stats: StatsMessage?, videoDimensions: CGSize, hasActiveCrispTile: Bool = false) -> Bool {
        guard let stats, !hasActiveCrispTile else { return false }
        if videoDimensions.width > 0, videoDimensions.height > 0 {
            let minBps = JustRemoteProtocol.minLegibleBitrateBps(width: Int(videoDimensions.width), height: Int(videoDimensions.height))
            if let targetKbps = stats.targetBitrateKbps {
                if targetKbps * 1_000 < minBps { return true }
            } else if let kbps = stats.bitrateKbps, let fps = stats.fps, fps >= 10, kbps * 1_000 < minBps {
                return true
            }
        }
        return stats.codec == "videotoolbox-h264"
    }

    @ViewBuilder
    private func capsuleActionButton(_ action: CapsuleActionID, compact: Bool, isVertical: Bool) -> some View {
        let hitW: CGFloat = compact ? (isVertical ? 38 : 42) : 44
        let hitH: CGFloat = compact ? (isVertical ? 42 : 38) : 44
        let title = action.localizedTitle(in: lang) { hostStore.preferences.resolveCapsuleShortcut(id: $0) }

        if case .shortcut(let shortcutID) = action,
           let item = hostStore.preferences.resolveCapsuleShortcut(id: shortcutID),
           item.isHoldableModifierShortcut,
           case .shortcut(let key, let code, _) = item.kind {
            HoldableCapsuleShortcutButton(client: client, title: title, key: key, code: code) { isHeld in
                shortcutKeycapBadge(for: shortcutID, compact: compact, isActive: isHeld)
                    .frame(width: hitW, height: hitH).contentShape(Rectangle())
            }
        } else {
            let active = CapsuleActionPresentation.isActive(
                action, client: client, hostStore: hostStore,
                isVoiceListening: isVoiceListening, isNativeKeyboardActive: isNativeKeyboardActive
            )
            Button { trigger(action, fromExpanded: !compact) } label: {
                actionIconContent(for: action, compact: compact, active: active)
                    .frame(width: hitW, height: hitH).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(CapsuleActionPresentation.accessibilityValue(for: action, client: client, language: lang))
            .accessibilityAddTraits(active ? .isSelected : [])
        }
    }

    @ViewBuilder
    private func actionIconContent(for action: CapsuleActionID, compact: Bool, active: Bool) -> some View {
        switch action {
        case .connectionStatus:
            StatusPulseDot(color: CapsuleActionPresentation.connectionStatusColor(client: client), outerSize: 15, innerSize: 9, frameSize: 16)
        case .shortcut(let shortcutID):
            shortcutKeycapBadge(for: shortcutID, compact: compact, isActive: false)
        default:
            let style = CapsuleActionPresentation.style(for: action, isActive: active, defaultColor: .primary)
            Image(systemName: action.systemImage(isActive: active))
                .font(compact ? .callout.weight(.semibold) : .headline)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(style.color)
                .symbolEffect(.pulse, isActive: style.pulse)
        }
    }

    private func shortcutKeycapBadge(for shortcutID: String, compact: Bool, isActive: Bool) -> some View {
        let cap = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Text(verbatim: CapsuleShortcutFormatter.badge(for: shortcutID, in: hostStore.preferences))
            .font((compact ? Font.caption2 : Font.caption).weight(.semibold)).fontDesign(.rounded)
            .foregroundStyle(isActive ? Color.white : Color.primary)
            .lineLimit(1).minimumScaleFactor(0.6)
            .padding(.horizontal, compact ? 4 : 5)
            .frame(minWidth: compact ? 24 : 28, maxWidth: compact ? 30 : 36, minHeight: compact ? 22 : 26, maxHeight: compact ? 22 : 26)
            .background {
                cap.fill(isActive ? Color.accentColor : Color.primary.opacity(0.08))
                    .overlay { if !isActive { cap.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5) } }
            }
    }

    private func trigger(_ action: CapsuleActionID, fromExpanded: Bool) {
        onExecuteAction(action)
        guard fromExpanded else { return }
        switch action {
        case .audio, .phoneMic, .lockInput, .touchMode, .windowFocusMode: break
        default: isExpanded = false
        }
    }

    private static let edgeInset: CGFloat = 6
    private static let cornerInset: CGFloat = 24

    private func pillGesture(containerSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($dragOffset) { value, state, _ in state = value.translation }
            .onChanged { _ in if !isDragging { isDragging = true } }
            .onEnded { value in
                isDragging = false
                let predicted = value.predictedEndTranslation
                let current = center(for: snapSlot, in: containerSize)
                let endX = current.x + value.translation.width
                let endY = current.y + value.translation.height

                if !isExpanded {
                    if hasExpandableItems {
                        let inward: CGFloat = switch anchor {
                        case .trailing: -value.translation.width
                        case .leading: value.translation.width
                        case .top: value.translation.height
                        }
                        let ortho = (anchor == .top) ? abs(value.translation.width) : abs(value.translation.height)
                        if inward > 12 && inward < 65 && ortho < 24 {
                            HapticFeedback.light(); isExpanded = true; return
                        }
                    }
                } else {
                    let flickedOutward: Bool = switch anchor {
                    case .trailing: predicted.width > 50 && abs(value.translation.height) < 40
                    case .leading: predicted.width < -50 && abs(value.translation.height) < 40
                    case .top: predicted.height < -45 && abs(value.translation.width) < 40
                    }
                    if flickedOutward { HapticFeedback.selection(); isExpanded = false; return }
                }

                let targetPoint = CGPoint(
                    x: min(max(endX + (predicted.width - value.translation.width) * 0.25, 0), containerSize.width),
                    y: min(max(endY + (predicted.height - value.translation.height) * 0.25, 0), containerSize.height)
                )
                snapSlot = PillSnapSlot.allCases.min { a, b in
                    let ca = center(for: a, in: containerSize), cb = center(for: b, in: containerSize)
                    return hypot(targetPoint.x - ca.x, targetPoint.y - ca.y) < hypot(targetPoint.x - cb.x, targetPoint.y - cb.y)
                } ?? snapSlot
                HapticFeedback.selection()
            }
    }

    private func center(for slot: PillSnapSlot, in size: CGSize) -> CGPoint {
        let pad = Self.edgeInset, topPad = max(Self.edgeInset, topSafeArea), cornerPad = max(Self.cornerInset, topSafeArea)
        let frame = pillSize(for: slot.edgeAnchor, expanded: isExpanded, in: size)
        let halfW = frame.width * 0.5, halfH = frame.height * 0.5
        let topY = min(cornerPad + halfH, size.height * 0.5), midY = size.height * 0.5
        let bottomY = max(size.height - Self.cornerInset - halfH, size.height * 0.5)
        let leadingX = min(pad + halfW, size.width * 0.5), trailingX = max(size.width - pad - halfW, size.width * 0.5)
        return switch slot {
        case .topLeading: CGPoint(x: leadingX, y: topY)
        case .centerLeading: CGPoint(x: leadingX, y: midY)
        case .bottomLeading: CGPoint(x: leadingX, y: bottomY)
        case .topCenter: CGPoint(x: size.width * 0.5, y: min(topPad + halfH, size.height * 0.5))
        case .topTrailing: CGPoint(x: trailingX, y: topY)
        case .centerTrailing: CGPoint(x: trailingX, y: midY)
        case .bottomTrailing: CGPoint(x: trailingX, y: bottomY)
        }
    }

    private func clampedPosition(_ point: CGPoint, in size: CGSize) -> CGPoint {
        let pad = Self.edgeInset, topPad = max(Self.edgeInset, topSafeArea)
        let frame = pillSize(for: anchor, expanded: isExpanded, in: size)
        let halfW = frame.width * 0.5, halfH = frame.height * 0.5
        return CGPoint(
            x: min(max(point.x, min(pad + halfW, size.width * 0.5)), max(size.width - pad - halfW, size.width * 0.5)),
            y: min(max(point.y, min(topPad + halfH, size.height * 0.5)), max(size.height - pad - halfH, size.height * 0.5))
        )
    }
}

enum CapsuleActionPresentation {
    @MainActor
    static func isActive(_ action: CapsuleActionID, client: RemoteClient, hostStore: HostStore,
                         isVoiceListening: Bool, isNativeKeyboardActive: Bool) -> Bool {
        switch action {
        case .voice: isVoiceListening
        case .phoneMic: client.isPhoneMicEnabled
        case .keyboard: isNativeKeyboardActive
        case .audio: !client.isAudioMuted
        case .lockInput: client.isObserveOnly
        case .touchMode: hostStore.preferences.touchInputMode == .direct
        case .windowFocusMode: client.viewDisplayMode == .windowFocus
        default: false
        }
    }

    static func style(for action: CapsuleActionID, isActive: Bool, defaultColor: Color = .primary) -> (color: Color, pulse: Bool) {
        switch action {
        case .voice, .phoneMic: (isActive ? .red : defaultColor, isActive)
        case .keyboard, .audio, .touchMode, .windowFocusMode: (isActive ? .accentColor : defaultColor, false)
        case .lockInput: (isActive ? .orange : defaultColor, false)
        case .disconnect: (Color.red.opacity(0.9), false)
        default: (defaultColor, false)
        }
    }

    @MainActor
    static func accessibilityValue(for action: CapsuleActionID, client: RemoteClient, language: AppLanguage) -> String {
        guard action == .connectionStatus else { return "" }
        if !client.connectionState.isConnected { return client.connectionState.statusLabel }
        if let rtt = client.rttMs { return "\(rtt) ms" }
        return L10n.tr("已连接", "Connected", language: language)
    }

    @MainActor
    static func connectionStatusColor(client: RemoteClient) -> Color {
        let degraded = UnifiedFloatingPill.isLowQualityLink(
            stats: client.stats, videoDimensions: client.videoDimensions,
            hasActiveCrispTile: client.latestCrispTile != nil
        )
        return UnifiedFloatingPill.connectionHealth(
            isConnected: client.connectionState.isConnected, rttMs: client.rttMs, isLowQualityLink: degraded
        ).color
    }
}

struct CustomizeCapsuleView: View {
    enum Target: Equatable { case edgeCapsule, touchBar }
    private enum LayerTab: Int, CaseIterable, Identifiable { case collapsed, expanded; var id: Int { rawValue } }

    @ObservedObject var hostStore: HostStore
    var target: Target = .edgeCapsule
    @State private var selectedTab: LayerTab = .collapsed
    @State private var editMode: EditMode = .active
    @State private var showingAddShortcut = false

    private var lang: AppLanguage { hostStore.preferences.language }
    private var layout: CapsuleLayoutConfig { hostStore.preferences.capsuleLayout }
    private var touchBarLayout: TouchBarLayoutConfig { hostStore.preferences.touchBarLayout }
    private var isEdge: Bool { target == .edgeCapsule }

    static func addableItems(for layout: CapsuleLayoutConfig, shortcuts: [QuickDockItem]) -> [CapsuleActionID] {
        layout.hiddenItems(allShortcuts: shortcuts)
    }

    private var activeItems: [CapsuleActionID] {
        isEdge ? (selectedTab == .collapsed ? layout.collapsedItems : layout.expandedItems) : touchBarLayout.items
    }
    private var addableItems: [CapsuleActionID] {
        let shortcuts = hostStore.preferences.allCapsuleShortcuts
        return isEdge ? Self.addableItems(for: layout, shortcuts: shortcuts) : touchBarLayout.hiddenItems(allShortcuts: shortcuts)
    }
    private var canAddToCurrentTarget: Bool { !isEdge || selectedTab == .expanded || layout.canAddToCollapsed }
    private var isDefaultLayout: Bool { isEdge ? layout == .defaultLayout : touchBarLayout == .defaultLayout }

    var body: some View {
        VStack(spacing: 0) {
            if isEdge {
                Picker(L10n.tr("胶囊层级", "Capsule Layer", language: lang), selection: $selectedTab) {
                    Text(L10n.tr("常驻", "Pinned", language: lang)).tag(LayerTab.collapsed)
                    Text(L10n.tr("展开", "Expanded", language: lang)).tag(LayerTab.expanded)
                }
                .labelsHidden().pickerStyle(.segmented)
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
                .background(Color(.systemGroupedBackground))
            }

            List {
                if isEdge {
                    Section {
                        SettingsSliderRow(
                            title: L10n.tr("背景透明度", "Background Transparency", language: lang),
                            valueText: "\(Int((layout.backgroundTransparency * 100).rounded()))%",
                            value: $hostStore.preferences.capsuleLayout.backgroundTransparency,
                            range: 0...1, step: 0.05
                        )
                    }
                }
                includedSection
                if !addableItems.isEmpty { availableSection }
                if !isDefaultLayout {
                    Section {
                        Button(role: .destructive) {
                            HapticFeedback.selection()
                            if isEdge { hostStore.resetCapsuleLayout() } else { hostStore.resetTouchBarLayout() }
                        } label: { Text(L10n.tr("恢复默认", "Reset to Default", language: lang)) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .id(isEdge ? selectedTab.rawValue : -1)
            .environment(\.editMode, $editMode)
        }
        .background(Color(.systemGroupedBackground))
        .onAppear { editMode = .active }
        .onChange(of: selectedTab) { _, _ in editMode = .active }
        .navigationTitle(isEdge ? L10n.tr("边缘胶囊", "Edge Capsule", language: lang) : "Touch Bar")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingAddShortcut = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel(L10n.tr("新增组合键", "New Shortcut", language: lang))
            }
        }
        .sheet(isPresented: $showingAddShortcut) {
            AddCustomShortcutSheet(language: lang) { newItem in
                hostStore.addCustomQuickItem(newItem)
                addActionToTarget(.shortcut(newItem.id), fallbackToExpanded: true)
            }
            .presentationDetents([.medium]).presentationDragIndicator(.visible)
        }
    }

    private func addActionToTarget(_ action: CapsuleActionID, fallbackToExpanded: Bool) {
        if isEdge {
            hostStore.updateCapsuleLayout { cfg in
                if selectedTab == .collapsed && (!fallbackToExpanded || cfg.canAddToCollapsed) {
                    _ = cfg.moveToCollapsed(action)
                } else {
                    cfg.moveToExpanded(action)
                }
            }
        } else {
            hostStore.updateTouchBarLayout { $0.add(action) }
        }
    }

    private var includedSection: some View {
        Section {
            if activeItems.isEmpty {
                Text(isEdge && selectedTab == .collapsed
                     ? L10n.tr("仅保留展开按钮", "Expand button only", language: lang)
                     : L10n.tr("暂无按钮", "No buttons", language: lang))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(activeItems) { action in
                    HStack(spacing: 12) {
                        rowIcon(for: action)
                        Text(verbatim: displayTitle(for: action)).foregroundStyle(action.isDestructive ? Color.red : Color.primary)
                    }
                    .deleteDisabled(!action.isHideable)
                }
                .onMove { source, destination in
                    if isEdge {
                        hostStore.updateCapsuleLayout { cfg in
                            if selectedTab == .collapsed { cfg.reorderCollapsed(fromOffsets: source, toOffset: destination) }
                            else { cfg.reorderExpanded(fromOffsets: source, toOffset: destination) }
                        }
                    } else {
                        hostStore.updateTouchBarLayout { $0.reorder(fromOffsets: source, toOffset: destination) }
                    }
                }
                .onDelete { offsets in
                    let items = offsets.map { activeItems[$0] }
                    if isEdge {
                        hostStore.updateCapsuleLayout { cfg in for item in items { _ = cfg.hide(item) } }
                    } else {
                        hostStore.updateTouchBarLayout { cfg in for item in items { _ = cfg.remove(item) } }
                    }
                }
            }
        } header: {
            if isEdge && selectedTab == .collapsed {
                Text(verbatim: L10n.tr(
                    "已添加（\(layout.collapsedItems.count)/\(CapsuleLayoutConfig.maxCollapsedCount)）",
                    "Included (\(layout.collapsedItems.count)/\(CapsuleLayoutConfig.maxCollapsedCount))",
                    language: lang
                ))
            } else {
                Text(L10n.tr("已添加", "Included", language: lang))
            }
        }
    }

    private var availableSection: some View {
        Section(L10n.tr("可添加", "Available", language: lang)) {
            ForEach(addableItems) { action in
                let customID: String? = if case .shortcut(let id) = action,
                                           hostStore.preferences.customQuickItems.contains(where: { $0.id == id }) { id } else { nil }
                HStack(spacing: 8) {
                    Button {
                        guard canAddToCurrentTarget else { return }
                        HapticFeedback.selection()
                        addActionToTarget(action, fallbackToExpanded: false)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "plus.circle.fill").font(.title3)
                                .foregroundStyle(canAddToCurrentTarget ? Color.green : Color.secondary.opacity(0.35))
                            rowIcon(for: action)
                            Text(verbatim: displayTitle(for: action))
                                .foregroundStyle(canAddToCurrentTarget ? Color.primary : Color.secondary)
                            Spacer(minLength: 8)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!canAddToCurrentTarget)

                    if let customID {
                        Button(role: .destructive) {
                            HapticFeedback.selection()
                            hostStore.removeCustomQuickItem(id: customID)
                        } label: {
                            Image(systemName: "trash").font(.subheadline).foregroundStyle(.red.opacity(0.85))
                                .frame(width: 36, height: 36).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("删除组合键", "Delete Shortcut", language: lang))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func rowIcon(for action: CapsuleActionID) -> some View {
        if case .shortcut(let id) = action {
            Text(verbatim: CapsuleShortcutFormatter.badge(for: id, in: hostStore.preferences))
                .font(.subheadline.weight(.semibold).monospaced()).foregroundStyle(.secondary)
                .frame(minWidth: 26, alignment: .center)
        } else {
            Image(systemName: action.systemImage(isActive: false))
                .font(action == .connectionStatus ? .caption2 : .body)
                .foregroundStyle(action == .connectionStatus ? Color.green : (action.isDestructive ? Color.red : Color.secondary))
                .frame(width: 24, alignment: .center)
        }
    }

    private func displayTitle(for action: CapsuleActionID) -> String {
        action.localizedTitle(in: lang) { hostStore.preferences.resolveCapsuleShortcut(id: $0) }
    }
}

struct HoldableCapsuleShortcutButton<Label: View>: View {
    let title: String
    let isEnabled: Bool
    let onKeyDown: () -> Void
    let onKeyUp: () -> Void
    let onTapFallback: () -> Void
    @ViewBuilder let label: (Bool) -> Label

    init(title: String, isEnabled: Bool, onKeyDown: @escaping () -> Void, onKeyUp: @escaping () -> Void,
         onTapFallback: @escaping () -> Void, @ViewBuilder label: @escaping (Bool) -> Label) {
        self.title = title; self.isEnabled = isEnabled
        self.onKeyDown = onKeyDown; self.onKeyUp = onKeyUp; self.onTapFallback = onTapFallback; self.label = label
    }

    @MainActor
    init(client: RemoteClient, title: String, key: String, code: String, @ViewBuilder label: @escaping (Bool) -> Label) {
        self.init(
            title: title, isEnabled: client.connectionState.isConnected && !client.isObserveOnly,
            onKeyDown: { HapticFeedback.light(); client.sendKeyDown(key: key, code: code, modifiers: []) },
            onKeyUp: { client.sendKeyUp(key: key, code: code, modifiers: []) },
            onTapFallback: { HapticFeedback.light(); client.sendKeyCombo(key: key, code: code, modifiers: []) },
            label: label
        )
    }

    var body: some View {
        HoldablePressControl(isEnabled: isEnabled, maxDragDistance: 10, useSimultaneousGesture: true,
                             onPressDown: onKeyDown, onPressUp: { _ in onKeyUp() }, content: label)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(title)
            .accessibilityAction { if isEnabled { onTapFallback() } }
    }
}

enum CapsuleShortcutFormatter {
    static func format(modifiers: [String], glyph: String) -> String {
        [("ctrl", "⌃"), ("opt", "⌥"), ("shift", "⇧"), ("cmd", "⌘")]
            .compactMap { modifiers.contains($0.0) ? $0.1 : nil }.joined() + glyph
    }

    static func badge(for shortcutID: String, in preferences: UserPreferences) -> String {
        guard let item = preferences.resolveCapsuleShortcut(id: shortcutID) else { return "⌘" }
        if case .shortcut(let key, let code, let modifiers) = item.kind {
            let result = format(modifiers: modifiers, glyph: ANSIKeyMap.displayGlyph(key: key, code: code, isChinese: preferences.language.isChinese))
            if !result.isEmpty { return result }
        }
        return String(item.localizedTitle(in: preferences.language).prefix(4))
    }
}

private struct LegacyEdgeTabChrome: ViewModifier {
    let isDark: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content }
        else {
            content
                .overlay(Capsule().stroke(Color.primary.opacity(0.22), lineWidth: 0.75))
                .shadow(color: Color.black.opacity(isDark ? 0.28 : 0.14), radius: 6, y: 1.5)
        }
    }
}

private struct AddCustomShortcutSheet: View {
    let language: AppLanguage
    let onAdd: (QuickDockItem) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var label = ""
    @State private var codeChoice = "KeyS"
    @State private var useCmd = true
    @State private var useCtrl = false
    @State private var useOpt = false
    @State private var useShift = false

    private struct KeySpec {
        let title, badge, code: String
        let isStandaloneModifier: Bool
        var key: String { ANSIKeyMap.keyForCode(code) ?? code }
    }

    private var commonKeys: [KeySpec] {
        let zh = language.isChinese
        let standalone: [(String, String)] = [
            ("Fn", "Fn"), (zh ? "左 ⌃" : "Left ⌃", "ControlLeft"),
            (zh ? "左 ⌥" : "Left ⌥", "AltLeft"), (zh ? "右 ⌥" : "Right ⌥", "AltRight"),
            (zh ? "左 ⌘" : "Left ⌘", "MetaLeft"), (zh ? "右 ⌘" : "Right ⌘", "MetaRight"),
            (zh ? "左 ⇧" : "Left ⇧", "ShiftLeft"), (zh ? "右 ⇧" : "Right ⇧", "ShiftRight"),
        ]
        let standard: [(String, String)] = [
            ("Space", "Space"), ("Tab", "Tab"), ("Esc", "Escape"), ("Enter", "Enter"),
            ("A", "KeyA"), ("C", "KeyC"), ("F", "KeyF"), ("K", "KeyK"), ("L", "KeyL"),
            ("N", "KeyN"), ("P", "KeyP"), ("Q", "KeyQ"), ("R", "KeyR"), ("S", "KeyS"),
            ("T", "KeyT"), ("V", "KeyV"), ("W", "KeyW"), ("X", "KeyX"), ("Z", "KeyZ"),
        ]
        return standalone.map { title, code in
            KeySpec(title: title, badge: ANSIKeyMap.displayGlyph(key: ANSIKeyMap.keyForCode(code) ?? code, code: code, isChinese: zh),
                    code: code, isStandaloneModifier: true)
        } + standard.map { KeySpec(title: $0.0, badge: $0.0, code: $0.1, isStandaloneModifier: false) }
    }

    private var selectedSpec: KeySpec { commonKeys.first { $0.code == codeChoice } ?? commonKeys[0] }
    private var selectedModifiers: [String] {
        guard !selectedSpec.isStandaloneModifier else { return [] }
        return [(useCtrl, "ctrl"), (useOpt, "opt"), (useShift, "shift"), (useCmd, "cmd")].compactMap { $0.0 ? $0.1 : nil }
    }
    private var previewSymbol: String {
        selectedSpec.isStandaloneModifier ? selectedSpec.badge : CapsuleShortcutFormatter.format(modifiers: selectedModifiers, glyph: selectedSpec.badge)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.tr("按键与修饰键", "Key & Modifiers", language: language)) {
                    TextField(L10n.tr("名称（可选）", "Name (Optional)", language: language), text: $label)
                    Picker(L10n.tr("按键", "Key", language: language), selection: $codeChoice) {
                        ForEach(commonKeys, id: \.code) { Text(verbatim: $0.title).tag($0.code) }
                    }
                    if !selectedSpec.isStandaloneModifier {
                        Toggle("Command (⌘)", isOn: $useCmd)
                        Toggle("Control (⌃)", isOn: $useCtrl)
                        Toggle("Option (⌥)", isOn: $useOpt)
                        Toggle("Shift (⇧)", isOn: $useShift)
                    }
                }
                Section { LabeledContent(L10n.tr("预览", "Preview", language: language), value: previewSymbol) }
            }
            .navigationTitle(L10n.tr("新增组合键", "New Shortcut", language: language))
            .navigationBarTitleDisplayMode(.inline)
            .sheetCancelConfirmToolbar(
                language: language, confirmLabel: L10n.tr("添加", "Add", language: language),
                onCancel: { dismiss() },
                onConfirm: {
                    let cleanName = label.trimmingCharacters(in: .whitespacesAndNewlines)
                    onAdd(QuickDockItem.customShortcut(
                        title: cleanName.isEmpty ? previewSymbol : "\(cleanName) (\(previewSymbol))",
                        key: selectedSpec.key, code: selectedSpec.code, modifiers: selectedModifiers
                    ))
                    dismiss()
                }
            )
        }
    }
}
