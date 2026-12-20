import AVFoundation
import Combine
import Foundation
import os
@preconcurrency import Speech

public extension Notification.Name {
    static let justRemoteSuspendAudioForDictation = Notification.Name("com.sunwujie.justremote.suspendAudioForDictation")
}

// MARK: - Apple-Native Keyboard-Free Voice-to-Text Engine (`SFSpeechRecognizer` + `AVAudioEngine`)

/// Streams live microphone audio into Apple's native `SFSpeechRecognizer` without summoning
/// the iOS software keyboard (keeping the remote Mac screen 100% full-size). Commits the
/// finalized transcript cleanly ONCE via `stopAndCommit()` and restores `.playback` audio
/// session immediately on teardown so Mac audio & PiP stay uninterrupted.
@MainActor
public final class VoiceDictationEngine: ObservableObject {
    @Published public private(set) var isListening: Bool = false
    @Published public private(set) var liveTranscript: String = ""
    @Published public private(set) var audioLevel: Float = 0

    /// Invoked immediately after stopping/cancelling dictation so `RemoteClient` can restore
    /// `.playback` (`.moviePlayback`, no `.mixWithOthers`) for Mac audio forwarding & PiP.
    public var onAudioSessionNeedsRestore: (() -> Void)?

    private final class ActiveRecognitionSession: @unchecked Sendable {
        let audioEngine: AVAudioEngine
        let recognitionRequest: SFSpeechAudioBufferRecognitionRequest
        var recognitionTask: SFSpeechRecognitionTask?
        private let invalidatedLock = OSAllocatedUnfairLock(initialState: false)

        init(audioEngine: AVAudioEngine, recognitionRequest: SFSpeechAudioBufferRecognitionRequest) {
            self.audioEngine = audioEngine
            self.recognitionRequest = recognitionRequest
        }

        func invalidate() {
            let shouldRun = invalidatedLock.withLock { done -> Bool in
                guard !done else { return false }
                done = true
                return true
            }
            guard shouldRun else { return }
            audioEngine.inputNode.removeTap(onBus: 0)
            if audioEngine.isRunning {
                audioEngine.stop()
            }
            recognitionRequest.endAudio()
            recognitionTask?.cancel()
            recognitionTask = nil
        }

        deinit {
            invalidate()
        }
    }

    private var activeSession: ActiveRecognitionSession?
    private var activeErrorHandler: ((String) -> Void)?
    private var finalResultContinuation: CheckedContinuation<Void, Never>?
    private var didReceiveFinalResult: Bool = false
    private var isFinishingGracefully: Bool = false
    private var sessionGeneration: UInt64 = 0
    private var startTask: Task<Void, Never>?

    public init() {}

    deinit {
        startTask?.cancel()
    }

    // MARK: - Public Pure Helpers (Unit-Tested)

    public nonisolated static func locale(for language: AppLanguage) -> Locale {
        language.isChinese ? Locale(identifier: "zh-CN") : Locale(identifier: "en-US")
    }

    public nonisolated static func sanitizeTranscript(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Lifecycle

    /// Requests Speech Recognition + Microphone permissions if needed and begins live streaming transcription.
    public func start(language: AppLanguage, onError: @escaping (String) -> Void) {
        startTask?.cancel()
        if isListening {
            cancel()
        }

        sessionGeneration &+= 1
        let generation = sessionGeneration
        liveTranscript = ""
        audioLevel = 0

        startTask = Task { @MainActor [weak self] in
            guard let self else { return }

            let speechAuthorized = await Self.requestSpeechAuthorization()
            guard !Task.isCancelled, self.sessionGeneration == generation else { return }
            guard speechAuthorized else {
                onError(L10n.tr(
                    "请在系统设置中开启“语音识别”权限以使用免键盘语音输入",
                    "Enable Speech Recognition in Settings for keyboard-free voice input",
                    language: language
                ))
                return
            }

            let micAuthorized = await Self.requestMicrophoneAuthorization()
            guard !Task.isCancelled, self.sessionGeneration == generation else { return }
            guard micAuthorized else {
                onError(L10n.tr(
                    "请在系统设置中开启“麦克风”权限以使用语音输入",
                    "Enable Microphone access in Settings for voice input",
                    language: language
                ))
                return
            }

            self.beginRecognitionSession(language: language, generation: generation, onError: onError)
        }
    }

    /// Stops microphone capture, calls `endAudio()`, waits up to `260ms` for Apple Speech's
    /// final trailing word & punctuation (`isFinal == true`), then tears down cleanly and restores `.playback`.
    @discardableResult
    public func finishAndCommit() async -> String {
        guard isListening, let session = activeSession else {
            return stopAndCommit()
        }
        guard !isFinishingGracefully else {
            return Self.sanitizeTranscript(liveTranscript)
        }
        isFinishingGracefully = true

        // Stop capturing audio immediately while letting the recognizer flush the trailing word.
        session.audioEngine.inputNode.removeTap(onBus: 0)
        if session.audioEngine.isRunning {
            session.audioEngine.stop()
        }
        audioLevel = 0
        session.recognitionRequest.endAudio()

        if !didReceiveFinalResult {
            let waitGeneration = sessionGeneration
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                self.finalResultContinuation = continuation
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(260))
                    guard let self, self.sessionGeneration == waitGeneration else { return }
                    self.resumeFinalWaiterIfNeeded()
                }
            }
        }

        let committed = Self.sanitizeTranscript(liveTranscript)
        tearDownSession(clearTranscript: true)
        return committed
    }

    /// Synchronously stops live recording & recognition, restores `.playback` audio session, and returns the
    /// final sanitized transcript ONCE (guaranteeing zero mid-speech duplication).
    @discardableResult
    public func stopAndCommit() -> String {
        let committed = Self.sanitizeTranscript(liveTranscript)
        tearDownSession(clearTranscript: true)
        return committed
    }

    /// Cancels live recording & recognition, discards any partial transcript, and restores `.playback`.
    public func cancel() {
        tearDownSession(clearTranscript: true)
    }

    // MARK: - Private Recognition Session

    private func beginRecognitionSession(
        language: AppLanguage,
        generation: UInt64,
        onError: @escaping (String) -> Void
    ) {
        let targetLocale = Self.locale(for: language)
        guard let recognizer = SFSpeechRecognizer(locale: targetLocale) ?? SFSpeechRecognizer(),
              recognizer.isAvailable else {
            onError(L10n.tr(
                "当前语音识别服务暂不可用，请稍后重试",
                "Speech recognition is currently unavailable",
                language: language
            ))
            return
        }

        // Synchronously suspend Mac AudioPlayer engine BEFORE switching AVAudioSession to .playAndRecord
        // so AudioPlayer's AVAudioEngineConfigurationChange observer never fights the microphone session!
        NotificationCenter.default.post(name: .justRemoteSuspendAudioForDictation, object: nil)

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.defaultToSpeaker, .allowBluetoothHFP]
            )
            try session.setActive(true, options: [.notifyOthersOnDeactivation])
        } catch {
            onAudioSessionNeedsRestore?()
            onError(L10n.tr(
                "无法启动麦克风音频会话",
                "Could not activate microphone audio session",
                language: language
            ))
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let rawFormat = inputNode.outputFormat(forBus: 0)
        let tapFormat: AVAudioFormat? = (rawFormat.sampleRate > 0 && rawFormat.channelCount > 0) ? rawFormat : nil

        let tapBridge = AudioTapBridge(request: request) { @Sendable [weak self] level in
            Task { @MainActor [weak self] in
                guard let self, self.sessionGeneration == generation, self.isListening else { return }
                self.audioLevel = level
            }
        }
        // CRITICAL (Swift 6): installTap MUST be registered from a `nonisolated` function so the
        // closure does NOT inherit `@MainActor` isolation and crash with `_dispatch_assert_queue_fail`
        // on CoreAudio's realtime audio thread!
        Self.installAudioTap(on: inputNode, format: tapFormat, bridge: tapBridge)

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            onAudioSessionNeedsRestore?()
            onError(L10n.tr("无法启动语音录制引擎", "Failed to start audio engine", language: language))
            return
        }

        let sessionBox = ActiveRecognitionSession(audioEngine: engine, recognitionRequest: request)
        self.activeSession = sessionBox
        self.activeErrorHandler = onError
        self.didReceiveFinalResult = false
        self.isFinishingGracefully = false
        self.isListening = true
        self.liveTranscript = ""
        self.audioLevel = 0

        // CRITICAL (Swift 6): recognitionTask MUST also be registered from a `nonisolated` function so
        // Speech's background XPC callback thread never hits a `@MainActor` runtime assertion!
        sessionBox.recognitionTask = Self.startRecognitionTask(
            recognizer: recognizer,
            request: request
        ) { @Sendable [weak self] transcriptText, isFinal, errorMessage in
            Task { @MainActor [weak self] in
                guard let self, self.sessionGeneration == generation else { return }
                if let transcriptText {
                    self.liveTranscript = Self.sanitizeTranscript(transcriptText)
                }
                if isFinal {
                    self.didReceiveFinalResult = true
                    self.resumeFinalWaiterIfNeeded()
                } else if let errorMessage {
                    if self.isFinishingGracefully {
                        self.resumeFinalWaiterIfNeeded()
                    } else if self.isListening && self.liveTranscript.isEmpty {
                        // Only surface error if session wasn't intentionally stopped/cancelled and no transcript arrived.
                        let handler = self.activeErrorHandler
                        self.tearDownSession(clearTranscript: true)
                        handler?(errorMessage)
                    }
                }
            }
        }
    }

    /// Registers `AVAudioInputNode.installTap` strictly outside `@MainActor` isolation so CoreAudio's
    /// realtime render thread never traps on Swift 6's MainActor executor check.
    private nonisolated static func installAudioTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat?,
        bridge: AudioTapBridge
    ) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            bridge.handle(buffer)
        }
    }

    /// Registers `SFSpeechRecognizer.recognitionTask` strictly outside `@MainActor` isolation so
    /// Speech's XPC callback queue never traps on Swift 6's MainActor executor check.
    private nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onResult: @escaping @Sendable (String?, Bool, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            onResult(
                result?.bestTranscription.formattedString,
                result?.isFinal ?? false,
                error?.localizedDescription
            )
        }
    }

    private func resumeFinalWaiterIfNeeded() {
        guard let continuation = finalResultContinuation else { return }
        finalResultContinuation = nil
        continuation.resume()
    }

    private func tearDownSession(clearTranscript: Bool) {
        let wasActive = isListening || activeSession != nil
        sessionGeneration &+= 1
        startTask?.cancel()
        startTask = nil
        resumeFinalWaiterIfNeeded()

        activeSession?.invalidate()
        activeSession = nil
        activeErrorHandler = nil
        didReceiveFinalResult = false
        isFinishingGracefully = false

        isListening = false
        audioLevel = 0
        if clearTranscript {
            liveTranscript = ""
        }

        if wasActive {
            onAudioSessionNeedsRestore?()
        }
    }

    // MARK: - Permissions

    private nonisolated static func requestSpeechAuthorization() async -> Bool {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current == .authorized { return true }
        if current == .denied || current == .restricted { return false }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    private nonisolated static func requestMicrophoneAuthorization() async -> Bool {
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

// MARK: - Realtime Audio Tap Bridge (Thread-Safe, Throttled RMS Metering)

private final class AudioTapBridge: @unchecked Sendable {
    private let request: SFSpeechAudioBufferRecognitionRequest
    private let onLevel: @Sendable (Float) -> Void
    private let lastMeterLock = OSAllocatedUnfairLock(initialState: CFAbsoluteTime(0))

    init(
        request: SFSpeechAudioBufferRecognitionRequest,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        self.request = request
        self.onLevel = onLevel
    }

    func handle(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        request.append(buffer)

        let now = CFAbsoluteTimeGetCurrent()
        let shouldEmit = lastMeterLock.withLock { last -> Bool in
            guard (now - last) >= 0.065 else { return false }
            last = now
            return true
        }
        guard shouldEmit,
              let channelData = buffer.floatChannelData?[0],
              buffer.frameLength > 0 else {
            return
        }

        let count = Int(buffer.frameLength)
        var sumSq: Float = 0
        for i in 0..<count {
            let sample = channelData[i]
            sumSq += sample * sample
        }
        let rms = sqrt(sumSq / Float(count))
        // Map typical voice RMS (~0.005...0.18) smoothly into 0...1.
        let normalized = min(max((rms - 0.004) / 0.14, 0), 1)
        onLevel(normalized)
    }
}
