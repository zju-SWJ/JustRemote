import SwiftUI
import UIKit

// MARK: - Native iOS 26+/27+ Liquid Glass Modifier with Graceful Fallback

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
}

struct AdaptiveGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 10, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

// MARK: - Native iOS 27.1+ iPhone Duo Tabletop/Laptop Hinge Posture Observer (`UIHingeInteraction` + `.division`)

struct HingePostureObserver: UIViewRepresentable {
    /// Reports `(isTabletopHover, hingeAngle)` — `true` ONLY when iPhone Duo is partially open
    /// with a **horizontal crease** (laptop/tabletop posture, NOT vertical book-style fold).
    var onHingeChanged: (Bool, CGFloat?) -> Void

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
        var onHingeChanged: ((Bool, CGFloat?) -> Void)?
        private var lastIsPartiallyOpen: Bool = false
        private var lastAngle: CGFloat?
        private var lastReportedTabletopHover: Bool = false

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
                    guard let hinge = update.hinge else {
                        self.lastIsPartiallyOpen = false
                        self.lastAngle = nil
                        self.evaluateAndReport()
                        return
                    }
                    self.lastIsPartiallyOpen = (hinge.status == .partiallyOpen)
                    self.lastAngle = hinge.angle
                    self.evaluateAndReport()
                }
                addInteraction(interaction)
            }
        }

        private func isHorizontalTabletopCrease() -> Bool {
            if #available(iOS 27.1, *) {
                let divisions = reservedRegions(kind: .division)
                if let division = divisions.first,
                   division.frame.width > 0 || division.frame.height > 0 {
                    return division.frame.width > division.frame.height
                }
            }
            if let scene = window?.windowScene {
                return scene.effectiveGeometry.interfaceOrientation.isLandscape
            }
            return bounds.width > bounds.height
        }

        private func evaluateAndReport() {
            let isTabletop = lastIsPartiallyOpen && isHorizontalTabletopCrease()
            if isTabletop != lastReportedTabletopHover {
                lastReportedTabletopHover = isTabletop
                onHingeChanged?(isTabletop, lastAngle)
            }
        }
    }
}

// MARK: - Full Dual-Axis Hinge Fold Observer (Horizontal L-Fold & Vertical Book V-Fold + Live Angle)

enum HingeCreaseAxis: Equatable, Sendable {
    case horizontal // Landscape tabletop / laptop L-fold (top + bottom halves)
    case vertical   // Portrait book / twin-panel V-fold (left + right halves)
}

struct HingeFoldState: Equatable, Sendable {
    var hasHingeHardware: Bool = false
    var isPartiallyOpen: Bool = false
    var angleRadians: CGFloat = .pi
    var creaseAxis: HingeCreaseAxis = .vertical
    var creaseRatio: CGFloat = 0.5
}

struct HingeFoldObserver: UIViewRepresentable {
    var onStateChanged: (HingeFoldState) -> Void

    func makeUIView(context: Context) -> FoldObserverView {
        let view = FoldObserverView()
        view.onStateChanged = onStateChanged
        view.installInteractionIfSupported()
        return view
    }

    func updateUIView(_ uiView: FoldObserverView, context: Context) {
        uiView.onStateChanged = onStateChanged
    }

    final class FoldObserverView: UIView {
        var onStateChanged: ((HingeFoldState) -> Void)?

        private var hasHardware: Bool = false
        private var rawPartiallyOpen: Bool = false
        private var rawAngle: CGFloat = .pi
        private var lastReported: HingeFoldState?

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
                    guard let hinge = update.hinge else {
                        self.hasHardware = false
                        self.rawPartiallyOpen = false
                        self.rawAngle = .pi
                        self.evaluateAndReport()
                        return
                    }
                    self.hasHardware = true
                    self.rawPartiallyOpen = (hinge.status == .partiallyOpen)
                    let clamped = min(max(hinge.angle, 0.35), .pi)
                    self.rawAngle = clamped.isFinite ? clamped : .pi
                    self.evaluateAndReport()
                }
                addInteraction(interaction)
            }
        }

        private func detectCreaseGeometry() -> (HingeCreaseAxis, CGFloat) {
            if #available(iOS 27.1, *) {
                let divisions = reservedRegions(kind: .division)
                if let division = divisions.first,
                   division.frame.width > 0 || division.frame.height > 0 {
                    let isHorizontal = division.frame.width > division.frame.height
                    if isHorizontal, bounds.height > 1 {
                        let ratio = min(max(division.frame.midY / bounds.height, 0.3), 0.7)
                        return (.horizontal, ratio)
                    } else if !isHorizontal, bounds.width > 1 {
                        let ratio = min(max(division.frame.midX / bounds.width, 0.3), 0.7)
                        return (.vertical, ratio)
                    }
                    return (isHorizontal ? .horizontal : .vertical, 0.5)
                }
            }
            if let scene = window?.windowScene {
                return (scene.effectiveGeometry.interfaceOrientation.isLandscape ? .horizontal : .vertical, 0.5)
            }
            return (bounds.width > bounds.height ? .horizontal : .vertical, 0.5)
        }

        private func evaluateAndReport() {
            let (axis, ratio) = detectCreaseGeometry()
            let next = HingeFoldState(
                hasHingeHardware: hasHardware,
                isPartiallyOpen: rawPartiallyOpen,
                angleRadians: rawAngle,
                creaseAxis: axis,
                creaseRatio: ratio
            )

            if let prev = lastReported {
                let sameFlags = prev.hasHingeHardware == next.hasHingeHardware
                    && prev.isPartiallyOpen == next.isPartiallyOpen
                    && prev.creaseAxis == next.creaseAxis
                let smallAngleDelta = abs(prev.angleRadians - next.angleRadians) < 0.008
                let smallRatioDelta = abs(prev.creaseRatio - next.creaseRatio) < 0.005
                if sameFlags && smallAngleDelta && smallRatioDelta {
                    return
                }
            }

            lastReported = next
            onStateChanged?(next)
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
            size = CGSize(width: 22, height: 24)
            hotspot = CGPoint(x: 8.5, y: 2.2)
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
            size = CGSize(width: 22, height: 22)
            hotspot = CGPoint(x: 11, y: 11)
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 3.0
        format.opaque = false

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
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 8.5, y: 2.2))
                path.addLine(to: CGPoint(x: 10.4, y: 2.2))
                path.addLine(to: CGPoint(x: 10.4, y: 8.2))
                path.addLine(to: CGPoint(x: 13.0, y: 8.2))
                path.addLine(to: CGPoint(x: 16.0, y: 9.0))
                path.addLine(to: CGPoint(x: 18.8, y: 10.8))
                path.addLine(to: CGPoint(x: 18.8, y: 15.8))
                path.addCurve(to: CGPoint(x: 14.2, y: 20.6), controlPoint1: CGPoint(x: 18.8, y: 18.6), controlPoint2: CGPoint(x: 16.8, y: 20.6))
                path.addLine(to: CGPoint(x: 10.8, y: 20.6))
                path.addCurve(to: CGPoint(x: 7.4, y: 19.0), controlPoint1: CGPoint(x: 9.3, y: 20.6), controlPoint2: CGPoint(x: 8.2, y: 19.9))
                path.addLine(to: CGPoint(x: 2.6, y: 13.4))
                path.addCurve(to: CGPoint(x: 4.8, y: 10.6), controlPoint1: CGPoint(x: 1.6, y: 12.2), controlPoint2: CGPoint(x: 3.4, y: 9.8))
                path.addLine(to: CGPoint(x: 6.6, y: 12.2))
                path.addLine(to: CGPoint(x: 6.6, y: 4.1))
                path.addCurve(to: CGPoint(x: 8.5, y: 2.2), controlPoint1: CGPoint(x: 6.6, y: 3.0), controlPoint2: CGPoint(x: 7.4, y: 2.2))
                path.close()
                white.setFill()
                black.setStroke()
                path.lineWidth = 1.4
                path.fill()
                path.stroke()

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
                let rect = shape == .grab
                    ? CGRect(x: 5, y: 5, width: 13, height: 13)
                    : CGRect(x: 5.5, y: 7.5, width: 12, height: 10.5)
                let path = UIBezierPath(roundedRect: rect, cornerRadius: 4.5)
                white.setFill()
                black.setStroke()
                path.lineWidth = 1.5
                path.fill()
                path.stroke()
            }
        }

        let cgImage = uiImage.cgImage!
        let anchor = CGPoint(x: hotspot.x / size.width, y: hotspot.y / size.height)
        return RenderedMacCursor(image: cgImage, size: size, anchorPoint: anchor)
    }
}
