import CoreGraphics
import Foundation
import UIKit

// MARK: - Taptic Engine Haptic Feedback Abstraction

public enum HapticStyle: Equatable, Sendable {
    case light
    case medium
    case rigid
    case soft
    case selection
    case success
    case warning
}

@MainActor
public enum HapticFeedback {
    public static var isEnabled: Bool = true

    private static let lightGen = UIImpactFeedbackGenerator(style: .light)
    private static let mediumGen = UIImpactFeedbackGenerator(style: .medium)
    private static let rigidGen = UIImpactFeedbackGenerator(style: .rigid)
    private static let softGen = UIImpactFeedbackGenerator(style: .soft)
    private static let selectionGen = UISelectionFeedbackGenerator()
    private static let notificationGen = UINotificationFeedbackGenerator()

    public static func prepare() {
        guard isEnabled else { return }
        lightGen.prepare()
        mediumGen.prepare()
        rigidGen.prepare()
        selectionGen.prepare()
    }

    public static func trigger(_ style: HapticStyle) {
        guard isEnabled else { return }
        switch style {
        case .light:
            lightGen.impactOccurred(intensity: 0.72)
        case .medium:
            mediumGen.impactOccurred(intensity: 0.85)
        case .rigid:
            rigidGen.impactOccurred(intensity: 0.92)
        case .soft:
            softGen.impactOccurred(intensity: 0.65)
        case .selection:
            selectionGen.selectionChanged()
        case .success:
            notificationGen.notificationOccurred(.success)
        case .warning:
            notificationGen.notificationOccurred(.warning)
        }
    }

    public static func light() { trigger(.light) }
    public static func medium() { trigger(.medium) }
    public static func rigid() { trigger(.rigid) }
    public static func soft() { trigger(.soft) }
    public static func selection() { trigger(.selection) }
}

// MARK: - Pure Deterministic Multi-Finger Mac Trackpad Gesture Engine

public struct TouchSample: Equatable, Sendable {
    public let id: Int
    public let location: CGPoint
    public let timestamp: TimeInterval

    public init(id: Int, location: CGPoint, timestamp: TimeInterval) {
        self.id = id
        self.location = location
        self.timestamp = timestamp
    }
}

public enum GestureAction: Equatable, Sendable {
    case mouseMove(nx: Double, ny: Double)
    case mouseDown(nx: Double, ny: Double, button: RemoteMouseButton)
    case mouseUp(nx: Double, ny: Double, button: RemoteMouseButton)
    case click(nx: Double, ny: Double, button: RemoteMouseButton, clickCount: Int)
    case rightClick(nx: Double, ny: Double)
    case scroll(
        nx: Double,
        ny: Double,
        dx: Double,
        dy: Double,
        phase: RemoteScrollPhase,
        momentumPhase: RemoteMomentumScrollPhase
    )
    case hostAction(HostAction)
    case canvasPinch(scaleDelta: Double, center: CGPoint)
    case canvasPinchEnded
    case canvasPan(dx: Double, dy: Double)
    case toggleKeyboard
    case haptic(HapticStyle)
    case visualRipple(nx: Double, ny: Double, isRightClick: Bool)
    case gestureBadge(String)
}

/// Pure, unit-testable state machine modeling native Apple MacBook Trackpad 1/2/3/4-finger gestures.
///
/// Supports:
/// - **1-finger**: Velocity-accelerated trackpad pointer (or direct touch), tap = left click,
///   fast double/triple tap = native `clickCount: 2/3`, double-tap-and-hold = drag.
/// - **2-finger**: Tap = right click, drag = smooth scroll with authentic Apple `phase` + inertial
///   `momentumPhase`, pinch = local canvas zoom (or Mac `zoomIn`/`zoomOut` toggle).
/// - **3-finger**: Steady glide = Mac 3-finger drag (`mouseDown` -> `mouseMove` -> `mouseUp`);
///   fast flick (or swipe when 3-finger drag is disabled) = Mission Control (up), App Exposé (down),
///   Spaces (left/right).
/// - **4-finger**: Pinch/grab inward = Launchpad, spread outward = Show Desktop,
///   4-finger swipe = Mission Control / App Exposé / Spaces.
public final class MacGestureEngine {
    // MARK: Configuration

    public var sensitivity: Double = 1.25
    public var naturalScroll: Bool = true
    public var threeFingerDragEnabled: Bool = true
    public var touchInputMode: TouchInputMode = .trackpad
    public var isCanvasZoomed: Bool = false
    /// Maps a view-space touch point into normalized Mac `[0, 1] × [0, 1]` coordinates for Direct Touch mode.
    public var directLocationMapper: ((CGPoint) -> CGPoint?)?
    public var surfaceSize: CGSize = CGSize(width: 400, height: 300)

    /// Current normalized Mac cursor location in `[0.0, 1.0]`.
    public var cursor: CGPoint = CGPoint(x: 0.5, y: 0.5)

    // MARK: Active Gesture Internal State

    private enum Mode: Equatable {
        case idle
        case singleFingerPending
        case singleFingerMoving
        case singleFingerDragging
        case directScrolling
        case directLongPressed
        case heldDrag(anchor: Int)
        case twoFingerPending
        case twoFingerScrolling
        case twoFingerPanning
        case twoFingerPinching
        case threeFingerPending
        case threeFingerDragging
        case threeFingerSwiped
        case fourFingerPending
        case fourFingerTriggered
    }

    private struct TrackedTouch {
        var id: Int
        var startLocation: CGPoint
        var currentLocation: CGPoint
        var previousLocation: CGPoint
        var startTime: TimeInterval
        var lastTime: TimeInterval
    }

    private var mode: Mode = .idle
    private var touches: [Int: TrackedTouch] = [:]
    private var peakTouchCount: Int = 0
    private var gestureStartTime: TimeInterval = 0
    private var gestureStartCentroid: CGPoint = .zero
    private var lastCentroid: CGPoint = .zero
    private var lastFullThreeFingerCentroid: CGPoint = .zero
    private var maxTouchMovement: Double = 0
    private var gestureStartSpan: Double = 0
    private var lastSpan: Double = 0
    private var gestureStartRadius: Double = 0

    // Double-tap / double-tap-hold detection
    private var lastTapTime: TimeInterval = -10
    private var lastTapLocation: CGPoint = .zero
    private var consecutiveTapCount: Int = 0
    private var armedDoubleTapDrag: Bool = false

    // Two-finger inertial momentum state
    private var scrollVelocity: CGPoint = .zero
    private var lastScrollTime: TimeInterval = 0
    private static let scrollPause: TimeInterval = 0.10
    private var momentumActive: Bool = false
    private var momentumBegun: Bool = false

    public var isMomentumActive: Bool { momentumActive }
    public var isDragging: Bool {
        switch mode {
        case .singleFingerDragging, .heldDrag, .threeFingerDragging: return true
        default: return false
        }
    }

    /// Starts a MacBook-style hold-to-drag gesture in Trackpad mode, or fires a phone-style right-click in Direct Touch mode.
    public func beginHoldDrag() -> [GestureAction] {
        guard mode == .singleFingerPending, let anchor = touches.keys.first else { return [] }
        if touchInputMode == .direct {
            guard let loc = touches[anchor]?.currentLocation else { return [] }
            let target = resolveDirectPoint(loc)
            cursor = target
            mode = .directLongPressed
            consecutiveTapCount = 0
            return [
                .mouseMove(nx: target.x, ny: target.y),
                .rightClick(nx: target.x, ny: target.y),
                .haptic(.medium),
                .visualRipple(nx: target.x, ny: target.y, isRightClick: true)
            ]
        }
        mode = .heldDrag(anchor: anchor)
        return [.mouseDown(nx: cursor.x, ny: cursor.y, button: .left), .haptic(.medium)]
    }

    public init() {}

    public func applyPreferences(_ prefs: UserPreferences) {
        sensitivity = prefs.trackpadSensitivity
        naturalScroll = prefs.naturalScroll
    }

    public func syncRemoteCursor(nx: Double, ny: Double) {
        cursor = CGPoint(x: clamp01(nx), y: clamp01(ny))
    }

    // MARK: - Touch Lifecycle Entry Points

    public func touchesBegan(_ incoming: [TouchSample]) -> [GestureAction] {
        var actions: [GestureAction] = []

        // Any new touch immediately stops residual scroll inertia.
        if momentumActive {
            momentumActive = false
            momentumBegun = false
            scrollVelocity = .zero
            actions.append(.scroll(
                nx: cursor.x, ny: cursor.y, dx: 0, dy: 0,
                phase: .none, momentumPhase: .end
            ))
        }

        let now = incoming.first?.timestamp ?? 0

        // Committed 1-finger drag/long-press or mature 1-finger move/scroll: ignore stray palm/edge grazes
        // so an accidental 2nd touch never aborts a drag or hijacks into pinch-zoom.
        if mode == .singleFingerDragging || mode == .directLongPressed {
            return actions
        }
        if (mode == .singleFingerMoving || mode == .directScrolling),
           touches.count == 1,
           incoming.count == 1,
           ((now - gestureStartTime) > 0.14 || maxTouchMovement > 24.0) {
            return actions
        }

        let wasEmpty = touches.isEmpty
        for sample in incoming {
            touches[sample.id] = TrackedTouch(
                id: sample.id,
                startLocation: sample.location,
                currentLocation: sample.location,
                previousLocation: sample.location,
                startTime: sample.timestamp,
                lastTime: sample.timestamp
            )
        }

        let count = touches.count
        peakTouchCount = max(peakTouchCount, count)

        if case .heldDrag = mode {
            // Keep anchor drag active while user adds/lifts a second dragging finger.
            lastCentroid = currentCentroid()
            return actions
        }

        if wasEmpty {
            gestureStartTime = now
            armedDoubleTapDrag = false
        }

        // Transition cleanly upward as additional fingers land within the multi-touch window.
        let centroid = currentCentroid()
        switch count {
        case 1:
            gestureStartCentroid = centroid
            lastCentroid = centroid
            maxTouchMovement = 0
            // Check if this touch immediately follows a tap (for double-tap-and-hold drag).
            if (now - lastTapTime) <= 0.28,
               distance(centroid, lastTapLocation) <= 28.0 {
                armedDoubleTapDrag = true
            }
            mode = .singleFingerPending

        case 2:
            if mode == .directScrolling {
                actions.append(.scroll(
                    nx: cursor.x, ny: cursor.y, dx: 0, dy: 0,
                    phase: .cancelled, momentumPhase: .none
                ))
                scrollVelocity = .zero
            }
            armedDoubleTapDrag = false
            gestureStartTime = now
            gestureStartCentroid = centroid
            lastCentroid = centroid
            maxTouchMovement = 0
            for key in touches.keys {
                if var t = touches[key] {
                    t.startLocation = t.currentLocation
                    touches[key] = t
                }
            }
            gestureStartSpan = currentTwoFingerSpan()
            lastSpan = gestureStartSpan
            mode = .twoFingerPending

        case 3:
            if mode == .twoFingerScrolling || mode == .directScrolling {
                actions.append(.scroll(
                    nx: cursor.x, ny: cursor.y, dx: 0, dy: 0,
                    phase: .cancelled, momentumPhase: .none
                ))
                scrollVelocity = .zero
            }
            armedDoubleTapDrag = false
            gestureStartTime = now
            gestureStartCentroid = centroid
            lastCentroid = centroid
            lastFullThreeFingerCentroid = centroid
            maxTouchMovement = 0
            for key in touches.keys {
                if var t = touches[key] {
                    t.startLocation = t.currentLocation
                    touches[key] = t
                }
            }
            mode = .threeFingerPending

        default:
            if count >= 4 {
                if mode == .threeFingerDragging {
                    actions.append(.mouseUp(nx: cursor.x, ny: cursor.y, button: .left))
                } else if mode == .twoFingerScrolling || mode == .directScrolling {
                    actions.append(.scroll(
                        nx: cursor.x, ny: cursor.y, dx: 0, dy: 0,
                        phase: .cancelled, momentumPhase: .none
                    ))
                    scrollVelocity = .zero
                }
                armedDoubleTapDrag = false
                gestureStartTime = now
                gestureStartCentroid = centroid
                lastCentroid = centroid
                gestureStartRadius = currentMeanRadius(around: centroid)
                mode = .fourFingerPending
            }
        }

        return actions
    }

    public func touchesMoved(_ incoming: [TouchSample]) -> [GestureAction] {
        guard !incoming.isEmpty else { return [] }
        var actions: [GestureAction] = []

        var maxDt: TimeInterval = 0
        var latestTime: TimeInterval = gestureStartTime
        var matchedTracked = false
        for sample in incoming {
            guard var existing = touches[sample.id] else { continue }
            matchedTracked = true
            let dt = max(sample.timestamp - existing.lastTime, 0.001)
            maxDt = max(maxDt, dt)
            latestTime = max(latestTime, sample.timestamp)
            existing.previousLocation = existing.currentLocation
            existing.currentLocation = sample.location
            existing.lastTime = sample.timestamp
            touches[sample.id] = existing
            maxTouchMovement = max(maxTouchMovement, distance(sample.location, existing.startLocation))
        }
        guard matchedTracked else { return [] }

        let dt = max(maxDt, 1.0 / 120.0)
        let centroid = currentCentroid()
        if touches.count == 3 {
            lastFullThreeFingerCentroid = centroid
        }
        let delta = CGPoint(x: centroid.x - lastCentroid.x, y: centroid.y - lastCentroid.y)
        let totalDisplacement = CGPoint(x: centroid.x - gestureStartCentroid.x, y: centroid.y - gestureStartCentroid.y)
        let totalDist = hypot(totalDisplacement.x, totalDisplacement.y)

        switch mode {
        case .singleFingerPending:
            if totalDist > 6.5 {
                if armedDoubleTapDrag {
                    mode = .singleFingerDragging
                    if touchInputMode == .direct {
                        let startTarget = resolveDirectPoint(gestureStartCentroid)
                        cursor = startTarget
                        actions.append(.mouseMove(nx: startTarget.x, ny: startTarget.y))
                        actions.append(.mouseDown(nx: startTarget.x, ny: startTarget.y, button: .left))
                        actions.append(.haptic(.light))
                        let nextTarget = resolveDirectPoint(centroid)
                        cursor = nextTarget
                        actions.append(.mouseMove(nx: nextTarget.x, ny: nextTarget.y))
                    } else {
                        actions.append(.mouseDown(nx: cursor.x, ny: cursor.y, button: .left))
                        actions.append(.haptic(.light))
                        movePointer(delta: delta, dt: dt, actions: &actions)
                    }
                } else if touchInputMode == .direct {
                    // Phone-intuition Direct Touch: 1-finger drag scrolls smoothly at the touched location.
                    let anchorPoint = resolveDirectPoint(gestureStartCentroid)
                    cursor = anchorPoint
                    mode = .directScrolling
                    let (sdx, sdy) = computeScrollDelta(delta, direct: true)
                    lastScrollTime = latestTime
                    updateScrollVelocity(sdx: sdx, sdy: sdy, dt: dt)
                    actions.append(.scroll(
                        nx: cursor.x, ny: cursor.y,
                        dx: sdx, dy: sdy,
                        phase: .began, momentumPhase: .none
                    ))
                } else {
                    mode = .singleFingerMoving
                    movePointer(delta: delta, dt: dt, actions: &actions)
                }
            }

        case .singleFingerMoving:
            movePointer(delta: delta, dt: dt, actions: &actions)

        case .singleFingerDragging:
            if touchInputMode == .direct {
                let nextTarget = resolveDirectPoint(centroid)
                cursor = nextTarget
                actions.append(.mouseMove(nx: nextTarget.x, ny: nextTarget.y))
            } else {
                movePointer(delta: delta, dt: dt, actions: &actions)
            }

        case .directScrolling:
            let (sdx, sdy) = computeScrollDelta(delta, direct: true)
            if abs(sdx) > 0.01 || abs(sdy) > 0.01 {
                lastScrollTime = latestTime
                updateScrollVelocity(sdx: sdx, sdy: sdy, dt: dt)
                actions.append(.scroll(
                    nx: cursor.x, ny: cursor.y,
                    dx: sdx, dy: sdy,
                    phase: .changed, momentumPhase: .none
                ))
            }

        case .directLongPressed:
            break

        case .heldDrag(let anchor):
            // Drive the drag strictly from touches that moved in THIS event (prefer secondary finger over anchor)
            // so a stationary finger's stale `previousLocation` can never cause phantom pointer jumps.
            let incomingTracked = incoming.compactMap { touches[$0.id] }
            let driver: TrackedTouch? = incomingTracked.first(where: { $0.id != anchor })
                ?? incomingTracked.first(where: { $0.id == anchor })
            if let driver {
                let d = CGPoint(
                    x: driver.currentLocation.x - driver.previousLocation.x,
                    y: driver.currentLocation.y - driver.previousLocation.y
                )
                if abs(d.x) > 0.01 || abs(d.y) > 0.01 {
                    movePointer(delta: d, dt: dt, actions: &actions)
                }
            }

        case .twoFingerPending:
            guard touches.count == 2 else { break }
            let pair = Array(touches.values)
            let v0 = CGPoint(
                x: pair[0].currentLocation.x - pair[0].startLocation.x,
                y: pair[0].currentLocation.y - pair[0].startLocation.y
            )
            let v1 = CGPoint(
                x: pair[1].currentLocation.x - pair[1].startLocation.x,
                y: pair[1].currentLocation.y - pair[1].startLocation.y
            )
            let d0 = Double(hypot(v0.x, v0.y))
            let d1 = Double(hypot(v1.x, v1.y))
            let span = distance(pair[0].currentLocation, pair[1].currentLocation)
            let spanDelta = span - gestureStartSpan
            let absSpanDelta = abs(spanDelta)
            let spanRatioDelta = gestureStartSpan > 1.0 ? (absSpanDelta / gestureStartSpan) : 0.0
            let parallelDot: Double? = (d0 > 6.0 && d1 > 6.0)
                ? Double(v0.x * v1.x + v0.y * v1.y) / (d0 * d1)
                : nil
            let isParallelMotion = (parallelDot ?? 0.0) > 0.55
            let isOpposingMotion = (parallelDot ?? 0.0) < -0.25
            let isZoomingInFromRest = !isCanvasZoomed && spanDelta > 0
            let minPinchPt: Double = isZoomingInFromRest ? 26.0 : 18.0
            let minPinchRatio: Double = isZoomingInFromRest ? 0.16 : 0.12
            let radialAlignmentOK: Bool = {
                if min(d0, d1) >= 6.0 { return true }
                let maxMove = max(d0, d1)
                return maxMove > 1.0 && (absSpanDelta / maxMove) >= 0.70
            }()

            if absSpanDelta >= minPinchPt
                && spanRatioDelta >= minPinchRatio
                && absSpanDelta >= totalDist * 1.15
                && !isParallelMotion
                && radialAlignmentOK {
                mode = .twoFingerPinching
                handlePinch(currentSpan: span, center: centroid, actions: &actions)
            } else if totalDist >= 10.0
                && absSpanDelta < max(16.0, totalDist * 0.60)
                && !isOpposingMotion {
                if touchInputMode == .direct && isCanvasZoomed {
                    // When zoomed in during Direct Touch, 2-finger drag pans the zoomed canvas cleanly.
                    mode = .twoFingerPanning
                    actions.append(.canvasPan(dx: Double(delta.x), dy: Double(delta.y)))
                } else {
                    if touchInputMode == .direct {
                        cursor = resolveDirectPoint(gestureStartCentroid)
                    }
                    mode = .twoFingerScrolling
                    let (sdx, sdy) = computeScrollDelta(delta, direct: touchInputMode == .direct)
                    lastScrollTime = latestTime
                    updateScrollVelocity(sdx: sdx, sdy: sdy, dt: dt)
                    actions.append(.scroll(
                        nx: cursor.x, ny: cursor.y,
                        dx: sdx, dy: sdy,
                        phase: .began, momentumPhase: .none
                    ))
                }
            }
            lastSpan = span

        case .twoFingerPanning:
            guard touches.count == 2 else { break }
            if abs(delta.x) > 0.01 || abs(delta.y) > 0.01 {
                actions.append(.canvasPan(dx: Double(delta.x), dy: Double(delta.y)))
            }

        case .twoFingerScrolling:
            guard touches.count == 2 else { break }
            let (sdx, sdy) = computeScrollDelta(delta, direct: touchInputMode == .direct)
            if abs(sdx) > 0.01 || abs(sdy) > 0.01 {
                lastScrollTime = latestTime
                updateScrollVelocity(sdx: sdx, sdy: sdy, dt: dt)
                actions.append(.scroll(
                    nx: cursor.x, ny: cursor.y,
                    dx: sdx, dy: sdy,
                    phase: .changed, momentumPhase: .none
                ))
            }

        case .twoFingerPinching:
            guard touches.count == 2 else { break }
            let span = currentTwoFingerSpan()
            handlePinch(currentSpan: span, center: centroid, actions: &actions)
            lastSpan = span

        case .threeFingerPending:
            guard touches.count == 3 else { break }
            let elapsed = max(latestTime - gestureStartTime, 0.008)
            let speed = totalDist / elapsed

            if !threeFingerDragEnabled {
                if totalDist >= 34.0 {
                    fireThreeFingerSwipe(dx: totalDisplacement.x, dy: totalDisplacement.y, actions: &actions)
                    mode = .threeFingerSwiped
                }
            } else {
                // Fast directional flick -> Mac Mission Control / App Exposé / Spaces!
                if totalDist >= 36.0 && speed >= 520.0 && elapsed <= 0.22 {
                    fireThreeFingerSwipe(dx: totalDisplacement.x, dy: totalDisplacement.y, actions: &actions)
                    mode = .threeFingerSwiped
                } else if totalDist >= 12.0 && elapsed >= 0.085 && speed < 420.0 {
                    // Steady controlled 3-finger glide -> macOS Three-Finger Drag!
                    mode = .threeFingerDragging
                    if touchInputMode == .direct {
                        let startTarget = resolveDirectPoint(gestureStartCentroid)
                        cursor = startTarget
                        actions.append(.mouseMove(nx: startTarget.x, ny: startTarget.y))
                    }
                    actions.append(.mouseDown(nx: cursor.x, ny: cursor.y, button: .left))
                    actions.append(.haptic(.light))
                    actions.append(.gestureBadge(L10n.tr("三指拖移", "Three-Finger Drag")))
                    movePointer(delta: delta, dt: dt, actions: &actions)
                }
            }

        case .threeFingerDragging:
            movePointer(delta: delta, dt: dt, actions: &actions)

        case .fourFingerPending:
            guard touches.count >= 4 else { break }
            let radius = currentMeanRadius(around: centroid)
            let radiusDelta = radius - gestureStartRadius
            let radiusRatio = gestureStartRadius > 1.0 ? (radius / gestureStartRadius) : 1.0

            if radiusDelta <= -24.0 || (gestureStartRadius > 30.0 && radiusRatio <= 0.74) {
                let action: HostAction = .launchpad
                actions.append(.hostAction(action))
                actions.append(.haptic(.rigid))
                actions.append(.gestureBadge(action.displayName))
                mode = .fourFingerTriggered
            } else if radiusDelta >= 24.0 || (gestureStartRadius > 30.0 && radiusRatio >= 1.28) {
                let action: HostAction = .showDesktop
                actions.append(.hostAction(action))
                actions.append(.haptic(.rigid))
                actions.append(.gestureBadge(action.displayName))
                mode = .fourFingerTriggered
            } else if totalDist >= 46.0 && abs(radiusDelta) < 18.0 {
                // 4-finger swipe fallback (identical to macOS when 3-finger drag is enabled)
                fireThreeFingerSwipe(dx: totalDisplacement.x, dy: totalDisplacement.y, actions: &actions)
                mode = .fourFingerTriggered
            }

        case .idle, .threeFingerSwiped, .fourFingerTriggered:
            break
        }

        lastCentroid = centroid
        return actions
    }

    public func touchesEnded(_ ended: [TouchSample]) -> [GestureAction] {
        var actions: [GestureAction] = []
        let now = ended.first?.timestamp ?? gestureStartTime
        for sample in ended {
            if var existing = touches[sample.id] {
                existing.currentLocation = sample.location
                touches[sample.id] = existing
                maxTouchMovement = max(maxTouchMovement, distance(sample.location, existing.startLocation))
            }
        }
        let finalCentroid = currentCentroid()
        if touches.count == 3 {
            lastFullThreeFingerCentroid = finalCentroid
        }

        var removedAny = false
        for sample in ended {
            if touches.removeValue(forKey: sample.id) != nil {
                removedAny = true
            }
        }
        guard removedAny else { return actions }

        if case .heldDrag(let anchor) = mode {
            if touches[anchor] == nil || touches.isEmpty {
                actions.append(.mouseUp(nx: cursor.x, ny: cursor.y, button: .left))
                actions.append(.haptic(.soft))
                consecutiveTapCount = 0
                if touches.isEmpty {
                    resetGestureState()
                } else {
                    mode = .idle
                    lastCentroid = currentCentroid()
                }
            } else {
                lastCentroid = currentCentroid()
            }
            return actions
        }

        // Wait until all fingers have lifted to finalize single-gesture state cleanly.
        guard touches.isEmpty else {
            lastCentroid = currentCentroid()
            return actions
        }

        let elapsed = now - gestureStartTime
        let totalDisplacement = CGPoint(
            x: finalCentroid.x - gestureStartCentroid.x,
            y: finalCentroid.y - gestureStartCentroid.y
        )
        let totalDist = hypot(totalDisplacement.x, totalDisplacement.y)

        switch mode {
        case .singleFingerPending:
            if peakTouchCount == 1 && elapsed <= 0.28 && totalDist <= 10.0 {
                if (now - lastTapTime) <= 0.30 && distance(finalCentroid, lastTapLocation) <= 28.0 {
                    consecutiveTapCount = min(consecutiveTapCount + 1, 3)
                } else {
                    consecutiveTapCount = 1
                }
                lastTapTime = now
                lastTapLocation = finalCentroid

                if touchInputMode == .direct {
                    let target = resolveDirectPoint(finalCentroid)
                    cursor = target
                    actions.append(.mouseMove(nx: target.x, ny: target.y))
                }
                actions.append(.click(
                    nx: cursor.x, ny: cursor.y,
                    button: .left, clickCount: consecutiveTapCount
                ))
                actions.append(.haptic(consecutiveTapCount >= 2 ? .medium : .light))
                actions.append(.visualRipple(nx: cursor.x, ny: cursor.y, isRightClick: false))
            }

        case .singleFingerDragging:
            actions.append(.mouseUp(nx: cursor.x, ny: cursor.y, button: .left))
            actions.append(.haptic(.soft))
            consecutiveTapCount = 0

        case .twoFingerPending:
            if peakTouchCount == 2 && elapsed <= 0.30 && maxTouchMovement <= 14.0 {
                if touchInputMode == .direct {
                    let target = resolveDirectPoint(gestureStartCentroid)
                    cursor = target
                    actions.append(.mouseMove(nx: target.x, ny: target.y))
                }
                actions.append(.rightClick(nx: cursor.x, ny: cursor.y))
                actions.append(.haptic(.medium))
                actions.append(.visualRipple(nx: cursor.x, ny: cursor.y, isRightClick: true))
            }

        case .twoFingerScrolling, .directScrolling:
            actions.append(.scroll(
                nx: cursor.x, ny: cursor.y,
                dx: 0, dy: 0,
                phase: .ended, momentumPhase: .none
            ))
            let speed = hypot(scrollVelocity.x, scrollVelocity.y)
            if speed >= 45.0 && (now - lastScrollTime) <= Self.scrollPause {
                momentumActive = true
                momentumBegun = false
            } else {
                scrollVelocity = .zero
            }

        case .threeFingerPending:
            let threeDisp = CGPoint(
                x: lastFullThreeFingerCentroid.x - gestureStartCentroid.x,
                y: lastFullThreeFingerCentroid.y - gestureStartCentroid.y
            )
            let threeDist = hypot(threeDisp.x, threeDisp.y)
            // If user lifted after a brisk 3-finger flick that crossed >= 30pt, still fire the swipe!
            if threeDist >= 30.0 && elapsed <= 0.32 {
                fireThreeFingerSwipe(dx: threeDisp.x, dy: threeDisp.y, actions: &actions)
            } else if peakTouchCount == 3 && elapsed < 0.32 && maxTouchMovement < 14.0 {
                // Clean 3-finger stationary tap anywhere -> toggle native keyboard!
                actions.append(.toggleKeyboard)
                actions.append(.haptic(.selection))
            }

        case .threeFingerDragging, .heldDrag:
            actions.append(.mouseUp(nx: cursor.x, ny: cursor.y, button: .left))
            actions.append(.haptic(.soft))

        case .twoFingerPinching:
            actions.append(.canvasPinchEnded)

        case .idle, .singleFingerMoving, .directLongPressed, .twoFingerPanning, .threeFingerSwiped, .fourFingerPending, .fourFingerTriggered:
            break
        }

        resetGestureState()
        return actions
    }

    public func touchesCancelled(_ cancelled: [TouchSample]) -> [GestureAction] {
        // Ignore system cancellations of untracked touches (e.g. a rejected palm graze)
        // while keeping `cancelled.isEmpty` (`cancelInput()`) as a full reset.
        if !cancelled.isEmpty, !cancelled.contains(where: { touches[$0.id] != nil }) {
            return []
        }
        var actions: [GestureAction] = []
        if isDragging {
            actions.append(.mouseUp(nx: cursor.x, ny: cursor.y, button: .left))
        } else if mode == .twoFingerScrolling || mode == .directScrolling {
            actions.append(.scroll(
                nx: cursor.x, ny: cursor.y,
                dx: 0, dy: 0,
                phase: .cancelled, momentumPhase: .none
            ))
        } else if mode == .twoFingerPinching {
            actions.append(.canvasPinchEnded)
        }
        touches.removeAll()
        momentumActive = false
        momentumBegun = false
        scrollVelocity = .zero
        resetGestureState()
        return actions
    }

    /// Advances macOS inertial scroll deceleration at 60–120Hz. Call from a display link while `isMomentumActive`.
    public func tickMomentum(dt: TimeInterval) -> [GestureAction] {
        guard momentumActive, dt > 0 else { return [] }

        let dx = scrollVelocity.x * dt
        let dy = scrollVelocity.y * dt
        let decay = pow(0.92, dt / (1.0 / 60.0))
        scrollVelocity = CGPoint(x: scrollVelocity.x * decay, y: scrollVelocity.y * decay)

        let remainingSpeed = hypot(scrollVelocity.x, scrollVelocity.y)
        if remainingSpeed < 12.0 {
            momentumActive = false
            momentumBegun = false
            scrollVelocity = .zero
            return [
                .scroll(
                    nx: cursor.x, ny: cursor.y,
                    dx: 0, dy: 0,
                    phase: .none, momentumPhase: .end
                )
            ]
        }

        let phase: RemoteMomentumScrollPhase = momentumBegun ? .continue : .begin
        momentumBegun = true
        return [
            .scroll(
                nx: cursor.x, ny: cursor.y,
                dx: dx, dy: dy,
                phase: .none, momentumPhase: phase
            )
        ]
    }

    // MARK: - Private Helpers

    private func resetGestureState() {
        mode = .idle
        peakTouchCount = 0
        armedDoubleTapDrag = false
        maxTouchMovement = 0
        lastFullThreeFingerCentroid = .zero
    }

    private func movePointer(
        delta: CGPoint,
        dt: TimeInterval,
        actions: inout [GestureAction]
    ) {
        let w = max(Double(surfaceSize.width), 200.0)
        let h = max(Double(surfaceSize.height), 150.0)
        let dist = hypot(Double(delta.x), Double(delta.y))
        let speed = dist / max(dt, 0.004)
        // Smooth Apple-like pointer acceleration curve: precision at low speed, swift across big displays.
        let accel = 1.0 + min(speed / 850.0, 1.35)
        let scale = sensitivity * accel

        let dnx = (Double(delta.x) * scale) / w
        let dny = (Double(delta.y) * scale) / h

        cursor = CGPoint(
            x: clamp01(Double(cursor.x) + dnx),
            y: clamp01(Double(cursor.y) + dny)
        )
        actions.append(.mouseMove(nx: cursor.x, ny: cursor.y))
    }

    private func resolveDirectPoint(_ location: CGPoint) -> CGPoint {
        if let mapped = directLocationMapper?(location) {
            return CGPoint(x: clamp01(Double(mapped.x)), y: clamp01(Double(mapped.y)))
        }
        let w = max(Double(surfaceSize.width), 1.0)
        let h = max(Double(surfaceSize.height), 1.0)
        return CGPoint(x: clamp01(Double(location.x) / w), y: clamp01(Double(location.y) / h))
    }

    private func computeScrollDelta(_ delta: CGPoint, direct: Bool = false) -> (Double, Double) {
        // Direct Touch always follows glass/phone scrolling; Trackpad honors `naturalScroll`.
        let sign: Double = (direct || naturalScroll) ? 1.0 : -1.0
        let gain = 1.65
        return (Double(delta.x) * gain * sign, Double(delta.y) * gain * sign)
    }

    private func updateScrollVelocity(sdx: Double, sdy: Double, dt: TimeInterval) {
        let instVx = sdx / max(dt, 0.004)
        let instVy = sdy / max(dt, 0.004)
        let alpha = 0.35
        scrollVelocity = CGPoint(
            x: scrollVelocity.x * (1.0 - alpha) + instVx * alpha,
            y: scrollVelocity.y * (1.0 - alpha) + instVy * alpha
        )
    }

    private func handlePinch(currentSpan: Double, center: CGPoint, actions: inout [GestureAction]) {
        guard lastSpan > 1.0 else { return }
        let ratio = currentSpan / lastSpan
        guard ratio.isFinite, ratio > 0 else { return }
        actions.append(.canvasPinch(scaleDelta: ratio, center: center))
    }

    private func fireThreeFingerSwipe(dx: CGFloat, dy: CGFloat, actions: inout [GestureAction]) {
        let action: HostAction
        if abs(dy) >= abs(dx) {
            action = (dy < 0) ? .missionControl : .appExpose
        } else {
            let swipeLeft = dx < 0
            if naturalScroll {
                action = swipeLeft ? .spaceRight : .spaceLeft
            } else {
                action = swipeLeft ? .spaceLeft : .spaceRight
            }
        }
        actions.append(.hostAction(action))
        actions.append(.haptic(.rigid))
        actions.append(.gestureBadge(action.displayName))
    }

    private func currentCentroid() -> CGPoint {
        guard !touches.isEmpty else { return .zero }
        var sx: CGFloat = 0
        var sy: CGFloat = 0
        for t in touches.values {
            sx += t.currentLocation.x
            sy += t.currentLocation.y
        }
        let n = CGFloat(touches.count)
        return CGPoint(x: sx / n, y: sy / n)
    }

    private func currentTwoFingerSpan() -> Double {
        let list = Array(touches.values)
        guard list.count >= 2 else { return 0 }
        return distance(list[0].currentLocation, list[1].currentLocation)
    }

    private func currentMeanRadius(around centroid: CGPoint) -> Double {
        guard !touches.isEmpty else { return 0 }
        let total = touches.values.reduce(0.0) { acc, t in
            acc + distance(t.currentLocation, centroid)
        }
        return total / Double(touches.count)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        Double(hypot(a.x - b.x, a.y - b.y))
    }

    private func clamp01(_ v: Double) -> Double {
        JustRemoteProtocol.clamp01(v)
    }
}
