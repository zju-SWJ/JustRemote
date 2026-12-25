import AVFoundation
import Foundation
import os

// MARK: - 20 ms 48 kHz Mono Int16 LE Mic Audio Packetizer (`frameType = 7`, `encoding = 8`)

public struct MicAudioPacketizer: Sendable {
    public static let sampleRate: Int = 48_000
    public static let channels: Int = 1
    public static let samplesPerPacket: Int = 960
    public static let bytesPerPacket: Int = samplesPerPacket * MemoryLayout<Int16>.size

    private var accumulator = Data()
    private var nextFrameId: UInt32 = 0

    public init() { accumulator.reserveCapacity(Self.bytesPerPacket * 2) }
    public mutating func reset() { accumulator.removeAll(keepingCapacity: true); nextFrameId = 0 }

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
            let chunk = Data(accumulator[start..<accumulator.index(start, offsetBy: Self.bytesPerPacket)])
            let header = BinaryFrameHeader(
                frameType: .micAudio, encoding: .pcmS16LE, flags: 0, frameId: nextFrameId,
                displayW: UInt16(Self.sampleRate), displayH: UInt16(Self.channels),
                tileX: 0, tileY: 0, tileW: 0, tileH: 0, timestampMs: timestampMs + packetIndex * 20
            )
            packets.append(BinaryFrameParser.encode(header: header, payload: chunk))
            offset += Self.bytesPerPacket
            packetIndex += 1
        }
        if offset == accumulator.count { accumulator.removeAll(keepingCapacity: true) }
        else if offset > 0 { accumulator = Data(accumulator.dropFirst(offset)) }
        return packets
    }
}

// MARK: - Smooth Zero-Clipping Adaptive Speech Gain

public struct PhoneMicGainStage: Sendable {
    public static let noiseFloorPeak: Float = 0.002
    public static let targetSpeechPeak: Float = 0.45
    public static let maxGain: Float = 16.0
    public static let limiterKnee: Float = 0.70

    public private(set) var currentGain: Float = 1.0
    public init() {}
    public mutating func reset() { currentGain = 1.0 }

    public mutating func nextGain(forRawPeak peak: Float) -> Float {
        if peak > Self.noiseFloorPeak {
            let desired = min(Self.maxGain, max(1.0, Self.targetSpeechPeak / peak))
            currentGain += (desired - currentGain) * (desired < currentGain ? 0.65 : 0.28)
        } else {
            currentGain += (1.0 - currentGain) * 0.08
        }
        return currentGain
    }

    public static func softLimit(_ sample: Float) -> Float {
        let absX = abs(sample)
        guard absX > limiterKnee else { return sample }
        let headroom = 1.0 - limiterKnee
        let capped = min(limiterKnee + headroom * tanhf((absX - limiterKnee) / headroom), 0.98)
        return sample >= 0 ? capped : -capped
    }

    public static func peakAmplitude(of buffer: AVAudioPCMBuffer) -> Float {
        let n = Int(buffer.frameLength)
        guard n > 0 else { return 0 }
        if let ch = buffer.floatChannelData?[0] {
            var p: Float = 0; for i in 0..<n { p = max(p, abs(ch[i])) }; return p
        }
        if let ch = buffer.int16ChannelData?[0] {
            var p: Int32 = 0; for i in 0..<n { p = max(p, abs(Int32(ch[i]))) }; return Float(p) / 32768.0
        }
        if let ch = buffer.int32ChannelData?[0] {
            var p: Int64 = 0; for i in 0..<n { p = max(p, abs(Int64(ch[i]))) }; return Float(Double(p) / Double(Int32.max))
        }
        return 0
    }
}

// MARK: - iPhone Microphone Capture Streamer

@MainActor
public final class PhoneMicStreamer: ObservableObject {
    public enum InterruptionAction: Equatable, Sendable { case ignore, pause, resume }

    @Published public private(set) var isStreaming = false
    public private(set) var isPausedForInterruption = false

    public var onAudioSessionWillActivate: (() -> Void)?
    public var onAudioSessionNeedsRestore: (() -> Void)?
    public var onInterrupted: (() -> Void)?
    public var onDiagnostic: (@Sendable (String) -> Void)?

    private struct CaptureState: Sendable {
        var packetizer = MicAudioPacketizer()
        var gainStage = PhoneMicGainStage()
        mutating func reset() { packetizer.reset(); gainStage.reset() }
    }

    public nonisolated static func interruptionAction(
        type: AVAudioSession.InterruptionType, isStreaming: Bool, isPaused: Bool
    ) -> InterruptionAction {
        guard isStreaming else { return .ignore }
        switch type {
        case .began: return isPaused ? .ignore : .pause
        case .ended: return isPaused ? .resume : .ignore
        @unknown default: return .ignore
        }
    }

    private var audioEngine: AVAudioEngine?
    private let observerBag = AudioSessionLifecycle.ObserverBag()
    private var sessionLease = AudioSessionLifecycle.RecordSessionLease()
    private var activeOnPacket: (@Sendable (Data) -> Void)?
    private var startGeneration: UInt64 = 0
    private let captureLock = OSAllocatedUnfairLock(initialState: CaptureState())

    public init() {}
    deinit { observerBag.removeAll() }

    public func start(
        language: AppLanguage,
        onPacket: @escaping @Sendable (Data) -> Void,
        onError: @escaping (String) -> Void,
        onStarted: @escaping () -> Void
    ) {
        if isStreaming { onStarted(); return }
        startGeneration &+= 1; let gen = startGeneration
        Task { @MainActor [weak self] in
            let authorized = await Self.requestMicrophonePermission()
            guard let self, self.startGeneration == gen else { return }
            guard authorized else {
                onError(L10n.tr("请在系统设置中开启“麦克风”权限以使用手机麦克风", "Enable Microphone access in Settings to use Phone Mic", language: language))
                return
            }
            do {
                try self.beginCapture(onPacket: onPacket)
                onStarted()
            } catch {
                self.stop(restoreAudioSession: true)
                onError(L10n.tr("无法启动手机麦克风，请重试", "Couldn't start Phone Mic. Try again.", language: language))
            }
        }
    }

    public func stop(restoreAudioSession: Bool = true) {
        startGeneration &+= 1
        observerBag.removeAll()
        activeOnPacket = nil
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            if engine.isRunning { engine.stop() }
            audioEngine = nil
        }
        captureLock.withLock { $0.reset() }
        isPausedForInterruption = false; isStreaming = false
        if sessionLease.consumeRestoreNeeded(restoreAudioSession: restoreAudioSession) { onAudioSessionNeedsRestore?() }
    }

    public func resumeIfPausedForInterruption() {
        guard isStreaming, isPausedForInterruption else { return }
        isPausedForInterruption = false
        recoverCaptureAfterRouteChange(logTag: "foreground-resumed")
    }

    private func beginCapture(onPacket: @escaping @Sendable (Data) -> Void) throws {
        sessionLease.markActivated()
        onAudioSessionWillActivate?()
        try AudioSessionLifecycle.activateRecordSession(mode: .default, preferMaxInputGain: true)
        let engine = AVAudioEngine()
        let fmt = try configureAndStartEngine(engine, onPacket: onPacket)
        audioEngine = engine; activeOnPacket = onPacket; isPausedForInterruption = false; isStreaming = true
        let inPort = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portType.rawValue ?? "none"
        onDiagnostic?("started sr=\(Int(fmt.sampleRate.rounded())) ch=\(fmt.channelCount) in=\(inPort)")

        let gen = startGeneration
        observerBag.observe(
            engine: engine, queue: .main,
            onInterruption: { [weak self] type, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.startGeneration == gen else { return }
                    switch Self.interruptionAction(type: type, isStreaming: self.isStreaming, isPaused: self.isPausedForInterruption) {
                    case .ignore: break
                    case .pause:
                        self.isPausedForInterruption = true
                        if let e = self.audioEngine, e.isRunning { e.pause() }
                        self.onDiagnostic?("interrupted-paused")
                    case .resume:
                        self.isPausedForInterruption = false
                        self.recoverCaptureAfterRouteChange(logTag: "interruption-resumed")
                    }
                }
            },
            onRouteChange: { [weak self] reason in
                guard AudioSessionLifecycle.isRecoverableRouteChange(reason) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.startGeneration == gen, self.isStreaming, !self.isPausedForInterruption else { return }
                    self.recoverCaptureAfterRouteChange()
                }
            },
            onEngineConfigChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.startGeneration == gen, self.isStreaming, !self.isPausedForInterruption else { return }
                    self.recoverCaptureAfterRouteChange()
                }
            }
        )
    }

    private func configureAndStartEngine(_ engine: AVAudioEngine, onPacket: @escaping @Sendable (Data) -> Void) throws -> AVAudioFormat {
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(MicAudioPacketizer.sampleRate),
                                               channels: AVAudioChannelCount(MicAudioPacketizer.channels), interleaved: true),
              let converter = Self.makeConverter(from: inputFormat, to: targetFormat) else {
            throw NSError(domain: "JustRemote.PhoneMic", code: -1)
        }
        captureLock.withLock { $0.reset() }
        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        let lock = captureLock
        AudioSessionLifecycle.installRealtimeAudioTap(on: inputNode, format: inputFormat) { buffer in
            let rawPeak = PhoneMicGainStage.peakAmplitude(of: buffer)
            let gain = lock.withLock { $0.gainStage.nextGain(forRawPeak: rawPeak) }
            guard let pcm = Self.convertToPCMInt16(inputBuffer: buffer, converter: converter, targetFormat: targetFormat, sampleRateRatio: ratio, gain: gain) else { return }
            let nowMs = UInt64(max(0, Int64(Date().timeIntervalSince1970 * 1000)))
            for packet in lock.withLock({ $0.packetizer.appendPCMBytes(pcm, timestampMs: nowMs) }) { onPacket(packet) }
        }
        engine.prepare()
        try engine.start()
        return inputFormat
    }

    private func recoverCaptureAfterRouteChange(logTag: String = "route-recovered") {
        guard isStreaming, let engine = audioEngine, let onPacket = activeOnPacket else { return }
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        do {
            try AudioSessionLifecycle.activateRecordSession(mode: .default, preferMaxInputGain: true)
            let fmt = try configureAndStartEngine(engine, onPacket: onPacket)
            let inPort = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portType.rawValue ?? "none"
            onDiagnostic?("\(logTag) sr=\(Int(fmt.sampleRate.rounded())) ch=\(fmt.channelCount) in=\(inPort)")
        } catch {
            stop(restoreAudioSession: true); onInterrupted?()
        }
    }

    public nonisolated static func makeConverter(from inputFormat: AVAudioFormat, to targetFormat: AVAudioFormat) -> AVAudioConverter? {
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { return nil }
        let convIn: AVAudioFormat = (inputFormat.channelCount > 1 && inputFormat.commonFormat == .pcmFormatFloat32 && !inputFormat.isInterleaved)
            ? (AVAudioFormat(standardFormatWithSampleRate: inputFormat.sampleRate, channels: 1) ?? inputFormat)
            : inputFormat
        guard let converter = AVAudioConverter(from: convIn, to: targetFormat) else { return nil }
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        converter.primeMethod = .none
        if convIn.channelCount > 1 && targetFormat.channelCount == 1 { converter.channelMap = [0] }
        return converter
    }

    public nonisolated static func convertToPCMInt16(
        inputBuffer: AVAudioPCMBuffer, converter: AVAudioConverter?,
        targetFormat: AVAudioFormat, sampleRateRatio: Double, gain: Float = 1.0
    ) -> Data? {
        let count = Int(inputBuffer.frameLength)
        guard count > 0 else { return nil }
        let effectiveGain = max(1.0, gain)

        if inputBuffer.format.commonFormat == .pcmFormatFloat32, !inputBuffer.format.isInterleaved,
           abs(inputBuffer.format.sampleRate - targetFormat.sampleRate) < 1.0, let ch0 = inputBuffer.floatChannelData?[0] {
            var pcm = Data(count: count * MemoryLayout<Int16>.size)
            pcm.withUnsafeMutableBytes { raw in
                let dst = raw.bindMemory(to: Int16.self)
                for i in 0..<count {
                    let s = effectiveGain > 1.001 ? PhoneMicGainStage.softLimit(ch0[i] * effectiveGain) : max(-1.0, min(1.0, ch0[i]))
                    dst[i] = Int16(clamping: Int32((Double(s) * 32767.0).rounded())).littleEndian
                }
            }
            return pcm
        }

        guard let converter else { return nil }
        let sourceBuffer: AVAudioPCMBuffer
        if inputBuffer.format.channelCount > 1, converter.inputFormat.channelCount == 1,
           inputBuffer.format.commonFormat == .pcmFormatFloat32, !inputBuffer.format.isInterleaved,
           let ch0 = inputBuffer.floatChannelData?[0] {
            guard let mono = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: inputBuffer.frameLength),
                  let dst = mono.floatChannelData?[0] else { return nil }
            mono.frameLength = inputBuffer.frameLength; dst.update(from: ch0, count: count)
            sourceBuffer = mono
        } else {
            sourceBuffer = inputBuffer
        }

        let cap = AVAudioFrameCount(max(ceil(Double(sourceBuffer.frameLength) * sampleRateRatio) + 64.0, 64.0))
        guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: cap) else { return nil }
        var supplied = false
        var err: NSError?
        let status = converter.convert(to: converted, error: &err) { _, outStatus in
            if supplied { outStatus.pointee = .noDataNow; return nil }
            supplied = true; outStatus.pointee = .haveData; return sourceBuffer
        }
        guard status != .error, err == nil, converted.frameLength > 0, let int16Ptr = converted.int16ChannelData?[0] else { return nil }
        let n = Int(converted.frameLength)
        if effectiveGain <= 1.001 { return Data(bytes: int16Ptr, count: n * MemoryLayout<Int16>.size) }
        var pcm = Data(count: n * MemoryLayout<Int16>.size)
        pcm.withUnsafeMutableBytes { raw in
            let dst = raw.bindMemory(to: Int16.self)
            for i in 0..<n {
                let s = PhoneMicGainStage.softLimit((Float(Int16(littleEndian: int16Ptr[i])) / 32768.0) * effectiveGain)
                dst[i] = Int16(clamping: Int32((Double(s) * 32767.0).rounded())).littleEndian
            }
        }
        return pcm
    }

    nonisolated static func requestMicrophonePermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        case .undetermined: return await AVAudioApplication.requestRecordPermission()
        @unknown default: return false
        }
    }
}
