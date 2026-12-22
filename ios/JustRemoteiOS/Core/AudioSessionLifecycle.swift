import AVFoundation
import Foundation
import os

// MARK: - Shared iOS Audio Session Lifecycle & Observer Utilities

/// Consolidates `.playAndRecord` microphone session activation, guaranteed `.playback` restore tracking,
/// and `AVAudioSession` / `AVAudioEngine` observer registration across `PhoneMicStreamer`,
/// `VoiceDictationEngine`, and `AudioPlayer`.
public enum AudioSessionLifecycle {
    /// Activates a `.playAndRecord` microphone session with `[.defaultToSpeaker, .allowBluetoothHFP]`.
    /// - `VoiceDictationEngine` keeps `.measurement` (unchanged for iOS Speech recognizer).
    /// - `PhoneMicStreamer` uses `.default` (+ max hardware input gain when supported) so iPhone's
    ///   standard hardware mic pre-amp & AGC stay active instead of attenuating speech by ~26 dB.
    public static func activateRecordSession(
        mode: AVAudioSession.Mode = .measurement,
        preferMaxInputGain: Bool = false
    ) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: mode,
            options: [.defaultToSpeaker, .allowBluetoothHFP]
        )
        try session.setActive(true, options: [.notifyOthersOnDeactivation])
        if preferMaxInputGain && session.isInputGainSettable {
            try? session.setInputGain(1.0)
        }
    }

    public nonisolated static func isRecoverableRouteChange(_ reason: AVAudioSession.RouteChangeReason) -> Bool {
        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .override, .routeConfigurationChange:
            return true
        default:
            return false
        }
    }

    /// Tracks whether an audio-capture owner suspended `AudioPlayer` or activated `.playAndRecord`,
    /// guaranteeing `onAudioSessionNeedsRestore` fires even when capture startup fails before `isStreaming == true`.
    public struct RecordSessionLease: Equatable, Sendable {
        public private(set) var didActivateAudioSession: Bool = false

        public init() {}

        public mutating func markActivated() {
            didActivateAudioSession = true
        }

        public mutating func consumeRestoreNeeded(restoreAudioSession: Bool) -> Bool {
            let needed = didActivateAudioSession
            didActivateAudioSession = false
            return restoreAudioSession && needed
        }
    }

    /// Thread-safe RAII bag holding `NotificationCenter` observers for audio interruptions, route changes,
    /// and `AVAudioEngine` configuration changes. Automatically unregisters on `removeAll()` and `deinit`.
    public final class ObserverBag: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<[NSObjectProtocol]>(uncheckedState: [])

        public init() {}

        deinit {
            removeAll()
        }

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
                next.append(nc.addObserver(
                    forName: AVAudioSession.interruptionNotification,
                    object: session,
                    queue: queue
                ) { notification in
                    guard let userInfo = notification.userInfo,
                          let typeRaw = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                          let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
                        return
                    }
                    let optionsRaw = (userInfo[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
                    onInterruption(type, AVAudioSession.InterruptionOptions(rawValue: optionsRaw))
                })
            }

            if let onRouteChange {
                next.append(nc.addObserver(
                    forName: AVAudioSession.routeChangeNotification,
                    object: session,
                    queue: queue
                ) { notification in
                    guard let userInfo = notification.userInfo,
                          let reasonRaw = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
                          let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else {
                        return
                    }
                    onRouteChange(reason)
                })
            }

            if let engine, let onEngineConfigChange {
                next.append(nc.addObserver(
                    forName: .AVAudioEngineConfigurationChange,
                    object: engine,
                    queue: queue
                ) { _ in
                    onEngineConfigChange()
                })
            }

            let previous = lock.withLockUnchecked { current -> [NSObjectProtocol] in
                let old = current
                current = next
                return old
            }
            for observer in previous {
                nc.removeObserver(observer)
            }
        }

        public func removeAll() {
            let previous = lock.withLockUnchecked { current -> [NSObjectProtocol] in
                let old = current
                current.removeAll()
                return old
            }
            guard !previous.isEmpty else { return }
            let nc = NotificationCenter.default
            for observer in previous {
                nc.removeObserver(observer)
            }
        }
    }
}
