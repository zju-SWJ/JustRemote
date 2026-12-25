import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os

public enum PrivacyFilterDecision: Sendable, Equatable { case passThrough, suppress, emergencyUnlock }

public struct PrivacyInputFilter: Sendable {
    public static let remoteEventMagicTag: Int64 = 0x4A524D54 // "JRMT"
    public static let rapidEscapeCount = 5
    public static let rapidEscapeWindowSeconds: TimeInterval = 2.0

    private var recentEscapeTimestamps: [Date] = []

    public init() {}
    public mutating func reset() { recentEscapeTimestamps.removeAll() }

    public mutating func evaluate(
        eventType: CGEventType, userData: Int64, keyCode: UInt16?, flags: CGEventFlags,
        sourceUnixPID: Int64 = 0, now: Date = Date()
    ) -> PrivacyFilterDecision {
        if userData == Self.remoteEventMagicTag || sourceUnixPID > 0 { return .passThrough }
        if eventType == .keyDown, keyCode == UInt16(kVK_Escape) {
            if flags.contains([.maskControl, .maskAlternate, .maskCommand]) {
                recentEscapeTimestamps.removeAll()
                return .emergencyUnlock
            }
            let cutoff = now.addingTimeInterval(-Self.rapidEscapeWindowSeconds)
            recentEscapeTimestamps = recentEscapeTimestamps.filter { $0 >= cutoff } + [now]
            if recentEscapeTimestamps.count >= Self.rapidEscapeCount {
                recentEscapeTimestamps.removeAll()
                return .emergencyUnlock
            }
            return .suppress
        }
        return .suppress
    }
}

@MainActor
public final class PrivacyCurtainController {
    public nonisolated static let curtainWindowTitle = "JustRemotePrivacyCurtain"

    public var onEmergencyUnlock: (@MainActor () -> Void)?
    public var onCurtainWindowIDsChanged: (@MainActor ([CGWindowID]) -> Void)?
    public private(set) var isEnabled = false
    public private(set) var curtainWindowIDs: [CGWindowID] = []

    private final class EventTapBox: @unchecked Sendable {
        private struct TapState: @unchecked Sendable { var tap: CFMachPort?; var source: CFRunLoopSource? }
        private let lock = OSAllocatedUnfairLock(initialState: TapState())
        func install(tap: CFMachPort, source: CFRunLoopSource?) { lock.withLockUnchecked { $0.tap = tap; $0.source = source } }
        func reEnable() { if let tap = lock.withLockUnchecked({ $0.tap }) { CGEvent.tapEnable(tap: tap, enable: true) } }
        func teardown() {
            let (tap, source) = lock.withLockUnchecked { s -> (CFMachPort?, CFRunLoopSource?) in
                defer { s.tap = nil; s.source = nil }
                return (s.tap, s.source)
            }
            if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
            if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        }
    }

    private final class CurtainWindowBox: @unchecked Sendable {
        var active: [NSWindow] = [], retiring: [NSWindow] = []
        func closeAll() {
            let all = active + retiring; active.removeAll(); retiring.removeAll()
            guard !all.isEmpty else { return }
            let close: @MainActor () -> Void = { for w in all { w.orderOut(nil); w.close() } }
            if Thread.isMainThread { MainActor.assumeIsolated(close) } else { DispatchQueue.main.async { MainActor.assumeIsolated(close) } }
        }
    }

    private let isDryRun: Bool
    private let windowBox = CurtainWindowBox()
    private var retireTask: Task<Void, Never>?
    private let tapBox = EventTapBox()
    private var screenObserverTask: Task<Void, Never>?
    private let filterLock = OSAllocatedUnfairLock(initialState: PrivacyInputFilter())

    public init(isDryRun: Bool = false) { self.isDryRun = isDryRun }
    deinit { screenObserverTask?.cancel(); retireTask?.cancel(); tapBox.teardown(); windowBox.closeAll() }

    @discardableResult
    public func enable() -> [CGWindowID] {
        guard !isEnabled else { return curtainWindowIDs }
        isEnabled = true
        filterLock.withLock { $0.reset() }
        if isDryRun { curtainWindowIDs = []; return [] }

        let ids = rebuildCurtainWindows()
        screenObserverTask?.cancel()
        screenObserverTask = Task { @MainActor [weak self] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didChangeScreenParametersNotification) {
                guard !Task.isCancelled, let self, self.isEnabled else { break }
                _ = self.refreshCurtainsForScreenChange()
            }
        }
        installEventTapIfPermitted()
        return ids
    }

    @discardableResult
    public func refreshCurtainsForScreenChange() -> [CGWindowID] {
        guard isEnabled else { return [] }
        if isDryRun { return curtainWindowIDs }
        let ids = rebuildCurtainWindows()
        onCurtainWindowIDsChanged?(ids)
        return ids
    }

    public func simulateLocalEmergencyUnlock() {
        guard isEnabled else { return }
        disable()
        onEmergencyUnlock?()
    }

    public func disable() {
        screenObserverTask?.cancel(); screenObserverTask = nil
        retireTask?.cancel(); retireTask = nil
        tapBox.teardown()
        windowBox.closeAll()
        curtainWindowIDs = []
        isEnabled = false
        filterLock.withLock { $0.reset() }
    }

    public static func resolvedIsChinese(
        storedLanguage: String? = UserDefaults.standard.string(forKey: "JustRemote.appLanguage"),
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> Bool {
        HostLanguage.isChinese(storedLanguage: storedLanguage, preferredLanguages: preferredLanguages)
    }

    public static func makeCurtainWindow(frame: NSRect, isChinese: Bool) -> NSWindow {
        let win = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.title = Self.curtainWindowTitle
        win.sharingType = .none
        win.backgroundColor = .clear
        win.isOpaque = false
        win.alphaValue = 0.996
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.level = .screenSaver
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        win.isReleasedWhenClosed = false
        win.contentView = PrivacyCurtainContentView(frame: NSRect(origin: .zero, size: frame.size), isChinese: isChinese)
        return win
    }

    public static func reconcileCurtainWindows(existing: [NSWindow], targetFrames: [NSRect], isChinese: Bool) -> (kept: [NSWindow], retired: [NSWindow]) {
        let kept: [NSWindow] = targetFrames.enumerated().map { idx, frame in
            if idx < existing.count {
                let w = existing[idx]
                if w.frame != frame { w.setFrame(frame, display: true) }
                w.orderFrontRegardless()
                return w
            }
            let w = makeCurtainWindow(frame: frame, isChinese: isChinese)
            w.displayIfNeeded(); w.orderFrontRegardless()
            return w
        }
        return (kept, existing.count > targetFrames.count ? Array(existing[targetFrames.count...]) : [])
    }

    private func rebuildCurtainWindows() -> [CGWindowID] {
        let (kept, newlyRetired) = Self.reconcileCurtainWindows(
            existing: windowBox.active, targetFrames: NSScreen.screens.map(\.frame), isChinese: Self.resolvedIsChinese()
        )
        windowBox.active = kept
        let ids = kept.compactMap { $0.windowNumber > 0 ? CGWindowID($0.windowNumber) : nil }
        curtainWindowIDs = ids

        if !newlyRetired.isEmpty {
            windowBox.retiring.append(contentsOf: newlyRetired)
            retireTask?.cancel()
            retireTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled, let self, self.isEnabled else { return }
                let toClose = self.windowBox.retiring; self.windowBox.retiring.removeAll(); self.retireTask = nil
                for w in toClose { w.orderOut(nil); w.close() }
            }
        }
        return ids
    }

    private func installEventTapIfPermitted() {
        tapBox.teardown()
        guard AXIsProcessTrusted() else { return }
        let types: [CGEventType] = [
            .keyDown, .keyUp, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
            .otherMouseDown, .otherMouseUp, .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: Self.eventTapCallback, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        tapBox.install(tap: tap, source: source)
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
        let keyCode: UInt16? = (type == .keyDown || type == .keyUp) ? UInt16(clamping: event.getIntegerValueField(.keyboardEventKeycode)) : nil
        let decision = controller.filterLock.withLock {
            $0.evaluate(eventType: type, userData: userData, keyCode: keyCode, flags: flags, sourceUnixPID: sourceUnixPID)
        }
        switch decision {
        case .passThrough: return Unmanaged.passUnretained(event)
        case .suppress: return nil
        case .emergencyUnlock:
            Task { @MainActor in controller.simulateLocalEmergencyUnlock() }
            return nil
        }
    }
}

@MainActor
private final class PrivacyCurtainContentView: NSView {
    init(frame frameRect: NSRect, isChinese: Bool) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor

        let stack = NSStackView()
        stack.orientation = .vertical; stack.alignment = .centerX; stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false

        let logo = NSImageView()
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.contentTintColor = NSColor(white: 0.30, alpha: 1.0)
        if let brand = Bundle.main.image(forResource: "MenuBarIcon") {
            let icon = brand.copy() as? NSImage ?? brand; icon.isTemplate = true; logo.image = icon
        } else {
            logo.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
        }
        NSLayoutConstraint.activate([logo.widthAnchor.constraint(equalToConstant: 46), logo.heightAnchor.constraint(equalToConstant: 46)])

        let title = NSTextField(labelWithString: isChinese ? "轻远控正在保护屏幕" : "Screen Protected by JustRemote")
        title.font = NSFont.systemFont(ofSize: 17, weight: .medium); title.textColor = NSColor(white: 0.50, alpha: 1.0); title.alignment = .center

        let subtitle = NSTextField(labelWithString: isChinese ? "本地键鼠已锁定 · 按 ⌃⌥⌘Esc 解除" : "Local input locked · Press ⌃⌥⌘Esc to unlock")
        subtitle.font = NSFont.systemFont(ofSize: 13, weight: .regular); subtitle.textColor = NSColor(white: 0.28, alpha: 1.0); subtitle.alignment = .center

        stack.addArrangedSubview(logo); stack.setCustomSpacing(18, after: logo)
        stack.addArrangedSubview(title); stack.setCustomSpacing(7, after: title)
        stack.addArrangedSubview(subtitle)
        addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -10)])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) { NSColor.black.setFill(); dirtyRect.fill() }
}
