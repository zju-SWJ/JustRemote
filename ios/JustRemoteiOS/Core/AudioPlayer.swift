import AudioToolbox
import AVFoundation
import Foundation
import os

public struct ParsedADTSFrame: Sendable, Equatable {
    public let sampleRate: Int
    public let channels: Int
    public let payload: Data
    public init(sampleRate: Int, channels: Int, payload: Data) {
        self.sampleRate = sampleRate; self.channels = channels; self.payload = payload
    }
}

public enum ADTSFrameParser {
    private static let sampleRateTable = [
        96_000, 88_200, 64_000, 48_000, 44_100, 32_000,
        24_000, 22_050, 16_000, 12_000, 11_025, 8_000, 7_350
    ]

    public static func parseFrames(from data: Data) -> [ParsedADTSFrame] {
        let count = data.count
        guard count >= 7 else { return [] }
        return data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [] }
            var frames: [ParsedADTSFrame] = []
            var offset = 0
            while offset + 7 <= count {
                guard ptr[offset] == 0xFF && (ptr[offset + 1] & 0xF0) == 0xF0 else { break }
                let headerLen = ((ptr[offset + 1] & 0x01) != 0) ? 7 : 9
                guard offset + headerLen <= count else { break }
                let srIndex = Int((ptr[offset + 2] >> 2) & 0x0F)
                let sampleRate = srIndex < sampleRateTable.count ? sampleRateTable[srIndex] : 48_000
                let channels = max(1, (Int(ptr[offset + 2] & 0x01) << 2) | Int((ptr[offset + 3] >> 6) & 0x03))
                let frameLength = (Int(ptr[offset + 3] & 0x03) << 11) | (Int(ptr[offset + 4]) << 3) | (Int(ptr[offset + 5]) >> 5)
                guard frameLength > headerLen, offset + frameLength <= count else { break }
                frames.append(ParsedADTSFrame(
                    sampleRate: sampleRate, channels: channels,
                    payload: Data(bytes: ptr.advanced(by: offset + headerLen), count: frameLength - headerLen)
                ))
                offset += frameLength
            }
            return frames
        }
    }
}

public final class AudioPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.sunwujie.justremote.ios.audio", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()

    private var isStarted = false, isMuted = false, isAudioSessionActive = false, isInterrupted = false, isGraphConfigured = false
    private var currentSampleRate = 48_000, currentChannels = 2
    private var aacFormat: AVAudioFormat?, pcmFormat: AVAudioFormat?, converter: AVAudioConverter?
    private let observerBag = AudioSessionLifecycle.ObserverBag()
    private let scheduledStateLock = OSAllocatedUnfairLock(initialState: (generation: UInt64(0), count: 0))
    private let maxScheduledBuffers = 6

    public init() {
        observerBag.observe(
            engine: engine, queue: nil,
            onInterruption: { [weak self] t, o in self?.handleAudioSessionInterruption(type: t, options: o) },
            onRouteChange: { [weak self] r in if AudioSessionLifecycle.isRecoverableRouteChange(r) { self?.recoverEngineAfterRouteOrConfigChange() } },
            onEngineConfigChange: { [weak self] in self?.recoverEngineAfterRouteOrConfigChange() }
        )
    }

    deinit {
        observerBag.removeAll()
        let capturedEngine = engine, capturedNode = playerNode
        queue.async {
            capturedNode.stop()
            if capturedEngine.isRunning { capturedEngine.stop() }
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }

    public func activatePiPAudioSession(forcePlaybackCategory: Bool = false, completion: (@Sendable () -> Void)? = nil) {
        queue.async { [weak self] in
            self?.configureAudioSessionLocked(active: true, forcePlaybackCategory: forcePlaybackCategory)
            completion?()
        }
    }

    public func start() { queue.async { [weak self] in self?.startLocked(sampleRate: 48_000, channels: 2) } }
    public func stop(deactivateSession: Bool = true) { queue.async { [weak self] in self?.stopLocked(deactivateSession: deactivateSession) } }
    public func suspendSynchronouslyForDictation() { queue.sync { stopLocked(deactivateSession: false) } }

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
            for frame in ADTSFrameParser.parseFrames(from: data) { self.decodeAndScheduleLocked(frame) }
        }
    }

    public nonisolated static func canStartPlayerNode(engineRunning: Bool, isGraphConfigured: Bool) -> Bool {
        engineRunning && isGraphConfigured
    }

    public static func shouldPreserveRecordCategory(currentCategory: AVAudioSession.Category, forcePlaybackCategory: Bool) -> Bool {
        !forcePlaybackCategory && currentCategory == .playAndRecord
    }

    private func handleAudioSessionInterruption(type: AVAudioSession.InterruptionType, options: AVAudioSession.InterruptionOptions) {
        queue.async { [weak self] in
            guard let self else { return }
            switch type {
            case .began:
                self.isInterrupted = true
                self.playerNode.pause()
                if self.engine.isRunning { self.engine.pause() }
            case .ended:
                self.isInterrupted = false
                guard self.isAudioSessionActive || self.isStarted else { return }
                self.configureAudioSessionLocked(active: true)
                if self.isStarted {
                    self.engine.mainMixerNode.outputVolume = self.isMuted ? 0.0 : 1.0
                    _ = self.ensurePlayingLocked()
                }
            @unknown default: break
            }
        }
    }

    @discardableResult
    private func ensurePlayingLocked() -> Bool {
        guard isGraphConfigured else { return false }
        if !engine.isRunning {
            engine.prepare()
            do { try engine.start() } catch { return false }
        }
        guard Self.canStartPlayerNode(engineRunning: engine.isRunning, isGraphConfigured: isGraphConfigured) else { return false }
        if !playerNode.isPlaying { playerNode.play() }
        return playerNode.isPlaying
    }

    private func resetScheduledBuffers() {
        scheduledStateLock.withLock { $0.generation &+= 1; $0.count = 0 }
    }

    private func recoverEngineAfterRouteOrConfigChange() {
        queue.async { [weak self] in
            guard let self, self.isStarted, !self.isInterrupted else { return }
            self.playerNode.stop()
            if self.engine.isRunning { self.engine.stop() }
            self.resetScheduledBuffers()
            self.configureAudioSessionLocked(active: true)
            if self.isGraphConfigured, let pcmFormat = self.pcmFormat {
                self.engine.disconnectNodeOutput(self.playerNode)
                self.engine.connect(self.playerNode, to: self.engine.mainMixerNode, format: pcmFormat)
            }
            self.engine.mainMixerNode.outputVolume = self.isMuted ? 0.0 : 1.0
            _ = self.ensurePlayingLocked()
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
        isStarted = true
        _ = ensurePlayingLocked()
    }

    private func stopLocked(deactivateSession: Bool) {
        isStarted = false
        isInterrupted = false
        playerNode.stop()
        if engine.isRunning { engine.stop() }
        converter?.reset()
        resetScheduledBuffers()
        if deactivateSession { configureAudioSessionLocked(active: false) }
    }

    private func configureConverterLocked(sampleRate: Int, channels: Int) {
        if converter != nil && currentSampleRate == sampleRate && currentChannels == channels { return }
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate), mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0
        )
        guard let inFormat = AVAudioFormat(streamDescription: &asbd),
              let outFormat = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: AVAudioChannelCount(channels)),
              let newConverter = AVAudioConverter(from: inFormat, to: outFormat) else { return }

        let formatChanged = currentSampleRate != sampleRate || currentChannels != channels
        currentSampleRate = sampleRate; currentChannels = channels
        aacFormat = inFormat; pcmFormat = outFormat; converter = newConverter

        if formatChanged && isGraphConfigured {
            playerNode.stop()
            engine.disconnectNodeOutput(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: outFormat)
            if isStarted { _ = ensurePlayingLocked() }
        }
    }

    private func decodeAndScheduleLocked(_ frame: ParsedADTSFrame) {
        configureConverterLocked(sampleRate: frame.sampleRate, channels: frame.channels)
        guard let aacFormat, let pcmFormat, let converter else { return }

        if scheduledStateLock.withLock({ $0.count }) >= maxScheduledBuffers {
            resetScheduledBuffers()
            playerNode.stop()
            _ = ensurePlayingLocked()
        }

        let byteCount = frame.payload.count
        guard byteCount > 0 else { return }
        let compressed = AVAudioCompressedBuffer(format: aacFormat, packetCapacity: 1, maximumPacketSize: byteCount)
        frame.payload.withUnsafeBytes { if let src = $0.baseAddress { memcpy(compressed.data, src, byteCount) } }
        compressed.byteLength = UInt32(byteCount)
        compressed.packetCount = 1
        compressed.packetDescriptions?[0] = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(byteCount))

        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: 1024) else { return }
        var didSupplyInput = false
        var convertError: NSError?
        let status = converter.convert(to: pcmBuffer, error: &convertError) { _, outStatus in
            if didSupplyInput { outStatus.pointee = .noDataNow; return nil }
            didSupplyInput = true; outStatus.pointee = .haveData; return compressed
        }
        guard status != .error, convertError == nil, pcmBuffer.frameLength > 0, ensurePlayingLocked() else { return }

        let activeGen = scheduledStateLock.withLock { s -> UInt64 in s.count += 1; return s.generation }
        let stateLock = scheduledStateLock
        playerNode.scheduleBuffer(pcmBuffer) {
            stateLock.withLock { if $0.generation == activeGen { $0.count = max(0, $0.count - 1) } }
        }
    }

    private func configureAudioSessionLocked(active: Bool, forcePlaybackCategory: Bool = false) {
        let session = AVAudioSession.sharedInstance()
        do {
            if active {
                if !Self.shouldPreserveRecordCategory(currentCategory: session.category, forcePlaybackCategory: forcePlaybackCategory) {
                    try session.setCategory(.playback, mode: .moviePlayback, options: [])
                    try session.setPreferredIOBufferDuration(0.01)
                }
                try session.setActive(true)
                isAudioSessionActive = true
            } else {
                isAudioSessionActive = false
                try session.setActive(false, options: [.notifyOthersOnDeactivation])
            }
        } catch {}
    }
}
