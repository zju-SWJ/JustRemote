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
        sourceUnixPID: Int64 = 0,
        now: Date = Date()
    ) -> PrivacyFilterDecision {
        // Pass through remotely injected JustRemote events (magic tag) AND local app-synthesized
        // CGEvents (e.g. Typeless/Skydive/Raycast automated Cmd+V or input, where sourceUnixPID > 0).
        // Physical hardware keyboard/trackpad/mouse events always report sourceUnixPID == 0.
        if userData == Self.remoteEventMagicTag || sourceUnixPID > 0 {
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
        private struct TapState: @unchecked Sendable {
            var eventTap: CFMachPort?
            var runLoopSource: CFRunLoopSource?
        }

        private let lock = OSAllocatedUnfairLock(initialState: TapState())

        func install(tap: CFMachPort, source: CFRunLoopSource?) {
            lock.withLockUnchecked { state in
                state.eventTap = tap
                state.runLoopSource = source
            }
        }

        func reEnable() {
            let tap = lock.withLockUnchecked { $0.eventTap }
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        }

        func teardown() {
            let (tap, source) = lock.withLockUnchecked { state -> (CFMachPort?, CFRunLoopSource?) in
                let t = state.eventTap
                let s = state.runLoopSource
                state.eventTap = nil
                state.runLoopSource = nil
                return (t, s)
            }
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFMachPortInvalidate(tap)
            }
            if let source {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
        }
    }

    /// Holds live and retiring curtain `NSWindow`s so `deinit` can guarantee window teardown on the main thread.
    private final class CurtainWindowBox: @unchecked Sendable {
        var active: [NSWindow] = []
        var retiring: [NSWindow] = []

        func closeAll() {
            let remaining = active + retiring
            active.removeAll()
            retiring.removeAll()
            guard !remaining.isEmpty else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    for win in remaining {
                        win.orderOut(nil)
                        win.close()
                    }
                }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        for win in remaining {
                            win.orderOut(nil)
                            win.close()
                        }
                    }
                }
            }
        }
    }

    private let isDryRun: Bool
    private let windowBox = CurtainWindowBox()
    private var retireTask: Task<Void, Never>?
    private let tapBox = EventTapBox()
    private var screenObserverTask: Task<Void, Never>?
    private let filterLock = OSAllocatedUnfairLock(initialState: PrivacyInputFilter())

    public init(isDryRun: Bool = false) {
        self.isDryRun = isDryRun
    }

    deinit {
        screenObserverTask?.cancel()
        retireTask?.cancel()
        tapBox.teardown()
        windowBox.closeAll()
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
        retireTask?.cancel()
        retireTask = nil
        removeEventTap()
        windowBox.closeAll()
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
        HostLanguage.isChinese(storedLanguage: storedLanguage, preferredLanguages: preferredLanguages)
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
        // CRITICAL: Keep the curtain non-opaque (`isOpaque = false`, `alphaValue = 0.996`, `floor(0.996 * 255) = 253 < 255`)
        // so macOS WindowServer NEVER marks underlying Electron/Chromium/WeChat windows as occluded
        // (`occlusionState == []`), which would otherwise pause their GPU compositor repaints while visually remaining pure black.
        win.backgroundColor = .clear
        win.isOpaque = false
        win.alphaValue = 0.996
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

    /// Reconciles existing curtain windows in-place against `targetFrames` so display resolution/mirror changes
    /// reuse existing `NSWindow` instances with zero destroy/recreate flicker, only adding or retiring windows
    /// when the display count actually changes.
    public static func reconcileCurtainWindows(
        existing: [NSWindow],
        targetFrames: [NSRect],
        isChinese: Bool
    ) -> (kept: [NSWindow], retired: [NSWindow]) {
        var kept: [NSWindow] = []
        kept.reserveCapacity(targetFrames.count)

        for (index, frame) in targetFrames.enumerated() {
            if index < existing.count {
                let win = existing[index]
                if win.frame != frame {
                    win.setFrame(frame, display: true)
                }
                win.orderFrontRegardless()
                kept.append(win)
            } else {
                let win = makeCurtainWindow(frame: frame, isChinese: isChinese)
                win.displayIfNeeded()
                win.orderFrontRegardless()
                kept.append(win)
            }
        }

        let retired = existing.count > targetFrames.count ? Array(existing[targetFrames.count...]) : []
        return (kept, retired)
    }

    private func rebuildCurtainWindows() -> [CGWindowID] {
        let isChinese = Self.resolvedIsChinese()
        let targetFrames = NSScreen.screens.map(\.frame)
        let (kept, newlyRetired) = Self.reconcileCurtainWindows(
            existing: windowBox.active,
            targetFrames: targetFrames,
            isChinese: isChinese
        )

        windowBox.active = kept
        let ids: [CGWindowID] = kept.compactMap { win in
            win.windowNumber > 0 ? CGWindowID(win.windowNumber) : nil
        }
        self.curtainWindowIDs = ids

        if !newlyRetired.isEmpty {
            windowBox.retiring.append(contentsOf: newlyRetired)
            retireTask?.cancel()
            retireTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard !Task.isCancelled, let self, self.isEnabled else { return }
                let toClose = self.windowBox.retiring
                self.windowBox.retiring.removeAll()
                self.retireTask = nil
                for win in toClose {
                    win.orderOut(nil)
                    win.close()
                }
            }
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
            | (1 << CGEventType.otherMouseDown.rawValue)
            | (1 << CGEventType.otherMouseUp.rawValue)
            | (1 << CGEventType.mouseMoved.rawValue)
            | (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.rightMouseDragged.rawValue)
            | (1 << CGEventType.otherMouseDragged.rawValue)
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
        let sourceUnixPID = event.getIntegerValueField(.eventSourceUnixProcessID)
        let flags = event.flags
        let keyCode: UInt16? = (type == .keyDown || type == .keyUp)
            ? UInt16(clamping: event.getIntegerValueField(.keyboardEventKeycode))
            : nil

        let decision = controller.filterLock.withLock { filter in
            filter.evaluate(
                eventType: type,
                userData: userData,
                keyCode: keyCode,
                flags: flags,
                sourceUnixPID: sourceUnixPID
            )
        }

        switch decision {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .suppress:
            return nil
        case .emergencyUnlock:
            Task { @MainActor in
                controller.simulateLocalEmergencyUnlock()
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

        let logo = NSImageView()
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.contentTintColor = NSColor(white: 0.30, alpha: 1.0)
        if let brandTemplate = Bundle.main.image(forResource: "MenuBarIcon") {
            let icon = brandTemplate.copy() as? NSImage ?? brandTemplate
            icon.isTemplate = true
            logo.image = icon
        } else {
            logo.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
        }
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 46),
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
