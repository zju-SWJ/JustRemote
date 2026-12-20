import SwiftUI

/// Single source of truth for macOS JustRemote spacing, radii, and Reduce-Motion-aware animations.
enum JustDesignTokens {
    static let popoverWidth: CGFloat = 296
    static let horizontalPadding: CGFloat = 14
    static let sectionVerticalPadding: CGFloat = 10
    static let cornerRadiusSmall: CGFloat = 6
    static let cornerRadiusMedium: CGFloat = 12

    static func snappy(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .snappy(duration: 0.22, extraBounce: 0.0)
    }

    static func quick(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.14)
    }
}

/// Apple Control Center circular symbol emblem with subtle pulse when actively streaming.
struct JustControlCenterSymbolBadge: View {
    let systemImage: String
    let isActive: Bool
    let isStreaming: Bool
    let tint: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle()
                .fill(isActive ? tint.opacity(0.16) : Color.primary.opacity(0.06))
                .overlay(
                    Circle()
                        .strokeBorder(
                            isActive ? tint.opacity(0.24) : Color.primary.opacity(0.08),
                            lineWidth: 0.5
                        )
                )

            if let brandTemplate = Bundle.main.image(forResource: "MenuBarIcon") {
                Image(nsImage: brandTemplate)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 15, height: 15)
                    .foregroundStyle(isActive ? tint : .secondary)
                    .opacity(isActive ? 1.0 : 0.65)
            } else {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(isActive ? tint : .secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(
                        .pulse,
                        options: .repeating.speed(0.55),
                        isActive: isStreaming && !reduceMotion
                    )
            }
        }
        .frame(width: 28, height: 28)
        .animation(JustDesignTokens.quick(reduceMotion: reduceMotion), value: isActive)
        .animation(JustDesignTokens.quick(reduceMotion: reduceMotion), value: tint)
        .accessibilityHidden(true)
    }
}

/// Crisp live status indicator combining a semantic color dot with tabular-numeric text transition.
struct JustStatusBadge: View {
    let color: Color
    let text: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
                .accessibilityHidden(true)

            Text(verbatim: text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .animation(JustDesignTokens.snappy(reduceMotion: reduceMotion), value: text)
        .animation(JustDesignTokens.quick(reduceMotion: reduceMotion), value: color)
    }
}

/// Aligned two-column Control Center metadata row with consistent label width.
struct JustKeyValueRow<ValueContent: View>: View {
    let label: String
    @ViewBuilder let value: () -> ValueContent

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(minWidth: 54, alignment: .leading)

            Spacer(minLength: 6)

            value()
                .multilineTextAlignment(.trailing)
        }
    }
}

/// Native macOS Control Center switch row (consistent across keep-awake and launch-at-login).
struct JustSwitchRow: View {
    let title: String
    var badgeText: String? = nil
    var badgeTint: Color = .green
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 6) {
                Text(verbatim: title)
                    .font(.caption)
                    .foregroundStyle(.primary)

                if let badgeText {
                    JustTagPill(text: badgeText, tint: badgeTint)
                }
            }

            Spacer()

            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
    }
}

/// Subtle semantic inline tag (e.g. Direct / DERP / active sleep prevention).
struct JustTagPill: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(verbatim: text)
            .font(.caption2.monospaced())
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(tint.opacity(0.11))
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(tint.opacity(0.18), lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

/// Native macOS icon button with uniform 24x24 hit box, hover highlight, and tactile press feedback.
struct JustHoverIconButton: View {
    let systemImage: String
    let accessibilityLabel: String
    let helpText: String
    var tint: Color = .secondary
    var hoverTint: Color = .primary
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.caption.weight(.medium))
                .symbolRenderingMode(.hierarchical)
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isHovered ? hoverTint : tint)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: JustDesignTokens.cornerRadiusSmall, style: .continuous)
                        .fill(isHovered ? Color.primary.opacity(0.08) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(JustTactilePlainButtonStyle(reduceMotion: reduceMotion))
        .onHover { hovering in
            withAnimation(JustDesignTokens.quick(reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
        .help(helpText)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Compact native macOS menu-panel footer action button (matches Apple Control Center footer style).
struct JustMenuFooterButton: View {
    let title: String
    var font: Font = .subheadline
    var isDisabled: Bool = false
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(font)
                .lineLimit(1)
                .foregroundStyle(isDisabled ? .tertiary : (isHovered ? .primary : .secondary))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: JustDesignTokens.cornerRadiusSmall, style: .continuous)
                        .fill(isHovered && !isDisabled ? Color.primary.opacity(0.08) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(JustTactilePlainButtonStyle(reduceMotion: reduceMotion))
        .disabled(isDisabled)
        .onHover { hovering in
            withAnimation(JustDesignTokens.quick(reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
    }
}

/// Full-width native macOS menu-panel action row (matches Apple Control Center footer rows).
struct JustMenuFooterRow: View {
    let title: String
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            HStack {
                Text(verbatim: title)
                    .font(.subheadline)
                    .foregroundStyle(isHovered ? .primary : .secondary)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: JustDesignTokens.cornerRadiusSmall, style: .continuous)
                    .fill(isHovered ? Color.primary.opacity(0.08) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(JustTactilePlainButtonStyle(reduceMotion: reduceMotion))
        .onHover { hovering in
            withAnimation(JustDesignTokens.quick(reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
    }
}

/// Lightweight tactile press feedback for plain macOS controls while honoring Reduce Motion.
struct JustTactilePlainButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.80 : 1.0)
            .animation(JustDesignTokens.quick(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}
