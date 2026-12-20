import QuartzCore
import SwiftUI
import UIKit

// MARK: - Pure Apple MacBook Hover Deck (Bottom Half of Half-Folded iPhone Duo)

struct HoverMacBookDeck: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    var isVoiceListening: Bool = false
    let onOpenNativeKeyboard: () -> Void
    let onToggleVoiceDictation: () -> Void
    let onToggleTelemetryHUD: () -> Void
    let onOpenControlSheet: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var stickyModifiers: Set<String> = []
    @State private var fnLayerActive: Bool = false
    @State private var capsLockActive: Bool = false

    private var isDark: Bool { colorScheme == .dark }
    private var lang: AppLanguage { hostStore.preferences.language }
    private var isKeyboardVisible: Bool { !hostStore.preferences.hoverKeyboardCollapsed }

    private var deckBackground: Color {
        isDark
            ? Color(red: 0.067, green: 0.071, blue: 0.086)
            : Color(red: 0.902, green: 0.910, blue: 0.929)
    }

    private var hingeColor: Color {
        isDark
            ? Color(red: 0.035, green: 0.038, blue: 0.048)
            : Color(red: 0.855, green: 0.864, blue: 0.886)
    }

    private var trackpadStrokeColor: Color {
        isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.10)
    }

    var body: some View {
        VStack(spacing: 0) {
            hingeStrip
            macBookBottomDeck
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(deckBackground)
    }

    private var statusDotColor: Color {
        switch client.connectionState {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .disconnected, .failed: return .red
        }
    }

    private var compactStatusLabel: String {
        if !client.connectionState.isConnected {
            return client.connectionState.statusLabel
        }
        if let rtt = client.rttMs {
            return "\(rtt) ms"
        }
        return L10n.tr("已连接", "Connected", language: lang)
    }

    // MARK: - Whisper-Quiet Hinge Strip (Zero Floating Clutter on Top Mac Display!)

    private var hingeStrip: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.08))
                .frame(height: 0.5)

            HStack(spacing: 8) {
                // Status dot + RTT -> toggles quiet Telemetry HUD
                Button {
                    HapticFeedback.selection()
                    onToggleTelemetryHUD()
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 7, height: 7)
                        Text(verbatim: compactStatusLabel)
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(
                        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                        in: Capsule()
                    )
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("连接状态与性能详情", "Connection & Performance", language: lang))

                // Native iOS keyboard / IME trigger
                Button {
                    HapticFeedback.light()
                    onOpenNativeKeyboard()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "character.cursor.ibeam")
                            .font(.system(size: 11, weight: .semibold))
                        Text(L10n.tr("输入", "Text", language: lang))
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(
                        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                        in: Capsule()
                    )
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                // Keyboard-free direct Voice-to-Text trigger
                Button {
                    onToggleVoiceDictation()
                } label: {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isVoiceListening ? Color.red : Color.secondary)
                        .symbolEffect(.pulse, isActive: isVoiceListening)
                        .frame(width: 34, height: 24)
                        .background(
                            isVoiceListening
                                ? Color.red.opacity(0.16)
                                : (isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)),
                            in: Capsule()
                        )
                        .frame(minWidth: 36, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isVoiceListening
                                    ? L10n.tr("完成语音输入并填入", "Finish Voice Input & Insert", language: lang)
                                    : L10n.tr("语音转文字", "Voice to Text", language: lang))

                Spacer()

                // 1-tap instant audio mute toggle (clear high-contrast semantic cue when muted)
                Button {
                    HapticFeedback.selection()
                    client.toggleAudioMute()
                } label: {
                    Image(systemName: client.isAudioMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(client.isAudioMuted ? Color.red.opacity(0.85) : Color.secondary)
                        .frame(width: 34, height: 24)
                        .background(
                            isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                            in: Capsule()
                        )
                        .frame(minWidth: 36, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(client.isAudioMuted
                                    ? L10n.tr("取消静音", "Unmute Audio", language: lang)
                                    : L10n.tr("静音", "Mute Audio", language: lang))

                // MacBook Deck keyboard show/hide toggle (distinct from `输入` system IME trigger; persisted across folds & reconnects)
                Button {
                    HapticFeedback.selection()
                    withAnimation(.snappy(duration: 0.24)) {
                        hostStore.preferences.hoverKeyboardCollapsed.toggle()
                    }
                } label: {
                    Image(systemName: isKeyboardVisible ? "keyboard.chevron.compact.down" : "rectangle.bottomhalf.inset.filled")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 24)
                        .background(
                            isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                            in: Capsule()
                        )
                        .frame(minWidth: 36, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isKeyboardVisible
                                    ? L10n.tr("隐藏键盘", "Hide Keyboard", language: lang)
                                    : L10n.tr("显示键盘", "Show Keyboard", language: lang))

                // More (`···` Control Center)
                Button {
                    HapticFeedback.light()
                    onOpenControlSheet()
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 24)
                        .background(
                            isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                            in: Capsule()
                        )
                        .frame(minWidth: 36, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("更多控制", "More Controls", language: lang))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 1)
            .background(hingeColor)

            Rectangle()
                .fill(isDark ? Color.black.opacity(0.75) : Color.black.opacity(0.10))
                .frame(height: 0.75)
        }
    }

    // MARK: - Authentic MacBook Bottom Deck (Natural-Proportion 5-Row ANSI Keyboard + Centered Force Touch Trackpad)

    private var macBookBottomDeck: some View {
        GeometryReader { geo in
            let topPad: CGFloat = 7
            let bottomPad: CGFloat = max(geo.safeAreaInsets.bottom, 16)
            let spacing: CGFloat = 8
            let availH = max(geo.size.height - topPad - bottomPad, 120)

            // Clamp 5-row keyboard height so keycaps ALWAYS stay in natural MacBook proportions (30...38pt/row, never stretched!).
            let maxNaturalKeyboardH: CGFloat = 5 * 38.0 + 4 * 3.5 + 9.0
            let minNaturalKeyboardH: CGFloat = 5 * 28.0 + 4 * 3.5 + 9.0
            let idealKeyboardH = min(max((availH - spacing) * 0.58, minNaturalKeyboardH), maxNaturalKeyboardH)
            let keyboardH = min(idealKeyboardH, max(availH - spacing - 76, 120))
            let trackpadH = isKeyboardVisible ? max(availH - spacing - keyboardH, 68) : availH
            let trackpadW = isKeyboardVisible
                ? min(geo.size.width * 0.58, 340)
                : max(geo.size.width - 16, 120)

            VStack(spacing: isKeyboardVisible ? spacing : 0) {
                if isKeyboardVisible {
                    MacBookANSIKeyboard(
                        stickyModifiers: $stickyModifiers,
                        fnLayerActive: $fnLayerActive,
                        capsLockActive: $capsLockActive,
                        onSendKeyCombo: { key, code, extra in
                            sendKeyWithSticky(key: key, code: code, extraModifiers: extra)
                        },
                        onToggleCapsLock: {
                            // Pure local Shift-Lock so letter case never cancels macOS CapsLock or leaves Mac stuck in CapsLock after disconnect.
                            capsLockActive.toggle()
                        }
                    )
                    .frame(height: keyboardH)
                    .padding(.horizontal, 7)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                HStack(spacing: 0) {
                    if isKeyboardVisible {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    ForceTouchTrackpadView(client: client, hostStore: hostStore, isDark: isDark)
                        .frame(width: trackpadW, height: trackpadH)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(trackpadStrokeColor, lineWidth: 0.75)
                        )
                        .shadow(color: .black.opacity(isDark ? 0.45 : 0.08), radius: 4, y: 1)
                    if isKeyboardVisible {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(height: trackpadH)
                .padding(.horizontal, 8)
            }
            .padding(.top, topPad)
            .padding(.bottom, bottomPad)
            .animation(.snappy(duration: 0.24), value: isKeyboardVisible)
        }
    }

    // MARK: - Helpers

    private func sendKeyWithSticky(key: String, code: String, extraModifiers: [String]) {
        let merged = Array(stickyModifiers.union(extraModifiers))
        client.sendKeyCombo(key: key, code: code, modifiers: merged)
        if !stickyModifiers.isEmpty {
            stickyModifiers.removeAll()
        }
    }
}

// MARK: - Authentic 5-Row Real Apple MacBook ANSI Keyboard

private struct MacKeySpec: Identifiable {
    enum Kind {
        case letter
        case symbol
        case modifier(String)
        case fnToggle
        case capsLock
        case action
        case space
        case halfBottomArrow
        case stackedUpDownArrows
    }

    let id: String
    let label: String
    let shiftLabel: String?
    let fnLabel: String?
    let key: String
    let code: String
    let fnKey: String?
    let fnCode: String?
    let kind: Kind
    let weight: CGFloat
    let accessibilityLabel: String

    init(
        id: String? = nil,
        label: String,
        shiftLabel: String? = nil,
        fnLabel: String? = nil,
        key: String,
        code: String,
        fnKey: String? = nil,
        fnCode: String? = nil,
        kind: Kind = .letter,
        weight: CGFloat = 1.0,
        accessibilityLabel: String? = nil
    ) {
        self.id = id ?? "\(code)-\(label)"
        self.label = label
        self.shiftLabel = shiftLabel
        self.fnLabel = fnLabel
        self.key = key
        self.code = code
        self.fnKey = fnKey
        self.fnCode = fnCode
        self.kind = kind
        self.weight = weight
        self.accessibilityLabel = accessibilityLabel ?? label
    }
}

private struct MacBookANSIKeyboard: View {
    @Binding var stickyModifiers: Set<String>
    @Binding var fnLayerActive: Bool
    @Binding var capsLockActive: Bool
    let onSendKeyCombo: (String, String, [String]) -> Void
    let onToggleCapsLock: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var isDark: Bool { colorScheme == .dark }

    private static let rows: [[MacKeySpec]] = [
        // Row 1 (15 keys — Authentic MacBook Number Row + esc, flips to F1–F12 + ⌦ when fn active)
        [
            MacKeySpec(label: "esc", key: "Escape", code: "Escape", kind: .action, weight: 1.15, accessibilityLabel: "Escape"),
            MacKeySpec(label: "`", shiftLabel: "~", fnLabel: "F1", key: "`", code: "Backquote", fnKey: "F1", fnCode: "F1", kind: .symbol),
            MacKeySpec(label: "1", shiftLabel: "!", fnLabel: "F2", key: "1", code: "Digit1", fnKey: "F2", fnCode: "F2", kind: .symbol),
            MacKeySpec(label: "2", shiftLabel: "@", fnLabel: "F3", key: "2", code: "Digit2", fnKey: "F3", fnCode: "F3", kind: .symbol),
            MacKeySpec(label: "3", shiftLabel: "#", fnLabel: "F4", key: "3", code: "Digit3", fnKey: "F4", fnCode: "F4", kind: .symbol),
            MacKeySpec(label: "4", shiftLabel: "$", fnLabel: "F5", key: "4", code: "Digit4", fnKey: "F5", fnCode: "F5", kind: .symbol),
            MacKeySpec(label: "5", shiftLabel: "%", fnLabel: "F6", key: "5", code: "Digit5", fnKey: "F6", fnCode: "F6", kind: .symbol),
            MacKeySpec(label: "6", shiftLabel: "^", fnLabel: "F7", key: "6", code: "Digit6", fnKey: "F7", fnCode: "F7", kind: .symbol),
            MacKeySpec(label: "7", shiftLabel: "&", fnLabel: "F8", key: "7", code: "Digit7", fnKey: "F8", fnCode: "F8", kind: .symbol),
            MacKeySpec(label: "8", shiftLabel: "*", fnLabel: "F9", key: "8", code: "Digit8", fnKey: "F9", fnCode: "F9", kind: .symbol),
            MacKeySpec(label: "9", shiftLabel: "(", fnLabel: "F10", key: "9", code: "Digit9", fnKey: "F10", fnCode: "F10", kind: .symbol),
            MacKeySpec(label: "0", shiftLabel: ")", fnLabel: "F11", key: "0", code: "Digit0", fnKey: "F11", fnCode: "F11", kind: .symbol),
            MacKeySpec(label: "-", shiftLabel: "_", fnLabel: "F12", key: "-", code: "Minus", fnKey: "F12", fnCode: "F12", kind: .symbol),
            MacKeySpec(label: "=", shiftLabel: "+", key: "=", code: "Equal", kind: .symbol),
            MacKeySpec(label: "⌫", fnLabel: "⌦", key: "Backspace", code: "Backspace", fnKey: "Delete", fnCode: "Delete", kind: .action, weight: 1.55, accessibilityLabel: "Delete"),
        ],
        // Row 2 (14 keys — Exact MacBook QWERTY)
        [
            MacKeySpec(label: "⇥", key: "Tab", code: "Tab", kind: .action, weight: 1.5, accessibilityLabel: "Tab"),
            MacKeySpec(label: "q", shiftLabel: "Q", key: "q", code: "KeyQ"),
            MacKeySpec(label: "w", shiftLabel: "W", key: "w", code: "KeyW"),
            MacKeySpec(label: "e", shiftLabel: "E", key: "e", code: "KeyE"),
            MacKeySpec(label: "r", shiftLabel: "R", key: "r", code: "KeyR"),
            MacKeySpec(label: "t", shiftLabel: "T", key: "t", code: "KeyT"),
            MacKeySpec(label: "y", shiftLabel: "Y", key: "y", code: "KeyY"),
            MacKeySpec(label: "u", shiftLabel: "U", key: "u", code: "KeyU"),
            MacKeySpec(label: "i", shiftLabel: "I", key: "i", code: "KeyI"),
            MacKeySpec(label: "o", shiftLabel: "O", key: "o", code: "KeyO"),
            MacKeySpec(label: "p", shiftLabel: "P", key: "p", code: "KeyP"),
            MacKeySpec(label: "[", shiftLabel: "{", key: "[", code: "BracketLeft", kind: .symbol),
            MacKeySpec(label: "]", shiftLabel: "}", key: "]", code: "BracketRight", kind: .symbol),
            MacKeySpec(label: "\\", shiftLabel: "|", key: "\\", code: "Backslash", kind: .symbol, weight: 1.15),
        ],
        // Row 3 (13 keys — Exact MacBook ASDF + CapsLock + Return)
        [
            MacKeySpec(label: "⇪", key: "CapsLock", code: "CapsLock", kind: .capsLock, weight: 1.75, accessibilityLabel: "Caps Lock"),
            MacKeySpec(label: "a", shiftLabel: "A", key: "a", code: "KeyA"),
            MacKeySpec(label: "s", shiftLabel: "S", key: "s", code: "KeyS"),
            MacKeySpec(label: "d", shiftLabel: "D", key: "d", code: "KeyD"),
            MacKeySpec(label: "f", shiftLabel: "F", key: "f", code: "KeyF"),
            MacKeySpec(label: "g", shiftLabel: "G", key: "g", code: "KeyG"),
            MacKeySpec(label: "h", shiftLabel: "H", key: "h", code: "KeyH"),
            MacKeySpec(label: "j", shiftLabel: "J", key: "j", code: "KeyJ"),
            MacKeySpec(label: "k", shiftLabel: "K", key: "k", code: "KeyK"),
            MacKeySpec(label: "l", shiftLabel: "L", key: "l", code: "KeyL"),
            MacKeySpec(label: ";", shiftLabel: ":", key: ";", code: "Semicolon", kind: .symbol),
            MacKeySpec(label: "'", shiftLabel: "\"", key: "'", code: "Quote", kind: .symbol),
            MacKeySpec(label: "↵", key: "Enter", code: "Enter", kind: .action, weight: 1.9, accessibilityLabel: "Return"),
        ],
        // Row 4 (12 keys — Exact MacBook ZXCV + Dual Shift)
        [
            MacKeySpec(id: "ShiftLeft", label: "⇧", key: "Shift", code: "ShiftLeft", kind: .modifier("shift"), weight: 2.25, accessibilityLabel: "Shift"),
            MacKeySpec(label: "z", shiftLabel: "Z", key: "z", code: "KeyZ"),
            MacKeySpec(label: "x", shiftLabel: "X", key: "x", code: "KeyX"),
            MacKeySpec(label: "c", shiftLabel: "C", key: "c", code: "KeyC"),
            MacKeySpec(label: "v", shiftLabel: "V", key: "v", code: "KeyV"),
            MacKeySpec(label: "b", shiftLabel: "B", key: "b", code: "KeyB"),
            MacKeySpec(label: "n", shiftLabel: "N", key: "n", code: "KeyN"),
            MacKeySpec(label: "m", shiftLabel: "M", key: "m", code: "KeyM"),
            MacKeySpec(label: ",", shiftLabel: "<", key: ",", code: "Comma", kind: .symbol),
            MacKeySpec(label: ".", shiftLabel: ">", key: ".", code: "Period", kind: .symbol),
            MacKeySpec(label: "/", shiftLabel: "?", key: "/", code: "Slash", kind: .symbol),
            MacKeySpec(id: "ShiftRight", label: "⇧", key: "Shift", code: "ShiftRight", kind: .modifier("shift"), weight: 2.25, accessibilityLabel: "Right Shift"),
        ],
        // Row 5 (10 slots — Exact MacBook Bottom Row: fn | ⌃ | ⌥ | ⌘ | Space | ⌘ | ⌥ | ← | ↑/↓ | →)
        [
            MacKeySpec(label: "fn", key: "Fn", code: "Fn", kind: .fnToggle, weight: 1.05, accessibilityLabel: "Function"),
            MacKeySpec(id: "ControlLeft", label: "⌃", key: "Control", code: "ControlLeft", kind: .modifier("ctrl"), weight: 1.05, accessibilityLabel: "Control"),
            MacKeySpec(id: "AltLeft", label: "⌥", key: "Alt", code: "AltLeft", kind: .modifier("opt"), weight: 1.05, accessibilityLabel: "Option"),
            MacKeySpec(id: "MetaLeft", label: "⌘", key: "Meta", code: "MetaLeft", kind: .modifier("cmd"), weight: 1.3, accessibilityLabel: "Command"),
            MacKeySpec(label: "Space", key: " ", code: "Space", kind: .space, weight: 5.2, accessibilityLabel: "Space"),
            MacKeySpec(id: "MetaRight", label: "⌘", key: "Meta", code: "MetaRight", kind: .modifier("cmd"), weight: 1.3, accessibilityLabel: "Right Command"),
            MacKeySpec(id: "AltRight", label: "⌥", key: "Alt", code: "AltRight", kind: .modifier("opt"), weight: 1.05, accessibilityLabel: "Right Option"),
            MacKeySpec(label: "←", key: "ArrowLeft", code: "ArrowLeft", kind: .halfBottomArrow, weight: 0.98, accessibilityLabel: "Left Arrow"),
            MacKeySpec(id: "ArrowsUpDown", label: "↑↓", key: "ArrowUp", code: "ArrowUp", kind: .stackedUpDownArrows, weight: 0.98, accessibilityLabel: "Up and Down Arrows"),
            MacKeySpec(label: "→", key: "ArrowRight", code: "ArrowRight", kind: .halfBottomArrow, weight: 0.98, accessibilityLabel: "Right Arrow"),
        ],
    ]

    var body: some View {
        GeometryReader { geo in
            let rowSpacing: CGFloat = 3.5
            let keySpacing: CGFloat = 3.5
            let pad: CGFloat = 4.5
            let innerW = max(geo.size.width - pad * 2, 100)
            let innerH = max(geo.size.height - pad * 2 - rowSpacing * 4, 100)
            let rowH = innerH / 5.0

            VStack(spacing: rowSpacing) {
                ForEach(0..<Self.rows.count, id: \.self) { rowIdx in
                    let row = Self.rows[rowIdx]
                    let totalWeight = row.reduce(CGFloat(0)) { $0 + $1.weight }
                    let availableW = max(innerW - keySpacing * CGFloat(row.count - 1), 60)

                    HStack(spacing: keySpacing) {
                        ForEach(row) { spec in
                            let keyW = availableW * (spec.weight / totalWeight)
                            keyView(for: spec, width: keyW, rowHeight: rowH)
                        }
                    }
                }
            }
            .padding(pad)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isDark ? Color(red: 0.036, green: 0.039, blue: 0.048) : Color(red: 0.815, green: 0.825, blue: 0.852))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.08), lineWidth: 0.75)
                    )
            )
        }
    }

    @ViewBuilder
    private func keyView(for spec: MacKeySpec, width: CGFloat, rowHeight: CGFloat) -> some View {
        let halfH = max((rowHeight - 2) * 0.5, 11)
        switch spec.kind {
        case .halfBottomArrow:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                MacKeycapButton(
                    title: spec.label,
                    secondaryTopLabel: nil,
                    hasLED: false,
                    isActive: false,
                    isFunctionKey: true,
                    isSpaceKey: false,
                    compactFont: true,
                    supportsRepeat: true
                ) { isRepeat in
                    handleKeyTap(spec, haptic: !isRepeat)
                }
                .frame(width: width, height: halfH)
            }
            .frame(width: width, height: rowHeight)
            .contentShape(Rectangle())
            .accessibilityLabel(spec.accessibilityLabel)

        case .stackedUpDownArrows:
            VStack(spacing: 2) {
                MacKeycapButton(
                    title: "↑",
                    secondaryTopLabel: nil,
                    hasLED: false,
                    isActive: false,
                    isFunctionKey: true,
                    isSpaceKey: false,
                    compactFont: true,
                    supportsRepeat: true
                ) { isRepeat in
                    if !isRepeat { HapticFeedback.light() }
                    onSendKeyCombo("ArrowUp", "ArrowUp", [])
                }
                .frame(width: width, height: halfH)
                .accessibilityLabel("Up Arrow")

                MacKeycapButton(
                    title: "↓",
                    secondaryTopLabel: nil,
                    hasLED: false,
                    isActive: false,
                    isFunctionKey: true,
                    isSpaceKey: false,
                    compactFont: true,
                    supportsRepeat: true
                ) { isRepeat in
                    if !isRepeat { HapticFeedback.light() }
                    onSendKeyCombo("ArrowDown", "ArrowDown", [])
                }
                .frame(width: width, height: halfH)
                .accessibilityLabel("Down Arrow")
            }
            .frame(width: width, height: rowHeight)

        default:
            MacKeycapButton(
                title: primaryTitle(for: spec),
                secondaryTopLabel: secondaryLegend(for: spec),
                hasLED: hasStatusLED(spec),
                isActive: isKeyActive(spec),
                isFunctionKey: isFunctionKey(spec),
                isSpaceKey: isSpaceKey(spec),
                compactFont: fnLayerActive && spec.fnLabel != nil,
                supportsRepeat: spec.code == "Backspace"
            ) { isRepeat in
                handleKeyTap(spec, haptic: !isRepeat)
            }
            .frame(width: width, height: rowHeight)
            .accessibilityLabel(spec.accessibilityLabel)
        }
    }

    private func primaryTitle(for spec: MacKeySpec) -> String {
        if case .space = spec.kind { return "" }
        if fnLayerActive, let fn = spec.fnLabel {
            return fn
        }
        let shifted = stickyModifiers.contains("shift")
        switch spec.kind {
        case .letter:
            if shifted != capsLockActive, let upper = spec.shiftLabel {
                return upper
            }
            return spec.label
        case .symbol:
            if shifted, let symShift = spec.shiftLabel {
                return symShift
            }
            return spec.label
        default:
            return spec.label
        }
    }

    private func secondaryLegend(for spec: MacKeySpec) -> String? {
        guard !fnLayerActive, case .symbol = spec.kind, !stickyModifiers.contains("shift") else {
            return nil
        }
        return spec.shiftLabel
    }

    private func hasStatusLED(_ spec: MacKeySpec) -> Bool {
        switch spec.kind {
        case .modifier, .capsLock, .fnToggle: return true
        default: return false
        }
    }

    private func isKeyActive(_ spec: MacKeySpec) -> Bool {
        switch spec.kind {
        case .modifier(let mod): return stickyModifiers.contains(mod)
        case .fnToggle: return fnLayerActive
        case .capsLock: return capsLockActive
        default: return false
        }
    }

    private func isFunctionKey(_ spec: MacKeySpec) -> Bool {
        switch spec.kind {
        case .action, .modifier, .fnToggle, .capsLock, .halfBottomArrow, .stackedUpDownArrows: return true
        default: return fnLayerActive && spec.fnLabel != nil
        }
    }

    private func isSpaceKey(_ spec: MacKeySpec) -> Bool {
        if case .space = spec.kind { return true }
        return false
    }

    private func handleKeyTap(_ spec: MacKeySpec, haptic: Bool = true) {
        switch spec.kind {
        case .fnToggle:
            if haptic { HapticFeedback.selection() }
            fnLayerActive.toggle()
        case .capsLock:
            if haptic { HapticFeedback.selection() }
            onToggleCapsLock()
        case .modifier(let mod):
            if haptic { HapticFeedback.selection() }
            if stickyModifiers.contains(mod) {
                stickyModifiers.remove(mod)
            } else {
                stickyModifiers.insert(mod)
            }
        default:
            if haptic { HapticFeedback.light() }
            if fnLayerActive, let fnKey = spec.fnKey, let fnCode = spec.fnCode {
                onSendKeyCombo(fnKey, fnCode, [])
                fnLayerActive = false
            } else {
                var extra: [String] = []
                if case .letter = spec.kind, capsLockActive, !stickyModifiers.contains("shift") {
                    extra.append("shift")
                }
                onSendKeyCombo(spec.key, spec.code, extra)
            }
        }
    }
}

private struct MacKeycapButton: View {
    let title: String
    let secondaryTopLabel: String?
    let hasLED: Bool
    let isActive: Bool
    let isFunctionKey: Bool
    let isSpaceKey: Bool
    let compactFont: Bool
    var supportsRepeat: Bool = false
    let action: (Bool) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isRepeatingPress: Bool = false
    @State private var repeatTask: Task<Void, Never>?

    private var isDark: Bool { colorScheme == .dark }
    private var cornerRadius: CGFloat { compactFont ? 4.0 : 5.0 }

    var body: some View {
        if supportsRepeat {
            keyLabel
                .background(keycapBackground(isPressed: isRepeatingPress))
                .scaleEffect(isRepeatingPress ? 0.96 : 1.0)
                .animation(.easeOut(duration: 0.06), value: isRepeatingPress)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { _ in
                            guard !isRepeatingPress else { return }
                            isRepeatingPress = true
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
                        .onEnded { _ in
                            isRepeatingPress = false
                            repeatTask?.cancel()
                            repeatTask = nil
                        }
                )
                .onDisappear {
                    isRepeatingPress = false
                    repeatTask?.cancel()
                    repeatTask = nil
                }
        } else {
            Button {
                action(false)
            } label: {
                keyLabel
            }
            .buttonStyle(MacKeycapStyle(isActive: isActive, isFunctionKey: isFunctionKey, isDark: isDark, cornerRadius: cornerRadius))
        }
    }

    private var keyLabel: some View {
        ZStack {
            if !isSpaceKey {
                if let secondaryTopLabel {
                    VStack(spacing: -1) {
                        Text(secondaryTopLabel)
                            .font(.system(size: 7.5, weight: .regular, design: .rounded))
                            .foregroundStyle(isDark ? Color.white.opacity(0.42) : Color.secondary.opacity(0.75))
                            .lineLimit(1)
                        Text(title)
                            .font(.system(size: 12, weight: .regular, design: .rounded))
                            .foregroundStyle(isDark ? Color.white.opacity(0.92) : Color.primary)
                            .lineLimit(1)
                    }
                } else {
                    Text(title)
                        .font(.system(
                            size: compactFont ? 9.5 : (isFunctionKey ? 10.5 : 13.5),
                            weight: isFunctionKey ? .medium : .regular,
                            design: .rounded
                        ))
                        .foregroundStyle(isDark ? (isActive ? Color.white : Color.white.opacity(0.92)) : Color.primary)
                        .minimumScaleFactor(0.65)
                        .lineLimit(1)
                }
            }

            if hasLED {
                VStack {
                    HStack {
                        Circle()
                            .fill(isActive ? Color(red: 0.188, green: 0.82, blue: 0.345) : (isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)))
                            .frame(width: 4, height: 4)
                            .shadow(color: isActive ? Color(red: 0.188, green: 0.82, blue: 0.345).opacity(0.8) : .clear, radius: 3)
                        Spacer()
                    }
                    Spacer()
                }
                .padding(3.5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func keycapBackground(isPressed: Bool) -> some View {
        let baseFill: Color = {
            if isDark {
                return isActive
                    ? Color(red: 0.17, green: 0.20, blue: 0.24)
                    : (isFunctionKey ? Color(red: 0.115, green: 0.122, blue: 0.142) : Color(red: 0.145, green: 0.153, blue: 0.176))
            } else {
                return isActive
                    ? Color(red: 0.88, green: 0.94, blue: 0.90)
                    : (isFunctionKey ? Color(red: 0.945, green: 0.953, blue: 0.968) : Color.white)
            }
        }()
        let fill: Color = isPressed
            ? (isDark ? Color(red: 0.25, green: 0.27, blue: 0.32) : Color(red: 0.84, green: 0.855, blue: 0.885))
            : baseFill
        return RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(fill)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        isActive
                            ? Color(red: 0.188, green: 0.82, blue: 0.345).opacity(0.55)
                            : (isDark
                               ? Color.white.opacity(isPressed ? 0.18 : 0.085)
                               : Color.black.opacity(isPressed ? 0.14 : 0.08)),
                        lineWidth: 0.6
                    )
            )
            .shadow(color: .black.opacity(isPressed ? 0.06 : (isDark ? 0.48 : 0.14)), radius: 0.8, y: isPressed ? 0 : 1.0)
    }
}

private struct MacKeycapStyle: ButtonStyle {
    let isActive: Bool
    let isFunctionKey: Bool
    let isDark: Bool
    let cornerRadius: CGFloat

    private var baseFill: Color {
        if isDark {
            return isActive
                ? Color(red: 0.17, green: 0.20, blue: 0.24)
                : (isFunctionKey ? Color(red: 0.115, green: 0.122, blue: 0.142) : Color(red: 0.145, green: 0.153, blue: 0.176))
        } else {
            return isActive
                ? Color(red: 0.88, green: 0.94, blue: 0.90)
                : (isFunctionKey ? Color(red: 0.945, green: 0.953, blue: 0.968) : Color.white)
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = configuration.isPressed
            ? (isDark ? Color(red: 0.25, green: 0.27, blue: 0.32) : Color(red: 0.84, green: 0.855, blue: 0.885))
            : baseFill

        configuration.label
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(
                                isActive
                                    ? Color(red: 0.188, green: 0.82, blue: 0.345).opacity(0.55)
                                    : (isDark
                                       ? Color.white.opacity(configuration.isPressed ? 0.18 : 0.085)
                                       : Color.black.opacity(configuration.isPressed ? 0.14 : 0.08)),
                                lineWidth: 0.6
                            )
                    )
                    .shadow(color: .black.opacity(configuration.isPressed ? 0.06 : (isDark ? 0.48 : 0.14)), radius: 0.8, y: configuration.isPressed ? 0 : 1.0)
            )
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.06), value: configuration.isPressed)
    }
}

// MARK: - Force Touch Glass Trackpad (`UIViewController` + `MacGestureEngine` + Fingertip Sheen + 120Hz Inertia)

struct ForceTouchTrackpadView: UIViewControllerRepresentable {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    var isDark: Bool

    func makeUIViewController(context: Context) -> ForceTouchTrackpadViewController {
        let vc = ForceTouchTrackpadViewController(client: client)
        vc.trackpadView.syncPreferences(hostStore.preferences)
        vc.trackpadView.applyTheme(isDark: isDark)
        return vc
    }

    func updateUIViewController(_ uiViewController: ForceTouchTrackpadViewController, context: Context) {
        uiViewController.trackpadView.syncPreferences(hostStore.preferences)
        uiViewController.trackpadView.syncCursor(client.cursorState)
        uiViewController.trackpadView.applyTheme(isDark: isDark)
    }

    static func dismantleUIViewController(_ uiViewController: ForceTouchTrackpadViewController, coordinator: ()) {
        uiViewController.trackpadView.stopMomentumDisplayLink()
    }
}

@MainActor
final class ForceTouchTrackpadViewController: UIViewController {
    let trackpadView: ForceTouchTrackpadSurface

    init(client: RemoteClient) {
        self.trackpadView = ForceTouchTrackpadSurface(client: client)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // Completely disables iOS's 3-finger Undo/Copy/Paste HUD over the Force Touch trackpad!
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    override func loadView() {
        view = trackpadView
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        trackpadView.stopMomentumDisplayLink()
    }
}

@MainActor
final class ForceTouchTrackpadSurface: UIView {
    private let client: RemoteClient
    private let gestureEngine = MacGestureEngine()

    private let sheenLayer = CAGradientLayer()
    private var momentumDisplayLink: CADisplayLink?
    private var lastDisplayLinkTimestamp: CFTimeInterval = 0

    init(client: RemoteClient) {
        self.client = client
        super.init(frame: .zero)

        isMultipleTouchEnabled = true
        clipsToBounds = true
        setupSheen()
        applyTheme(isDark: true)
        syncPreferences(client.hostStore.preferences)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    private func setupSheen() {
        sheenLayer.type = .radial
        sheenLayer.locations = [0.0, 0.45, 1.0]
        sheenLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        sheenLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        sheenLayer.bounds = CGRect(x: 0, y: 0, width: 150, height: 150)
        sheenLayer.opacity = 0
        layer.addSublayer(sheenLayer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gestureEngine.surfaceSize = bounds.size
    }

    func applyTheme(isDark: Bool) {
        backgroundColor = isDark
            ? UIColor(red: 0.095, green: 0.102, blue: 0.122, alpha: 1.0)
            : UIColor(red: 0.955, green: 0.960, blue: 0.972, alpha: 1.0)
        sheenLayer.colors = isDark
            ? [
                UIColor.white.withAlphaComponent(0.14).cgColor,
                UIColor.white.withAlphaComponent(0.04).cgColor,
                UIColor.clear.cgColor
            ]
            : [
                UIColor.black.withAlphaComponent(0.07).cgColor,
                UIColor.black.withAlphaComponent(0.02).cgColor,
                UIColor.clear.cgColor
            ]
    }

    func syncPreferences(_ prefs: UserPreferences) {
        gestureEngine.applyPreferences(prefs)
        HapticFeedback.isEnabled = prefs.hapticsEnabled
    }

    func syncCursor(_ state: CursorState) {
        gestureEngine.syncRemoteCursor(nx: state.x, ny: state.y)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        syncPreferences(client.hostStore.preferences)
        HapticFeedback.prepare()
        gestureEngine.syncRemoteCursor(nx: client.cursorState.x, ny: client.cursorState.y)
        let samples = makeSamples(from: touches)
        updateSheen(at: centroid(of: event?.allTouches ?? touches), visible: true)
        dispatch(gestureEngine.touchesBegan(samples))
        updateMomentumDisplayLink()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let samples = makeSamples(from: touches)
        updateSheen(at: centroid(of: event?.allTouches ?? touches), visible: true)
        dispatch(gestureEngine.touchesMoved(samples))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let samples = makeSamples(from: touches)
        let remaining = (event?.allTouches ?? []).filter { $0.phase != .ended && $0.phase != .cancelled }
        if remaining.isEmpty {
            updateSheen(at: nil, visible: false)
        }
        dispatch(gestureEngine.touchesEnded(samples))
        updateMomentumDisplayLink()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let samples = makeSamples(from: touches)
        updateSheen(at: nil, visible: false)
        dispatch(gestureEngine.touchesCancelled(samples))
        updateMomentumDisplayLink()
    }

    private func makeSamples(from touches: Set<UITouch>) -> [TouchSample] {
        touches.map { touch in
            TouchSample(
                id: ObjectIdentifier(touch).hashValue,
                location: touch.location(in: self),
                timestamp: touch.timestamp
            )
        }
    }

    private func centroid(of touches: Set<UITouch>) -> CGPoint? {
        let active = touches.filter { $0.phase != .ended && $0.phase != .cancelled }
        guard !active.isEmpty else { return nil }
        var sx: CGFloat = 0
        var sy: CGFloat = 0
        for t in active {
            let loc = t.location(in: self)
            sx += loc.x
            sy += loc.y
        }
        return CGPoint(x: sx / CGFloat(active.count), y: sy / CGFloat(active.count))
    }

    private func updateSheen(at point: CGPoint?, visible: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let point {
            sheenLayer.position = point
        }
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setAnimationDuration(visible ? 0.08 : 0.22)
        sheenLayer.opacity = visible ? 1.0 : 0.0
        CATransaction.commit()
    }

    private func dispatch(_ actions: [GestureAction]) {
        for action in actions {
            client.dispatchGestureAction(action)
        }
    }

    func stopMomentumDisplayLink() {
        momentumDisplayLink?.invalidate()
        momentumDisplayLink = nil
    }

    private func updateMomentumDisplayLink() {
        if gestureEngine.isMomentumActive {
            if momentumDisplayLink == nil {
                lastDisplayLinkTimestamp = CACurrentMediaTime()
                let link = CADisplayLink(target: self, selector: #selector(handleMomentumTick(_:)))
                link.add(to: .main, forMode: .common)
                momentumDisplayLink = link
            }
        } else {
            stopMomentumDisplayLink()
        }
    }

    @objc private func handleMomentumTick(_ link: CADisplayLink) {
        let dt = link.timestamp - lastDisplayLinkTimestamp
        lastDisplayLinkTimestamp = link.timestamp
        let actions = gestureEngine.tickMomentum(dt: min(max(dt, 0.004), 0.05))
        dispatch(actions)
        if !gestureEngine.isMomentumActive {
            stopMomentumDisplayLink()
        }
    }
}
