import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os

public enum PrivacyFilterDecision: Sendable, Equatable {
    case passThrough
    case suppress
    case emergencyUnlock
}

/// Pure, unit-testable local input filter for Privacy Mode:
/// - Passes through remotely injected events stamped with `remoteEventMagicTag` (`"JRMT"` = `0x4A524D54`).
/// - Triggers emergency local unlock on `⌃⌥⌘Esc` OR 5× rapid `Esc` presses within 2 seconds.
/// - Suppresses stray physical bystander mouse/keyboard input while the black curtain is active.
public struct PrivacyInputFilter: Sendable {
    public static let remoteEventMagicTag: Int64 = 0x4A524D54 // "JRMT"
    public static let rapidEscapeCount: Int = 5
    public static let rapidEscapeWindowSeconds: TimeInterval = 2.0

    private var recentEscapeTimestamps: [Date] = []

    public init() {}

    public mutating func reset() {
        recentEscapeTimestamps.removeAll()
    }

    public mutating func evaluate(
        eventType: CGEventType,
        userData: Int64,
        keyCode: UInt16?,
        flags: CGEventFlags,
        now: Date = Date()
    ) -> PrivacyFilterDecision {
        // Always pass through remotely injected CGEvents from JustRemote InputInjector!
        if userData == Self.remoteEventMagicTag {
            return .passThrough
        }

        if eventType == .keyDown, let keyCode, keyCode == UInt16(kVK_Escape) {
            // Emergency Combo 1: ⌃⌥⌘Esc
            let emergencyCombo: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
            if flags.contains(emergencyCombo) {
                recentEscapeTimestamps.removeAll()
                return .emergencyUnlock
            }

            // Emergency Combo 2: 5× rapid physical Esc within 2 seconds
            let cutoff = now.addingTimeInterval(-Self.rapidEscapeWindowSeconds)
            recentEscapeTimestamps = recentEscapeTimestamps.filter { $0 >= cutoff }
            recentEscapeTimestamps.append(now)
            if recentEscapeTimestamps.count >= Self.rapidEscapeCount {
                recentEscapeTimestamps.removeAll()
                return .emergencyUnlock
            }
            return .suppress
        }

        // Suppress local physical mouse/scroll/keyboard events while Privacy Curtain is active.
        return .suppress
    }
}

/// Manages fail-safe pure-black physical screen curtains excluded from ScreenCaptureKit capture
/// plus an optional `CGEventTap` local input guard with triple fail-safe unlock.
@MainActor
public final class PrivacyCurtainController {
    public nonisolated static let curtainWindowTitle: String = "JustRemotePrivacyCurtain"

    public var onEmergencyUnlock: (@MainActor () -> Void)?
    public var onCurtainWindowIDsChanged: (@MainActor ([CGWindowID]) -> Void)?

    public private(set) var isEnabled: Bool = false
    public private(set) var curtainWindowIDs: [CGWindowID] = []

    private final class EventTapBox: @unchecked Sendable {
        private let lock = NSLock()
        private var eventTap: CFMachPort?
        private var runLoopSource: CFRunLoopSource?

        func install(tap: CFMachPort, source: CFRunLoopSource?) {
            lock.lock()
            eventTap = tap
            runLoopSource = source
            lock.unlock()
        }

        func reEnable() {
            lock.lock()
            let tap = eventTap
            lock.unlock()
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        }

        func teardown() {
            lock.lock()
            let tap = eventTap
            let source = runLoopSource
            eventTap = nil
            runLoopSource = nil
            lock.unlock()
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFMachPortInvalidate(tap)
            }
            if let source {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
        }
    }

    private let isDryRun: Bool
    private var windows: [NSWindow] = []
    private let tapBox = EventTapBox()
    private var screenObserverTask: Task<Void, Never>?
    private let filterLock = OSAllocatedUnfairLock(initialState: PrivacyInputFilter())

    public init(isDryRun: Bool = false) {
        self.isDryRun = isDryRun
    }

    deinit {
        screenObserverTask?.cancel()
        tapBox.teardown()
    }

    /// Enables the pure-black physical screen curtain on all attached displays and activates the local input guard.
    @discardableResult
    public func enable() -> [CGWindowID] {
        guard !isEnabled else { return curtainWindowIDs }
        isEnabled = true
        filterLock.withLock { $0.reset() }

        if isDryRun {
            curtainWindowIDs = []
            return []
        }

        let ids = rebuildCurtainWindows()
        startObservingScreenChanges()
        installEventTapIfPermitted()
        return ids
    }

    /// Rebuilds pure-black `.screenSaver` curtains across all active `NSScreen`s (e.g., when Adaptive Virtual Display
    /// creates, mirrors, or resizes displays). Orders new curtains front BEFORE closing old ones to avoid any flash.
    @discardableResult
    public func refreshCurtainsForScreenChange() -> [CGWindowID] {
        guard isEnabled else { return [] }
        if isDryRun {
            return curtainWindowIDs
        }
        let ids = rebuildCurtainWindows()
        onCurtainWindowIDsChanged?(ids)
        return ids
    }

    /// Simulates a local Mac emergency unlock (e.g. `⌃⌥⌘Esc` or 5× `Esc`) for deterministic automated tests.
    public func simulateLocalEmergencyUnlock() {
        guard isEnabled else { return }
        disable()
        onEmergencyUnlock?()
    }

    /// Tears down all curtain windows and releases the local `CGEventTap` immediately.
    public func disable() {
        screenObserverTask?.cancel()
        screenObserverTask = nil
        removeEventTap()
        for win in windows {
            win.orderOut(nil)
            win.close()
        }
        windows.removeAll()
        curtainWindowIDs = []
        isEnabled = false
        filterLock.withLock { $0.reset() }
    }

    private func startObservingScreenChanges() {
        screenObserverTask?.cancel()
        screenObserverTask = Task { @MainActor [weak self] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didChangeScreenParametersNotification) {
                guard !Task.isCancelled, let self, self.isEnabled else { break }
                _ = self.refreshCurtainsForScreenChange()
            }
        }
    }

    /// Resolves whether the Privacy Curtain copy should display Simplified Chinese (`轻远控`) or English (`JustRemote`),
    /// honoring the user's live `JustRemote.appLanguage` preference (`system` / `zh-Hans` / `en`).
    public static func resolvedIsChinese(
        storedLanguage: String? = UserDefaults.standard.string(forKey: "JustRemote.appLanguage"),
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> Bool {
        switch storedLanguage {
        case "zh-Hans":
            return true
        case "en":
            return false
        default:
            return preferredLanguages.first?.lowercased().hasPrefix("zh") ?? true
        }
    }

    /// Renders an offscreen 2× Retina PNG preview of the OLED Privacy Curtain (for visual QA without locking real monitors).
    public static func renderPreviewPNG(size: CGSize = CGSize(width: 960, height: 600), isChinese: Bool) -> Data? {
        let view = PrivacyCurtainContentView(frame: NSRect(origin: .zero, size: size), isChinese: isChinese)
        view.layoutSubtreeIfNeeded()
        let pixelW = max(1, Int((size.width * 2).rounded()))
        let pixelH = max(1, Int((size.height * 2).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = ctx
        view.displayIgnoringOpacity(view.bounds, in: ctx)
        return rep.representation(using: .png, properties: [:])
    }

    /// Builds a pure-black `.screenSaver` Privacy Curtain window configured with `sharingType = .none`
    /// so macOS WindowServer never composites it into ScreenCaptureKit even during display reconfiguration races.
    public static func makeCurtainWindow(frame: NSRect, isChinese: Bool) -> NSWindow {
        let win = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.title = Self.curtainWindowTitle
        // CRITICAL: Hardware compositor exclusion from millisecond 0 (eliminates SCContentFilter windowID race!).
        win.sharingType = .none
        win.backgroundColor = .black
        win.isOpaque = true
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.level = .screenSaver
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        win.isReleasedWhenClosed = false

        let contentView = PrivacyCurtainContentView(
            frame: NSRect(origin: .zero, size: frame.size),
            isChinese: isChinese
        )
        win.contentView = contentView
        return win
    }

    private func rebuildCurtainWindows() -> [CGWindowID] {
        let oldWindows = self.windows
        let isChinese = Self.resolvedIsChinese()
        var createdWindows: [NSWindow] = []
        var ids: [CGWindowID] = []

        for screen in NSScreen.screens {
            let win = Self.makeCurtainWindow(frame: screen.frame, isChinese: isChinese)
            win.orderFrontRegardless()
            createdWindows.append(win)
            if win.windowNumber > 0 {
                ids.append(CGWindowID(win.windowNumber))
            }
        }

        self.windows = createdWindows
        self.curtainWindowIDs = ids

        for old in oldWindows {
            old.orderOut(nil)
            old.close()
        }
        return ids
    }

    // MARK: - Local Input Guard (`CGEventTap`)

    private func installEventTapIfPermitted() {
        removeEventTap()
        guard AXIsProcessTrusted() else { return }

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.rightMouseUp.rawValue)
            | (1 << CGEventType.mouseMoved.rawValue)
            | (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.rightMouseDragged.rawValue)
            | (1 << CGEventType.scrollWheel.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: Self.eventTapCallback,
            userInfo: userInfo
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        tapBox.install(tap: tap, source: source)
    }

    private func removeEventTap() {
        tapBox.teardown()
    }

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, refcon in
        guard let refcon else { return Unmanaged.passUnretained(event) }
        let controller = Unmanaged<PrivacyCurtainController>.fromOpaque(refcon).takeUnretainedValue()

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            controller.tapBox.reEnable()
            return Unmanaged.passUnretained(event)
        }

        let userData = event.getIntegerValueField(.eventSourceUserData)
        let flags = event.flags
        let keyCode: UInt16? = (type == .keyDown || type == .keyUp)
            ? UInt16(clamping: event.getIntegerValueField(.keyboardEventKeycode))
            : nil

        let decision = controller.filterLock.withLock { filter in
            filter.evaluate(eventType: type, userData: userData, keyCode: keyCode, flags: flags)
        }

        switch decision {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .suppress:
            return nil
        case .emergencyUnlock:
            Task { @MainActor in
                controller.disable()
                controller.onEmergencyUnlock?()
            }
            return nil
        }
    }
}

// MARK: - OLED Lock-Screen Privacy Curtain View (Pure CoreGraphics Separated Two-Wing Brand Mark)

@MainActor
private final class PrivacyCurtainContentView: NSView {
    init(frame frameRect: NSRect, isChinese: Bool) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false

        let logo = PrivacyFoldedPortalMarkView()
        logo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 52),
            logo.heightAnchor.constraint(equalToConstant: 46)
        ])

        let title = NSTextField(labelWithString: isChinese ? "轻远控正在保护屏幕" : "Screen Protected by JustRemote")
        title.font = NSFont.systemFont(ofSize: 17, weight: .medium)
        title.textColor = NSColor(white: 0.50, alpha: 1.0)
        title.alignment = .center

        let subtitle = NSTextField(labelWithString: isChinese ? "本地键鼠已锁定 · 按 ⌃⌥⌘Esc 解除" : "Local input locked · Press ⌃⌥⌘Esc to unlock")
        subtitle.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        subtitle.textColor = NSColor(white: 0.28, alpha: 1.0)
        subtitle.alignment = .center

        stack.addArrangedSubview(logo)
        stack.setCustomSpacing(18, after: logo)
        stack.addArrangedSubview(title)
        stack.setCustomSpacing(7, after: title)
        stack.addArrangedSubview(subtitle)

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -10)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        dirtyRect.fill()
    }
}

@MainActor
private final class PrivacyFoldedPortalMarkView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let rect = bounds.insetBy(dx: 2, dy: 2)
        let w = rect.width
        let h = rect.height
        let minX = rect.minX
        let maxX = rect.maxX
        let midX = rect.midX

        // Exact separated two-wing Folded Continuity Portal geometry matching AppIcon & MenuBarIcon
        let halfGap = w * 0.034
        let outerBottomY = rect.minY + h * 0.04
        let outerTopY = rect.maxY - h * 0.04
        let innerBottomY = rect.minY + h * 0.175
        let innerTopY = rect.maxY - h * 0.175
        let rOuter = min(w, h) * 0.115
        let rInner = min(w, h) * 0.028

        func makeFacet(innerX: CGFloat, outerX: CGFloat) -> CGPath {
            let pInnerBottom = CGPoint(x: innerX, y: innerBottomY)
            let pOuterBottom = CGPoint(x: outerX, y: outerBottomY)
            let pOuterTop = CGPoint(x: outerX, y: outerTopY)
            let pInnerTop = CGPoint(x: innerX, y: innerTopY)
            let innerMid = CGPoint(x: innerX, y: (innerBottomY + innerTopY) * 0.5)

            let path = CGMutablePath()
            path.move(to: innerMid)
            path.addArc(tangent1End: pInnerBottom, tangent2End: pOuterBottom, radius: rInner)
            path.addArc(tangent1End: pOuterBottom, tangent2End: pOuterTop, radius: rOuter)
            path.addArc(tangent1End: pOuterTop, tangent2End: pInnerTop, radius: rOuter)
            path.addArc(tangent1End: pInnerTop, tangent2End: innerMid, radius: rInner)
            path.closeSubpath()
            return path
        }

        // Matte low-luminance silver-gray two-facet depth (zero glare on OLED black!)
        let leftPath = makeFacet(innerX: midX - halfGap, outerX: minX)
        ctx.setFillColor(NSColor(white: 0.30, alpha: 1.0).cgColor)
        ctx.addPath(leftPath)
        ctx.fillPath()

        let rightPath = makeFacet(innerX: midX + halfGap, outerX: maxX)
        ctx.setFillColor(NSColor(white: 0.22, alpha: 1.0).cgColor)
        ctx.addPath(rightPath)
        ctx.fillPath()

        ctx.restoreGState()
    }
}
