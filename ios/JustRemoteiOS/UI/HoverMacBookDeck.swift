import QuartzCore
import SwiftUI
import UIKit

// MARK: - Pure Apple MacBook Pro Hover Deck (Matte-Black OLED Touch Bar + Real 5-Row ANSI Keyboard + Force Touch Trackpad)

struct HoverMacBookDeck: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    var isVoiceListening: Bool = false
    var isSystemKeyboardActive: Bool = false
    let onToggleNativeKeyboard: () -> Void
    let onToggleVoiceDictation: () -> Void
    let onPasteFromPhone: () -> Void
    let onSendFile: () -> Void
    let onMissionControl: () -> Void
    let onOpenControlSheet: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var stickyModifiers: Set<String> = []
    @State private var fnLayerActive: Bool = false
    @State private var capsLockActive: Bool = false

    private var isDark: Bool { colorScheme == .dark }
    private var lang: AppLanguage { hostStore.preferences.language }
    private var isKeyboardVisible: Bool { !hostStore.preferences.hoverKeyboardCollapsed }

    private var deckBackground: LinearGradient {
        let tones: [Double] = isDark ? [0.18, 0.28, 0.21, 0.16] : [0.70, 0.90, 0.81, 0.73]
        return LinearGradient(
            colors: tones.map { Color(red: $0, green: $0 + 0.01, blue: $0 + 0.025) },
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            // Subtle MacBook hinge crease shadow along the top edge
            Rectangle()
                .fill(.black.opacity(0.85))
                .frame(height: 0.5)
                .shadow(color: .black, radius: 1.5, y: 1)

            macBookBottomDeck
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(deckBackground)
    }

    // MARK: - Authentic MacBook Pro Matte-Black OLED Touch Bar (Physical `esc` + OLED Strip + Control Strip; `fn` -> F1–F12)

    private var touchBarStrip: some View {
        HStack(spacing: 6) {
            // Separated physical `esc` key aligned above Row 1's backtick (`~`), matching MacBook Pro Touch Bar geometry
            MacKeycapButton(
                title: "esc",
                secondaryTopLabel: nil,
                isActive: false,
                isFunctionKey: true,
                isSpaceKey: false,
                compactFont: true
            ) { _ in
                HapticFeedback.light()
                sendKeyWithSticky(key: "Escape", code: "Escape", extraModifiers: [])
            }
            .frame(width: 44, height: 26)
            .accessibilityLabel("Escape")

            // Recessed matte-black OLED Touch Bar strip
            Group {
                if fnLayerActive {
                    HStack(spacing: 2) {
                        ForEach(1...12, id: \.self) { index in
                            let keyName = "F\(index)"
                            Button {
                                HapticFeedback.light()
                                sendKeyWithSticky(key: keyName, code: keyName, extraModifiers: [])
                                fnLayerActive = false
                            } label: {
                                Text(verbatim: keyName)
                                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(Color(white: 0.21), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                } else {
                    HStack(spacing: 5) {
                        // Left Input Group: Native System IME + Direct Voice-to-Text
                        touchBarPill(
                            title: L10n.tr("输入", "IME", language: lang),
                            systemImage: "character.cursor.ibeam",
                            fill: isSystemKeyboardActive ? Color.accentColor : Color(white: 0.22),
                            accessibilityLabel: L10n.tr("系统输入法", "System Keyboard", language: lang)
                        ) {
                            HapticFeedback.light()
                            onToggleNativeKeyboard()
                        }

                        Button {
                            onToggleVoiceDictation()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "mic.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .symbolEffect(.pulse, isActive: isVoiceListening)
                                Text(L10n.tr("语音", "Voice", language: lang))
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(.white.opacity(0.95))
                            .padding(.horizontal, 9)
                            .frame(maxHeight: .infinity)
                            .background(
                                isVoiceListening ? Color.red.opacity(0.88) : Color(white: 0.22),
                                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isVoiceListening
                                            ? L10n.tr("完成语音输入并填入", "Finish Voice Input & Insert", language: lang)
                                            : L10n.tr("语音转文字", "Voice to Text", language: lang))

                        Spacer(minLength: 2)

                        // Pixel-art Cream British Shorthair divider between Input group and Action group
                        TouchBarPixelPet(species: .creamBritishShorthair)

                        Spacer(minLength: 2)

                        // Center Touch Bar Quick Actions (high-frequency phone-to-Mac & macOS desktop actions not on a single ANSI key)
                        touchBarPill(
                            title: L10n.tr("粘贴", "Paste", language: lang),
                            systemImage: "doc.on.clipboard",
                            accessibilityLabel: L10n.tr("粘贴到 Mac", "Paste to Mac", language: lang)
                        ) {
                            onPasteFromPhone()
                        }

                        touchBarPill(
                            title: L10n.tr("文件", "File", language: lang),
                            systemImage: "arrow.up.doc",
                            accessibilityLabel: L10n.tr("发送文件到 Mac", "Send File to Mac", language: lang)
                        ) {
                            onSendFile()
                        }

                        touchBarPill(
                            title: L10n.tr("调度", "Spaces", language: lang),
                            systemImage: "rectangle.3.group",
                            accessibilityLabel: L10n.tr("调度中心", "Mission Control", language: lang)
                        ) {
                            onMissionControl()
                        }

                        Spacer(minLength: 2)

                        // Pixel-art Border Collie divider between Action group and Control Strip
                        TouchBarPixelPet(species: .borderCollie)

                        Spacer(minLength: 2)

                        Button {
                            HapticFeedback.selection()
                            client.toggleAudioMute()
                        } label: {
                            Image(systemName: client.isAudioMuted ? "speaker.slash" : "speaker.wave.2.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(client.isAudioMuted ? Color.white.opacity(0.82) : Color.accentColor)
                                .frame(width: 30)
                                .frame(maxHeight: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(client.isAudioMuted
                                            ? L10n.tr("取消静音", "Unmute Audio", language: lang)
                                            : L10n.tr("静音", "Mute Audio", language: lang))

                        Button {
                            HapticFeedback.selection()
                            withAnimation(.snappy(duration: 0.24)) {
                                hostStore.preferences.hoverKeyboardCollapsed.toggle()
                            }
                        } label: {
                            Image(systemName: isKeyboardVisible ? "keyboard.chevron.compact.down" : "rectangle.bottomhalf.inset.filled")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.86))
                                .frame(width: 30)
                                .frame(maxHeight: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isKeyboardVisible
                                            ? L10n.tr("隐藏键盘", "Hide Keyboard", language: lang)
                                            : L10n.tr("显示键盘", "Show Keyboard", language: lang))

                        Button {
                            HapticFeedback.light()
                            onOpenControlSheet()
                        } label: {
                            Image(systemName: "gearshape")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.86))
                                .frame(width: 30)
                                .frame(maxHeight: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("设置", "Settings", language: lang))
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background {
                let bar = RoundedRectangle(cornerRadius: 6, style: .continuous)
                bar.fill(Color(white: 0.055).shadow(.inner(color: .black, radius: 1.5, y: 1)))
                    .overlay(bar.strokeBorder(.black.opacity(0.88), lineWidth: 0.75))
                    .shadow(color: .white.opacity(isDark ? 0.14 : 0.45), radius: 0.5, y: 0.7)
            }
        }
        .padding(.horizontal, 4.5)
        .padding(.vertical, 3)
        .background {
            let recess = RoundedRectangle(cornerRadius: 9, style: .continuous)
            recess.fill(Color(white: 0.065).shadow(.inner(color: .black, radius: 2, y: 1)))
                .overlay(recess.strokeBorder(.black.opacity(0.85), lineWidth: 0.75))
                .shadow(color: .white.opacity(isDark ? 0.16 : 0.48), radius: 0.5, y: 0.8)
        }
        .animation(.snappy(duration: 0.18), value: fnLayerActive)
    }

    private func touchBarPill(
        title: String,
        systemImage: String,
        fill: Color = Color(white: 0.22),
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(verbatim: title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.white.opacity(0.94))
            .padding(.horizontal, 9)
            .frame(maxHeight: .infinity)
            .background(fill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    // MARK: - Authentic MacBook Bottom Deck (OLED Touch Bar + Natural-Proportion 5-Row ANSI Keyboard + Force Touch Trackpad)

    private var macBookBottomDeck: some View {
        GeometryReader { geo in
            // Generous brushed-aluminum clearance below the physical Duo hinge crease (mirrors real MacBook Pro top bezel)
            let topPad: CGFloat = 18
            let bottomPad: CGFloat = max(geo.safeAreaInsets.bottom, 10)
            let touchBarH: CGFloat = 34
            let touchBarGap: CGFloat = 4.5
            let spacing: CGFloat = 7
            let availBelowBar = max(geo.size.height - topPad - bottomPad - touchBarH - touchBarGap, 110)

            // Clamp 5-row keyboard height so keycaps ALWAYS stay in natural MacBook proportions (28...38pt/row, never stretched!).
            let maxNaturalKeyboardH: CGFloat = 5 * 38.0 + 4 * 3.5 + 9.0
            let minNaturalKeyboardH: CGFloat = 5 * 28.0 + 4 * 3.5 + 9.0
            let idealKeyboardH = min(max((availBelowBar - spacing) * 0.58, minNaturalKeyboardH), maxNaturalKeyboardH)
            let keyboardH = min(idealKeyboardH, max(availBelowBar - spacing - 76, 120))
            let trackpadH = isKeyboardVisible ? max(availBelowBar - spacing - keyboardH, 68) : availBelowBar
            let trackpadW = isKeyboardVisible
                ? min(geo.size.width * 0.58, 340)
                : max(geo.size.width - 16, 120)

            VStack(spacing: 0) {
                touchBarStrip
                    .frame(height: touchBarH)
                    .padding(.horizontal, 7)

                Spacer().frame(height: touchBarGap)

                if isSystemKeyboardActive {
                    // System IME (Apple / WeChat / Sogou) occupies the lower half cleanly below the OLED Touch Bar —
                    // hiding the virtual MacBook keyboard prevents double-keyboard overlap or peeking keys.
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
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
                        let glass = RoundedRectangle(cornerRadius: 12, style: .continuous)
                        ForceTouchTrackpadView(client: client, hostStore: hostStore, isDark: isDark)
                            .frame(width: trackpadW, height: trackpadH)
                            .clipShape(glass)
                            .overlay {
                                glass.fill(.linearGradient(
                                    colors: [.white.opacity(0.09), .clear, .black.opacity(0.05)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing
                                ))
                                .overlay {
                                    glass.strokeBorder(.black.opacity(isDark ? 0.82 : 0.48), lineWidth: 0.85)
                                        .shadow(color: .white.opacity(isDark ? 0.3 : 0.8), radius: 0.4, y: 0.8)
                                }
                                .allowsHitTesting(false)
                            }
                        if isKeyboardVisible {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(height: trackpadH)
                    .padding(.horizontal, 8)
                }
                }
            }
            .padding(.top, topPad)
            .padding(.bottom, bottomPad)
            .animation(.snappy(duration: 0.24), value: isKeyboardVisible)
            .animation(.snappy(duration: 0.22), value: isSystemKeyboardActive)
        }
    }

    // MARK: - Helpers

    private func sendKeyWithSticky(key: String, code: String, extraModifiers: [String]) {
        let merged = Array(stickyModifiers.symmetricDifference(extraModifiers))
        client.sendKeyCombo(key: key, code: code, modifiers: merged)
        if !stickyModifiers.isEmpty {
            stickyModifiers.removeAll()
        }
    }
}

// MARK: - Touch Bar Pixel Pets (Cream British Shorthair & Border Collie Group Dividers)

private struct TouchBarPixelPet: View {
    enum Species {
        case creamBritishShorthair
        case borderCollie
    }

    let species: Species

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var altFrame: Bool = false
    @State private var happyBounce: Bool = false
    @State private var showHeart: Bool = false
    @State private var heartResetTask: Task<Void, Never>?

    private var activeGrid: [String] {
        switch species {
        case .creamBritishShorthair:
            return (altFrame || happyBounce) ? Self.catAlt : Self.catIdle
        case .borderCollie:
            return (altFrame || happyBounce) ? Self.collieAlt : Self.collieIdle
        }
    }

    var body: some View {
        Button {
            HapticFeedback.soft()
            heartResetTask?.cancel()
            withAnimation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.55)) {
                happyBounce = true
                showHeart = true
            }
            heartResetTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(260))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    happyBounce = false
                }
                try? await Task.sleep(for: .milliseconds(560))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                    showHeart = false
                }
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { context, size in
                    let grid = activeGrid
                    let rows = grid.count
                    let cols = grid.first?.count ?? 24
                    let px = min(size.width / CGFloat(cols), size.height / CGFloat(rows))
                    let originX = (size.width - px * CGFloat(cols)) * 0.5
                    let originY = size.height - px * CGFloat(rows)

                    for (r, row) in grid.enumerated() {
                        for (c, ch) in row.enumerated() {
                            guard let color = pixelColor(for: ch) else { continue }
                            let rect = CGRect(
                                x: originX + CGFloat(c) * px,
                                y: originY + CGFloat(r) * px,
                                width: px + 0.15,
                                height: px + 0.15
                            )
                            context.fill(Path(rect), with: .color(color))
                        }
                    }
                }
                .frame(width: 36, height: 24)
                .offset(y: happyBounce ? -2.2 : 0)

                if showHeart {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(Color(red: 0.98, green: 0.45, blue: 0.62))
                        .offset(x: 2, y: -1)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 40, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(species == .creamBritishShorthair ? "Cream British Shorthair" : "Border Collie")
        .task(id: reduceMotion) {
            guard !reduceMotion else {
                altFrame = false
                return
            }
            let initialDelayMs = species == .creamBritishShorthair ? 1400 : 2100
            try? await Task.sleep(for: .milliseconds(initialDelayMs))
            while !Task.isCancelled {
                altFrame = true
                try? await Task.sleep(for: .milliseconds(species == .creamBritishShorthair ? 240 : 420))
                guard !Task.isCancelled else { break }
                altFrame = false
                try? await Task.sleep(for: .milliseconds(species == .creamBritishShorthair ? 2800 : 1800))
            }
        }
        .onDisappear {
            heartResetTask?.cancel()
            heartResetTask = nil
        }
    }

    private func pixelColor(for ch: Character) -> Color? {
        switch species {
        case .creamBritishShorthair:
            switch ch {
            case "O": return Color(red: 0.776, green: 0.667, blue: 0.502) // Warm cream outline
            case "C": return Color(red: 0.965, green: 0.910, blue: 0.808) // Rich cream-ivory fur
            case "H": return Color(red: 1.000, green: 0.973, blue: 0.918) // Bright cream highlight
            case "W": return Color(red: 1.000, green: 0.992, blue: 0.973) // Fluffy white chest & paws
            case "P": return Color(red: 0.961, green: 0.596, blue: 0.682) // Pink inner ears & nose
            case "A": return Color(red: 0.863, green: 0.525, blue: 0.110) // Round amber British Shorthair eyes
            case "D": return Color(red: 0.165, green: 0.110, blue: 0.071) // Dark pupil / blink line
            default: return nil
            }
        case .borderCollie:
            switch ch {
            case "O": return Color(red: 0.329, green: 0.361, blue: 0.424) // Crisp charcoal silhouette rim on OLED
            case "B": return Color(red: 0.086, green: 0.098, blue: 0.125) // Deep black Border Collie coat
            case "G": return Color(red: 0.188, green: 0.212, blue: 0.259) // Soft charcoal coat sheen
            case "W": return Color(red: 0.973, green: 0.980, blue: 0.988) // Snow-white blaze, ruff, socks & tail tip
            case "P": return Color(red: 0.973, green: 0.518, blue: 0.643) // Happy pink tongue
            case "K": return Color(red: 0.039, green: 0.043, blue: 0.055) // Eye pupil
            case "E": return Color(red: 1.000, green: 0.973, blue: 0.878) // Bright eye catchlight
            case "N": return Color(red: 0.039, green: 0.043, blue: 0.055) // Nose tip
            default: return nil
            }
        }
    }

    // 24×16 visually verified pixel art — plump Cream British Shorthair with big amber eyes, pink ears/nose & curled tail
    private static let catIdle: [String] = [
        "........................",
        "..........OO.....OO.....",
        ".........OCHO...OCHO....",
        ".........OCPOOOOOCPO....",
        "...OO...OCCCCCCCCCCCO...",
        "..OCHO..OCDAWCCCDAWCO...",
        "..OCCO..OCDAACCCDAACO...",
        "..OCCO..OCCCCCPPCCCCO...",
        "..OCCO.OCCCWWWWWWCCCO...",
        "...OCOOCCCWWWWWWWWCCO...",
        "...OCCCCCCWWWWWWWWCCO...",
        "....OCCCCCCWWWWWWCCO....",
        "....OCCCCCCCWWWWCCO.....",
        ".....OCCCCCCCCCCCO......",
        "......OWWO...OWWO.......",
        ".......OO.....OO........",
    ]

    private static let catAlt: [String] = [
        "........................",
        "..........OO.....OO.....",
        ".........OCHO...OCHO....",
        ".........OCPOOOOOCPO....",
        "....OO..OCCCCCCCCCCCO...",
        "...OCHO.OCCCCCCCCCCCO...",
        "...OCCO.OCDDCCCCDDCCO...",
        "...OCCO.OCCCCCPPCCCCO...",
        "...OCCOOCCCWWWWWWCCCO...",
        "....OCOCCCWWWWWWWWCCO...",
        "....OCCCCCWWWWWWWWCCO...",
        "....OCCCCCCWWWWWWCCO....",
        "....OCCCCCCCWWWWCCO.....",
        ".....OCCCCCCCCCCCO......",
        "......OWWO...OWWO.......",
        ".......OO.....OO........",
    ]

    // 24×16 visually verified pixel art — Border Collie side profile with long snout, black eye-patch, white ruff/socks & wagging white-tip tail
    private static let collieIdle: [String] = [
        "........................",
        "......OO....OO..........",
        ".....OBGO..OBBO.........",
        "....OBBGOOOGBBBO........",
        "....OBBWWBBBBBBO........",
        "..OOOBBWWBKEBBBO.....OO.",
        ".ONWWBWWWBBBGBBO....OWWO",
        ".ONWWWWWWWWWGBBO...OWBBO",
        "..OOOWWPPWWWBBOO...OBGBO",
        ".....OOWWWWWWWBBBOOBGBO.",
        "......OWWWWWWWBBBBBGGO..",
        "......OWWWWWWWBBBBBBBO..",
        ".......OWWWWWBBBBBBBO...",
        ".......OWWO.OOBB.OWWO...",
        ".......OWWO......OWWO...",
        "........OO........OO....",
    ]

    private static let collieAlt: [String] = [
        "........................",
        "......OO....OO..........",
        ".....OBGO..OBBO.........",
        "....OBBGOOOGBBBO....OO..",
        "....OBBWWBBBBBBO...OWWO.",
        "..OOOBBWWBKEBBBO...OWBO.",
        ".ONWWBWWWBBBGBBO...OBGO.",
        ".ONWWWWWWWWWGBBO...OBBO.",
        "..OOOWWPPWWWBBOO..OBGBO.",
        ".....OOWWWWWWWBBBOOBGO..",
        "......OWWWWWWWBBBBBGGO..",
        "......OWWWWWWWBBBBBBBO..",
        ".......OWWWWWBBBBBBBO...",
        ".......OWWO.OOBB.OWWO...",
        ".......OWWO......OWWO...",
        "........OO........OO....",
    ]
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

    private static let rows: [[MacKeySpec]] = [
        // Row 1 (14 keys — Exact MacBook Pro ANSI Number Row, now that `esc` lives on the Touch Bar above!)
        [
            MacKeySpec(label: "`", shiftLabel: "~", key: "`", code: "Backquote", kind: .symbol),
            MacKeySpec(label: "1", shiftLabel: "!", key: "1", code: "Digit1", kind: .symbol),
            MacKeySpec(label: "2", shiftLabel: "@", key: "2", code: "Digit2", kind: .symbol),
            MacKeySpec(label: "3", shiftLabel: "#", key: "3", code: "Digit3", kind: .symbol),
            MacKeySpec(label: "4", shiftLabel: "$", key: "4", code: "Digit4", kind: .symbol),
            MacKeySpec(label: "5", shiftLabel: "%", key: "5", code: "Digit5", kind: .symbol),
            MacKeySpec(label: "6", shiftLabel: "^", key: "6", code: "Digit6", kind: .symbol),
            MacKeySpec(label: "7", shiftLabel: "&", key: "7", code: "Digit7", kind: .symbol),
            MacKeySpec(label: "8", shiftLabel: "*", key: "8", code: "Digit8", kind: .symbol),
            MacKeySpec(label: "9", shiftLabel: "(", key: "9", code: "Digit9", kind: .symbol),
            MacKeySpec(label: "0", shiftLabel: ")", key: "0", code: "Digit0", kind: .symbol),
            MacKeySpec(label: "-", shiftLabel: "_", key: "-", code: "Minus", kind: .symbol),
            MacKeySpec(label: "=", shiftLabel: "+", key: "=", code: "Equal", kind: .symbol),
            MacKeySpec(label: "⌫", fnLabel: "⌦", key: "Backspace", code: "Backspace", fnKey: "Delete", fnCode: "Delete", kind: .action, weight: 1.65, accessibilityLabel: "Delete"),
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
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                MacKeycapButton(
                    title: spec.label,
                    secondaryTopLabel: nil,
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
                    isActive: false,
                    isFunctionKey: true,
                    isSpaceKey: false,
                    compactFont: true,
                    supportsRepeat: true
                ) { isRepeat in
                    if !isRepeat {
                        HapticFeedback.light()
                    }
                    onSendKeyCombo("ArrowUp", "ArrowUp", [])
                }
                .frame(width: width, height: halfH)
                .accessibilityLabel("Up Arrow")

                MacKeycapButton(
                    title: "↓",
                    secondaryTopLabel: nil,
                    isActive: false,
                    isFunctionKey: true,
                    isSpaceKey: false,
                    compactFont: true,
                    supportsRepeat: true
                ) { isRepeat in
                    if !isRepeat {
                        HapticFeedback.light()
                    }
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
                isActive: isKeyActive(spec),
                isFunctionKey: isFunctionKey(spec),
                isSpaceKey: isSpaceKey(spec),
                compactFont: fnLayerActive && spec.fnLabel != nil,
                supportsRepeat: spec.code == "Backspace"
            ) { isRepeat in
                handleKeyTap(spec, haptic: !isRepeat)
            }
            .frame(width: width, height: rowHeight)
            .accessibilityLabel(spokenLabel(for: spec))
        }
    }

    private func spokenLabel(for spec: MacKeySpec) -> String {
        if fnLayerActive, let fnKey = spec.fnKey { return fnKey }
        switch spec.kind {
        case .symbol, .letter: return primaryTitle(for: spec)
        default: return spec.accessibilityLabel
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
            if haptic {
                switch spec.code {
                case "Space": HapticFeedback.soft()
                case "Enter": HapticFeedback.medium()
                default: HapticFeedback.light()
                }
            }
            if fnLayerActive, let fnKey = spec.fnKey, let fnCode = spec.fnCode {
                onSendKeyCombo(fnKey, fnCode, [])
                fnLayerActive = false
            } else {
                var extra: [String] = []
                if case .letter = spec.kind, capsLockActive {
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
    let isActive: Bool
    let isFunctionKey: Bool
    let isSpaceKey: Bool
    let compactFont: Bool
    var supportsRepeat: Bool = false
    let action: (Bool) -> Void

    @State private var isRepeatingPress: Bool = false
    @State private var repeatTask: Task<Void, Never>?

    private var cornerRadius: CGFloat { compactFont ? 4 : 5 }

    var body: some View {
        if supportsRepeat {
            keyLabel
                .modifier(MacKeycapSurface(isPressed: isRepeatingPress, isActive: isActive, cornerRadius: cornerRadius))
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
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { action(false) }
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
                        Text(secondaryTopLabel)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                        Text(title)
                            .font(.system(size: 12, weight: .medium))
                    }
                } else if let symbolName {
                    Image(systemName: symbolName)
                        .font(.system(size: 13, weight: .medium))
                } else {
                    Text(title)
                        .font(.system(size: compactFont ? 10 : (isFunctionKey ? 12 : 14), weight: isFunctionKey ? .medium : .regular))
                        .minimumScaleFactor(0.65)
                }
            }
        }
        .lineLimit(1)
        .foregroundStyle(.white.opacity(0.96))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            if title == "f" || title == "F" || title == "j" || title == "J" {
                Capsule()
                    .fill(.white.opacity(0.24))
                    .frame(width: 7, height: 1)
                    .shadow(color: .black, radius: 0.5, y: 0.7)
                    .padding(.bottom, 3)
            }
        }
        .overlay(alignment: .topLeading) {
            if isActive {
                Circle()
                    .fill(Color.mint)
                    .frame(width: 4, height: 4)
                    .shadow(color: .mint, radius: 2)
                    .padding(3.5)
            }
        }
    }
}

private struct MacKeycapStyle: ButtonStyle {
    let isActive: Bool
    let cornerRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(MacKeycapSurface(
            isPressed: configuration.isPressed, isActive: isActive, cornerRadius: cornerRadius
        ))
    }
}

// Ordinary and repeating keys share the same travel without moving the touch target.
private struct MacKeycapSurface: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isPressed: Bool
    let isActive: Bool
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let cap = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let travel: CGFloat = 1.5
        let down = isPressed && !reduceMotion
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
            .padding(.bottom, travel)
            .offset(y: down ? travel : 0)
            .background {
                cap.fill(Color(white: 0.105))
                    .shadow(color: .black.opacity(0.85), radius: down ? 0 : 1, y: down ? 0 : 1)
            }
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: isPressed ? 0.045 : 0.095), value: isPressed)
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
        if !client.connectionState.isConnected {
            uiViewController.trackpadView.cancelInput()
        }
        uiViewController.trackpadView.syncPreferences(hostStore.preferences)
        uiViewController.trackpadView.syncCursor(client.cursorState)
        uiViewController.trackpadView.applyTheme(isDark: isDark)
    }

    static func dismantleUIViewController(_ uiViewController: ForceTouchTrackpadViewController, coordinator: ()) {
        uiViewController.trackpadView.cancelInput()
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
        trackpadView.cancelInput()
    }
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
        setupSheen()

        let controller = MacTouchSurfaceController(client: client, view: self)
        controller.onToggleKeyboard = { [weak client] in
            client?.hostStore.preferences.hoverKeyboardCollapsed.toggle()
        }
        controller.onPinch = { [weak client] scale, _ in
            // The trackpad has its own coordinate space. Zoom around the Mac pointer.
            client?.onCanvasPinch?(scale, nil)
        }
        controller.onActiveTouchCentroid = { [weak self] point in
            self?.updateSheen(at: point)
        }
        touchController = controller
        client.cancelTrackpadInput = { [weak self] in self?.cancelInput() }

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
        touchController.updateSurfaceSize(bounds.size)
    }

    func applyTheme(isDark: Bool) {
        backgroundColor = isDark
            ? UIColor(red: 0.19, green: 0.20, blue: 0.215, alpha: 1.0)
            : UIColor(red: 0.805, green: 0.815, blue: 0.83, alpha: 1.0)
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
        if keyboardCollapsed != prefs.hoverKeyboardCollapsed {
            cancelInput()
            keyboardCollapsed = prefs.hoverKeyboardCollapsed
        }
        touchController.syncPreferences(prefs)
    }

    func syncCursor(_ state: CursorState) {
        touchController.syncCursor(state)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        syncPreferences(client.hostStore.preferences)
        touchController.handleTouchesBegan(touches, allActiveTouches: event?.touches(for: self) ?? touches)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchController.handleTouchesMoved(touches, allActiveTouches: event?.touches(for: self) ?? touches)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchController.handleTouchesEnded(touches, allActiveTouches: event?.touches(for: self) ?? [])
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelInput()
    }

    func cancelInput() {
        touchController.cancelInput()
    }

    private func updateSheen(at point: CGPoint?) {
        let visible = point != nil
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
}
