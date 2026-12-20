import AudioToolbox
import AVFoundation
import Foundation
import os

// MARK: - ADTS AAC-LC Frame Parser

public struct ParsedADTSFrame: Sendable, Equatable {
    public let sampleRate: Int
    public let channels: Int
    public let payload: Data

    public init(sampleRate: Int, channels: Int, payload: Data) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.payload = payload
    }
}

public enum ADTSFrameParser {
    private static let sampleRateTable: [Int] = [
        96_000, 88_200, 64_000, 48_000, 44_100, 32_000,
        24_000, 22_050, 16_000, 12_000, 11_025, 8_000, 7_350
    ]

    /// Extracts one or more raw AAC-LC payloads from an ADTS-framed byte buffer (7B or 9B header).
    public static func parseFrames(from data: Data) -> [ParsedADTSFrame] {
        let count = data.count
        guard count >= 7 else { return [] }

        return data.withUnsafeBytes { raw -> [ParsedADTSFrame] in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [] }

            var frames: [ParsedADTSFrame] = []
            var offset = 0

            while offset + 7 <= count {
                // 12-bit syncword: 0xFFF
                guard ptr[offset] == 0xFF && (ptr[offset + 1] & 0xF0) == 0xF0 else {
                    break
                }

                let protectionAbsent = (ptr[offset + 1] & 0x01) != 0
                let headerLen = protectionAbsent ? 7 : 9
                guard offset + headerLen <= count else { break }

                let srIndex = Int((ptr[offset + 2] >> 2) & 0x0F)
                let sampleRate = (srIndex < sampleRateTable.count) ? sampleRateTable[srIndex] : 48_000

                let chHigh = Int(ptr[offset + 2] & 0x01)
                let chLow = Int((ptr[offset + 3] >> 6) & 0x03)
                let channels = max(1, (chHigh << 2) | chLow)

                let frameLength = (Int(ptr[offset + 3] & 0x03) << 11)
                    | (Int(ptr[offset + 4]) << 3)
                    | (Int(ptr[offset + 5]) >> 5)

                guard frameLength > headerLen, offset + frameLength <= count else {
                    break
                }

                let payloadLen = frameLength - headerLen
                let payload = Data(bytes: ptr.advanced(by: offset + headerLen), count: payloadLen)
                frames.append(ParsedADTSFrame(sampleRate: sampleRate, channels: channels, payload: payload))
                offset += frameLength
            }

            return frames
        }
    }
}

// MARK: - Native Low-Latency iOS AAC-LC Audio Player (`AVAudioEngine` + `AVAudioConverter`)

/// Decodes incoming 48kHz stereo ADTS AAC-LC packets (`frameType = 5, encoding = 6`) via Apple's
/// native `AVAudioConverter` and plays them through `AVAudioEngine` + `AVAudioPlayerNode` with a
/// strict ~120ms jitter cap so audio stays lip-synced with 60fps video.
public final class AudioPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.sunwujie.justremote.ios.audio", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()

    private var isStarted: Bool = false
    private var isMuted: Bool = false
    private var isAudioSessionActive: Bool = false
    private var isInterrupted: Bool = false
    private var isGraphConfigured: Bool = false
    private var currentSampleRate: Int = 48_000
    private var currentChannels: Int = 2
    private var aacFormat: AVAudioFormat?
    private var pcmFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var configChangeObserver: NSObjectProtocol?

    /// Tracks in-flight scheduled 21.3ms PCM buffers with generation counter for race-free drop-oldest flush.
    private let scheduledStateLock = OSAllocatedUnfairLock(initialState: (generation: UInt64(0), count: 0))
    private let maxScheduledBuffers = 6

    public init() {
        let session = AVAudioSession.sharedInstance()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let typeRaw = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
                return
            }
            let optionsRaw = (userInfo[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            self?.handleAudioSessionInterruption(type: type, options: options)
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let reasonRaw = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else {
                return
            }
            self?.handleAudioRouteChange(reason: reason)
        }

        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.handleEngineConfigurationChange()
        }
    }

    deinit {
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = routeChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        // Capture engine/node directly (never `[weak self]` inside `deinit`, which is always nil).
        let capturedEngine = engine
        let capturedNode = playerNode
        queue.async {
            capturedNode.stop()
            if capturedEngine.isRunning {
                capturedEngine.stop()
            }
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }

    /// Activates `.playback` (`.moviePlayback`, NO `.mixWithOthers`) so iOS enables automatic
    /// `AVPictureInPictureController` even when audio is muted or Mac audio forwarding is off.
    /// Invokes `completion` strictly after `AVAudioSession.setActive(true)` has completed.
    public func activatePiPAudioSession(completion: (@Sendable () -> Void)? = nil) {
        queue.async { [weak self] in
            self?.configureAudioSessionLocked(active: true)
            completion?()
        }
    }

    public func start() {
        queue.async { [weak self] in
            self?.startLocked(sampleRate: 48_000, channels: 2)
        }
    }

    public func stop(deactivateSession: Bool = true) {
        queue.async { [weak self] in
            self?.stopLocked(deactivateSession: deactivateSession)
        }
    }

    /// Synchronously pauses `AVAudioEngine` without deactivating `AVAudioSession` so
    /// `VoiceDictationEngine` can switch to `.playAndRecord` without `AVAudioEngineConfigurationChange` fighting it.
    public func suspendSynchronouslyForDictation() {
        queue.sync {
            stopLocked(deactivateSession: false)
        }
    }

    /// Instantaneous 0ms clickless mute/unmute without tearing down the audio stream or unmuting Mac speakers.
    public func setMuted(_ muted: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.isMuted = muted
            self.engine.mainMixerNode.outputVolume = muted ? 0.0 : 1.0
        }
    }

    public func enqueueADTS(_ data: Data) {
        queue.async { [weak self] in
            guard let self, self.isStarted, !self.isInterrupted else { return }
            let frames = ADTSFrameParser.parseFrames(from: data)
            guard !frames.isEmpty else { return }

            for frame in frames {
                self.decodeAndScheduleLocked(frame)
            }
        }
    }

    // MARK: - Private Audio Pipeline (always on `queue`)

    private func handleAudioSessionInterruption(
        type: AVAudioSession.InterruptionType,
        options: AVAudioSession.InterruptionOptions
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            switch type {
            case .began:
                // Pause audio cleanly (e.g. WeChat voice message / phone call) without killing live video/PiP.
                self.isInterrupted = true
                self.playerNode.pause()
                if self.engine.isRunning {
                    self.engine.pause()
                }
            case .ended:
                self.isInterrupted = false
                guard self.isAudioSessionActive || self.isStarted else { return }
                // Reactivate `.playback` even when iOS omits `.shouldResume` (e.g. after Siri / WeChat voice),
                // so automatic inline PiP never dies silently on the next swipe home.
                self.configureAudioSessionLocked(active: true)
                if self.isStarted {
                    self.engine.mainMixerNode.outputVolume = self.isMuted ? 0.0 : 1.0
                    if !self.engine.isRunning {
                        try? self.engine.start()
                    }
                    if !self.playerNode.isPlaying {
                        self.playerNode.play()
                    }
                }
            @unknown default:
                break
            }
        }
    }

    private func handleAudioRouteChange(reason: AVAudioSession.RouteChangeReason) {
        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .override, .routeConfigurationChange:
            recoverEngineAfterRouteOrConfigChange()
        default:
            break
        }
    }

    private func handleEngineConfigurationChange() {
        recoverEngineAfterRouteOrConfigChange()
    }

    /// Safely recovers `AVAudioEngine` + `AVAudioPlayerNode` after AirPods / Bluetooth headphone
    /// connect/disconnect or hardware sample-rate route reconfiguration, preserving `isMuted`.
    private func recoverEngineAfterRouteOrConfigChange() {
        queue.async { [weak self] in
            guard let self, self.isStarted, !self.isInterrupted else { return }
            self.playerNode.stop()
            if self.engine.isRunning {
                self.engine.stop()
            }
            self.scheduledStateLock.withLock { state in
                state.generation &+= 1
                state.count = 0
            }
            self.configureAudioSessionLocked(active: true)
            if self.isGraphConfigured, let pcmFormat = self.pcmFormat {
                self.engine.disconnectNodeOutput(self.playerNode)
                self.engine.connect(self.playerNode, to: self.engine.mainMixerNode, format: pcmFormat)
            }
            self.engine.mainMixerNode.outputVolume = self.isMuted ? 0.0 : 1.0
            self.engine.prepare()
            do {
                try self.engine.start()
                self.playerNode.play()
            } catch {
                // Will retry cleanly on the next incoming ADTS frame.
            }
        }
    }

    private func startLocked(sampleRate: Int, channels: Int) {
        isInterrupted = false
        configureAudioSessionLocked(active: true)
        configureConverterLocked(sampleRate: sampleRate, channels: channels)

        if !isGraphConfigured, let pcmFormat {
            engine.attach(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: pcmFormat)
            isGraphConfigured = true
        }
        engine.mainMixerNode.outputVolume = isMuted ? 0.0 : 1.0

        if !engine.isRunning {
            engine.prepare()
            do {
                try engine.start()
            } catch {
                return
            }
        }

        if !playerNode.isPlaying {
            playerNode.play()
        }
        isStarted = true
    }

    private func stopLocked(deactivateSession: Bool) {
        isStarted = false
        isInterrupted = false
        playerNode.stop()
        if engine.isRunning {
            engine.stop()
        }
        converter?.reset()
        scheduledStateLock.withLock { state in
            state.generation &+= 1
            state.count = 0
        }
        if deactivateSession {
            configureAudioSessionLocked(active: false)
        }
    }

    private func configureConverterLocked(sampleRate: Int, channels: Int) {
        if converter != nil && currentSampleRate == sampleRate && currentChannels == channels {
            return
        }

        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate),
            mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 1024,
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0,
            mReserved: 0
        )

        guard let inFormat = AVAudioFormat(streamDescription: &asbd),
              let outFormat = AVAudioFormat(
                standardFormatWithSampleRate: Double(sampleRate),
                channels: AVAudioChannelCount(channels)
              ),
              let newConverter = AVAudioConverter(from: inFormat, to: outFormat) else {
            return
        }

        let formatChanged = (currentSampleRate != sampleRate || currentChannels != channels)
        currentSampleRate = sampleRate
        currentChannels = channels
        aacFormat = inFormat
        pcmFormat = outFormat
        converter = newConverter

        if formatChanged && isGraphConfigured {
            playerNode.stop()
            engine.disconnectNodeOutput(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: outFormat)
            if isStarted && !engine.isRunning {
                try? engine.start()
            }
            if isStarted {
                playerNode.play()
            }
        }
    }

    private func decodeAndScheduleLocked(_ frame: ParsedADTSFrame) {
        configureConverterLocked(sampleRate: frame.sampleRate, channels: frame.channels)
        guard let aacFormat, let pcmFormat, let converter else { return }

        // Enforce ~120ms lip-sync ceiling via drop-oldest flush so audio snaps back to fresh lip-sync!
        let pending = scheduledStateLock.withLock { $0.count }
        if pending >= maxScheduledBuffers {
            scheduledStateLock.withLock { state in
                state.generation &+= 1
                state.count = 0
            }
            playerNode.stop()
            playerNode.play()
        }

        let byteCount = frame.payload.count
        guard byteCount > 0 else { return }

        let compressed = AVAudioCompressedBuffer(
            format: aacFormat,
            packetCapacity: 1,
            maximumPacketSize: byteCount
        )
        frame.payload.withUnsafeBytes { raw in
            guard let src = raw.baseAddress else { return }
            memcpy(compressed.data, src, byteCount)
        }
        compressed.byteLength = UInt32(byteCount)
        compressed.packetCount = 1
        if let desc = compressed.packetDescriptions {
            desc[0] = AudioStreamPacketDescription(
                mStartOffset: 0,
                mVariableFramesInPacket: 0,
                mDataByteSize: UInt32(byteCount)
            )
        }

        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: 1024) else {
            return
        }

        var didSupplyInput = false
        var convertError: NSError?
        let status = converter.convert(to: pcmBuffer, error: &convertError) { _, outStatus in
            if didSupplyInput {
                outStatus.pointee = .noDataNow
                return nil
            }
            didSupplyInput = true
            outStatus.pointee = .haveData
            return compressed
        }

        guard status != .error, convertError == nil, pcmBuffer.frameLength > 0 else {
            return
        }

        if !engine.isRunning {
            try? engine.start()
        }
        if !playerNode.isPlaying {
            playerNode.play()
        }

        let activeGen = scheduledStateLock.withLock { state -> UInt64 in
            state.count += 1
            return state.generation
        }
        let stateLock = scheduledStateLock
        playerNode.scheduleBuffer(pcmBuffer) {
            stateLock.withLock { state in
                guard state.generation == activeGen else { return }
                state.count = max(0, state.count - 1)
            }
        }
    }

    private func configureAudioSessionLocked(active: Bool) {
        let session = AVAudioSession.sharedInstance()
        do {
            if active {
                // Apple requires `.playback` WITHOUT `.mixWithOthers` for automatic inline PiP.
                try session.setCategory(.playback, mode: .moviePlayback, options: [])
                try session.setPreferredIOBufferDuration(0.01)
                try session.setActive(true)
                isAudioSessionActive = true
            } else {
                isAudioSessionActive = false
                try session.setActive(false, options: [.notifyOthersOnDeactivation])
            }
        } catch {
            // Best-effort on Simulator or interrupted audio route.
        }
    }
}
