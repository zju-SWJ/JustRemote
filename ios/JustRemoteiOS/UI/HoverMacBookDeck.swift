import QuartzCore
import SwiftUI
import UIKit

struct HoverMacBookDeck: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    var isVoiceListening: Bool = false
    var isSystemKeyboardActive: Bool = false
    let onExecuteAction: (CapsuleActionID) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var modifierPolicy = HoverModifierKeyPolicy()
    @State private var capsLockActive = false

    private var isDark: Bool { colorScheme == .dark }
    private var lang: AppLanguage { hostStore.preferences.language }
    private var isKeyboardVisible: Bool { !hostStore.preferences.hoverKeyboardCollapsed }

    private var deckBackground: LinearGradient {
        let tones: [Double] = isDark ? [0.18, 0.28, 0.21, 0.16] : [0.70, 0.90, 0.81, 0.73]
        return LinearGradient(colors: tones.map { Color(red: $0, green: $0 + 0.01, blue: $0 + 0.025) },
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(.black.opacity(0.85)).frame(height: 0.5).shadow(color: .black, radius: 1.5, y: 1)
            macBookBottomDeck.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(deckBackground)
    }

    // MARK: - OLED Touch Bar

    private var touchBarStrip: some View {
        HStack(spacing: 6) {
            MacKeycapButton(title: "esc", secondaryTopLabel: nil, isActive: false, isFunctionKey: true, isSpaceKey: false, compactFont: true) { _ in
                HapticFeedback.light()
                sendKeyWithSticky(key: "Escape", code: "Escape", extraModifiers: [])
            }
            .frame(width: 44, height: 26).accessibilityLabel("Escape")

            Group {
                if modifierPolicy.isFnActive {
                    HStack(spacing: 2) {
                        ForEach(1...12, id: \.self) { index in
                            let keyName = "F\(index)"
                            Button {
                                HapticFeedback.light()
                                sendKeyWithSticky(key: keyName, code: keyName, extraModifiers: [])
                                modifierPolicy.fnLayerActive = false
                            } label: {
                                Text(verbatim: keyName).font(.system(size: 10.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.92)).frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(Color(white: 0.21), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                } else {
                    HStack(spacing: 4) {
                        TouchBarPixelPet(species: .creamBritishShorthair, language: lang)
                        GeometryReader { stripGeo in
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 5) {
                                    ForEach(hostStore.preferences.touchBarLayout.items) { touchBarDynamicButton(for: $0) }
                                }
                                .frame(minWidth: stripGeo.size.width, alignment: .center).frame(height: stripGeo.size.height)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        TouchBarPixelPet(species: .borderCollie, language: lang)
                        touchBarPill(
                            systemImage: isKeyboardVisible ? "keyboard.chevron.compact.down" : "rectangle.bottomhalf.inset.filled",
                            fill: nil, foreground: .white.opacity(0.86),
                            accessibilityLabel: isKeyboardVisible
                                ? L10n.tr("收起键盘", "Hide Keyboard", language: lang)
                                : L10n.tr("显示键盘", "Show Keyboard", language: lang)
                        ) {
                            HapticFeedback.selection()
                            withAnimation(.snappy) { hostStore.preferences.hoverKeyboardCollapsed.toggle() }
                        }
                    }
                    .padding(.horizontal, 4)
                }
            }
            .frame(maxWidth: .infinity).frame(height: 28)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .background {
                let bar = RoundedRectangle(cornerRadius: 6, style: .continuous)
                bar.fill(Color(white: 0.055).shadow(.inner(color: .black, radius: 1.5, y: 1)))
                    .overlay(bar.strokeBorder(.black.opacity(0.88), lineWidth: 0.75))
                    .shadow(color: .white.opacity(isDark ? 0.14 : 0.45), radius: 0.5, y: 0.7)
            }
        }
        .padding(.horizontal, 4.5).padding(.vertical, 3)
        .background {
            let recess = RoundedRectangle(cornerRadius: 9, style: .continuous)
            recess.fill(Color(white: 0.065).shadow(.inner(color: .black, radius: 2, y: 1)))
                .overlay(recess.strokeBorder(.black.opacity(0.85), lineWidth: 0.75))
                .shadow(color: .white.opacity(isDark ? 0.16 : 0.48), radius: 0.5, y: 0.8)
        }
        .animation(.snappy, value: modifierPolicy.isFnActive)
    }

    @ViewBuilder
    private func touchBarDynamicButton(for action: CapsuleActionID) -> some View {
        let title = action.localizedTitle(in: lang) { hostStore.preferences.resolveCapsuleShortcut(id: $0) }
        if case .shortcut(let shortcutID) = action {
            if let item = hostStore.preferences.resolveCapsuleShortcut(id: shortcutID),
               item.isHoldableModifierShortcut, case .shortcut(let key, let code, _) = item.kind {
                HoldableCapsuleShortcutButton(client: client, title: title, key: key, code: code) {
                    touchBarShortcutBadge(for: shortcutID, isHeld: $0)
                }
            } else {
                Button { onExecuteAction(action) } label: { touchBarShortcutBadge(for: shortcutID, isHeld: false) }
                    .buttonStyle(.plain).accessibilityLabel(title)
            }
        } else if action == .connectionStatus {
            Button { onExecuteAction(action) } label: {
                StatusPulseDot(color: CapsuleActionPresentation.connectionStatusColor(client: client), outerSize: 13, innerSize: 7.5, frameSize: 14)
                    .frame(width: 34).frame(maxHeight: .infinity)
                    .background { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(white: 0.22)).padding(.vertical, 3) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(title)
            .accessibilityValue(CapsuleActionPresentation.accessibilityValue(for: action, client: client, language: lang))
        } else {
            let active = CapsuleActionPresentation.isActive(action, client: client, hostStore: hostStore,
                                                            isVoiceListening: isVoiceListening, isNativeKeyboardActive: isSystemKeyboardActive)
            let style = CapsuleActionPresentation.style(for: action, isActive: active, defaultColor: .white.opacity(0.94))
            let filledActive = active && (action == .voice || action == .phoneMic || action == .keyboard || action == .lockInput)
            let pillFill: Color = if active && (action == .voice || action == .phoneMic) { Color.red.opacity(0.88) }
                else if active && action == .keyboard { .accentColor }
                else if active && action == .lockInput { Color.orange.opacity(0.85) }
                else { Color(white: 0.22) }
            let symbolName = (action == .keyboard && !active) ? "character.cursor.ibeam" : action.systemImage(isActive: active)
            touchBarPill(systemImage: symbolName, fill: pillFill, foreground: filledActive ? .white : style.color,
                         pulse: style.pulse, accessibilityLabel: title) { onExecuteAction(action) }
                .accessibilityAddTraits(active ? .isSelected : [])
        }
    }

    private func touchBarShortcutBadge(for shortcutID: String, isHeld: Bool) -> some View {
        Text(verbatim: CapsuleShortcutFormatter.badge(for: shortcutID, in: hostStore.preferences))
            .font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.96))
            .lineLimit(1).padding(.horizontal, 6).frame(minWidth: 34).frame(maxHeight: .infinity)
            .background { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(isHeld ? Color.accentColor : Color(white: 0.22)).padding(.vertical, 3) }
            .contentShape(Rectangle())
    }

    private func touchBarPill(systemImage: String, fill: Color? = Color(white: 0.22), foreground: Color = .white.opacity(0.94),
                              pulse: Bool = false, accessibilityLabel: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.system(size: fill == nil ? 12 : 11.5, weight: .semibold))
                .symbolEffect(.pulse, isActive: pulse).foregroundStyle(foreground)
                .frame(width: fill == nil ? 32 : 34).frame(maxHeight: .infinity)
                .background { if let fill { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(fill).padding(.vertical, 3) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(accessibilityLabel)
    }

    // MARK: - Bottom Deck Layout

    private var macBookBottomDeck: some View {
        GeometryReader { geo in
            let topPad: CGFloat = 18
            let bottomPad: CGFloat = 10
            let touchBarH: CGFloat = 34, touchBarGap: CGFloat = 4.5, spacing: CGFloat = 7
            let avail = max(geo.size.height - topPad - bottomPad - touchBarH - touchBarGap, 110)
            let idealKbdH = min(max((avail - spacing) * 0.58, 5 * 28.0 + 4 * 3.5 + 9.0), 5 * 38.0 + 4 * 3.5 + 9.0)
            let keyboardH = min(idealKbdH, max(avail - spacing - 76, 120))
            let trackpadH = isKeyboardVisible ? max(avail - spacing - keyboardH, 68) : avail
            let trackpadW = isKeyboardVisible ? min(geo.size.width * 0.58, 340) : max(geo.size.width - 16, 120)

            VStack(spacing: 0) {
                touchBarStrip.frame(height: touchBarH).padding(.horizontal, 7)
                Spacer().frame(height: touchBarGap)

                if isSystemKeyboardActive {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: isKeyboardVisible ? spacing : 0) {
                        if isKeyboardVisible {
                            MacBookANSIKeyboard(
                                modifierPolicy: $modifierPolicy, capsLockActive: $capsLockActive,
                                onSendKeyCombo: { sendKeyWithSticky(key: $0, code: $1, extraModifiers: $2, preserveSticky: $3) },
                                onModifierKeyChange: { spec, isDown in
                                    guard client.connectionState.isConnected else { return }
                                    if isDown {
                                        guard !client.isObserveOnly else { return }
                                        client.sendKeyDown(key: spec.key, code: spec.code, modifiers: [])
                                    } else {
                                        client.sendKeyUp(key: spec.key, code: spec.code, modifiers: [])
                                    }
                                },
                                onClearStickyModifiers: { modifierPolicy.stickyModifiers.removeAll() },
                                onToggleCapsLock: { capsLockActive.toggle() }
                            )
                            .frame(height: keyboardH).padding(.horizontal, 7)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }

                        HStack(spacing: 0) {
                            if isKeyboardVisible { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
                            let glass = RoundedRectangle(cornerRadius: 12, style: .continuous)
                            ForceTouchTrackpadView(client: client, hostStore: hostStore, isDark: isDark)
                                .frame(width: trackpadW, height: trackpadH).clipShape(glass)
                                .overlay {
                                    glass.fill(.linearGradient(colors: [.white.opacity(0.09), .clear, .black.opacity(0.05)],
                                                               startPoint: .topLeading, endPoint: .bottomTrailing))
                                        .overlay {
                                            glass.strokeBorder(.black.opacity(isDark ? 0.82 : 0.48), lineWidth: 0.85)
                                                .shadow(color: .white.opacity(isDark ? 0.3 : 0.8), radius: 0.4, y: 0.8)
                                        }
                                        .allowsHitTesting(false)
                                }
                            if isKeyboardVisible { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
                        }
                        .frame(height: trackpadH).padding(.horizontal, 8)
                    }
                }
            }
            .padding(.top, topPad).padding(.bottom, bottomPad)
            .animation(.snappy, value: isKeyboardVisible)
            .animation(.snappy, value: isSystemKeyboardActive)
            .onChange(of: isKeyboardVisible) { _, v in if !v { releaseAllHeldModifiers(clearStickyAndFn: true) } }
            .onChange(of: isSystemKeyboardActive) { _, a in if a { releaseAllHeldModifiers(clearStickyAndFn: true) } }
            .onChange(of: client.connectionState.isConnected) { _, c in if !c { releaseAllHeldModifiers(clearStickyAndFn: true, sendKeyUp: false) } }
            .onChange(of: client.isObserveOnly) { _, o in if o { releaseAllHeldModifiers(clearStickyAndFn: true, sendKeyUp: true) } }
            .onDisappear { releaseAllHeldModifiers(clearStickyAndFn: true) }
        }
    }

    private func sendKeyWithSticky(key: String, code: String, extraModifiers: [String], preserveSticky: Bool = false) {
        let merged = modifierPolicy.consumeForKeyCombo(extraModifiers: extraModifiers, preserveSticky: preserveSticky)
        client.sendKeyCombo(key: key, code: code, modifiers: merged)
    }

    private func releaseAllHeldModifiers(clearStickyAndFn: Bool, sendKeyUp: Bool = true) {
        let released = modifierPolicy.releaseAllHeld(clearStickyAndFn: clearStickyAndFn)
        guard sendKeyUp, client.connectionState.isConnected else { return }
        for d in released { client.sendKeyUp(key: d.key, code: d.code, modifiers: []) }
    }
}

// MARK: - Modifier State Machine

struct HoverModifierKeyPolicy: Equatable, Sendable {
    static let holdThreshold: TimeInterval = 0.22

    struct Descriptor: Equatable, Sendable {
        let key, code: String
        let stickyModifier: String?
        let isFn: Bool
    }

    private struct ActivePress: Equatable, Sendable {
        let descriptor: Descriptor
        let startedAt: TimeInterval
        var chordedWithOtherKey = false
    }

    private var activePresses: [String: ActivePress] = [:]
    var stickyModifiers: Set<String> = []
    var fnLayerActive = false

    var heldCodes: Set<String> { Set(activePresses.keys) }
    var heldModifierNames: Set<String> { Set(activePresses.values.compactMap(\.descriptor.stickyModifier)) }
    var isFnActive: Bool { fnLayerActive || activePresses.values.contains(where: \.descriptor.isFn) }

    func isModifierActive(_ modifierName: String) -> Bool {
        stickyModifiers.contains(modifierName) || heldModifierNames.contains(modifierName)
    }

    func isKeyHighlighted(code: String, stickyModifier: String?, isFn: Bool) -> Bool {
        if activePresses[code] != nil { return true }
        if isFn { return fnLayerActive }
        return stickyModifier.map { stickyModifiers.contains($0) } ?? false
    }

    @discardableResult
    mutating func beginPress(_ descriptor: Descriptor, at now: TimeInterval) -> Bool {
        guard activePresses[descriptor.code] == nil else { return false }
        activePresses[descriptor.code] = ActivePress(descriptor: descriptor, startedAt: now)
        return true
    }

    mutating func consumeForKeyCombo(extraModifiers: [String], preserveSticky: Bool) -> [String] {
        for code in activePresses.keys { activePresses[code]?.chordedWithOtherKey = true }
        let merged = Array(stickyModifiers.union(heldModifierNames).symmetricDifference(extraModifiers))
        if !preserveSticky && !stickyModifiers.isEmpty { stickyModifiers.removeAll() }
        return merged
    }

    @discardableResult
    mutating func endPress(code: String, at now: TimeInterval, allowStickyToggle: Bool = true) -> Descriptor? {
        guard let press = activePresses.removeValue(forKey: code) else { return nil }
        if allowStickyToggle && !press.chordedWithOtherKey && max(0, now - press.startedAt) < Self.holdThreshold {
            if press.descriptor.isFn {
                fnLayerActive.toggle()
            } else if let mod = press.descriptor.stickyModifier {
                if !stickyModifiers.insert(mod).inserted { stickyModifiers.remove(mod) }
            }
        }
        return press.descriptor
    }

    mutating func releaseAllHeld(clearStickyAndFn: Bool = false) -> [Descriptor] {
        let released = activePresses.values.map(\.descriptor)
        activePresses.removeAll()
        if clearStickyAndFn { stickyModifiers.removeAll(); fnLayerActive = false }
        return released
    }
}

// MARK: - Touch Bar Pixel Pets

private struct TouchBarPixelPet: View {
    enum Species {
        case creamBritishShorthair, borderCollie
        var assetName: String { self == .creamBritishShorthair ? "TouchBarPetCat" : "TouchBarPetCollie" }
        var nativeSize: CGSize { self == .creamBritishShorthair ? CGSize(width: 16.5, height: 20) : CGSize(width: 18.5, height: 20) }
        func accessibilityTitle(in lang: AppLanguage) -> String {
            self == .creamBritishShorthair ? L10n.tr("奶油英短", "Cream British Shorthair", language: lang) : L10n.tr("边牧", "Border Collie", language: lang)
        }
    }

    let species: Species
    var language: AppLanguage = .system
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var wiggleAngle: Double = 0
    @State private var showHeart = false
    @State private var interactionTask: Task<Void, Never>?

    var body: some View {
        Button {
            HapticFeedback.soft()
            interactionTask?.cancel()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { showHeart = true }
            interactionTask = Task { @MainActor in
                if !reduceMotion {
                    let dir: Double = (species == .creamBritishShorthair) ? -1 : 1
                    for (angle, ms) in [(9.0 * dir, 95), (-9.0 * dir, 110), (5.0 * dir, 95), (0.0, 95)] {
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeInOut(duration: Double(ms) / 1000.0)) { wiggleAngle = angle }
                        try? await Task.sleep(for: .milliseconds(ms))
                    }
                }
                try? await Task.sleep(for: .milliseconds(420))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { showHeart = false }
            }
        } label: {
            ZStack {
                Image(species.assetName).interpolation(.none).resizable()
                    .frame(width: species.nativeSize.width, height: species.nativeSize.height)
                    .rotationEffect(.degrees(wiggleAngle), anchor: .center)
                if showHeart {
                    Image(systemName: "heart.fill").font(.system(size: 6, weight: .bold))
                        .foregroundStyle(Color(red: 0.98, green: 0.45, blue: 0.62))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 3).padding(.trailing, 2)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 28, height: 28).clipped().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(species.accessibilityTitle(in: language))
        .onDisappear { interactionTask?.cancel(); interactionTask = nil }
    }
}

// MARK: - 5-Row ANSI Keyboard

private struct MacKeySpec: Identifiable {
    enum Kind { case letter, symbol, modifier(String), fnToggle, capsLock, action, space, halfBottomArrow, stackedUpDownArrows }

    let id, label, key, code, accessibilityLabel: String
    let shiftLabel, fnLabel, fnKey, fnCode: String?
    let kind: Kind
    let weight: CGFloat

    init(id: String? = nil, label: String, shiftLabel: String? = nil, fnLabel: String? = nil,
         key: String, code: String, fnKey: String? = nil, fnCode: String? = nil,
         kind: Kind = .letter, weight: CGFloat = 1.0, accessibilityLabel: String? = nil) {
        self.id = id ?? "\(code)-\(label)"; self.label = label; self.shiftLabel = shiftLabel; self.fnLabel = fnLabel
        self.key = key; self.code = code; self.fnKey = fnKey; self.fnCode = fnCode
        self.kind = kind; self.weight = weight; self.accessibilityLabel = accessibilityLabel ?? label
    }

    static func ansi(_ ch: Character, weight: CGFloat = 1.0) -> MacKeySpec {
        let entry = ANSIKeyMap.entry(forBaseCharacter: ch)!
        return MacKeySpec(label: entry.key, shiftLabel: entry.shiftSymbol, key: entry.key, code: entry.code,
                          kind: (ch.isASCII && ch.isLetter) ? .letter : .symbol, weight: weight)
    }

    var modifierDescriptor: HoverModifierKeyPolicy.Descriptor? {
        switch kind {
        case .modifier(let mod): HoverModifierKeyPolicy.Descriptor(key: key, code: code, stickyModifier: mod, isFn: false)
        case .fnToggle: HoverModifierKeyPolicy.Descriptor(key: key, code: code, stickyModifier: nil, isFn: true)
        default: nil
        }
    }
}

private struct MacBookANSIKeyboard: View {
    @Binding var modifierPolicy: HoverModifierKeyPolicy
    @Binding var capsLockActive: Bool
    let onSendKeyCombo: (String, String, [String], Bool) -> Void
    let onModifierKeyChange: (MacKeySpec, Bool) -> Void
    let onClearStickyModifiers: () -> Void
    let onToggleCapsLock: () -> Void

    private static let rows: [[MacKeySpec]] = [
        [.ansi("`"), .ansi("1"), .ansi("2"), .ansi("3"), .ansi("4"), .ansi("5"), .ansi("6"), .ansi("7"),
         .ansi("8"), .ansi("9"), .ansi("0"), .ansi("-"), .ansi("="),
         MacKeySpec(label: "⌫", fnLabel: "⌦", key: "Backspace", code: "Backspace", fnKey: "Delete", fnCode: "Delete", kind: .action, weight: 1.65, accessibilityLabel: "Delete")],
        [MacKeySpec(label: "⇥", key: "Tab", code: "Tab", kind: .action, weight: 1.5, accessibilityLabel: "Tab"),
         .ansi("q"), .ansi("w"), .ansi("e"), .ansi("r"), .ansi("t"), .ansi("y"), .ansi("u"), .ansi("i"),
         .ansi("o"), .ansi("p"), .ansi("["), .ansi("]"), .ansi("\\", weight: 1.15)],
        [MacKeySpec(label: "⇪", key: "CapsLock", code: "CapsLock", kind: .capsLock, weight: 1.75, accessibilityLabel: "Caps Lock"),
         .ansi("a"), .ansi("s"), .ansi("d"), .ansi("f"), .ansi("g"), .ansi("h"), .ansi("j"), .ansi("k"),
         .ansi("l"), .ansi(";"), .ansi("'"),
         MacKeySpec(label: "↵", key: "Enter", code: "Enter", kind: .action, weight: 1.9, accessibilityLabel: "Return")],
        [MacKeySpec(id: "ShiftLeft", label: "⇧", key: "Shift", code: "ShiftLeft", kind: .modifier("shift"), weight: 2.25, accessibilityLabel: "Shift"),
         .ansi("z"), .ansi("x"), .ansi("c"), .ansi("v"), .ansi("b"), .ansi("n"), .ansi("m"),
         .ansi(","), .ansi("."), .ansi("/"),
         MacKeySpec(id: "ShiftRight", label: "⇧", key: "Shift", code: "ShiftRight", kind: .modifier("shift"), weight: 2.25, accessibilityLabel: "Right Shift")],
        [MacKeySpec(label: "fn", key: "Fn", code: "Fn", kind: .fnToggle, weight: 1.05, accessibilityLabel: "Function"),
         MacKeySpec(id: "ControlLeft", label: "⌃", key: "Control", code: "ControlLeft", kind: .modifier("ctrl"), weight: 1.05, accessibilityLabel: "Control"),
         MacKeySpec(id: "AltLeft", label: "⌥", key: "Alt", code: "AltLeft", kind: .modifier("opt"), weight: 1.05, accessibilityLabel: "Option"),
         MacKeySpec(id: "MetaLeft", label: "⌘", key: "Meta", code: "MetaLeft", kind: .modifier("cmd"), weight: 1.3, accessibilityLabel: "Command"),
         MacKeySpec(label: "Space", key: " ", code: "Space", kind: .space, weight: 5.2, accessibilityLabel: "Space"),
         MacKeySpec(id: "MetaRight", label: "⌘", key: "Meta", code: "MetaRight", kind: .modifier("cmd"), weight: 1.3, accessibilityLabel: "Right Command"),
         MacKeySpec(id: "AltRight", label: "⌥", key: "Alt", code: "AltRight", kind: .modifier("opt"), weight: 1.05, accessibilityLabel: "Right Option"),
         MacKeySpec(label: "←", key: "ArrowLeft", code: "ArrowLeft", kind: .halfBottomArrow, weight: 0.98, accessibilityLabel: "Left Arrow"),
         MacKeySpec(id: "ArrowsUpDown", label: "↑↓", key: "ArrowUp", code: "ArrowUp", kind: .stackedUpDownArrows, weight: 0.98, accessibilityLabel: "Up and Down Arrows"),
         MacKeySpec(label: "→", key: "ArrowRight", code: "ArrowRight", kind: .halfBottomArrow, weight: 0.98, accessibilityLabel: "Right Arrow")],
    ]

    var body: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 3.5, pad: CGFloat = 4.5
            let innerW = max(geo.size.width - pad * 2, 100)
            let rowH = max(geo.size.height - pad * 2 - spacing * 4, 100) / 5.0

            VStack(spacing: spacing) {
                ForEach(0..<Self.rows.count, id: \.self) { rowIdx in
                    let row = Self.rows[rowIdx]
                    let totalWeight = row.reduce(CGFloat(0)) { $0 + $1.weight }
                    let availW = max(innerW - spacing * CGFloat(row.count - 1), 60)
                    HStack(spacing: spacing) {
                        ForEach(row) { spec in keyView(for: spec, width: availW * (spec.weight / totalWeight), rowHeight: rowH) }
                    }
                }
            }
            .padding(pad)
            .background {
                let well = RoundedRectangle(cornerRadius: 11, style: .continuous)
                well.fill(Color(white: 0.065).shadow(.inner(color: .black, radius: 2, y: 1)))
                    .overlay(well.strokeBorder(.black.opacity(0.85), lineWidth: 0.75))
                    .shadow(color: .white.opacity(0.48), radius: 0.5, y: 0.8)
            }
        }
    }

    @ViewBuilder
    private func keyView(for spec: MacKeySpec, width: CGFloat, rowHeight: CGFloat) -> some View {
        let halfH = max((rowHeight - 2) * 0.5, 11)
        switch spec.kind {
        case .halfBottomArrow:
            MacKeycapButton(title: spec.label, secondaryTopLabel: nil, isActive: false, isFunctionKey: true,
                            isSpaceKey: false, compactFont: true, bottomVisualHeight: halfH,
                            gestureMode: .repeating, onRelease: onClearStickyModifiers) {
                handleKeyTap(spec, haptic: !$0, preserveSticky: true)
            }
            .frame(width: width, height: rowHeight).accessibilityLabel(spec.accessibilityLabel)

        case .stackedUpDownArrows:
            VStack(spacing: 2) {
                ForEach([("↑", "ArrowUp", "Up Arrow"), ("↓", "ArrowDown", "Down Arrow")], id: \.1) { glyph, code, a11y in
                    MacKeycapButton(title: glyph, secondaryTopLabel: nil, isActive: false, isFunctionKey: true,
                                    isSpaceKey: false, compactFont: true, gestureMode: .repeating,
                                    onRelease: onClearStickyModifiers) { isRepeat in
                        if !isRepeat { HapticFeedback.light() }
                        onSendKeyCombo(code, code, [], true)
                    }
                    .frame(width: width, height: halfH).accessibilityLabel(a11y)
                }
            }
            .frame(width: width, height: rowHeight)

        default:
            let repeatable = spec.code == "Backspace"
            let isHoldable = spec.modifierDescriptor != nil
            MacKeycapButton(
                title: primaryTitle(for: spec), secondaryTopLabel: secondaryLegend(for: spec),
                isActive: isKeyActive(spec), isFunctionKey: isFunctionKey(spec), isSpaceKey: isSpaceKey(spec),
                compactFont: modifierPolicy.isFnActive && spec.fnLabel != nil,
                gestureMode: isHoldable ? .holdable : (repeatable ? .repeating : .tap),
                onHoldStateChange: isHoldable ? { handleModifierPressChange(spec, isDown: $0, allowStickyToggle: $1) } : nil,
                onRelease: repeatable ? onClearStickyModifiers : nil
            ) { handleKeyTap(spec, haptic: !$0, preserveSticky: repeatable) }
            .frame(width: width, height: rowHeight).accessibilityLabel(spokenLabel(for: spec))
        }
    }

    private func spokenLabel(for spec: MacKeySpec) -> String {
        if modifierPolicy.isFnActive, let fnKey = spec.fnKey { return fnKey }
        if case .symbol = spec.kind { return primaryTitle(for: spec) }
        if case .letter = spec.kind { return primaryTitle(for: spec) }
        return spec.accessibilityLabel
    }

    private func primaryTitle(for spec: MacKeySpec) -> String {
        if case .space = spec.kind { return "" }
        if modifierPolicy.isFnActive, let fn = spec.fnLabel { return fn }
        let shifted = modifierPolicy.isModifierActive("shift")
        switch spec.kind {
        case .letter: return (shifted != capsLockActive) ? (spec.shiftLabel ?? spec.label) : spec.label
        case .symbol: return shifted ? (spec.shiftLabel ?? spec.label) : spec.label
        default: return spec.label
        }
    }

    private func secondaryLegend(for spec: MacKeySpec) -> String? {
        guard !modifierPolicy.isFnActive, case .symbol = spec.kind, !modifierPolicy.isModifierActive("shift") else { return nil }
        return spec.shiftLabel
    }

    private func isKeyActive(_ spec: MacKeySpec) -> Bool {
        switch spec.kind {
        case .modifier(let mod): modifierPolicy.isKeyHighlighted(code: spec.code, stickyModifier: mod, isFn: false)
        case .fnToggle: modifierPolicy.isKeyHighlighted(code: spec.code, stickyModifier: nil, isFn: true)
        case .capsLock: capsLockActive
        default: false
        }
    }

    private func isFunctionKey(_ spec: MacKeySpec) -> Bool {
        switch spec.kind {
        case .action, .modifier, .fnToggle, .capsLock, .halfBottomArrow, .stackedUpDownArrows: true
        default: modifierPolicy.isFnActive && spec.fnLabel != nil
        }
    }

    private func isSpaceKey(_ spec: MacKeySpec) -> Bool { if case .space = spec.kind { true } else { false } }

    private func handleModifierPressChange(_ spec: MacKeySpec, isDown: Bool, allowStickyToggle: Bool) {
        guard let d = spec.modifierDescriptor else { return }
        let now = CFAbsoluteTimeGetCurrent()
        if isDown {
            guard modifierPolicy.beginPress(d, at: now) else { return }
            HapticFeedback.light()
            onModifierKeyChange(spec, true)
        } else if modifierPolicy.endPress(code: d.code, at: now, allowStickyToggle: allowStickyToggle) != nil {
            onModifierKeyChange(spec, false)
        }
    }

    private func handleKeyTap(_ spec: MacKeySpec, haptic: Bool = true, preserveSticky: Bool = false) {
        switch spec.kind {
        case .fnToggle, .modifier: break
        case .capsLock:
            if haptic { HapticFeedback.selection() }
            onToggleCapsLock()
        default:
            if haptic {
                switch spec.code {
                case "Space": HapticFeedback.soft()
                case "Enter": HapticFeedback.medium()
                default: HapticFeedback.light()
                }
            }
            if modifierPolicy.isFnActive, let fnKey = spec.fnKey, let fnCode = spec.fnCode {
                onSendKeyCombo(fnKey, fnCode, [], false)
                modifierPolicy.fnLayerActive = false
            } else {
                let extra: [String] = if case .letter = spec.kind, capsLockActive { ["shift"] } else { [] }
                onSendKeyCombo(spec.key, spec.code, extra, preserveSticky)
            }
        }
    }
}

private struct MacKeycapButton: View {
    enum GestureMode { case tap, repeating, holdable }

    let title: String
    let secondaryTopLabel: String?
    let isActive, isFunctionKey, isSpaceKey, compactFont: Bool
    var bottomVisualHeight: CGFloat? = nil
    var gestureMode: GestureMode = .tap
    var onHoldStateChange: ((Bool, Bool) -> Void)? = nil
    var onRelease: (() -> Void)? = nil
    let action: (Bool) -> Void

    @State private var repeatTask: Task<Void, Never>?
    private var cornerRadius: CGFloat { compactFont ? 4 : 5 }

    @ViewBuilder
    private func renderedKeycap(isPressed: Bool) -> some View {
        let cap = keyLabel.modifier(MacKeycapSurface(isPressed: isPressed, isActive: isActive, cornerRadius: cornerRadius))
        if let visualHeight = bottomVisualHeight {
            VStack(spacing: 0) { Spacer(minLength: 0); cap.frame(height: visualHeight) }
                .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        } else { cap }
    }

    var body: some View {
        if gestureMode != .tap {
            let isHoldable = gestureMode == .holdable
            HoldablePressControl(
                maxDragDistance: isHoldable ? nil : 36,
                onPressDown: {
                    if isHoldable { onHoldStateChange?(true, true) }
                    else {
                        action(false)
                        repeatTask?.cancel()
                        repeatTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(380))
                            while !Task.isCancelled {
                                action(true)
                                try? await Task.sleep(for: .milliseconds(65))
                            }
                        }
                    }
                },
                onPressUp: { isCancelled in
                    repeatTask?.cancel(); repeatTask = nil
                    if isHoldable { onHoldStateChange?(false, !isCancelled) } else { onRelease?() }
                },
                content: renderedKeycap
            )
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction {
                if isHoldable { onHoldStateChange?(true, true); onHoldStateChange?(false, true) }
                else { action(false); onRelease?() }
            }
        } else {
            Button { action(false) } label: { keyLabel }
                .buttonStyle(MacKeycapStyle(isActive: isActive, cornerRadius: cornerRadius))
                .accessibilityAddTraits(isActive ? .isSelected : [])
        }
    }

    private var symbolName: String? {
        switch title {
        case "⇥": "arrow.right.to.line"
        case "↵": "return"
        case "⌫": "delete.left"
        case "⌦": "delete.right"
        case "⇧": "shift"
        case "⇪": "capslock"
        default: nil
        }
    }

    private var keyLabel: some View {
        ZStack {
            if !isSpaceKey {
                if let secondaryTopLabel {
                    VStack(spacing: -1) {
                        Text(secondaryTopLabel).font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                        Text(title).font(.system(size: 12, weight: .medium))
                    }
                } else if let symbolName {
                    Image(systemName: symbolName).font(.system(size: 13, weight: .medium))
                } else {
                    Text(title)
                        .font(.system(size: compactFont ? 10 : (isFunctionKey ? 12 : 14), weight: isFunctionKey ? .medium : .regular))
                        .minimumScaleFactor(0.65)
                }
            }
        }
        .lineLimit(1).foregroundStyle(.white.opacity(0.96)).frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if ["f", "F", "j", "J"].contains(title) {
                Capsule().fill(.white.opacity(0.24)).frame(width: 7, height: 1)
                    .shadow(color: .black, radius: 0.5, y: 0.7).padding(.bottom, 3)
            }
        }
        .overlay(alignment: .topLeading) {
            if isActive { Circle().fill(Color.mint).frame(width: 4, height: 4).shadow(color: .mint, radius: 2).padding(3.5) }
        }
    }
}

private struct MacKeycapStyle: ButtonStyle {
    let isActive: Bool
    let cornerRadius: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(MacKeycapSurface(isPressed: configuration.isPressed, isActive: isActive, cornerRadius: cornerRadius))
    }
}

private struct MacKeycapSurface: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isPressed, isActive: Bool
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let cap = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let travel: CGFloat = 1.5, down = isPressed && !reduceMotion
        let face: [Color] = isActive
            ? [Color(red: 0.24, green: 0.38, blue: 0.35), Color(red: 0.14, green: 0.25, blue: 0.23)]
            : [Color(white: 0.23), Color(white: 0.18), Color(white: 0.20)]
        content
            .background {
                cap.fill(.linearGradient(colors: face, startPoint: .top, endPoint: .bottom))
                    .overlay(cap.fill(.white.opacity(isPressed ? 0.17 : 0)))
                    .overlay {
                        cap.strokeBorder(.linearGradient(
                            colors: [.white.opacity(0.36), .white.opacity(0.06), .black.opacity(0.32)],
                            startPoint: .top, endPoint: .bottom
                        ), lineWidth: 0.7)
                    }
            }
            .padding(.bottom, travel).offset(y: down ? travel : 0)
            .background { cap.fill(Color(white: 0.105)).shadow(color: .black.opacity(0.85), radius: down ? 0 : 1, y: down ? 0 : 1) }
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: isPressed ? 0.045 : 0.095), value: isPressed)
    }
}

// MARK: - Force Touch Trackpad

struct ForceTouchTrackpadView: UIViewControllerRepresentable {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    var isDark: Bool

    func makeUIViewController(context: Context) -> ForceTouchTrackpadViewController {
        let vc = ForceTouchTrackpadViewController(client: client)
        vc.trackpadView.syncTrackpadPreferences(hostStore.preferences)
        vc.trackpadView.applyTheme(isDark: isDark)
        return vc
    }

    func updateUIViewController(_ uiViewController: ForceTouchTrackpadViewController, context: Context) {
        if !client.connectionState.isConnected { uiViewController.trackpadView.cancelTrackpadInput() }
        uiViewController.trackpadView.syncTrackpadPreferences(hostStore.preferences)
        uiViewController.trackpadView.syncTrackpadCursor(client.cursorState)
        uiViewController.trackpadView.applyTheme(isDark: isDark)
    }

    static func dismantleUIViewController(_ uiViewController: ForceTouchTrackpadViewController, coordinator: ()) {
        uiViewController.trackpadView.detachTrackpadCallbacks()
    }
}

@MainActor
final class ForceTouchTrackpadViewController: UIViewController {
    let trackpadView: ForceTouchTrackpadSurface
    init(client: RemoteClient) { self.trackpadView = ForceTouchTrackpadSurface(client: client); super.init(nibName: nil, bundle: nil) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }
    override func loadView() { view = trackpadView }
    override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); trackpadView.cancelTrackpadInput() }
}

@MainActor
final class ForceTouchTrackpadSurface: UIView {
    private let client: RemoteClient
    private var touchController: MacTouchSurfaceController!
    private var keyboardCollapsed = false
    private let sheenLayer = CAGradientLayer()

    init(client: RemoteClient) {
        self.client = client
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        clipsToBounds = true

        sheenLayer.type = .radial
        sheenLayer.locations = [0.0, 0.45, 1.0]
        sheenLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        sheenLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        sheenLayer.bounds = CGRect(x: 0, y: 0, width: 150, height: 150)
        sheenLayer.opacity = 0
        layer.addSublayer(sheenLayer)

        let controller = MacTouchSurfaceController(client: client, view: self)
        controller.onToggleKeyboard = { [weak client] in client?.hostStore.preferences.hoverKeyboardCollapsed.toggle() }
        controller.onPinch = { [weak client] scale, _ in client?.onCanvasPinch?(scale, nil) }
        controller.onActiveTouchCentroid = { [weak self] in self?.updateSheen(at: $0) }
        touchController = controller
        client.cancelTrackpadInput = { [weak self] in self?.cancelTrackpadInput() }

        applyTheme(isDark: true)
        syncTrackpadPreferences(client.hostStore.preferences)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    func detachTrackpadCallbacks() { cancelTrackpadInput(); client.cancelTrackpadInput = nil }
    override func layoutSubviews() { super.layoutSubviews(); touchController.updateSurfaceSize(bounds.size) }

    func applyTheme(isDark: Bool) {
        backgroundColor = isDark
            ? UIColor(red: 0.19, green: 0.20, blue: 0.215, alpha: 1.0)
            : UIColor(red: 0.805, green: 0.815, blue: 0.83, alpha: 1.0)
        sheenLayer.colors = isDark
            ? [UIColor.white.withAlphaComponent(0.14).cgColor, UIColor.white.withAlphaComponent(0.04).cgColor, UIColor.clear.cgColor]
            : [UIColor.black.withAlphaComponent(0.07).cgColor, UIColor.black.withAlphaComponent(0.02).cgColor, UIColor.clear.cgColor]
    }

    func syncTrackpadPreferences(_ prefs: UserPreferences) {
        if keyboardCollapsed != prefs.hoverKeyboardCollapsed { cancelTrackpadInput(); keyboardCollapsed = prefs.hoverKeyboardCollapsed }
        touchController.syncPreferences(prefs)
    }

    func syncTrackpadCursor(_ state: CursorState) { touchController.syncCursor(state) }
    func cancelTrackpadInput() { touchController.cancelInput() }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        client.cancelCanvasInput?()
        syncTrackpadPreferences(client.hostStore.preferences)
        touchController.handleTouchesBegan(touches, allActiveTouches: event?.touches(for: self) ?? touches)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchController.handleTouchesMoved(touches, allActiveTouches: event?.touches(for: self) ?? touches)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchController.handleTouchesEnded(touches, allActiveTouches: event?.touches(for: self) ?? [])
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchController.handleTouchesCancelled(touches, allActiveTouches: event?.touches(for: self) ?? [])
    }

    private func updateSheen(at point: CGPoint?) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let point { sheenLayer.position = point }
        CATransaction.commit()
        CATransaction.begin(); CATransaction.setAnimationDuration(point != nil ? 0.08 : 0.22)
        sheenLayer.opacity = point != nil ? 1.0 : 0.0
        CATransaction.commit()
    }
}
