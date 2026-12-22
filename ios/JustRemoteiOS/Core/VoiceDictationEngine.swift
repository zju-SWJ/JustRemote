import AVFoundation
import Combine
import Foundation
import os
@preconcurrency import Speech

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

    /// Invoked immediately before switching `AVAudioSession` to `.playAndRecord` so `RemoteClient`
    /// suspends its playback engine without colliding with the microphone session.
    public var onAudioSessionWillActivate: (() -> Void)?

    /// Invoked immediately after stopping/cancelling dictation so `RemoteClient` can restore
    /// `.playback` (`.moviePlayback`, no `.mixWithOthers`) for Mac audio forwarding & PiP.
    public var onAudioSessionNeedsRestore: (() -> Void)?

    private final class ActiveRecognitionSession: @unchecked Sendable {
        let audioEngine: AVAudioEngine
        let tapBridge: AudioTapBridge
        let recognizer: SFSpeechRecognizer
        var recognitionRequest: SFSpeechAudioBufferRecognitionRequest
        var recognitionTask: SFSpeechRecognitionTask?
        var rotationCount: Int = 0
        private let invalidatedLock = OSAllocatedUnfairLock(initialState: false)

        init(
            audioEngine: AVAudioEngine,
            tapBridge: AudioTapBridge,
            recognizer: SFSpeechRecognizer,
            recognitionRequest: SFSpeechAudioBufferRecognitionRequest
        ) {
            self.audioEngine = audioEngine
            self.tapBridge = tapBridge
            self.recognizer = recognizer
            self.recognitionRequest = recognitionRequest
        }

        func swapRequest(_ newRequest: SFSpeechAudioBufferRecognitionRequest) {
            let oldRequest = recognitionRequest
            let oldTask = recognitionTask
            recognitionRequest = newRequest
            recognitionTask = nil
            tapBridge.replaceRequest(newRequest)
            oldRequest.endAudio()
            oldTask?.cancel()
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
    private var taskGeneration: UInt64 = 0
    private var transcriptAccumulator = VoiceTranscriptAccumulator()
    private var startTask: Task<Void, Never>?
    private let observerBag = AudioSessionLifecycle.ObserverBag()
    private var sessionLease = AudioSessionLifecycle.RecordSessionLease()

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
        sessionLease.markActivated()
        onAudioSessionWillActivate?()

        do {
            try AudioSessionLifecycle.activateRecordSession()
        } catch {
            if sessionLease.consumeRestoreNeeded(restoreAudioSession: true) {
                onAudioSessionNeedsRestore?()
            }
            onError(L10n.tr(
                "无法启动麦克风音频会话",
                "Could not activate microphone audio session",
                language: language
            ))
            return
        }

        let request = Self.makeRecognitionRequest(for: recognizer)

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
            if sessionLease.consumeRestoreNeeded(restoreAudioSession: true) {
                onAudioSessionNeedsRestore?()
            }
            onError(L10n.tr("无法启动语音录制引擎", "Failed to start audio engine", language: language))
            return
        }

        let sessionBox = ActiveRecognitionSession(
            audioEngine: engine,
            tapBridge: tapBridge,
            recognizer: recognizer,
            recognitionRequest: request
        )
        self.activeSession = sessionBox
        self.activeErrorHandler = onError
        self.didReceiveFinalResult = false
        self.isFinishingGracefully = false
        self.transcriptAccumulator.reset()
        self.isListening = true
        self.liveTranscript = ""
        self.audioLevel = 0

        registerSessionObservers(for: sessionBox, sessionGeneration: generation)
        attachRecognitionTask(to: sessionBox, sessionGeneration: generation)
    }

    private func registerSessionObservers(for sessionBox: ActiveRecognitionSession, sessionGeneration generation: UInt64) {
        observerBag.observe(
            engine: sessionBox.audioEngine,
            queue: .main,
            onInterruption: { [weak self] type, _ in
                guard type == .began else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.sessionGeneration == generation, self.isListening else { return }
                    // Phone call / Siri / WeChat call took microphone: tear down cleanly so red mic UI never freezes.
                    self.tearDownSession(clearTranscript: true)
                }
            },
            onRouteChange: { [weak self] reason in
                guard AudioSessionLifecycle.isRecoverableRouteChange(reason) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.sessionGeneration == generation, self.isListening, !self.isFinishingGracefully else { return }
                    self.recoverAudioEngineAfterRouteChange(sessionBox: sessionBox, sessionGeneration: generation)
                }
            },
            onEngineConfigChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.sessionGeneration == generation, self.isListening, !self.isFinishingGracefully else { return }
                    self.recoverAudioEngineAfterRouteChange(sessionBox: sessionBox, sessionGeneration: generation)
                }
            }
        )
    }

    private func recoverAudioEngineAfterRouteChange(sessionBox: ActiveRecognitionSession, sessionGeneration generation: UInt64) {
        guard isListening, !isFinishingGracefully, self.sessionGeneration == generation else { return }
        let engine = sessionBox.audioEngine
        let inputNode = engine.inputNode
        inputNode.removeTap(onBus: 0)
        if engine.isRunning {
            engine.stop()
        }
        // Pass `format: nil` so the tap automatically adapts to the new hardware sample rate (e.g. 48kHz mic <-> 16kHz Bluetooth HFP).
        Self.installAudioTap(on: inputNode, format: nil, bridge: sessionBox.tapBridge)
        engine.prepare()
        do {
            try engine.start()
            transcriptAccumulator.commitCurrent()
            liveTranscript = transcriptAccumulator.combinedText
            rotateRecognitionRequestIfPossible(sessionBox: sessionBox, sessionGeneration: generation)
        } catch {
            tearDownSession(clearTranscript: false)
        }
    }

    private static func makeRecognitionRequest(for recognizer: SFSpeechRecognizer) -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        return request
    }

    private func attachRecognitionTask(to sessionBox: ActiveRecognitionSession, sessionGeneration generation: UInt64) {
        taskGeneration &+= 1
        let currentTaskGen = taskGeneration

        // CRITICAL (Swift 6): recognitionTask MUST also be registered from a `nonisolated` function so
        // Speech's background XPC callback thread never hits a `@MainActor` runtime assertion!
        sessionBox.recognitionTask = Self.startRecognitionTask(
            recognizer: sessionBox.recognizer,
            request: sessionBox.recognitionRequest
        ) { @Sendable [weak self] transcriptText, firstSegmentTimestamp, isFinal, errorCode, errorMessage in
            Task { @MainActor [weak self] in
                guard let self,
                      self.sessionGeneration == generation,
                      self.taskGeneration == currentTaskGen else { return }

                if let transcriptText {
                    self.liveTranscript = self.transcriptAccumulator.ingest(
                        rawText: transcriptText,
                        firstSegmentTimestamp: firstSegmentTimestamp,
                        isFinal: isFinal
                    )
                }

                if isFinal {
                    if self.isFinishingGracefully {
                        self.didReceiveFinalResult = true
                        self.resumeFinalWaiterIfNeeded()
                    } else if self.isListening {
                        // Apple's on-device Speech recognizer auto-finalizes after a 1–3s pause;
                        // bank the utterance and seamlessly rotate to a fresh request on the same live mic!
                        self.transcriptAccumulator.commitCurrent()
                        self.liveTranscript = self.transcriptAccumulator.combinedText
                        self.rotateRecognitionRequestIfPossible(sessionBox: sessionBox, sessionGeneration: generation)
                    }
                } else if let errorMessage {
                    if self.isFinishingGracefully {
                        self.resumeFinalWaiterIfNeeded()
                    } else if self.isListening {
                        // kAFAssistantErrorDomain Code=1110 = "No speech detected" (common when pausing 2–4s before speaking).
                        let isNoSpeechTimeout = (errorCode == 1110)
                        if !self.liveTranscript.isEmpty || isNoSpeechTimeout {
                            // Silence timeout / mid-session segment reset: preserve captured text & rotate seamlessly.
                            self.transcriptAccumulator.commitCurrent()
                            self.liveTranscript = self.transcriptAccumulator.combinedText
                            self.rotateRecognitionRequestIfPossible(sessionBox: sessionBox, sessionGeneration: generation)
                        } else {
                            // Only surface error if session wasn't intentionally stopped/cancelled and no transcript arrived.
                            let handler = self.activeErrorHandler
                            self.tearDownSession(clearTranscript: true)
                            handler?(errorMessage)
                        }
                    }
                }
            }
        }
    }

    private func rotateRecognitionRequestIfPossible(sessionBox: ActiveRecognitionSession, sessionGeneration generation: UInt64) {
        guard isListening, !isFinishingGracefully else { return }
        guard sessionBox.rotationCount < 24 else {
            // Avoid silently leaving the mic stuck after excessive silence rotations.
            tearDownSession(clearTranscript: false)
            return
        }
        sessionBox.rotationCount += 1
        let nextRequest = Self.makeRecognitionRequest(for: sessionBox.recognizer)
        sessionBox.swapRequest(nextRequest)
        attachRecognitionTask(to: sessionBox, sessionGeneration: generation)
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
        onResult: @escaping @Sendable (String?, TimeInterval?, Bool, Int?, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            let firstTimestamp = result?.bestTranscription.segments.first?.timestamp
            let nsErr = error as NSError?
            onResult(
                text,
                firstTimestamp,
                result?.isFinal ?? false,
                nsErr?.code,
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
        observerBag.removeAll()

        activeSession?.invalidate()
        activeSession = nil
        activeErrorHandler = nil
        didReceiveFinalResult = false
        isFinishingGracefully = false

        isListening = false
        audioLevel = 0
        if clearTranscript {
            transcriptAccumulator.reset()
            liveTranscript = ""
        }

        if sessionLease.consumeRestoreNeeded(restoreAudioSession: true) || wasActive {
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
        await PhoneMicStreamer.requestMicrophonePermission()
    }
}

// MARK: - Pause-Safe Utterance Accumulator (Pure & Unit-Tested)

/// Accumulates partial & final Apple Speech callbacks across mid-sentence pauses without ever
/// wiping previously spoken text when `SFSpeechRecognizer` emits empty partials, rolls over
/// to a fresh utterance buffer, or auto-finalizes mid-session.
public struct VoiceTranscriptAccumulator: Sendable, Equatable {
    public private(set) var committedPrefix: String = ""
    public private(set) var currentUtterance: String = ""
    private var currentStartTimestamp: TimeInterval?
    private var lastUpdateWallTime: CFAbsoluteTime?

    public init() {}

    public var combinedText: String {
        Self.join(committedPrefix, currentUtterance)
    }

    public mutating func reset() {
        committedPrefix = ""
        currentUtterance = ""
        currentStartTimestamp = nil
        lastUpdateWallTime = nil
    }

    public mutating func commitCurrent() {
        guard !currentUtterance.isEmpty else { return }
        committedPrefix = Self.join(committedPrefix, currentUtterance)
        currentUtterance = ""
        currentStartTimestamp = nil
        lastUpdateWallTime = nil
    }

    @discardableResult
    public mutating func ingest(
        rawText: String,
        firstSegmentTimestamp: TimeInterval? = nil,
        isFinal: Bool = false,
        now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    ) -> String {
        let cleaned = VoiceDictationEngine.sanitizeTranscript(rawText)

        if cleaned.isEmpty {
            // Apple on-device speech frequently emits an empty partial callback during silence/pauses;
            // bank what was already spoken instead of clearing the transcript.
            commitCurrent()
            return combinedText
        }

        if !committedPrefix.isEmpty, cleaned.hasPrefix(committedPrefix) {
            let tail = VoiceDictationEngine.sanitizeTranscript(String(cleaned.dropFirst(committedPrefix.count)))
            currentUtterance = tail
            lastUpdateWallTime = now
            if isFinal {
                commitCurrent()
            }
            return combinedText
        }

        if !currentUtterance.isEmpty {
            let timestampRolledOver: Bool = {
                guard let prevTS = currentStartTimestamp,
                      let newTS = firstSegmentTimestamp,
                      prevTS > 0, newTS > 0 else {
                    return false
                }
                return (newTS - prevTS > 0.8) || (newTS < prevTS - 0.5)
            }()

            let wallClockGap = lastUpdateWallTime.map { now - $0 } ?? 0
            let disjointRollover = !Self.isLikelyRevision(
                older: currentUtterance,
                newer: cleaned,
                wallClockGap: wallClockGap
            )

            if timestampRolledOver || disjointRollover {
                commitCurrent()
            }
        }

        currentUtterance = cleaned
        lastUpdateWallTime = now
        if let ts = firstSegmentTimestamp, ts > 0, currentStartTimestamp == nil {
            currentStartTimestamp = ts
        }

        if isFinal {
            commitCurrent()
        }
        return combinedText
    }

    public static func join(_ prefix: String, _ suffix: String) -> String {
        let a = VoiceDictationEngine.sanitizeTranscript(prefix)
        let b = VoiceDictationEngine.sanitizeTranscript(suffix)
        guard !a.isEmpty else { return b }
        guard !b.isEmpty else { return a }
        if a.hasSuffix(b) { return a }

        let cjkTrailingPunct: Set<Character> = ["，", "。", "！", "？", "、", "；", "："]
        if let last = a.last, cjkTrailingPunct.contains(last) {
            return a + b
        }
        return a + " " + b
    }

    /// Distinguishes an in-place ASR refinement/extension of the current utterance from a silent
    /// post-pause buffer rollover into a brand-new sentence (even when both sentences start with a
    /// common Chinese character or starter like "我" / "这个").
    private static func isLikelyRevision(older: String, newer: String, wallClockGap: CFAbsoluteTime) -> Bool {
        let a = older.lowercased()
        let b = newer.lowercased()
        if b.hasPrefix(a) {
            return true
        }

        let sentenceTerminators: Set<Character> = ["。", "！", "？", ".", "!", "?"]
        let endedWithSentenceTerminator = a.last.map { sentenceTerminators.contains($0) } ?? false

        let charsA = Array(a.filter { !$0.isWhitespace && !$0.isPunctuation })
        let charsB = Array(b.filter { !$0.isWhitespace && !$0.isPunctuation })
        guard !charsA.isEmpty else { return true }
        guard !charsB.isEmpty else { return false }

        // Exact LCS length (capped to 64 chars) avoids greedy traps when an early homophone char recurs late.
        let prefixA = Array(charsA.prefix(64))
        let prefixB = Array(charsB.prefix(64))
        let matched = Self.lcsLength(prefixA, prefixB)
        let overlapRatio = Double(matched) / Double(prefixA.count)

        if endedWithSentenceTerminator && wallClockGap >= 0.8 {
            // Allow Apple Speech's `addsPunctuation` in-place period->comma continuation (e.g. "居中对齐。" -> "居中对齐，然后再测试"),
            // while still banking genuinely new sentences after a terminator + pause (e.g. "好的。" -> "好吧。").
            let isPunctuationContinuation = (prefixA.count >= 2 && prefixB.starts(with: prefixA)) || overlapRatio >= 0.75
            if !isPunctuationContinuation {
                return false
            }
        }

        if wallClockGap >= 1.0 {
            return overlapRatio >= 0.55
        }
        if prefixA.count <= 2 && wallClockGap < 0.8 && !endedWithSentenceTerminator {
            // Rapid initial 1–2 char homophone revisions (e.g. "再" -> "在吗", "青元" -> "轻远控", "eye" -> "I think")
            return true
        }
        if prefixA.count <= 3 {
            // Fast initial homophone/expansion revisions (e.g. "帮我吧" -> "帮我把胶囊", "我想" -> "我像")
            if overlapRatio >= 0.5 {
                return true
            }
            return prefixA.first == prefixB.first && prefixB.count >= prefixA.count && wallClockGap < 0.8
        }
        return overlapRatio >= 0.45
    }

    private static func lcsLength(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var prev = [Int](repeating: 0, count: b.count + 1)
        var curr = [Int](repeating: 0, count: b.count + 1)
        for chA in a {
            for j in 0..<b.count {
                if chA == b[j] {
                    curr[j + 1] = prev[j] + 1
                } else {
                    curr[j + 1] = max(prev[j + 1], curr[j])
                }
            }
            swap(&prev, &curr)
            for j in 0...b.count { curr[j] = 0 }
        }
        return prev[b.count]
    }
}

// MARK: - Realtime Audio Tap Bridge (Thread-Safe, Throttled RMS Metering)

private final class AudioTapBridge: @unchecked Sendable {
    private let requestLock: OSAllocatedUnfairLock<SFSpeechAudioBufferRecognitionRequest>
    private let onLevel: @Sendable (Float) -> Void
    private let lastMeterLock = OSAllocatedUnfairLock(initialState: CFAbsoluteTime(0))

    init(
        request: SFSpeechAudioBufferRecognitionRequest,
        onLevel: @escaping @Sendable (Float) -> Void
    ) {
        self.requestLock = OSAllocatedUnfairLock(initialState: request)
        self.onLevel = onLevel
    }

    func replaceRequest(_ newRequest: SFSpeechAudioBufferRecognitionRequest) {
        requestLock.withLock { current in
            current = newRequest
        }
    }

    func handle(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        let activeRequest = requestLock.withLock { $0 }
        activeRequest.append(buffer)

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
