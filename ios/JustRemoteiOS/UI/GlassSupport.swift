import SwiftUI
import UIKit

// MARK: - Shared ClientToast SwiftUI Styling

extension ClientToast.Kind {
    var tintColor: Color {
        switch self {
        case .info: return .blue
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }
}

// MARK: - Shared Uniform Floating Circle Icon Button (`28×28` Visual Circle in `32×32` Tap Target)

struct FloatingCircleIconButton: View {
    let systemImage: String
    var glyphSize: CGFloat = 13
    var weight: Font.Weight = .semibold
    var foreground: Color = .white
    var background: Color = .accentColor
    let accessibilityLabel: String
    let action: () -> Void

    static func dismiss(
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> FloatingCircleIconButton {
        FloatingCircleIconButton(
            systemImage: "xmark",
            glyphSize: 11.5,
            weight: .bold,
            foreground: .secondary,
            background: Color.primary.opacity(0.08),
            accessibilityLabel: accessibilityLabel,
            action: action
        )
    }

    static func secondary(
        systemImage: String,
        foreground: Color = .primary,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> FloatingCircleIconButton {
        FloatingCircleIconButton(
            systemImage: systemImage,
            glyphSize: 13,
            weight: .semibold,
            foreground: foreground,
            background: Color.primary.opacity(0.08),
            accessibilityLabel: accessibilityLabel,
            action: action
        )
    }

    static func primary(
        systemImage: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> FloatingCircleIconButton {
        FloatingCircleIconButton(
            systemImage: systemImage,
            glyphSize: 13,
            weight: .semibold,
            foreground: .white,
            background: .accentColor,
            accessibilityLabel: accessibilityLabel,
            action: action
        )
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: glyphSize, weight: weight))
                .foregroundStyle(foreground)
                .frame(width: 28, height: 28)
                .background(background, in: Circle())
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
        .accessibilityLabel(accessibilityLabel)
    }
}

// MARK: - Unified Floating Input Composer Shell (Voice Bar + Full-Screen & Half-Fold Keyboard Draft Bar)

/// Single Liquid Glass floating input bar shell shared across:
/// 1. Built-in voice-to-text bar (`SessionView.liveVoiceBar`)
/// 2. Full-screen local draft keyboard bridge (`KeyboardDraftComposerBar`)
/// 3. Half-fold Touch Bar system-keyboard draft bridge (`KeyboardDraftComposerBar`)
struct InputComposerShell<Leading: View, Content: View, Actions: View>: View {
    private let expandsToFillWidth: Bool
    private let leading: Leading
    private let content: Content
    private let actions: Actions

    init(
        expandsToFillWidth: Bool = true,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions
    ) {
        self.expandsToFillWidth = expandsToFillWidth
        self.leading = leading()
        self.content = content()
        self.actions = actions()
    }

    init(
        expandsToFillWidth: Bool = true,
        @ViewBuilder content: () -> Content,
        @ViewBuilder actions: () -> Actions
    ) where Leading == EmptyView {
        self.expandsToFillWidth = expandsToFillWidth
        self.leading = EmptyView()
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if Leading.self != EmptyView.self {
                leading
            }

            content
                .frame(minWidth: 0, maxWidth: expandsToFillWidth ? .infinity : nil, alignment: .leading)

            HStack(spacing: 6) {
                actions
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxWidth: expandsToFillWidth ? .infinity : nil)
        .padding(.leading, Leading.self == EmptyView.self ? 14 : 10)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true)
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}

// MARK: - Shared Status Pulse Dot & Glass Status Pill

struct StatusPulseDot: View {
    let color: Color
    var level: Float = 0
    var outerSize: CGFloat = 14
    var innerSize: CGFloat = 8
    var frameSize: CGFloat = 24

    var body: some View {
        let scale = 1.0 + CGFloat(min(max(level, 0), 1)) * 0.75
        ZStack {
            Circle()
                .fill(color.opacity(0.24))
                .frame(width: outerSize, height: outerSize)
                .scaleEffect(scale)
                .animation(.easeOut(duration: 0.1), value: level)
            Circle()
                .fill(color)
                .frame(width: innerSize, height: innerSize)
        }
        .frame(width: frameSize, height: frameSize)
    }
}

struct GlassStatusPill: View {
    var systemImage: String? = nil
    var trailingSystemImage: String? = nil
    var iconColor: Color = .secondary
    var progress: Double? = nil
    let text: String
    var font: Font = .footnote.weight(.medium)
    var textColor: Color = .primary
    var monospacedDigits: Bool = false
    var maxLineLimit: Int = 2
    var shadowOpacity: Double = 0
    var action: (() -> Void)? = nil

    @ViewBuilder
    private var pillLabel: some View {
        HStack(spacing: trailingSystemImage != nil ? 5 : 8) {
            if let progress {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(iconColor)
            }
            Text(text)
                .font(monospacedDigits ? font.monospacedDigit() : font)
                .foregroundStyle(textColor)
                .lineLimit(maxLineLimit)
            if let trailingSystemImage {
                Image(systemName: trailingSystemImage)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(textColor)
            }
        }
        .padding(.horizontal, trailingSystemImage != nil ? 12 : 14)
        .padding(.vertical, trailingSystemImage != nil ? 7 : 8)
        .adaptiveGlass(in: Capsule(), interactive: action != nil)
        .shadow(color: .black.opacity(shadowOpacity), radius: 10, y: 4)
    }

    var body: some View {
        if let action {
            Button(action: action) {
                pillLabel
            }
            .buttonStyle(.plain)
        } else {
            pillLabel
        }
    }
}

// MARK: - Shared Native UIActivityViewController Share Sheet

/// Shares a real UTF-8 `.txt` file URL for AirDrop / Save to Files / Mail (avoiding iOS `bplist00`
/// `NSKeyedArchiver` serialization of raw `String`s) while still placing plain text on the pasteboard for Copy.
final class PlainTextFileActivityItemSource: NSObject, UIActivityItemSource {
    let fileURL: URL
    let text: String

    init(fileURL: URL, text: String) {
        self.fileURL = fileURL
        self.text = text
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        fileURL
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        itemForActivityType activityType: UIActivity.ActivityType?
    ) -> Any? {
        activityType == .copyToPasteboard ? text : fileURL
    }

    func activityViewController(
        _ activityViewController: UIActivityViewController,
        subjectForActivityType activityType: UIActivity.ActivityType?
    ) -> String {
        fileURL.lastPathComponent
    }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            onComplete?()
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Native iOS 26+/27+ Liquid Glass & Shared Sheet Toolbar Modifiers

extension View {
    @ViewBuilder
    func adaptiveGlass<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            if interactive {
                self.glassEffect(.regular.interactive(), in: shape)
            } else {
                self.glassEffect(.regular, in: shape)
            }
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
        }
    }

    func floatingCapsuleBannerChrome() -> some View {
        self
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .adaptiveGlass(in: Capsule(), interactive: true)
            .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
    }

    func sheetCloseToolbar(
        isPresented: Bool = true,
        language: AppLanguage,
        onClose: @escaping () -> Void
    ) -> some View {
        toolbar {
            if isPresented {
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(L10n.tr("关闭", "Close", language: language))
                }
            }
        }
    }

    func sheetCancelConfirmToolbar(
        language: AppLanguage,
        confirmLabel: String,
        confirmDisabled: Bool = false,
        onCancel: @escaping () -> Void,
        onConfirm: @escaping () -> Void
    ) -> some View {
        toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel(L10n.tr("取消", "Cancel", language: language))
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(action: onConfirm) {
                    Image(systemName: "checkmark")
                }
                .accessibilityLabel(confirmLabel)
                .disabled(confirmDisabled)
            }
        }
    }
}

// MARK: - Shared Press-and-Hold Gesture Control (Edge Capsule Holdable Modifiers & Half-Fold Keyboard Keys)

/// Reusable press-and-hold wrapper backed by `@GestureState` so system interruptions
/// (Control Center, edge swipe, backgrounding) always release cleanly without stuck keys.
struct HoldablePressControl<Content: View>: View {
    var isEnabled: Bool = true
    var maxDragDistance: CGFloat? = nil
    var useSimultaneousGesture: Bool = false
    let onPressDown: () -> Void
    let onPressUp: (_ isCancelled: Bool) -> Void
    @ViewBuilder let content: (_ isPressed: Bool) -> Content

    @GestureState private var isGestureDown: Bool = false
    @State private var isHeld: Bool = false

    private func releaseIfHeld(cancelled: Bool) {
        guard isHeld else { return }
        isHeld = false
        onPressUp(cancelled)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isGestureDown) { value, state, _ in
                if let maxDist = maxDragDistance {
                    state = hypot(value.translation.width, value.translation.height) <= maxDist
                } else {
                    state = true
                }
            }
    }

    var body: some View {
        Group {
            if useSimultaneousGesture {
                content(isHeld)
                    .simultaneousGesture(dragGesture)
            } else {
                content(isHeld)
                    .gesture(dragGesture)
            }
        }
        .onChange(of: isGestureDown) { _, down in
            if down {
                guard isEnabled, !isHeld else { return }
                isHeld = true
                onPressDown()
            } else {
                releaseIfHeld(cancelled: false)
            }
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled {
                releaseIfHeld(cancelled: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            releaseIfHeld(cancelled: true)
        }
        .onDisappear {
            releaseIfHeld(cancelled: true)
        }
    }
}

// MARK: - Native iOS 27.1+ iPhone Duo Tabletop/Laptop Hinge Posture Observer (`UIHingeInteraction` + `.division`)

struct HingePostureObserver: UIViewRepresentable {
    var onHingeChanged: (Bool) -> Void

    nonisolated static func isTabletopPosture(
        isPartiallyOpen: Bool,
        creaseFrame: CGRect,
        isLandscapeFallback: Bool
    ) -> Bool {
        guard isPartiallyOpen else { return false }
        if creaseFrame.width > 0 && creaseFrame.height > 0 {
            return creaseFrame.width > creaseFrame.height
        }
        return isLandscapeFallback
    }

    func makeUIView(context: Context) -> HingeObserverView {
        let view = HingeObserverView()
        view.onHingeChanged = onHingeChanged
        view.installInteractionIfSupported()
        return view
    }

    func updateUIView(_ uiView: HingeObserverView, context: Context) {
        uiView.onHingeChanged = onHingeChanged
    }

    final class HingeObserverView: UIView {
        var onHingeChanged: ((Bool) -> Void)?
        private var isPartiallyOpen = false
        private var isTabletop = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            evaluateAndReport()
        }

        func installInteractionIfSupported() {
            if #available(iOS 27.1, *) {
                let interaction = UIHingeInteraction { [weak self] _, update in
                    guard let self else { return }
                    let partial = update.hinge?.status == .partiallyOpen
                    self.isPartiallyOpen = partial
                    self.evaluateAndReport()
                    if partial {
                        self.setNeedsLayout()
                    }
                }
                addInteraction(interaction)
            }
        }

        private func evaluateAndReport() {
            guard #available(iOS 27.1, *) else { return }
            let crease = isPartiallyOpen ? (reservedRegions(kind: .division).first?.frame ?? .zero) : .zero
            let isLandscape = window?.windowScene?.effectiveGeometry.interfaceOrientation.isLandscape == true
            let tabletop = HingePostureObserver.isTabletopPosture(
                isPartiallyOpen: isPartiallyOpen,
                creaseFrame: crease,
                isLandscapeFallback: isLandscape
            )
            guard tabletop != isTabletop else { return }
            isTabletop = tabletop
            onHingeChanged?(tabletop)
        }
    }
}

// MARK: - Crisp Retina Vector macOS Cursor Renderer (120Hz Decoupled Cursor)

struct RenderedMacCursor {
    let image: CGImage
    let size: CGSize
    let anchorPoint: CGPoint
}

@MainActor
enum MacCursorRenderer {
    private static var cache: [CursorShape: RenderedMacCursor] = [:]

    static func cursor(for shape: CursorShape) -> RenderedMacCursor {
        if let cached = cache[shape] {
            return cached
        }
        let rendered = render(shape: shape)
        cache[shape] = rendered
        return rendered
    }

    private static func render(shape: CursorShape) -> RenderedMacCursor {
        let size: CGSize
        let hotspot: CGPoint

        switch shape {
        case .arrow:
            size = CGSize(width: 22, height: 22)
            hotspot = CGPoint(x: 3.2, y: 2.2)
        case .ibeam:
            size = CGSize(width: 18, height: 22)
            hotspot = CGPoint(x: 9, y: 11)
        case .pointer:
            size = CGSize(width: 24, height: 24)
            hotspot = CGPoint(x: 9.8, y: 2.8)
        case .crosshair:
            size = CGSize(width: 22, height: 22)
            hotspot = CGPoint(x: 11, y: 11)
        case .resizeEW:
            size = CGSize(width: 24, height: 18)
            hotspot = CGPoint(x: 12, y: 9)
        case .resizeNS:
            size = CGSize(width: 18, height: 24)
            hotspot = CGPoint(x: 9, y: 12)
        case .grab, .grabbing:
            size = CGSize(width: 24, height: 24)
            hotspot = CGPoint(x: 12, y: 12)
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 3.0
        format.opaque = false
        format.preferredRange = .standard

        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let uiImage = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setAllowsAntialiasing(true)
            cg.setShouldAntialias(true)
            cg.setLineJoin(.round)
            cg.setLineCap(.round)

            // Subtle authentic macOS cursor drop shadow for visibility on both white and black apps.
            cg.setShadow(
                offset: CGSize(width: 0, height: 1.2),
                blur: 2.0,
                color: UIColor.black.withAlphaComponent(0.38).cgColor
            )

            let black = UIColor(red: 0.043, green: 0.047, blue: 0.055, alpha: 1.0)
            let white = UIColor.white

            switch shape {
            case .arrow:
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 3.2, y: 2.2))
                path.addLine(to: CGPoint(x: 3.2, y: 18.2))
                path.addLine(to: CGPoint(x: 7.4, y: 14.3))
                path.addLine(to: CGPoint(x: 10.3, y: 20.1))
                path.addLine(to: CGPoint(x: 12.7, y: 18.9))
                path.addLine(to: CGPoint(x: 9.8, y: 13.1))
                path.addLine(to: CGPoint(x: 15.6, y: 13.1))
                path.close()
                black.setFill()
                white.setStroke()
                path.lineWidth = 1.6
                path.lineJoinStyle = .round
                path.stroke()
                path.fill()

            case .ibeam:
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 5.5, y: 2.5))
                path.addLine(to: CGPoint(x: 12.5, y: 2.5))
                path.move(to: CGPoint(x: 5.5, y: 19.5))
                path.addLine(to: CGPoint(x: 12.5, y: 19.5))
                path.move(to: CGPoint(x: 9.0, y: 2.5))
                path.addLine(to: CGPoint(x: 9.0, y: 19.5))
                white.setStroke()
                path.lineWidth = 3.2
                path.stroke()
                black.setStroke()
                path.lineWidth = 1.4
                path.stroke()

            case .pointer:
                drawLayeredSymbol(
                    fillName: "hand.point.up.fill",
                    outlineName: "hand.point.up",
                    pointSize: 17.5,
                    weight: .medium,
                    in: size,
                    fillColor: white,
                    outlineColor: black,
                    cg: cg
                )

            case .crosshair:
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 11, y: 2))
                path.addLine(to: CGPoint(x: 11, y: 20))
                path.move(to: CGPoint(x: 2, y: 11))
                path.addLine(to: CGPoint(x: 20, y: 11))
                white.setStroke()
                path.lineWidth = 3.2
                path.stroke()
                black.setStroke()
                path.lineWidth = 1.4
                path.stroke()

            case .resizeEW:
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 2.5, y: 9))
                path.addLine(to: CGPoint(x: 7.5, y: 4.5))
                path.addLine(to: CGPoint(x: 7.5, y: 7.4))
                path.addLine(to: CGPoint(x: 16.5, y: 7.4))
                path.addLine(to: CGPoint(x: 16.5, y: 4.5))
                path.addLine(to: CGPoint(x: 21.5, y: 9))
                path.addLine(to: CGPoint(x: 16.5, y: 13.5))
                path.addLine(to: CGPoint(x: 16.5, y: 10.6))
                path.addLine(to: CGPoint(x: 7.5, y: 10.6))
                path.addLine(to: CGPoint(x: 7.5, y: 13.5))
                path.close()
                black.setFill()
                white.setStroke()
                path.lineWidth = 1.5
                path.stroke()
                path.fill()

            case .resizeNS:
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 9, y: 2.5))
                path.addLine(to: CGPoint(x: 13.5, y: 7.5))
                path.addLine(to: CGPoint(x: 10.6, y: 7.5))
                path.addLine(to: CGPoint(x: 10.6, y: 16.5))
                path.addLine(to: CGPoint(x: 13.5, y: 16.5))
                path.addLine(to: CGPoint(x: 9, y: 21.5))
                path.addLine(to: CGPoint(x: 4.5, y: 16.5))
                path.addLine(to: CGPoint(x: 7.4, y: 16.5))
                path.addLine(to: CGPoint(x: 7.4, y: 7.5))
                path.addLine(to: CGPoint(x: 4.5, y: 7.5))
                path.close()
                black.setFill()
                white.setStroke()
                path.lineWidth = 1.5
                path.stroke()
                path.fill()

            case .grab, .grabbing:
                drawLayeredSymbol(
                    fillName: "hand.raised.fill",
                    outlineName: "hand.raised",
                    pointSize: shape == .grab ? 16.5 : 15.0,
                    weight: .medium,
                    in: size,
                    fillColor: white,
                    outlineColor: black,
                    cg: cg
                )
            }
        }

        let cgImage = uiImage.cgImage!
        let resolvedHotspot = shape == .pointer
            ? (fingertipHotspot(in: cgImage, pointSize: size) ?? hotspot)
            : hotspot
        let anchor = CGPoint(x: resolvedHotspot.x / size.width, y: resolvedHotspot.y / size.height)
        return RenderedMacCursor(image: cgImage, size: size, anchorPoint: anchor)
    }

    private static func drawLayeredSymbol(
        fillName: String,
        outlineName: String,
        pointSize: CGFloat,
        weight: UIImage.SymbolWeight,
        in canvasSize: CGSize,
        fillColor: UIColor,
        outlineColor: UIColor,
        cg: CGContext
    ) {
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let drawCentered: (UIImage) -> Void = { img in
            let drawRect = CGRect(
                x: (canvasSize.width - img.size.width) * 0.5,
                y: (canvasSize.height - img.size.height) * 0.5,
                width: img.size.width,
                height: img.size.height
            )
            img.draw(in: drawRect)
        }
        if let fillImage = UIImage(systemName: fillName, withConfiguration: config)?
            .withTintColor(fillColor, renderingMode: .alwaysOriginal) {
            drawCentered(fillImage)
        }
        // Turn off drop shadow for the dark outline pass so inner finger lines stay razor-sharp.
        cg.saveGState()
        cg.setShadow(offset: .zero, blur: 0, color: nil)
        if let outlineImage = UIImage(systemName: outlineName, withConfiguration: config)?
            .withTintColor(outlineColor, renderingMode: .alwaysOriginal) {
            drawCentered(outlineImage)
        }
        cg.restoreGState()
    }

    /// Locates the exact top index-fingertip center from the rendered `hand.point.up` bitmap so the
    /// cursor hotspot aligns pixel-accurately with the fingertip across all iOS SF Symbol metrics.
    private static func fingertipHotspot(in cgImage: CGImage, pointSize: CGSize) -> CGPoint? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0, let data = cgImage.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else {
            return nil
        }
        let bpp = cgImage.bitsPerPixel / 8
        let bpr = cgImage.bytesPerRow
        guard cgImage.bitsPerComponent == 8, bpp >= 4 else { return nil }
        let isLittle = cgImage.bitmapInfo.contains(.byteOrder32Little)
        let alphaFirst = cgImage.alphaInfo == .premultipliedFirst || cgImage.alphaInfo == .first
        let alphaOffset = (isLittle == alphaFirst) ? 3 : 0
        for y in 0..<h {
            var minX = w
            var maxX = -1
            for x in 0..<w {
                let alpha = ptr[y * bpr + x * bpp + alphaOffset]
                if alpha >= 180 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                }
            }
            if maxX >= minX {
                let centerX = (CGFloat(minX + maxX) * 0.5) / CGFloat(w) * pointSize.width
                let tipY = (CGFloat(y) + 1.5) / CGFloat(h) * pointSize.height
                return CGPoint(x: centerX, y: min(tipY, pointSize.height - 1))
            }
        }
        return nil
    }
}
