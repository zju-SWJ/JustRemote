import SwiftUI
import UniformTypeIdentifiers

// MARK: - 2-Layer Highly Customizable Edge Capsule (Full-Screen Mode ONLY)

enum PillEdgeAnchor: String, Codable {
    case trailing
    case leading
    case top
}

/// 7 symmetric standard magnetic snap slots (left 3, right 3, top center — excludes bottom center to avoid Home Indicator).
enum PillSnapSlot: String, Codable, CaseIterable {
    case topLeading
    case centerLeading
    case bottomLeading
    case topCenter
    case topTrailing
    case centerTrailing
    case bottomTrailing

    var edgeAnchor: PillEdgeAnchor {
        switch self {
        case .topLeading, .centerLeading, .bottomLeading: return .leading
        case .topCenter: return .top
        case .topTrailing, .centerTrailing, .bottomTrailing: return .trailing
        }
    }
}

struct UnifiedFloatingPill: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    @Binding var isNativeKeyboardActive: Bool
    let canvasTouchSignal: Int
    var keyboardHeight: CGFloat = 0
    var isVoiceListening: Bool = false
    let onExecuteAction: (CapsuleActionID) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("com.sunwujie.justremote.ios.unifiedPill.edge.v1")
    private var anchorRaw: String = PillEdgeAnchor.trailing.rawValue
    @AppStorage("com.sunwujie.justremote.ios.unifiedPill.slot.v2")
    private var slotRaw: String = PillSnapSlot.centerTrailing.rawValue

    @State private var isExpanded: Bool = false
    @GestureState private var dragOffset: CGSize = .zero
    @State private var isDragging: Bool = false

    private var lang: AppLanguage { hostStore.preferences.language }
    private var layout: CapsuleLayoutConfig { hostStore.preferences.capsuleLayout }

    private var snapSlot: PillSnapSlot {
        get { PillSnapSlot(rawValue: slotRaw) ?? .centerTrailing }
        nonmutating set {
            slotRaw = newValue.rawValue
            anchorRaw = newValue.edgeAnchor.rawValue
        }
    }

    private var anchor: PillEdgeAnchor {
        snapSlot.edgeAnchor
    }

    private var hasExpandableItems: Bool {
        !layout.expandedItems.isEmpty
    }

    private var collapsedSlotCount: Int {
        layout.collapsedItems.count + (hasExpandableItems ? 1 : 0)
    }

    private var collapsedVisualLength: CGFloat {
        let count = collapsedSlotCount
        let dividerOverhead = CGFloat(max(count - 1, 0)) * 0.5
        return max(CGFloat(count) * 42 + dividerOverhead, 44)
    }

    private var naturalExpandedLength: CGFloat {
        let count = layout.expandedItems.count + 1 // user-ordered items + fixed `×` collapse button
        return CGFloat(count) * 44 + CGFloat(max(count - 1, 0)) * 4 + 12
    }

    var body: some View {
        GeometryReader { geo in
            let usableHeight = max(geo.size.height - keyboardHeight, 96)
            let usableSize = CGSize(width: geo.size.width, height: usableHeight)
            let pos = snappedCenter(in: usableSize)

            ZStack {
                pillOrSliver(containerSize: usableSize)
                    .gesture(pillGesture(containerSize: usableSize))
                    .position(
                        x: clampedX(pos.x + dragOffset.width, in: usableSize.width),
                        y: clampedY(pos.y + dragOffset.height, in: usableSize.height)
                    )
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .animation(.snappy(duration: 0.24), value: isExpanded)
            .animation(.snappy(duration: 0.26), value: slotRaw)
            .animation(isDragging ? nil : .snappy(duration: 0.22), value: dragOffset)
            .animation(.snappy(duration: 0.25), value: keyboardHeight)
            .onAppear {
                anchorRaw = snapSlot.edgeAnchor.rawValue
            }
            .onChange(of: geo.size) { _, _ in
                isDragging = false
            }
        }
        .ignoresSafeArea(.all)
        .onChange(of: client.connectionState.isConnected) { _, connected in
            if connected {
                isExpanded = false
            }
        }
        .onChange(of: layout.expandedItems.isEmpty) { _, isEmpty in
            if isEmpty && isExpanded {
                isExpanded = false
            }
        }
        .onChange(of: canvasTouchSignal) { _, _ in
            if isExpanded && !isDragging {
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
                tuckedEdgeSliver(containerSize: containerSize)
                    .transition(.opacity.combined(with: .scale(scale: 0.82)))
            }
        }
    }

    private func collapsedLength(for containerSize: CGSize) -> CGFloat {
        let isVertical = (anchor != .top)
        let maxLen = isVertical
            ? max(containerSize.height - 16, 44)
            : max(containerSize.width - 16, 44)
        return min(collapsedVisualLength, maxLen)
    }

    /// Sleek `38pt`-thick Liquid Glass edge capsule rendering `collapsedItems` (0–4 user-ordered items) + fixed expand anchor.
    /// Applies `.adaptiveGlass` directly on the stack container so icons render INSIDE the iOS 26/27 Liquid Glass content layer with full crisp contrast.
    private func tuckedEdgeSliver(containerSize: CGSize) -> some View {
        let isVertical = (anchor != .top)
        let finalLen = collapsedLength(for: containerSize)
        let needsScroll = collapsedVisualLength > finalLen + 0.5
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
            Image(systemName: chevronName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.75))
                .frame(width: isVertical ? 38 : 42, height: isVertical ? 42 : 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.tr("展开控制条", "Show Controls", language: lang))

        return Group {
            if isVertical {
                let content = VStack(spacing: 0) {
                    ForEach(Array(layout.collapsedItems.enumerated()), id: \.element.id) { idx, action in
                        capsuleActionButton(action, compact: true, isVertical: true)
                        if idx < layout.collapsedItems.count - 1 || hasExpandableItems {
                            Rectangle()
                                .fill(Color.primary.opacity(0.16))
                                .frame(width: 18, height: 0.5)
                        }
                    }
                    if hasExpandableItems {
                        expandButton
                    }
                }
                if needsScroll {
                    ScrollView(.vertical, showsIndicators: false) { content }
                        .frame(width: 38, height: finalLen)
                } else {
                    content.frame(width: 38, height: finalLen)
                }
            } else {
                let content = HStack(spacing: 0) {
                    ForEach(Array(layout.collapsedItems.enumerated()), id: \.element.id) { idx, action in
                        capsuleActionButton(action, compact: true, isVertical: false)
                        if idx < layout.collapsedItems.count - 1 || hasExpandableItems {
                            Rectangle()
                                .fill(Color.primary.opacity(0.16))
                                .frame(width: 0.5, height: 18)
                        }
                    }
                    if hasExpandableItems {
                        expandButton
                    }
                }
                if needsScroll {
                    ScrollView(.horizontal, showsIndicators: false) { content }
                        .frame(width: finalLen, height: 38)
                } else {
                    content.frame(width: finalLen, height: 38)
                }
            }
        }
        .adaptiveGlass(in: Capsule(), interactive: true)
        .modifier(LegacyEdgeTabChrome(isDark: colorScheme == .dark))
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

        // Fixed collapse button (`×`)
        Button {
            HapticFeedback.selection()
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
    }

    // MARK: - Dynamic Capsule Action Button Rendering

    @ViewBuilder
    private func capsuleActionButton(_ action: CapsuleActionID, compact: Bool, isVertical: Bool) -> some View {
        let hitW: CGFloat = compact ? (isVertical ? 38 : 42) : 44
        let hitH: CGFloat = compact ? (isVertical ? 42 : 38) : 44
        let title = action.localizedTitle(in: lang) { hostStore.preferences.resolveCapsuleShortcut(id: $0) }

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

    @ViewBuilder
    private func actionIconContent(for action: CapsuleActionID, compact: Bool) -> some View {
        let iconSize: CGFloat = compact ? 15.5 : 17.5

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
                .font(.system(size: iconSize, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(!client.isAudioMuted ? Color.accentColor : Color.primary)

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
            Text(verbatim: CapsuleShortcutFormatter.badge(for: shortcutID, in: hostStore.preferences))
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
                return hostStore.preferences.quickDockAutoCollapse
            }
        }()
        if shouldCollapseImmediately {
            isExpanded = false
        }
    }

    // MARK: - 7-Slot Magnetic Standard Edge Drag (Top-L / Mid-L / Bot-L / Top-Center / Top-R / Mid-R / Bot-R)

    private static let edgeInset: CGFloat = 6
    private static let cornerInset: CGFloat = 24

    private func pillGesture(containerSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($dragOffset) { value, state, _ in
                state = value.translation
            }
            .onChanged { _ in
                if !isDragging {
                    isDragging = true
                }
            }
            .onEnded { value in
                isDragging = false
                let predicted = value.predictedEndTranslation

                let current = snappedCenter(in: containerSize)
                let endX = current.x + value.translation.width
                let endY = current.y + value.translation.height

                if !isExpanded {
                    if hasExpandableItems {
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
                        isExpanded = false
                        return
                    }
                }

                // Project lightly along drag momentum so quick flicks snap cleanly to the intended standard slot.
                let targetPoint = CGPoint(
                    x: min(max(endX + (predicted.width - value.translation.width) * 0.25, 0), containerSize.width),
                    y: min(max(endY + (predicted.height - value.translation.height) * 0.25, 0), containerSize.height)
                )
                snapSlot = nearestSlot(to: targetPoint, in: containerSize)
                HapticFeedback.selection()
            }
    }

    private func center(for slot: PillSnapSlot, in size: CGSize) -> CGPoint {
        let pad = Self.edgeInset
        let cornerPad = Self.cornerInset
        let halfThickness: CGFloat = isExpanded ? 24 : 19
        let isSlotVertical = (slot.edgeAnchor != .top)
        let mainLen: CGFloat = {
            if isExpanded {
                let maxLen = isSlotVertical
                    ? max(min(size.height * 0.78, size.height - 20), 88)
                    : max(min(size.width * 0.78, size.width - 20), 120)
                return min(naturalExpandedLength, maxLen)
            } else {
                let maxLen = isSlotVertical
                    ? max(size.height - 16, 44)
                    : max(size.width - 16, 44)
                return min(collapsedVisualLength, maxLen)
            }
        }()
        let halfMain = mainLen * 0.5
        let topY = min(cornerPad + halfMain, size.height * 0.5)
        let midY = size.height * 0.5
        let bottomY = max(size.height - cornerPad - halfMain, size.height * 0.5)
        let leadingX = min(pad + halfThickness, size.width * 0.5)
        let trailingX = max(size.width - pad - halfThickness, size.width * 0.5)

        switch slot {
        case .topLeading:     return CGPoint(x: leadingX, y: topY)
        case .centerLeading:  return CGPoint(x: leadingX, y: midY)
        case .bottomLeading:  return CGPoint(x: leadingX, y: bottomY)
        case .topCenter:      return CGPoint(x: size.width * 0.5, y: min(pad + halfThickness, size.height * 0.5))
        case .topTrailing:    return CGPoint(x: trailingX, y: topY)
        case .centerTrailing: return CGPoint(x: trailingX, y: midY)
        case .bottomTrailing: return CGPoint(x: trailingX, y: bottomY)
        }
    }

    private func nearestSlot(to point: CGPoint, in size: CGSize) -> PillSnapSlot {
        var bestSlot = snapSlot
        var bestDistSq = CGFloat.greatestFiniteMagnitude
        for candidate in PillSnapSlot.allCases {
            let c = center(for: candidate, in: size)
            let dx = point.x - c.x
            let dy = point.y - c.y
            let distSq = dx * dx + dy * dy
            if distSq < bestDistSq {
                bestDistSq = distSq
                bestSlot = candidate
            }
        }
        return bestSlot
    }

    private func snappedCenter(in size: CGSize) -> CGPoint {
        center(for: snapSlot, in: size)
    }

    private func clampedX(_ x: CGFloat, in width: CGFloat) -> CGFloat {
        let pad = Self.edgeInset
        let maxExpandedW = max(min(width * 0.78, width - 20), 120)
        let maxCollapsedW = max(width - 16, 44)
        let desiredHalfW: CGFloat = isExpanded
            ? (anchor == .top ? min(naturalExpandedLength, maxExpandedW) * 0.5 : 24)
            : (anchor == .top ? min(collapsedVisualLength, maxCollapsedW) * 0.5 : 19)
        let minX = min(pad + desiredHalfW, width * 0.5)
        let maxX = max(width - pad - desiredHalfW, width * 0.5)
        return min(max(x, minX), maxX)
    }

    private func clampedY(_ y: CGFloat, in height: CGFloat) -> CGFloat {
        let pad = Self.edgeInset
        let maxExpandedH = max(min(height * 0.78, height - 20), 88)
        let maxCollapsedH = max(height - 16, 44)
        let desiredHalfH: CGFloat = isExpanded
            ? (anchor == .top ? 24 : min(naturalExpandedLength, maxExpandedH) * 0.5)
            : (anchor == .top ? 19 : min(collapsedVisualLength, maxCollapsedH) * 0.5)
        let minY = min(pad + desiredHalfH, height * 0.5)
        let maxY = max(height - pad - desiredHalfH, height * 0.5)
        return min(max(y, minY), maxY)
    }
}

// MARK: - Apple-Native Edge Capsule Customizer (`边缘胶囊`, strictly aligned with Settings → Control Center)

struct CustomizeCapsuleView: View {
    private enum LayerTab: Int, CaseIterable, Identifiable {
        case collapsed
        case expanded
        var id: Int { rawValue }
    }

    @ObservedObject var hostStore: HostStore
    @State private var selectedTab: LayerTab = .collapsed
    @State private var editMode: EditMode = .active
    @State private var showingAddShortcut = false

    private var lang: AppLanguage { hostStore.preferences.language }
    private var layout: CapsuleLayoutConfig { hostStore.preferences.capsuleLayout }

    private var activeItems: [CapsuleActionID] {
        selectedTab == .collapsed ? layout.collapsedItems : layout.expandedItems
    }

    private var addableItems: [CapsuleActionID] {
        let allItems = CapsuleActionID.allBuiltIns + hostStore.preferences.allCapsuleShortcuts.map { .shortcut($0.id) }
        let currentSet = Set(activeItems)
        return allItems.filter { !currentSet.contains($0) }
    }

    private var canAddToSelectedTab: Bool {
        selectedTab == .expanded || layout.canAddToCollapsed
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selectedTab) {
                Text(L10n.tr("收起时", "Collapsed", language: lang)).tag(LayerTab.collapsed)
                Text(L10n.tr("展开时", "Expanded", language: lang)).tag(LayerTab.expanded)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .background(Color(.systemGroupedBackground))

            List {
                includedSection
                availableSection

                if layout != .defaultLayout {
                    Section {
                        Button(role: .destructive) {
                            HapticFeedback.selection()
                            hostStore.resetCapsuleLayout()
                        } label: {
                            Text(L10n.tr("恢复默认", "Reset to Default", language: lang))
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .id(selectedTab)
            .environment(\.editMode, $editMode)
        }
        .background(Color(.systemGroupedBackground))
        .onAppear {
            editMode = .active
        }
        .onChange(of: selectedTab) { _, _ in
            editMode = .active
        }
        .navigationTitle(L10n.tr("边缘胶囊", "Edge Capsule", language: lang))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAddShortcut = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(L10n.tr("新增组合键", "New Shortcut", language: lang))
            }
        }
        .sheet(isPresented: $showingAddShortcut) {
            AddCustomShortcutSheet(language: lang) { newItem in
                hostStore.addCustomQuickItem(newItem)
                hostStore.updateCapsuleLayout { cfg in
                    if selectedTab == .collapsed && cfg.canAddToCollapsed {
                        _ = cfg.moveToCollapsed(.shortcut(newItem.id))
                    } else {
                        cfg.moveToExpanded(.shortcut(newItem.id))
                    }
                }
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
    }

    private var includedSection: some View {
        Section {
            if activeItems.isEmpty {
                Text(
                    selectedTab == .collapsed
                        ? L10n.tr("仅保留展开按钮", "Expand button only", language: lang)
                        : L10n.tr("暂无按钮", "No buttons", language: lang)
                )
                .foregroundStyle(.secondary)
            } else {
                ForEach(activeItems) { action in
                    HStack(spacing: 12) {
                        rowIcon(for: action)
                        Text(verbatim: displayTitle(for: action))
                            .foregroundStyle(action.isDestructive ? Color.red : Color.primary)
                    }
                    .deleteDisabled(!action.isHideable)
                }
                .onMove { source, destination in
                    hostStore.updateCapsuleLayout { cfg in
                        if selectedTab == .collapsed {
                            cfg.reorderCollapsed(fromOffsets: source, toOffset: destination)
                        } else {
                            cfg.reorderExpanded(fromOffsets: source, toOffset: destination)
                        }
                    }
                }
                .onDelete { offsets in
                    let items = offsets.map { activeItems[$0] }
                    hostStore.updateCapsuleLayout { cfg in
                        for item in items {
                            _ = cfg.hide(item)
                        }
                    }
                }
            }
        } header: {
            if selectedTab == .collapsed {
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
        Section(L10n.tr("可添加", "More Controls", language: lang)) {
            ForEach(addableItems) { action in
                let inOtherLayer = selectedTab == .collapsed
                    ? layout.expandedItems.contains(action)
                    : layout.collapsedItems.contains(action)
                let customShortcutID: String? = {
                    if case .shortcut(let id) = action,
                       hostStore.preferences.customQuickItems.contains(where: { $0.id == id }) {
                        return id
                    }
                    return nil
                }()

                HStack(spacing: 8) {
                    Button {
                        guard canAddToSelectedTab else { return }
                        HapticFeedback.selection()
                        hostStore.updateCapsuleLayout { cfg in
                            if selectedTab == .collapsed {
                                _ = cfg.moveToCollapsed(action)
                            } else {
                                cfg.moveToExpanded(action)
                            }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                                .foregroundStyle(canAddToSelectedTab ? Color.green : Color.secondary.opacity(0.35))

                            rowIcon(for: action)

                            Text(verbatim: displayTitle(for: action))
                                .foregroundStyle(canAddToSelectedTab ? Color.primary : Color.secondary)

                            Spacer(minLength: 8)

                            if inOtherLayer {
                                Text(
                                    selectedTab == .collapsed
                                        ? L10n.tr("展开中", "Expanded", language: lang)
                                        : L10n.tr("收起中", "Collapsed", language: lang)
                                )
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canAddToSelectedTab)

                    if let customShortcutID {
                        Button(role: .destructive) {
                            HapticFeedback.selection()
                            hostStore.removeCustomQuickItem(id: customShortcutID)
                        } label: {
                            Image(systemName: "trash")
                                .font(.subheadline)
                                .foregroundStyle(.red.opacity(0.85))
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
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
                .font(.subheadline.weight(.semibold).monospaced())
                .foregroundStyle(.secondary)
                .frame(minWidth: 26, alignment: .center)
        } else {
            Image(systemName: action.systemImage(isActive: false))
                .font(.body)
                .foregroundStyle(action.isDestructive ? Color.red : Color.secondary)
                .frame(width: 24, alignment: .center)
        }
    }

    private func displayTitle(for action: CapsuleActionID) -> String {
        action.localizedTitle(in: lang) { hostStore.preferences.resolveCapsuleShortcut(id: $0) }
    }
}

private enum CapsuleShortcutFormatter {
    static func badge(for shortcutID: String, in preferences: UserPreferences) -> String {
        guard let item = preferences.resolveCapsuleShortcut(id: shortcutID) else {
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
            let result = combo + glyph
            if !result.isEmpty { return result }
        }
        return String(item.localizedTitle(in: preferences.language).prefix(4))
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
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(L10n.tr("取消", "Cancel", language: language))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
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
                    } label: {
                        Image(systemName: "checkmark")
                    }
                    .accessibilityLabel(L10n.tr("添加", "Add", language: language))
                }
            }
        }
    }
}
