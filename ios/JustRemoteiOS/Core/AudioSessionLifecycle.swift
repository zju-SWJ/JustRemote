import AVFoundation
import Foundation
import os

// MARK: - Shared iOS Audio Session Lifecycle & Observer Utilities

public enum AudioSessionLifecycle {
    public static func activateRecordSession(
        mode: AVAudioSession.Mode = .measurement,
        preferMaxInputGain: Bool = false
    ) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: mode, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true, options: [.notifyOthersOnDeactivation])
        if preferMaxInputGain && session.isInputGainSettable {
            try? session.setInputGain(1.0)
        }
    }

    public nonisolated static func isRecoverableRouteChange(_ reason: AVAudioSession.RouteChangeReason) -> Bool {
        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .override, .routeConfigurationChange: return true
        default: return false
        }
    }

    /// Registers `AVAudioInputNode.installTap` strictly outside `@MainActor` isolation so CoreAudio's
    /// realtime render thread never traps on Swift 6 executor assertions.
    public nonisolated static func installRealtimeAudioTap(
        on inputNode: AVAudioInputNode,
        bufferSize: AVAudioFrameCount = 1024,
        format: AVAudioFormat?,
        handler: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: format) { buffer, _ in
            handler(buffer)
        }
    }

    public struct RecordSessionLease: Equatable, Sendable {
        public private(set) var didActivateAudioSession = false
        public init() {}
        public mutating func markActivated() { didActivateAudioSession = true }
        public mutating func consumeRestoreNeeded(restoreAudioSession: Bool) -> Bool {
            let needed = didActivateAudioSession
            didActivateAudioSession = false
            return restoreAudioSession && needed
        }
    }

    public final class ObserverBag: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<[NSObjectProtocol]>(uncheckedState: [])
        public init() {}
        deinit { removeAll() }

        public func observe(
            engine: AVAudioEngine?,
            queue: OperationQueue? = nil,
            onInterruption: (@Sendable (AVAudioSession.InterruptionType, AVAudioSession.InterruptionOptions) -> Void)? = nil,
            onRouteChange: (@Sendable (AVAudioSession.RouteChangeReason) -> Void)? = nil,
            onEngineConfigChange: (@Sendable () -> Void)? = nil
        ) {
            let nc = NotificationCenter.default
            let session = AVAudioSession.sharedInstance()
            var next: [NSObjectProtocol] = []
            if let onInterruption {
                next.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: queue) { note in
                    guard let info = note.userInfo,
                          let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                          let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                    let opts = AVAudioSession.InterruptionOptions(rawValue: (info[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0)
                    onInterruption(type, opts)
                })
            }
            if let onRouteChange {
                next.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: queue) { note in
                    guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                          let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
                    onRouteChange(reason)
                })
            }
            if let engine, let onEngineConfigChange {
                next.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: queue) { _ in
                    onEngineConfigChange()
                })
            }
            let prev = lock.withLockUnchecked { let old = $0; $0 = next; return old }
            prev.forEach { nc.removeObserver($0) }
        }

        public func removeAll() {
            let prev = lock.withLockUnchecked { let old = $0; $0.removeAll(); return old }
            prev.forEach { NotificationCenter.default.removeObserver($0) }
        }
    }
}
