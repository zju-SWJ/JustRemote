import CoreGraphics
import Foundation
import UIKit

// MARK: - Taptic Engine Haptic Feedback

public enum HapticStyle: Equatable, Sendable { case light, medium, rigid, soft, selection, success, warning }

@MainActor
public enum HapticFeedback {
    public static var isEnabled = true
    private static let lightGen = UIImpactFeedbackGenerator(style: .light)
    private static let mediumGen = UIImpactFeedbackGenerator(style: .medium)
    private static let rigidGen = UIImpactFeedbackGenerator(style: .rigid)
    private static let softGen = UIImpactFeedbackGenerator(style: .soft)
    private static let selectionGen = UISelectionFeedbackGenerator()
    private static let notificationGen = UINotificationFeedbackGenerator()

    public static func prepare() {
        guard isEnabled else { return }
        lightGen.prepare(); mediumGen.prepare(); rigidGen.prepare(); selectionGen.prepare()
    }

    public static func trigger(_ style: HapticStyle) {
        guard isEnabled else { return }
        switch style {
        case .light: lightGen.impactOccurred()
        case .medium: mediumGen.impactOccurred()
        case .rigid: rigidGen.impactOccurred()
        case .soft: softGen.impactOccurred()
        case .selection: selectionGen.selectionChanged()
        case .success: notificationGen.notificationOccurred(.success)
        case .warning: notificationGen.notificationOccurred(.warning)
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
        self.id = id; self.location = location; self.timestamp = timestamp
    }
}

public enum GestureAction: Equatable, Sendable {
    case mouseMove(nx: Double, ny: Double)
    case mouseDown(nx: Double, ny: Double, button: RemoteMouseButton)
    case mouseUp(nx: Double, ny: Double, button: RemoteMouseButton)
    case click(nx: Double, ny: Double, button: RemoteMouseButton, clickCount: Int)
    case rightClick(nx: Double, ny: Double)
    case scroll(nx: Double, ny: Double, dx: Double, dy: Double, phase: RemoteScrollPhase, momentumPhase: RemoteMomentumScrollPhase)
    case hostAction(HostAction)
    case canvasPinch(scaleDelta: Double, center: CGPoint)
    case canvasPinchEnded
    case canvasPan(dx: Double, dy: Double)
    case toggleKeyboard
    case haptic(HapticStyle)
    case visualRipple(nx: Double, ny: Double, isRightClick: Bool)
    case gestureBadge(String)
}

public final class MacGestureEngine {
    public var sensitivity: Double = 1.25
    public var naturalScroll = true
    public var threeFingerDragEnabled = true
    public var touchInputMode: TouchInputMode = .trackpad
    public var isCanvasZoomed = false
    public var directLocationMapper: ((CGPoint) -> CGPoint?)?
    public var surfaceSize = CGSize(width: 400, height: 300)
    public var cursor = CGPoint(x: 0.5, y: 0.5)

    private enum Mode: Equatable {
        case idle, singleFingerPending, singleFingerMoving, singleFingerDragging
        case directScrolling, directLongPressed, heldDrag(anchor: Int)
        case twoFingerPending, twoFingerScrolling, twoFingerPanning, twoFingerPinching
        case threeFingerPending, threeFingerDragging, threeFingerSwiped
        case fourFingerPending, fourFingerTriggered
    }

    private struct TrackedTouch {
        var id: Int
        var startLocation, currentLocation, previousLocation: CGPoint
        var startTime, lastTime: TimeInterval
    }

    private var mode: Mode = .idle
    private var touches: [Int: TrackedTouch] = [:]
    private var peakTouchCount = 0
    private var gestureStartTime: TimeInterval = 0
    private var gestureStartCentroid = CGPoint.zero, lastCentroid = CGPoint.zero, lastFullThreeFingerCentroid = CGPoint.zero
    private var maxTouchMovement: Double = 0, gestureStartSpan: Double = 0, lastSpan: Double = 0, gestureStartRadius: Double = 0
    private var lastTapTime: TimeInterval = -10, lastTapLocation = CGPoint.zero
    private var consecutiveTapCount = 0, armedDoubleTapDrag = false
    private var scrollVelocity = CGPoint.zero, lastScrollTime: TimeInterval = 0
    private static let tapWindowSec: TimeInterval = 0.30
    private static let tapSlopPt: Double = 10.0
    private static let multiTapSlopPt: Double = 14.0
    private static let doubleTapRadiusPt: Double = 28.0
    private static let dragSlopPt: Double = 6.5
    private static let pinchMinSpanPt: Double = 18.0
    private static let swipeCommitPt: Double = 34.0
    private static let scrollPause: TimeInterval = 0.10
    private static let minFrameDt: TimeInterval = 0.004
    private static let scrollGain: Double = 1.65
    private var momentumActive = false, momentumBegun = false

    public var isMomentumActive: Bool { momentumActive }
    public var isDragging: Bool {
        switch mode {
        case .singleFingerDragging, .heldDrag, .threeFingerDragging: return true
        default: return false
        }
    }

    public init() {}

    public func applyPreferences(_ prefs: UserPreferences) {
        sensitivity = prefs.trackpadSensitivity; naturalScroll = prefs.naturalScroll
    }

    public func syncRemoteCursor(nx: Double, ny: Double) {
        cursor = CGPoint(x: JustRemoteProtocol.clamp01(nx), y: JustRemoteProtocol.clamp01(ny))
    }

    public func beginHoldDrag() -> [GestureAction] {
        guard mode == .singleFingerPending, let anchor = touches.keys.first else { return [] }
        if touchInputMode == .direct {
            guard let loc = touches[anchor]?.currentLocation else { return [] }
            let target = resolveDirectPoint(loc)
            cursor = target; mode = .directLongPressed; consecutiveTapCount = 0
            return [.mouseMove(nx: target.x, ny: target.y), .rightClick(nx: target.x, ny: target.y),
                    .haptic(.medium), .visualRipple(nx: target.x, ny: target.y, isRightClick: true)]
        }
        mode = .heldDrag(anchor: anchor)
        return [.mouseDown(nx: cursor.x, ny: cursor.y, button: .left), .haptic(.medium)]
    }

    // MARK: - Touch Lifecycle

    public func touchesBegan(_ incoming: [TouchSample]) -> [GestureAction] {
        var actions: [GestureAction] = []
        if momentumActive {
            momentumActive = false; momentumBegun = false; scrollVelocity = .zero
            actions.append(.scroll(nx: cursor.x, ny: cursor.y, dx: 0, dy: 0, phase: .none, momentumPhase: .end))
        }
        let now = incoming.first?.timestamp ?? 0
        if mode == .singleFingerDragging || mode == .directLongPressed { return actions }
        if (mode == .singleFingerMoving || mode == .directScrolling),
           touches.count == 1, incoming.count == 1, ((now - gestureStartTime) > 0.14 || maxTouchMovement > 24.0) { return actions }

        let wasEmpty = touches.isEmpty
        for s in incoming {
            touches[s.id] = TrackedTouch(id: s.id, startLocation: s.location, currentLocation: s.location,
                                         previousLocation: s.location, startTime: s.timestamp, lastTime: s.timestamp)
        }
        peakTouchCount = max(peakTouchCount, touches.count)
        if case .heldDrag = mode { lastCentroid = currentCentroid(); return actions }
        if wasEmpty { gestureStartTime = now; armedDoubleTapDrag = false }

        let centroid = currentCentroid()
        switch touches.count {
        case 1:
            gestureStartCentroid = centroid; lastCentroid = centroid; maxTouchMovement = 0
            if (now - lastTapTime) <= Self.tapWindowSec, distance(centroid, lastTapLocation) <= Self.doubleTapRadiusPt { armedDoubleTapDrag = true }
            mode = .singleFingerPending
        case 2:
            cancelActiveScrollIfNeeded(in: &actions)
            reanchorMultiTouch(now: now, centroid: centroid, resetTouchStarts: true)
            gestureStartSpan = currentTwoFingerSpan(); lastSpan = gestureStartSpan
            mode = .twoFingerPending
        case 3:
            cancelActiveScrollIfNeeded(in: &actions)
            reanchorMultiTouch(now: now, centroid: centroid, resetTouchStarts: true)
            lastFullThreeFingerCentroid = centroid
            mode = .threeFingerPending
        default:
            if mode == .threeFingerDragging { actions.append(.mouseUp(nx: cursor.x, ny: cursor.y, button: .left)) }
            else { cancelActiveScrollIfNeeded(in: &actions) }
            reanchorMultiTouch(now: now, centroid: centroid, resetTouchStarts: false)
            gestureStartRadius = currentMeanRadius(around: centroid)
            mode = .fourFingerPending
        }
        return actions
    }

    public func touchesMoved(_ incoming: [TouchSample]) -> [GestureAction] {
        guard !incoming.isEmpty else { return [] }
        var actions: [GestureAction] = []
        var maxDt: TimeInterval = 0, latestTime = gestureStartTime, matched = false
        for s in incoming {
            guard var t = touches[s.id] else { continue }
            matched = true
            maxDt = max(maxDt, max(s.timestamp - t.lastTime, 0.001))
            latestTime = max(latestTime, s.timestamp)
            t.previousLocation = t.currentLocation; t.currentLocation = s.location; t.lastTime = s.timestamp
            touches[s.id] = t
            maxTouchMovement = max(maxTouchMovement, distance(s.location, t.startLocation))
        }
        guard matched else { return [] }

        let dt = max(maxDt, 1.0 / 120.0)
        let centroid = currentCentroid()
        if touches.count == 3 { lastFullThreeFingerCentroid = centroid }
        let delta = CGPoint(x: centroid.x - lastCentroid.x, y: centroid.y - lastCentroid.y)
        let totalDisp = CGPoint(x: centroid.x - gestureStartCentroid.x, y: centroid.y - gestureStartCentroid.y)
        let totalDist = hypot(totalDisp.x, totalDisp.y)

        switch mode {
        case .singleFingerPending:
            guard totalDist > Self.dragSlopPt else { break }
            if armedDoubleTapDrag {
                mode = .singleFingerDragging
                if touchInputMode == .direct {
                    let start = resolveDirectPoint(gestureStartCentroid), next = resolveDirectPoint(centroid)
                    cursor = next
                    actions += [.mouseMove(nx: start.x, ny: start.y), .mouseDown(nx: start.x, ny: start.y, button: .left),
                                .haptic(.light), .mouseMove(nx: next.x, ny: next.y)]
                } else {
                    actions += [.mouseDown(nx: cursor.x, ny: cursor.y, button: .left), .haptic(.light)]
                    movePointer(delta: delta, dt: dt, actions: &actions)
                }
            } else if touchInputMode == .direct {
                cursor = resolveDirectPoint(gestureStartCentroid); mode = .directScrolling
                emitScroll(delta: delta, direct: true, phase: .began, dt: dt, time: latestTime, actions: &actions)
            } else {
                mode = .singleFingerMoving
                movePointer(delta: delta, dt: dt, actions: &actions)
            }

        case .singleFingerMoving, .threeFingerDragging:
            movePointer(delta: delta, dt: dt, actions: &actions)

        case .singleFingerDragging:
            if touchInputMode == .direct {
                cursor = resolveDirectPoint(centroid)
                actions.append(.mouseMove(nx: cursor.x, ny: cursor.y))
            } else { movePointer(delta: delta, dt: dt, actions: &actions) }

        case .directScrolling:
            emitScroll(delta: delta, direct: true, phase: .changed, dt: dt, time: latestTime, actions: &actions)

        case .heldDrag(let anchor):
            let moved = incoming.compactMap { touches[$0.id] }
            if let driver = moved.first(where: { $0.id != anchor }) ?? moved.first(where: { $0.id == anchor }) {
                let d = CGPoint(x: driver.currentLocation.x - driver.previousLocation.x, y: driver.currentLocation.y - driver.previousLocation.y)
                if abs(d.x) > 0.01 || abs(d.y) > 0.01 { movePointer(delta: d, dt: dt, actions: &actions) }
            }

        case .twoFingerPending:
            guard touches.count == 2 else { break }
            let pair = Array(touches.values)
            let v0 = CGPoint(x: pair[0].currentLocation.x - pair[0].startLocation.x, y: pair[0].currentLocation.y - pair[0].startLocation.y)
            let v1 = CGPoint(x: pair[1].currentLocation.x - pair[1].startLocation.x, y: pair[1].currentLocation.y - pair[1].startLocation.y)
            let d0 = Double(hypot(v0.x, v0.y)), d1 = Double(hypot(v1.x, v1.y))
            let span = distance(pair[0].currentLocation, pair[1].currentLocation)
            let spanDelta = span - gestureStartSpan, absSpan = abs(spanDelta)
            let spanRatio = gestureStartSpan > 1.0 ? absSpan / gestureStartSpan : 0
            let dot: Double? = (d0 > 6.0 && d1 > 6.0) ? Double(v0.x * v1.x + v0.y * v1.y) / (d0 * d1) : nil
            let zoomInFromRest = !isCanvasZoomed && spanDelta > 0
            let radialOK = min(d0, d1) >= 6.0 || (max(d0, d1) > 1.0 && absSpan / max(d0, d1) >= 0.70)

            if absSpan >= (zoomInFromRest ? Self.pinchMinSpanPt * 1.45 : Self.pinchMinSpanPt), spanRatio >= (zoomInFromRest ? 0.16 : 0.12),
               absSpan >= totalDist * 1.15, (dot ?? 0) <= 0.55, radialOK {
                mode = .twoFingerPinching
                handlePinch(currentSpan: span, center: centroid, actions: &actions)
            } else if totalDist >= Self.tapSlopPt, absSpan < max(Self.pinchMinSpanPt - 2.0, totalDist * 0.60), (dot ?? 0) >= -0.25 {
                if touchInputMode == .direct && isCanvasZoomed {
                    mode = .twoFingerPanning
                    actions.append(.canvasPan(dx: Double(delta.x), dy: Double(delta.y)))
                } else {
                    if touchInputMode == .direct { cursor = resolveDirectPoint(gestureStartCentroid) }
                    mode = .twoFingerScrolling
                    emitScroll(delta: delta, direct: touchInputMode == .direct, phase: .began, dt: dt, time: latestTime, actions: &actions)
                }
            }
            lastSpan = span

        case .twoFingerPanning:
            if touches.count == 2, abs(delta.x) > 0.01 || abs(delta.y) > 0.01 {
                actions.append(.canvasPan(dx: Double(delta.x), dy: Double(delta.y)))
            }

        case .twoFingerScrolling:
            if touches.count == 2 {
                emitScroll(delta: delta, direct: touchInputMode == .direct, phase: .changed, dt: dt, time: latestTime, actions: &actions)
            }

        case .twoFingerPinching:
            guard touches.count == 2 else { break }
            let span = currentTwoFingerSpan()
            handlePinch(currentSpan: span, center: centroid, actions: &actions)
            lastSpan = span

        case .threeFingerPending:
            guard touches.count == 3 else { break }
            let elapsed = max(latestTime - gestureStartTime, 0.008), speed = totalDist / elapsed
            if !threeFingerDragEnabled {
                if totalDist >= Self.swipeCommitPt { fireThreeFingerSwipe(dx: totalDisp.x, dy: totalDisp.y, actions: &actions); mode = .threeFingerSwiped }
            } else if totalDist >= Self.swipeCommitPt && speed >= 520.0 && elapsed <= 0.22 {
                fireThreeFingerSwipe(dx: totalDisp.x, dy: totalDisp.y, actions: &actions); mode = .threeFingerSwiped
            } else if totalDist >= Self.tapSlopPt + 2.0 && elapsed >= 0.085 && speed < 420.0 {
                mode = .threeFingerDragging
                if touchInputMode == .direct {
                    cursor = resolveDirectPoint(gestureStartCentroid)
                    actions.append(.mouseMove(nx: cursor.x, ny: cursor.y))
                }
                actions += [.mouseDown(nx: cursor.x, ny: cursor.y, button: .left), .haptic(.light),
                            .gestureBadge(L10n.tr("三指拖移", "Three-Finger Drag"))]
                movePointer(delta: delta, dt: dt, actions: &actions)
            }

        case .fourFingerPending:
            guard touches.count >= 4 else { break }
            let radius = currentMeanRadius(around: centroid), dR = radius - gestureStartRadius
            let ratio = gestureStartRadius > 1.0 ? radius / gestureStartRadius : 1.0
            if dR <= -24.0 || (gestureStartRadius > 30.0 && ratio <= 0.74) {
                actions += [.hostAction(.launchpad), .haptic(.rigid), .gestureBadge(HostAction.launchpad.displayName)]
                mode = .fourFingerTriggered
            } else if dR >= 24.0 || (gestureStartRadius > 30.0 && ratio >= 1.28) {
                actions += [.hostAction(.showDesktop), .haptic(.rigid), .gestureBadge(HostAction.showDesktop.displayName)]
                mode = .fourFingerTriggered
            } else if totalDist >= 46.0 && abs(dR) < 18.0 {
                fireThreeFingerSwipe(dx: totalDisp.x, dy: totalDisp.y, actions: &actions); mode = .fourFingerTriggered
            }

        case .idle, .directLongPressed, .threeFingerSwiped, .fourFingerTriggered:
            break
        }
        lastCentroid = centroid
        return actions
    }

    public func touchesEnded(_ ended: [TouchSample]) -> [GestureAction] {
        var actions: [GestureAction] = []
        let now = ended.first?.timestamp ?? gestureStartTime
        for s in ended {
            if var t = touches[s.id] {
                t.currentLocation = s.location; touches[s.id] = t
                maxTouchMovement = max(maxTouchMovement, distance(s.location, t.startLocation))
            }
        }
        let finalCentroid = currentCentroid()
        if touches.count == 3 { lastFullThreeFingerCentroid = finalCentroid }
        var removedAny = false
        for s in ended where touches.removeValue(forKey: s.id) != nil { removedAny = true }
        guard removedAny else { return actions }

        if case .heldDrag(let anchor) = mode {
            if touches[anchor] == nil || touches.isEmpty {
                actions += [.mouseUp(nx: cursor.x, ny: cursor.y, button: .left), .haptic(.soft)]
                consecutiveTapCount = 0
                if touches.isEmpty { resetGestureState() } else { mode = .idle; lastCentroid = currentCentroid() }
            } else { lastCentroid = currentCentroid() }
            return actions
        }
        guard touches.isEmpty else { lastCentroid = currentCentroid(); return actions }

        let elapsed = now - gestureStartTime
        let totalDist = distance(finalCentroid, gestureStartCentroid)
        switch mode {
        case .singleFingerPending:
            if peakTouchCount == 1 && elapsed <= Self.tapWindowSec && totalDist <= Self.tapSlopPt {
                consecutiveTapCount = ((now - lastTapTime) <= Self.tapWindowSec && distance(finalCentroid, lastTapLocation) <= Self.doubleTapRadiusPt)
                    ? min(consecutiveTapCount + 1, 3) : 1
                lastTapTime = now; lastTapLocation = finalCentroid
                if touchInputMode == .direct {
                    cursor = resolveDirectPoint(finalCentroid)
                    actions.append(.mouseMove(nx: cursor.x, ny: cursor.y))
                }
                actions += [.click(nx: cursor.x, ny: cursor.y, button: .left, clickCount: consecutiveTapCount),
                            .haptic(consecutiveTapCount >= 2 ? .medium : .light),
                            .visualRipple(nx: cursor.x, ny: cursor.y, isRightClick: false)]
            }
        case .singleFingerDragging:
            actions += [.mouseUp(nx: cursor.x, ny: cursor.y, button: .left), .haptic(.soft)]
            consecutiveTapCount = 0
        case .twoFingerPending:
            if peakTouchCount == 2 && elapsed <= Self.tapWindowSec && maxTouchMovement <= Self.multiTapSlopPt {
                if touchInputMode == .direct {
                    cursor = resolveDirectPoint(gestureStartCentroid)
                    actions.append(.mouseMove(nx: cursor.x, ny: cursor.y))
                }
                actions += [.rightClick(nx: cursor.x, ny: cursor.y), .haptic(.medium),
                            .visualRipple(nx: cursor.x, ny: cursor.y, isRightClick: true)]
            }
        case .twoFingerScrolling, .directScrolling:
            actions.append(.scroll(nx: cursor.x, ny: cursor.y, dx: 0, dy: 0, phase: .ended, momentumPhase: .none))
            if hypot(scrollVelocity.x, scrollVelocity.y) >= 45.0 && (now - lastScrollTime) <= Self.scrollPause {
                momentumActive = true; momentumBegun = false
            } else { scrollVelocity = .zero }
        case .threeFingerPending:
            let d = CGPoint(x: lastFullThreeFingerCentroid.x - gestureStartCentroid.x, y: lastFullThreeFingerCentroid.y - gestureStartCentroid.y)
            if hypot(d.x, d.y) >= Self.swipeCommitPt - 4.0 && elapsed <= Self.tapWindowSec { fireThreeFingerSwipe(dx: d.x, dy: d.y, actions: &actions) }
            else if peakTouchCount == 3 && elapsed <= Self.tapWindowSec && maxTouchMovement < Self.multiTapSlopPt { actions += [.toggleKeyboard, .haptic(.selection)] }
        case .threeFingerDragging, .heldDrag:
            actions += [.mouseUp(nx: cursor.x, ny: cursor.y, button: .left), .haptic(.soft)]
        case .twoFingerPinching:
            actions.append(.canvasPinchEnded)
        default: break
        }
        resetGestureState()
        return actions
    }

    public func touchesCancelled(_ cancelled: [TouchSample]) -> [GestureAction] {
        if !cancelled.isEmpty, !cancelled.contains(where: { touches[$0.id] != nil }) { return [] }
        var actions: [GestureAction] = []
        if isDragging { actions.append(.mouseUp(nx: cursor.x, ny: cursor.y, button: .left)) }
        else if mode == .twoFingerPinching { actions.append(.canvasPinchEnded) }
        else { cancelActiveScrollIfNeeded(in: &actions) }
        touches.removeAll(); momentumActive = false; momentumBegun = false; scrollVelocity = .zero
        resetGestureState()
        return actions
    }

    public func tickMomentum(dt: TimeInterval) -> [GestureAction] {
        guard momentumActive, dt > 0 else { return [] }
        let dx = scrollVelocity.x * dt, dy = scrollVelocity.y * dt
        let decay = pow(0.92, dt / (1.0 / 60.0))
        scrollVelocity = CGPoint(x: scrollVelocity.x * decay, y: scrollVelocity.y * decay)
        if hypot(scrollVelocity.x, scrollVelocity.y) < 12.0 {
            momentumActive = false; momentumBegun = false; scrollVelocity = .zero
            return [.scroll(nx: cursor.x, ny: cursor.y, dx: 0, dy: 0, phase: .none, momentumPhase: .end)]
        }
        let phase: RemoteMomentumScrollPhase = momentumBegun ? .continue : .begin
        momentumBegun = true
        return [.scroll(nx: cursor.x, ny: cursor.y, dx: dx, dy: dy, phase: .none, momentumPhase: phase)]
    }

    // MARK: - Private Helpers

    private func resetGestureState() {
        mode = .idle; peakTouchCount = 0; armedDoubleTapDrag = false; maxTouchMovement = 0; lastFullThreeFingerCentroid = .zero
    }

    private func cancelActiveScrollIfNeeded(in actions: inout [GestureAction]) {
        guard mode == .twoFingerScrolling || mode == .directScrolling else { return }
        actions.append(.scroll(nx: cursor.x, ny: cursor.y, dx: 0, dy: 0, phase: .cancelled, momentumPhase: .none))
        scrollVelocity = .zero
    }

    private func reanchorMultiTouch(now: TimeInterval, centroid: CGPoint, resetTouchStarts: Bool) {
        armedDoubleTapDrag = false; gestureStartTime = now; gestureStartCentroid = centroid; lastCentroid = centroid; maxTouchMovement = 0
        if resetTouchStarts {
            for k in touches.keys {
                if var t = touches[k] { t.startLocation = t.currentLocation; touches[k] = t }
            }
        }
    }

    private func emitScroll(delta: CGPoint, direct: Bool, phase: RemoteScrollPhase, dt: TimeInterval, time: TimeInterval, actions: inout [GestureAction]) {
        let sign: Double = (direct || naturalScroll) ? 1.0 : -1.0
        let sdx = Double(delta.x) * Self.scrollGain * sign, sdy = Double(delta.y) * Self.scrollGain * sign
        guard phase == .began || abs(sdx) > 0.01 || abs(sdy) > 0.01 else { return }
        lastScrollTime = time
        let denom = max(dt, Self.minFrameDt)
        scrollVelocity = CGPoint(x: scrollVelocity.x * 0.65 + (sdx / denom) * 0.35, y: scrollVelocity.y * 0.65 + (sdy / denom) * 0.35)
        actions.append(.scroll(nx: cursor.x, ny: cursor.y, dx: sdx, dy: sdy, phase: phase, momentumPhase: .none))
    }

    private func movePointer(delta: CGPoint, dt: TimeInterval, actions: inout [GestureAction]) {
        let w = max(Double(surfaceSize.width), 200.0), h = max(Double(surfaceSize.height), 150.0)
        let speed = hypot(Double(delta.x), Double(delta.y)) / max(dt, Self.minFrameDt)
        let scale = sensitivity * (1.0 + min(speed / 850.0, 1.35))
        cursor = CGPoint(
            x: JustRemoteProtocol.clamp01(Double(cursor.x) + (Double(delta.x) * scale) / w),
            y: JustRemoteProtocol.clamp01(Double(cursor.y) + (Double(delta.y) * scale) / h)
        )
        actions.append(.mouseMove(nx: cursor.x, ny: cursor.y))
    }

    private func resolveDirectPoint(_ location: CGPoint) -> CGPoint {
        if let mapped = directLocationMapper?(location) {
            return CGPoint(x: JustRemoteProtocol.clamp01(Double(mapped.x)), y: JustRemoteProtocol.clamp01(Double(mapped.y)))
        }
        return CGPoint(x: JustRemoteProtocol.clamp01(Double(location.x) / max(Double(surfaceSize.width), 1.0)),
                       y: JustRemoteProtocol.clamp01(Double(location.y) / max(Double(surfaceSize.height), 1.0)))
    }

    private func handlePinch(currentSpan: Double, center: CGPoint, actions: inout [GestureAction]) {
        guard lastSpan > 1.0 else { return }
        let ratio = currentSpan / lastSpan
        if ratio.isFinite, ratio > 0 { actions.append(.canvasPinch(scaleDelta: ratio, center: center)) }
    }

    private func fireThreeFingerSwipe(dx: CGFloat, dy: CGFloat, actions: inout [GestureAction]) {
        let action: HostAction = abs(dy) >= abs(dx)
            ? (dy < 0 ? .missionControl : .appExpose)
            : ((dx < 0) == naturalScroll ? .spaceRight : .spaceLeft)
        actions += [.hostAction(action), .haptic(.rigid), .gestureBadge(action.displayName)]
    }

    private func currentCentroid() -> CGPoint {
        guard !touches.isEmpty else { return .zero }
        let sum = touches.values.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.currentLocation.x, y: $0.y + $1.currentLocation.y) }
        return CGPoint(x: sum.x / CGFloat(touches.count), y: sum.y / CGFloat(touches.count))
    }

    private func currentTwoFingerSpan() -> Double {
        let list = Array(touches.values)
        return list.count >= 2 ? distance(list[0].currentLocation, list[1].currentLocation) : 0
    }

    private func currentMeanRadius(around centroid: CGPoint) -> Double {
        touches.isEmpty ? 0 : touches.values.reduce(0.0) { $0 + distance($1.currentLocation, centroid) } / Double(touches.count)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double { Double(hypot(a.x - b.x, a.y - b.y)) }
}
