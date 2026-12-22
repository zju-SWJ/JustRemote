import AVFoundation
import Foundation
import os

// MARK: - Deterministic 20 ms 48 kHz Mono Int16 LE Mic Audio Packetizer (`frameType = 7`, `encoding = 8`)

public struct MicAudioPacketizer: Sendable {
    public static let sampleRate: Int = 48_000
    public static let channels: Int = 1
    public static let samplesPerPacket: Int = 960 // 20 ms @ 48 kHz
    public static let bytesPerPacket: Int = samplesPerPacket * MemoryLayout<Int16>.size // 1920 bytes

    private var accumulator = Data()
    private var nextFrameId: UInt32 = 0

    public init() {
        accumulator.reserveCapacity(Self.bytesPerPacket * 2)
    }

    public mutating func reset() {
        accumulator.removeAll(keepingCapacity: true)
        nextFrameId = 0
    }

    /// Appends arbitrary-length 48 kHz Mono Int16 LE PCM bytes and emits exact 20 ms (`1920 B`)
    /// `BinaryFrameParser`-framed packets ready for QUIC `0x04` or WebSocket E2EE binary transport.
    public mutating func appendPCMBytes(_ pcmBytes: Data, timestampMs: UInt64) -> [Data] {
        guard !pcmBytes.isEmpty else { return [] }
        accumulator.append(pcmBytes)
        guard accumulator.count >= Self.bytesPerPacket else { return [] }

        var packets: [Data] = []
        var offset = 0
        var packetIndex: UInt64 = 0
        while accumulator.count - offset >= Self.bytesPerPacket {
            nextFrameId &+= 1
            let start = accumulator.index(accumulator.startIndex, offsetBy: offset)
            let end = accumulator.index(start, offsetBy: Self.bytesPerPacket)
            let chunk = Data(accumulator[start..<end])
            let header = BinaryFrameHeader(
                frameType: .micAudio,
                encoding: .pcmS16LE,
                flags: 0,
                frameId: nextFrameId,
                displayW: UInt16(Self.sampleRate),
                displayH: UInt16(Self.channels),
                tileX: 0,
                tileY: 0,
                tileW: 0,
                tileH: 0,
                timestampMs: timestampMs + packetIndex * 20
            )
            packets.append(BinaryFrameParser.encode(header: header, payload: chunk))
            offset += Self.bytesPerPacket
            packetIndex += 1
        }

        if offset > 0 {
            if offset == accumulator.count {
                accumulator.removeAll(keepingCapacity: true)
            } else {
                accumulator = Data(accumulator.dropFirst(offset))
            }
        }
        return packets
    }
}

// MARK: - Smooth Zero-Clipping Adaptive Speech Gain (Noise-Floor Gated + `tanh` Soft Limiter)

/// Brings quiet iPhone microphone speech smoothly into normal Mac built-in microphone loudness
/// (`~0.30–0.55` peak) without amplifying background room noise or hard-clipping loud transients.
public struct PhoneMicGainStage: Sendable {
    public static let noiseFloorPeak: Float = 0.002
    public static let targetSpeechPeak: Float = 0.45
    public static let maxGain: Float = 16.0
    public static let limiterKnee: Float = 0.70

    public private(set) var currentGain: Float = 1.0

    public init() {}

    public mutating func reset() {
        currentGain = 1.0
    }

    /// Updates smoothed gain for the next capture buffer (`~20 ms`) based on its raw peak amplitude.
    public mutating func nextGain(forRawPeak peak: Float) -> Float {
        if peak > Self.noiseFloorPeak {
            let desired = min(Self.maxGain, max(1.0, Self.targetSpeechPeak / peak))
            let alpha: Float = desired < currentGain ? 0.65 : 0.28
            currentGain += (desired - currentGain) * alpha
        } else {
            currentGain += (1.0 - currentGain) * 0.08
        }
        return currentGain
    }

    /// Bit-transparent linear below `±0.70`, then smooth `tanh` soft knee asymptotically capped at `±0.98`.
    public static func softLimit(_ sample: Float) -> Float {
        let absX = abs(sample)
        guard absX > limiterKnee else { return sample }
        let headroom = 1.0 - limiterKnee
        let shaped = limiterKnee + headroom * tanhf((absX - limiterKnee) / headroom)
        let capped = min(shaped, 0.98)
        return sample >= 0 ? capped : -capped
    }

    /// Computes channel-0 peak amplitude in `[0, 1]` for live gain tracking across Float32/Int16/Int32 capture formats.
    public static func peakAmplitude(of buffer: AVAudioPCMBuffer) -> Float {
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        if let ch0 = buffer.floatChannelData?[0] {
            var peak: Float = 0
            for i in 0..<count { peak = max(peak, abs(ch0[i])) }
            return peak
        }
        if let ch0 = buffer.int16ChannelData?[0] {
            var peak: Int32 = 0
            for i in 0..<count { peak = max(peak, abs(Int32(ch0[i]))) }
            return Float(peak) / 32768.0
        }
        if let ch0 = buffer.int32ChannelData?[0] {
            var peak: Int64 = 0
            for i in 0..<count { peak = max(peak, abs(Int64(ch0[i]))) }
            return Float(Double(peak) / Double(Int32.max))
        }
        return 0
    }
}

// MARK: - iPhone Microphone Capture Streamer (`AVAudioEngine` -> 48 kHz Mono Int16 LE)

@MainActor
public final class PhoneMicStreamer: ObservableObject {
    public enum InterruptionAction: Equatable, Sendable {
        case ignore
        case pause
        case resume
    }

    @Published public private(set) var isStreaming: Bool = false
    public private(set) var isPausedForInterruption: Bool = false

    public var onAudioSessionWillActivate: (() -> Void)?
    public var onAudioSessionNeedsRestore: (() -> Void)?
    public var onInterrupted: (() -> Void)?
    public var onDiagnostic: (@Sendable (String) -> Void)?

    private struct CaptureState: Sendable {
        var packetizer = MicAudioPacketizer()
        var gainStage = PhoneMicGainStage()

        mutating func reset() {
            packetizer.reset()
            gainStage.reset()
        }
    }

    public nonisolated static func interruptionAction(
        type: AVAudioSession.InterruptionType,
        isStreaming: Bool,
        isPaused: Bool
    ) -> InterruptionAction {
        guard isStreaming else { return .ignore }
        switch type {
        case .began:
            return isPaused ? .ignore : .pause
        case .ended:
            return isPaused ? .resume : .ignore
        @unknown default:
            return .ignore
        }
    }

    private var audioEngine: AVAudioEngine?
    private let observerBag = AudioSessionLifecycle.ObserverBag()
    private var sessionLease = AudioSessionLifecycle.RecordSessionLease()
    private var activeOnPacket: (@Sendable (Data) -> Void)?
    private var startGeneration: UInt64 = 0
    private let captureLock = OSAllocatedUnfairLock(initialState: CaptureState())

    public init() {}

    deinit {
        observerBag.removeAll()
    }

    public func start(
        language: AppLanguage,
        onPacket: @escaping @Sendable (Data) -> Void,
        onError: @escaping (String) -> Void,
        onStarted: @escaping () -> Void
    ) {
        if isStreaming {
            onStarted()
            return
        }
        startGeneration &+= 1
        let generation = startGeneration

        Task { @MainActor [weak self] in
            let authorized = await Self.requestMicrophonePermission()
            guard let self, self.startGeneration == generation else { return }
            guard authorized else {
                onError(L10n.tr(
                    "请在系统设置中开启“麦克风”权限以使用手机麦克风",
                    "Enable Microphone access in Settings to use Phone Mic",
                    language: language
                ))
                return
            }

            do {
                try self.beginCapture(onPacket: onPacket)
                onStarted()
            } catch {
                self.stop(restoreAudioSession: true)
                onError(L10n.tr(
                    "无法启动手机麦克风，请重试",
                    "Couldn't start Phone Mic. Try again.",
                    language: language
                ))
            }
        }
    }

    public func stop(restoreAudioSession: Bool = true) {
        startGeneration &+= 1
        observerBag.removeAll()
        activeOnPacket = nil
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            if engine.isRunning {
                engine.stop()
            }
            audioEngine = nil
        }
        captureLock.withLock { $0.reset() }
        isPausedForInterruption = false
        isStreaming = false
        if sessionLease.consumeRestoreNeeded(restoreAudioSession: restoreAudioSession) {
            onAudioSessionNeedsRestore?()
        }
    }

    /// Fallback recovery when returning to foreground after a transient interruption (e.g. WeChat / media app)
    /// if iOS omitted the `.ended` interruption notification, preventing a silent red mic indicator.
    public func resumeIfPausedForInterruption() {
        guard isStreaming, isPausedForInterruption else { return }
        isPausedForInterruption = false
        recoverCaptureAfterRouteChange(logTag: "foreground-resumed")
    }

    // MARK: - Private Capture Pipeline

    private func beginCapture(onPacket: @escaping @Sendable (Data) -> Void) throws {
        // Synchronously suspend Mac AudioPlayer BEFORE switching AVAudioSession to .playAndRecord
        // (matching VoiceDictationEngine so AudioPlayer never fights the microphone session).
        sessionLease.markActivated()
        onAudioSessionWillActivate?()
        // Use `.default` mode (+ max hardware input gain) so iPhone's hardware mic pre-amp & AGC stay active
        // (avoids `.measurement`'s ~26 dB attenuation that causes Mac voice apps like Typeless to treat speech as silence).
        try AudioSessionLifecycle.activateRecordSession(mode: .default, preferMaxInputGain: true)

        let engine = AVAudioEngine()
        let inputFormat = try configureAndStartEngine(engine, onPacket: onPacket)
        audioEngine = engine
        activeOnPacket = onPacket
        isPausedForInterruption = false
        isStreaming = true

        let inPort = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portType.rawValue ?? "none"
        onDiagnostic?("started sr=\(Int(inputFormat.sampleRate.rounded())) ch=\(inputFormat.channelCount) in=\(inPort)")

        let generation = startGeneration
        observerBag.observe(
            engine: engine,
            queue: .main,
            onInterruption: { [weak self] type, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.startGeneration == generation else { return }
                    self.handleInterruption(type)
                }
            },
            onRouteChange: { [weak self] reason in
                guard AudioSessionLifecycle.isRecoverableRouteChange(reason) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.startGeneration == generation, self.isStreaming, !self.isPausedForInterruption else { return }
                    self.recoverCaptureAfterRouteChange()
                }
            },
            onEngineConfigChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.startGeneration == generation, self.isStreaming, !self.isPausedForInterruption else { return }
                    self.recoverCaptureAfterRouteChange()
                }
            }
        )
    }

    private func handleInterruption(_ type: AVAudioSession.InterruptionType) {
        switch Self.interruptionAction(type: type, isStreaming: isStreaming, isPaused: isPausedForInterruption) {
        case .ignore:
            return
        case .pause:
            isPausedForInterruption = true
            if let engine = audioEngine, engine.isRunning {
                engine.pause()
            }
            onDiagnostic?("interrupted-paused")
        case .resume:
            isPausedForInterruption = false
            recoverCaptureAfterRouteChange(logTag: "interruption-resumed")
        }
    }

    private func configureAndStartEngine(
        _ engine: AVAudioEngine,
        onPacket: @escaping @Sendable (Data) -> Void
    ) throws -> AVAudioFormat {
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let targetFormat = AVAudioFormat(
                  commonFormat: .pcmFormatInt16,
                  sampleRate: Double(MicAudioPacketizer.sampleRate),
                  channels: AVAudioChannelCount(MicAudioPacketizer.channels),
                  interleaved: true
              ),
              let converter = Self.makeConverter(from: inputFormat, to: targetFormat) else {
            throw NSError(domain: "JustRemote.PhoneMic", code: -1)
        }

        captureLock.withLock { $0.reset() }
        // CRITICAL (Swift 6): installTap MUST be registered from a `nonisolated` function so the
        // closure never inherits `@MainActor` isolation on CoreAudio's realtime audio thread.
        Self.installAudioTap(
            on: inputNode,
            inputFormat: inputFormat,
            targetFormat: targetFormat,
            converter: converter,
            captureLock: captureLock,
            onPacket: onPacket
        )

        engine.prepare()
        try engine.start()
        return inputFormat
    }

    /// Rebuilds the tap & sample-rate converter after AirPods / Bluetooth HFP transitions or ended
    /// audio interruptions so Phone Mic stays live across hardware sample-rate or session changes.
    private func recoverCaptureAfterRouteChange(logTag: String = "route-recovered") {
        guard isStreaming, let engine = audioEngine, let onPacket = activeOnPacket else { return }
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning {
            engine.stop()
        }
        do {
            try AudioSessionLifecycle.activateRecordSession(mode: .default, preferMaxInputGain: true)
            let inputFormat = try configureAndStartEngine(engine, onPacket: onPacket)
            let inPort = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portType.rawValue ?? "none"
            onDiagnostic?("\(logTag) sr=\(Int(inputFormat.sampleRate.rounded())) ch=\(inputFormat.channelCount) in=\(inPort)")
        } catch {
            stop(restoreAudioSession: true)
            onInterrupted?()
        }
    }

    /// Builds a high-quality streaming converter from hardware capture format (including multi-channel
    /// or non-48 kHz VoiceProcessingIO AEC streams) to 48 kHz Mono Int16 LE.
    /// For multi-channel non-interleaved Float32 inputs, normalizes the converter's input to standard
    /// Mono Float32 so `channel 0` is extracted directly before resampling, avoiding VoiceProcessingIO
    /// multi-channel layout silence/attenuation pitfalls.
    public nonisolated static func makeConverter(
        from inputFormat: AVAudioFormat,
        to targetFormat: AVAudioFormat
    ) -> AVAudioConverter? {
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            return nil
        }
        let converterInputFormat: AVAudioFormat
        if inputFormat.channelCount > 1 && inputFormat.commonFormat == .pcmFormatFloat32 && !inputFormat.isInterleaved,
           let monoFloat = AVAudioFormat(standardFormatWithSampleRate: inputFormat.sampleRate, channels: 1) {
            converterInputFormat = monoFloat
        } else {
            converterInputFormat = inputFormat
        }
        guard let converter = AVAudioConverter(from: converterInputFormat, to: targetFormat) else {
            return nil
        }
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        converter.primeMethod = .none
        if converterInputFormat.channelCount > 1 && targetFormat.channelCount == 1 {
            converter.channelMap = [NSNumber(value: 0)]
        }
        return converter
    }

    /// Converts one live capture buffer into packed 48 kHz Mono Int16 LE PCM bytes with optional
    /// soft-limited speech gain (`gain > 1.0` applies linear boost + `tanh` soft limiter to avoid clipping).
    /// - Fast path (48 kHz Float32 non-interleaved): directly processes channel 0 into Int16 LE,
    ///   completely bypassing `AVAudioConverter` multi-channel layout quirks.
    /// - Resample path (16/24/44.1 kHz, e.g. Bluetooth HFP): extracts channel 0 into a clean
    ///   Mono Float32 buffer when multi-channel before feeding the persistent `AVAudioConverter`.
    public nonisolated static func convertToPCMInt16(
        inputBuffer: AVAudioPCMBuffer,
        converter: AVAudioConverter?,
        targetFormat: AVAudioFormat,
        sampleRateRatio: Double,
        gain: Float = 1.0
    ) -> Data? {
        let frameCount = Int(inputBuffer.frameLength)
        guard frameCount > 0 else { return nil }
        let effectiveGain = max(1.0, gain)

        // Direct ch0 -> Int16 LE fast path for native 48 kHz Float32 buffers (bypasses AVAudioConverter completely).
        if inputBuffer.format.commonFormat == .pcmFormatFloat32,
           !inputBuffer.format.isInterleaved,
           abs(inputBuffer.format.sampleRate - targetFormat.sampleRate) < 1.0,
           let ch0 = inputBuffer.floatChannelData?[0] {
            var pcmData = Data(count: frameCount * MemoryLayout<Int16>.size)
            pcmData.withUnsafeMutableBytes { raw in
                let dst = raw.bindMemory(to: Int16.self)
                for i in 0..<frameCount {
                    let shaped = effectiveGain > 1.001
                        ? PhoneMicGainStage.softLimit(ch0[i] * effectiveGain)
                        : max(-1.0, min(1.0, ch0[i]))
                    dst[i] = Int16(clamping: Int32((Double(shaped) * 32767.0).rounded())).littleEndian
                }
            }
            return pcmData
        }

        guard let converter else { return nil }

        // If hardware delivered multi-channel Float32 at a non-48 kHz rate, extract channel 0 into a clean
        // standard Mono Float32 buffer matching `converter.inputFormat`.
        let sourceBuffer: AVAudioPCMBuffer
        if inputBuffer.format.channelCount > 1,
           converter.inputFormat.channelCount == 1,
           inputBuffer.format.commonFormat == .pcmFormatFloat32,
           !inputBuffer.format.isInterleaved,
           let ch0 = inputBuffer.floatChannelData?[0] {
            guard let monoBuf = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: inputBuffer.frameLength),
                  let monoDst = monoBuf.floatChannelData?[0] else {
                return nil
            }
            monoBuf.frameLength = inputBuffer.frameLength
            monoDst.update(from: ch0, count: frameCount)
            sourceBuffer = monoBuf
        } else {
            sourceBuffer = inputBuffer
        }

        let estimatedFrames = AVAudioFrameCount(
            max(ceil(Double(sourceBuffer.frameLength) * sampleRateRatio) + 64.0, 64.0)
        )
        guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: estimatedFrames) else {
            return nil
        }

        var didSupplyInput = false
        var convertError: NSError?
        let status = converter.convert(to: converted, error: &convertError) { _, outStatus in
            if didSupplyInput {
                outStatus.pointee = .noDataNow
                return nil
            }
            didSupplyInput = true
            outStatus.pointee = .haveData
            return sourceBuffer
        }

        guard status != .error, convertError == nil,
              converted.frameLength > 0,
              let int16Ptr = converted.int16ChannelData?[0] else {
            return nil
        }
        let sampleCount = Int(converted.frameLength)
        if effectiveGain <= 1.001 {
            return Data(bytes: int16Ptr, count: sampleCount * MemoryLayout<Int16>.size)
        }
        var pcmData = Data(count: sampleCount * MemoryLayout<Int16>.size)
        pcmData.withUnsafeMutableBytes { raw in
            let dst = raw.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                let normalized = Float(Int16(littleEndian: int16Ptr[i])) / 32768.0
                let shaped = PhoneMicGainStage.softLimit(normalized * effectiveGain)
                dst[i] = Int16(clamping: Int32((Double(shaped) * 32767.0).rounded())).littleEndian
            }
        }
        return pcmData
    }

    private nonisolated static func installAudioTap(
        on inputNode: AVAudioInputNode,
        inputFormat: AVAudioFormat,
        targetFormat: AVAudioFormat,
        converter: AVAudioConverter,
        captureLock: OSAllocatedUnfairLock<CaptureState>,
        onPacket: @escaping @Sendable (Data) -> Void
    ) {
        let sampleRateRatio = targetFormat.sampleRate / inputFormat.sampleRate
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { inputBuffer, _ in
            let rawPeak = PhoneMicGainStage.peakAmplitude(of: inputBuffer)
            let gain = captureLock.withLock { $0.gainStage.nextGain(forRawPeak: rawPeak) }
            guard let pcmData = Self.convertToPCMInt16(
                inputBuffer: inputBuffer,
                converter: converter,
                targetFormat: targetFormat,
                sampleRateRatio: sampleRateRatio,
                gain: gain
            ) else {
                return
            }
            let nowMs = UInt64(max(0, Int64(Date().timeIntervalSince1970 * 1000)))
            let packets = captureLock.withLock { $0.packetizer.appendPCMBytes(pcmData, timestampMs: nowMs) }
            for packet in packets {
                onPacket(packet)
            }
        }
    }

    nonisolated static func requestMicrophonePermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        @unknown default:
            return false
        }
    }
}
