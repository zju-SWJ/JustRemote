import SwiftUI
import UIKit

extension ClientToast.Kind {
    var tintColor: Color {
        switch self {
        case .info: return .blue; case .success: return .green; case .warning: return .orange; case .error: return .red
        }
    }
}

// MARK: - Shared Floating Circle Icon Button & Input Composer Shell

enum JustUI {
    static let edgeMargin: CGFloat = 12
    static let compactGap: CGFloat = 8
    static let touchTarget: CGFloat = 44
    static let cardRadius: CGFloat = 22
    static let controlRadius: CGFloat = 12
}

struct FloatingCircleIconButton: View {
    let systemImage: String
    var font: Font = .footnote.weight(.semibold)
    var foreground: Color = .white
    var background: Color = .accentColor
    let accessibilityLabel: String
    let action: () -> Void

    static func dismiss(accessibilityLabel: String, action: @escaping () -> Void) -> Self {
        Self(systemImage: "xmark", font: .caption2.weight(.bold), foreground: .secondary,
             background: Color.primary.opacity(0.08), accessibilityLabel: accessibilityLabel, action: action)
    }

    static func secondary(systemImage: String, foreground: Color = .primary, accessibilityLabel: String, action: @escaping () -> Void) -> Self {
        Self(systemImage: systemImage, foreground: foreground, background: Color.primary.opacity(0.08),
             accessibilityLabel: accessibilityLabel, action: action)
    }

    static func primary(systemImage: String, accessibilityLabel: String, action: @escaping () -> Void) -> Self {
        Self(systemImage: systemImage, accessibilityLabel: accessibilityLabel, action: action)
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(font)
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

struct InputComposerShell<Leading: View, Content: View, Actions: View>: View {
    private let expandsToFillWidth: Bool
    private let leading: Leading
    private let content: Content
    private let actions: Actions

    init(expandsToFillWidth: Bool = true, @ViewBuilder leading: () -> Leading,
         @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions) {
        self.expandsToFillWidth = expandsToFillWidth; self.leading = leading(); self.content = content(); self.actions = actions()
    }

    init(expandsToFillWidth: Bool = true, @ViewBuilder content: () -> Content,
         @ViewBuilder actions: () -> Actions) where Leading == EmptyView {
        self.expandsToFillWidth = expandsToFillWidth; self.leading = EmptyView(); self.content = content(); self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if Leading.self != EmptyView.self { leading }
            content.frame(minWidth: 0, maxWidth: expandsToFillWidth ? .infinity : nil, alignment: .leading)
            HStack(spacing: 6) { actions }.fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxWidth: expandsToFillWidth ? .infinity : nil)
        .padding(.leading, Leading.self == EmptyView.self ? 14 : 10).padding(.trailing, 6).padding(.vertical, 6)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: JustUI.cardRadius, style: .continuous), interactive: true)
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}

// MARK: - Shared Status Pulse Dot & Glass Status Pill

struct StatusPulseDot: View {
    let color: Color
    var level: Float = 0, outerSize: CGFloat = 14, innerSize: CGFloat = 8, frameSize: CGFloat = 24

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.24)).frame(width: outerSize, height: outerSize)
                .scaleEffect(1.0 + CGFloat(min(max(level, 0), 1)) * 0.75)
                .animation(.easeOut(duration: 0.1), value: level)
            Circle().fill(color).frame(width: innerSize, height: innerSize)
        }
        .frame(width: frameSize, height: frameSize)
    }
}

struct GlassStatusPill: View {
    var systemImage: String?
    var trailingSystemImage: String?
    var iconColor: Color = .secondary
    var progress: Double?
    let text: String
    var font: Font = .footnote.weight(.medium)
    var textColor: Color = .primary
    var monospacedDigits = false
    var maxLineLimit = 2
    var shadowOpacity: Double = 0
    var action: (() -> Void)?

    private var pillLabel: some View {
        HStack(spacing: trailingSystemImage != nil ? 5 : 8) {
            if let progress {
                ProgressView(value: progress).progressViewStyle(.circular).controlSize(.mini)
            } else if let systemImage {
                Image(systemName: systemImage).font(.caption.weight(.semibold)).foregroundStyle(iconColor)
            }
            Text(text).font(monospacedDigits ? font.monospacedDigit() : font).foregroundStyle(textColor).lineLimit(maxLineLimit)
            if let trailingSystemImage {
                Image(systemName: trailingSystemImage).font(.caption2.weight(.bold)).foregroundStyle(textColor)
            }
        }
        .padding(.horizontal, trailingSystemImage != nil ? 12 : 14)
        .padding(.vertical, trailingSystemImage != nil ? 7 : 8)
        .adaptiveGlass(in: Capsule(), interactive: action != nil)
        .shadow(color: .black.opacity(shadowOpacity), radius: 10, y: 4)
    }

    var body: some View {
        if let action { Button(action: action) { pillLabel }.buttonStyle(.plain) } else { pillLabel }
    }
}

// MARK: - Share Sheet & Liquid Glass Modifiers

final class PlainTextFileActivityItemSource: NSObject, UIActivityItemSource {
    let fileURL: URL
    let text: String
    init(fileURL: URL, text: String) { self.fileURL = fileURL; self.text = text }
    func activityViewControllerPlaceholderItem(_ vc: UIActivityViewController) -> Any { fileURL }
    func activityViewController(_ vc: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? { type == .copyToPasteboard ? text : fileURL }
    func activityViewController(_ vc: UIActivityViewController, subjectForActivityType type: UIActivity.ActivityType?) -> String { fileURL.lastPathComponent }
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: (() -> Void)?
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.completionWithItemsHandler = { _, _, _, _ in onComplete?() }
        return vc
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

extension View {
    @ViewBuilder
    func adaptiveGlass<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape).overlay(shape.stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
        }
    }

    func floatingCapsuleBannerChrome() -> some View {
        self.padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6)
            .adaptiveGlass(in: Capsule(), interactive: true).shadow(color: .black.opacity(0.16), radius: 12, y: 4)
    }

    func sheetCloseToolbar(isPresented: Bool = true, language: AppLanguage, onClose: @escaping () -> Void) -> some View {
        toolbar {
            if isPresented {
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: onClose) { Image(systemName: "xmark") }.accessibilityLabel(L10n.tr("关闭", "Close", language: language))
                }
            }
        }
    }

    func sheetCancelConfirmToolbar(language: AppLanguage, confirmLabel: String, confirmDisabled: Bool = false,
                                   onCancel: @escaping () -> Void, onConfirm: @escaping () -> Void) -> some View {
        toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(action: onCancel) { Image(systemName: "xmark") }.accessibilityLabel(L10n.tr("取消", "Cancel", language: language))
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(action: onConfirm) { Image(systemName: "checkmark") }.accessibilityLabel(confirmLabel).disabled(confirmDisabled)
            }
        }
    }
}

// MARK: - Press-and-Hold Control & iPhone Duo Hinge Posture Observer

struct HoldablePressControl<Content: View>: View {
    var isEnabled = true
    var maxDragDistance: CGFloat?
    var useSimultaneousGesture = false
    let onPressDown: () -> Void
    let onPressUp: (_ isCancelled: Bool) -> Void
    @ViewBuilder let content: (_ isPressed: Bool) -> Content

    @GestureState private var isGestureDown = false
    @State private var isHeld = false

    private func releaseIfHeld(cancelled: Bool) { guard isHeld else { return }; isHeld = false; onPressUp(cancelled) }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0).updating($isGestureDown) { v, s, _ in
            s = maxDragDistance.map { hypot(v.translation.width, v.translation.height) <= $0 } ?? true
        }
    }

    var body: some View {
        Group {
            if useSimultaneousGesture { content(isHeld).simultaneousGesture(dragGesture) }
            else { content(isHeld).gesture(dragGesture) }
        }
        .onChange(of: isGestureDown) { _, down in
            if down { guard isEnabled, !isHeld else { return }; isHeld = true; onPressDown() }
            else { releaseIfHeld(cancelled: false) }
        }
        .onChange(of: isEnabled) { _, on in if !on { releaseIfHeld(cancelled: true) } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in releaseIfHeld(cancelled: true) }
        .onDisappear { releaseIfHeld(cancelled: true) }
    }
}

struct HingePostureObserver: UIViewRepresentable {
    var onHingeChanged: (Bool) -> Void

    nonisolated static func isTabletopPosture(isPartiallyOpen: Bool, creaseFrame: CGRect, isLandscapeFallback: Bool) -> Bool {
        guard isPartiallyOpen else { return false }
        return (creaseFrame.width > 0 && creaseFrame.height > 0) ? (creaseFrame.width > creaseFrame.height) : isLandscapeFallback
    }

    func makeUIView(context: Context) -> HingeObserverView {
        let v = HingeObserverView(); v.onHingeChanged = onHingeChanged; v.installInteractionIfSupported(); return v
    }
    func updateUIView(_ v: HingeObserverView, context: Context) { v.onHingeChanged = onHingeChanged }

    final class HingeObserverView: UIView {
        var onHingeChanged: ((Bool) -> Void)?
        private var isPartiallyOpen = false, isTabletop = false

        override init(frame: CGRect) { super.init(frame: frame); isUserInteractionEnabled = false; backgroundColor = .clear }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func layoutSubviews() { super.layoutSubviews(); evaluateAndReport() }

        func installInteractionIfSupported() {
            guard #available(iOS 27.1, *) else { return }
            addInteraction(UIHingeInteraction { [weak self] _, update in
                guard let self else { return }
                let partial = update.hinge?.status == .partiallyOpen
                self.isPartiallyOpen = partial; self.evaluateAndReport()
                if partial { self.setNeedsLayout() }
            })
        }

        private func evaluateAndReport() {
            guard #available(iOS 27.1, *) else { return }
            let crease = isPartiallyOpen ? (reservedRegions(kind: .division).first?.frame ?? .zero) : .zero
            let landscape = window?.windowScene?.effectiveGeometry.interfaceOrientation.isLandscape == true
            let tabletop = HingePostureObserver.isTabletopPosture(isPartiallyOpen: isPartiallyOpen, creaseFrame: crease, isLandscapeFallback: landscape)
            guard tabletop != isTabletop else { return }
            isTabletop = tabletop; onHingeChanged?(tabletop)
        }
    }
}

// MARK: - Crisp Retina Vector macOS Cursor Renderer

struct RenderedMacCursor {
    let image: CGImage
    let size: CGSize
    let anchorPoint: CGPoint
}

@MainActor
enum MacCursorRenderer {
    private static var cache: [CursorShape: RenderedMacCursor] = [:]

    static func cursor(for shape: CursorShape) -> RenderedMacCursor {
        if let cached = cache[shape] { return cached }
        let rendered = render(shape: shape); cache[shape] = rendered; return rendered
    }

    private static func makePolygon(_ pts: [(CGFloat, CGFloat)]) -> UIBezierPath {
        let p = UIBezierPath()
        for (i, pt) in pts.enumerated() {
            let cg = CGPoint(x: pt.0, y: pt.1)
            if i == 0 { p.move(to: cg) } else { p.addLine(to: cg) }
        }
        p.close(); return p
    }

    private static func makeLines(_ segs: [(CGFloat, CGFloat, CGFloat, CGFloat)]) -> UIBezierPath {
        let p = UIBezierPath()
        for (x1, y1, x2, y2) in segs { p.move(to: CGPoint(x: x1, y: y1)); p.addLine(to: CGPoint(x: x2, y: y2)) }
        return p
    }

    private static func render(shape: CursorShape) -> RenderedMacCursor {
        let (size, hotspot): (CGSize, CGPoint) = switch shape {
        case .arrow: (CGSize(width: 22, height: 22), CGPoint(x: 3.2, y: 2.2))
        case .ibeam: (CGSize(width: 18, height: 22), CGPoint(x: 9, y: 11))
        case .pointer: (CGSize(width: 24, height: 24), CGPoint(x: 9.8, y: 2.8))
        case .crosshair: (CGSize(width: 22, height: 22), CGPoint(x: 11, y: 11))
        case .resizeEW: (CGSize(width: 24, height: 18), CGPoint(x: 12, y: 9))
        case .resizeNS: (CGSize(width: 18, height: 24), CGPoint(x: 9, y: 12))
        case .grab, .grabbing: (CGSize(width: 24, height: 24), CGPoint(x: 12, y: 12))
        }

        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 3.0; fmt.opaque = false; fmt.preferredRange = .standard
        let uiImage = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            let cg = ctx.cgContext
            cg.setAllowsAntialiasing(true); cg.setShouldAntialias(true); cg.setLineJoin(.round); cg.setLineCap(.round)
            cg.setShadow(offset: CGSize(width: 0, height: 1.2), blur: 2.0, color: UIColor.black.withAlphaComponent(0.38).cgColor)
            let black = UIColor(red: 0.043, green: 0.047, blue: 0.055, alpha: 1.0), white = UIColor.white
            func fillStroked(_ path: UIBezierPath, width: CGFloat) {
                black.setFill(); white.setStroke(); path.lineWidth = width; path.lineJoinStyle = .round; path.stroke(); path.fill()
            }
            func doubleStroke(_ path: UIBezierPath) {
                white.setStroke(); path.lineWidth = 3.2; path.stroke(); black.setStroke(); path.lineWidth = 1.4; path.stroke()
            }

            switch shape {
            case .arrow:
                fillStroked(makePolygon([(3.2, 2.2), (3.2, 18.2), (7.4, 14.3), (10.3, 20.1), (12.7, 18.9), (9.8, 13.1), (15.6, 13.1)]), width: 1.6)
            case .ibeam:
                doubleStroke(makeLines([(5.5, 2.5, 12.5, 2.5), (5.5, 19.5, 12.5, 19.5), (9.0, 2.5, 9.0, 19.5)]))
            case .crosshair:
                doubleStroke(makeLines([(11, 2, 11, 20), (2, 11, 20, 11)]))
            case .resizeEW:
                fillStroked(makePolygon([(2.5, 9), (7.5, 4.5), (7.5, 7.4), (16.5, 7.4), (16.5, 4.5), (21.5, 9), (16.5, 13.5), (16.5, 10.6), (7.5, 10.6), (7.5, 13.5)]), width: 1.5)
            case .resizeNS:
                fillStroked(makePolygon([(9, 2.5), (13.5, 7.5), (10.6, 7.5), (10.6, 16.5), (13.5, 16.5), (9, 21.5), (4.5, 16.5), (7.4, 16.5), (7.4, 7.5), (4.5, 7.5)]), width: 1.5)
            case .pointer:
                drawLayeredSymbol(fill: "hand.point.up.fill", outline: "hand.point.up", pointSize: 17.5, in: size, fillColor: white, outlineColor: black, cg: cg)
            case .grab, .grabbing:
                drawLayeredSymbol(fill: "hand.raised.fill", outline: "hand.raised", pointSize: shape == .grab ? 16.5 : 15.0, in: size, fillColor: white, outlineColor: black, cg: cg)
            }
        }
        let cgImage = uiImage.cgImage!
        let resolved = shape == .pointer ? (fingertipHotspot(in: cgImage, pointSize: size) ?? hotspot) : hotspot
        return RenderedMacCursor(image: cgImage, size: size, anchorPoint: CGPoint(x: resolved.x / size.width, y: resolved.y / size.height))
    }

    private static func drawLayeredSymbol(fill: String, outline: String, pointSize: CGFloat, in canvasSize: CGSize,
                                          fillColor: UIColor, outlineColor: UIColor, cg: CGContext) {
        let cfg = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        func draw(_ name: String, tint: UIColor) {
            guard let img = UIImage(systemName: name, withConfiguration: cfg)?.withTintColor(tint, renderingMode: .alwaysOriginal) else { return }
            img.draw(in: CGRect(x: (canvasSize.width - img.size.width) * 0.5, y: (canvasSize.height - img.size.height) * 0.5,
                                width: img.size.width, height: img.size.height))
        }
        draw(fill, tint: fillColor)
        cg.saveGState(); cg.setShadow(offset: .zero, blur: 0, color: nil)
        draw(outline, tint: outlineColor)
        cg.restoreGState()
    }

    private static func fingertipHotspot(in cgImage: CGImage, pointSize: CGSize) -> CGPoint? {
        let w = cgImage.width, h = cgImage.height, bpp = cgImage.bitsPerPixel / 8, bpr = cgImage.bytesPerRow
        guard w > 0, h > 0, cgImage.bitsPerComponent == 8, bpp >= 4,
              let data = cgImage.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else { return nil }
        let alphaOffset = (cgImage.bitmapInfo.contains(.byteOrder32Little) == (cgImage.alphaInfo == .premultipliedFirst || cgImage.alphaInfo == .first)) ? 3 : 0
        for y in 0..<h {
            var minX = w, maxX = -1
            for x in 0..<w where ptr[y * bpr + x * bpp + alphaOffset] >= 180 { minX = min(minX, x); maxX = max(maxX, x) }
            if maxX >= minX {
                return CGPoint(x: (CGFloat(minX + maxX) * 0.5) / CGFloat(w) * pointSize.width,
                               y: min((CGFloat(y) + 1.5) / CGFloat(h) * pointSize.height, pointSize.height - 1))
            }
        }
        return nil
    }
}
