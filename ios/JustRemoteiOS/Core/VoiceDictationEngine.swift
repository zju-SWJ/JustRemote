import AVFoundation
import Combine
import Foundation
import os
@preconcurrency import Speech

// MARK: - Apple-Native Keyboard-Free Voice-to-Text Engine (`SFSpeechRecognizer` + `AVAudioEngine`)

@MainActor
public final class VoiceDictationEngine: ObservableObject {
    @Published public private(set) var isListening = false
    @Published public private(set) var liveTranscript = ""
    @Published public private(set) var audioLevel: Float = 0

    public var onAudioSessionWillActivate: (() -> Void)?
    public var onAudioSessionNeedsRestore: (() -> Void)?

    private final class ActiveRecognitionSession: @unchecked Sendable {
        let audioEngine: AVAudioEngine
        let tapBridge: AudioTapBridge
        let recognizer: SFSpeechRecognizer
        var recognitionRequest: SFSpeechAudioBufferRecognitionRequest
        var recognitionTask: SFSpeechRecognitionTask?
        var rotationCount = 0
        private let invalidated = OSAllocatedUnfairLock(initialState: false)

        init(audioEngine: AVAudioEngine, tapBridge: AudioTapBridge, recognizer: SFSpeechRecognizer,
             recognitionRequest: SFSpeechAudioBufferRecognitionRequest) {
            self.audioEngine = audioEngine; self.tapBridge = tapBridge
            self.recognizer = recognizer; self.recognitionRequest = recognitionRequest
        }

        func swapRequest(_ newRequest: SFSpeechAudioBufferRecognitionRequest) {
            let oldReq = recognitionRequest, oldTask = recognitionTask
            recognitionRequest = newRequest; recognitionTask = nil
            tapBridge.replaceRequest(newRequest)
            oldReq.endAudio(); oldTask?.cancel()
        }

        func invalidate() {
            guard invalidated.withLock({ let d = $0; $0 = true; return !d }) else { return }
            audioEngine.inputNode.removeTap(onBus: 0)
            if audioEngine.isRunning { audioEngine.stop() }
            recognitionRequest.endAudio(); recognitionTask?.cancel(); recognitionTask = nil
        }

        deinit { invalidate() }
    }

    private var activeSession: ActiveRecognitionSession?
    private var activeErrorHandler: ((String) -> Void)?
    private var finalResultContinuation: CheckedContinuation<Void, Never>?
    private var didReceiveFinalResult = false
    private var isFinishingGracefully = false
    private var sessionGeneration: UInt64 = 0
    private var taskGeneration: UInt64 = 0
    private var transcriptAccumulator = VoiceTranscriptAccumulator()
    private var startTask: Task<Void, Never>?
    private let observerBag = AudioSessionLifecycle.ObserverBag()
    private var sessionLease = AudioSessionLifecycle.RecordSessionLease()

    public init() {}
    deinit { startTask?.cancel() }

    public nonisolated static func locale(for language: AppLanguage) -> Locale {
        language.isChinese ? Locale(identifier: "zh-CN") : Locale(identifier: "en-US")
    }

    public nonisolated static func sanitizeTranscript(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func start(language: AppLanguage, onError: @escaping (String) -> Void) {
        startTask?.cancel()
        if isListening { cancel() }
        sessionGeneration &+= 1; let gen = sessionGeneration
        liveTranscript = ""; audioLevel = 0

        startTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let speechOK = await Self.requestSpeechAuthorization()
            guard !Task.isCancelled, self.sessionGeneration == gen else { return }
            guard speechOK else {
                onError(L10n.tr("请在系统设置中开启“语音识别”权限以使用免键盘语音输入", "Enable Speech Recognition in Settings for keyboard-free voice input", language: language))
                return
            }
            let micOK = await PhoneMicStreamer.requestMicrophonePermission()
            guard !Task.isCancelled, self.sessionGeneration == gen else { return }
            guard micOK else {
                onError(L10n.tr("请在系统设置中开启“麦克风”权限以使用语音输入", "Enable Microphone access in Settings for voice input", language: language))
                return
            }
            self.beginRecognitionSession(language: language, generation: gen, onError: onError)
        }
    }

    @discardableResult
    public func finishAndCommit() async -> String {
        guard isListening, let session = activeSession else { return stopAndCommit() }
        guard !isFinishingGracefully else { return Self.sanitizeTranscript(liveTranscript) }
        isFinishingGracefully = true
        session.audioEngine.inputNode.removeTap(onBus: 0)
        if session.audioEngine.isRunning { session.audioEngine.stop() }
        audioLevel = 0
        session.recognitionRequest.endAudio()

        if !didReceiveFinalResult {
            let gen = sessionGeneration
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                finalResultContinuation = cont
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(260))
                    if let self, self.sessionGeneration == gen { self.resumeFinalWaiterIfNeeded() }
                }
            }
        }
        let committed = Self.sanitizeTranscript(liveTranscript)
        tearDownSession(clearTranscript: true)
        return committed
    }

    @discardableResult
    public func stopAndCommit() -> String {
        let committed = Self.sanitizeTranscript(liveTranscript)
        tearDownSession(clearTranscript: true)
        return committed
    }

    public func cancel() { tearDownSession(clearTranscript: true) }

    private func beginRecognitionSession(language: AppLanguage, generation: UInt64, onError: @escaping (String) -> Void) {
        guard let recognizer = SFSpeechRecognizer(locale: Self.locale(for: language)) ?? SFSpeechRecognizer(),
              recognizer.isAvailable else {
            onError(L10n.tr("当前语音识别服务暂不可用，请稍后重试", "Speech recognition is currently unavailable", language: language))
            return
        }
        sessionLease.markActivated(); onAudioSessionWillActivate?()
        do { try AudioSessionLifecycle.activateRecordSession() } catch {
            if sessionLease.consumeRestoreNeeded(restoreAudioSession: true) { onAudioSessionNeedsRestore?() }
            onError(L10n.tr("无法启动麦克风音频会话", "Could not activate microphone audio session", language: language))
            return
        }

        let request = Self.makeRecognitionRequest(for: recognizer)
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let rawFmt = inputNode.outputFormat(forBus: 0)
        let tapFmt: AVAudioFormat? = (rawFmt.sampleRate > 0 && rawFmt.channelCount > 0) ? rawFmt : nil
        let bridge = AudioTapBridge(request: request) { @Sendable [weak self] level in
            Task { @MainActor [weak self] in
                if let self, self.sessionGeneration == generation, self.isListening { self.audioLevel = level }
            }
        }
        AudioSessionLifecycle.installRealtimeAudioTap(on: inputNode, format: tapFmt) { bridge.handle($0) }

        engine.prepare()
        do { try engine.start() } catch {
            inputNode.removeTap(onBus: 0)
            if sessionLease.consumeRestoreNeeded(restoreAudioSession: true) { onAudioSessionNeedsRestore?() }
            onError(L10n.tr("无法启动语音录制引擎", "Failed to start audio engine", language: language))
            return
        }

        let box = ActiveRecognitionSession(audioEngine: engine, tapBridge: bridge, recognizer: recognizer, recognitionRequest: request)
        activeSession = box; activeErrorHandler = onError
        didReceiveFinalResult = false; isFinishingGracefully = false
        transcriptAccumulator.reset(); isListening = true; liveTranscript = ""; audioLevel = 0

        observerBag.observe(
            engine: engine, queue: .main,
            onInterruption: { [weak self] type, _ in
                guard type == .began else { return }
                Task { @MainActor [weak self] in
                    if let self, self.sessionGeneration == generation, self.isListening { self.tearDownSession(clearTranscript: true) }
                }
            },
            onRouteChange: { [weak self] reason in
                guard AudioSessionLifecycle.isRecoverableRouteChange(reason) else { return }
                Task { @MainActor [weak self] in
                    if let self, self.sessionGeneration == generation, self.isListening, !self.isFinishingGracefully {
                        self.recoverAudioEngineAfterRouteChange(sessionBox: box, sessionGeneration: generation)
                    }
                }
            },
            onEngineConfigChange: { [weak self] in
                Task { @MainActor [weak self] in
                    if let self, self.sessionGeneration == generation, self.isListening, !self.isFinishingGracefully {
                        self.recoverAudioEngineAfterRouteChange(sessionBox: box, sessionGeneration: generation)
                    }
                }
            }
        )
        attachRecognitionTask(to: box, sessionGeneration: generation)
    }

    private func recoverAudioEngineAfterRouteChange(sessionBox: ActiveRecognitionSession, sessionGeneration generation: UInt64) {
        guard isListening, !isFinishingGracefully, self.sessionGeneration == generation else { return }
        let engine = sessionBox.audioEngine
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        let bridge = sessionBox.tapBridge
        AudioSessionLifecycle.installRealtimeAudioTap(on: engine.inputNode, format: nil) { bridge.handle($0) }
        engine.prepare()
        do {
            try engine.start()
            transcriptAccumulator.commitCurrent(); liveTranscript = transcriptAccumulator.combinedText
            rotateRecognitionRequestIfPossible(sessionBox: sessionBox, sessionGeneration: generation)
        } catch {
            tearDownSession(clearTranscript: false)
        }
    }

    private static func makeRecognitionRequest(for recognizer: SFSpeechRecognizer) -> SFSpeechAudioBufferRecognitionRequest {
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true; req.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        return req
    }

    private func attachRecognitionTask(to sessionBox: ActiveRecognitionSession, sessionGeneration generation: UInt64) {
        taskGeneration &+= 1; let taskGen = taskGeneration
        sessionBox.recognitionTask = Self.startRecognitionTask(recognizer: sessionBox.recognizer, request: sessionBox.recognitionRequest) {
            @Sendable [weak self] text, firstTS, isFinal, errCode, errMsg in
            Task { @MainActor [weak self] in
                guard let self, self.sessionGeneration == generation, self.taskGeneration == taskGen else { return }
                if let text {
                    self.liveTranscript = self.transcriptAccumulator.ingest(rawText: text, firstSegmentTimestamp: firstTS, isFinal: isFinal)
                }
                if isFinal {
                    if self.isFinishingGracefully { self.didReceiveFinalResult = true; self.resumeFinalWaiterIfNeeded() }
                    else if self.isListening {
                        self.transcriptAccumulator.commitCurrent(); self.liveTranscript = self.transcriptAccumulator.combinedText
                        self.rotateRecognitionRequestIfPossible(sessionBox: sessionBox, sessionGeneration: generation)
                    }
                } else if let errMsg {
                    if self.isFinishingGracefully { self.resumeFinalWaiterIfNeeded() }
                    else if self.isListening {
                        if !self.liveTranscript.isEmpty || errCode == 1110 {
                            self.transcriptAccumulator.commitCurrent(); self.liveTranscript = self.transcriptAccumulator.combinedText
                            self.rotateRecognitionRequestIfPossible(sessionBox: sessionBox, sessionGeneration: generation)
                        } else {
                            let handler = self.activeErrorHandler
                            self.tearDownSession(clearTranscript: true)
                            handler?(errMsg)
                        }
                    }
                }
            }
        }
    }

    private func rotateRecognitionRequestIfPossible(sessionBox: ActiveRecognitionSession, sessionGeneration generation: UInt64) {
        guard isListening, !isFinishingGracefully else { return }
        guard sessionBox.rotationCount < 24 else { tearDownSession(clearTranscript: false); return }
        sessionBox.rotationCount += 1
        sessionBox.swapRequest(Self.makeRecognitionRequest(for: sessionBox.recognizer))
        attachRecognitionTask(to: sessionBox, sessionGeneration: generation)
    }

    private nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer, request: SFSpeechAudioBufferRecognitionRequest,
        onResult: @escaping @Sendable (String?, TimeInterval?, Bool, Int?, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            onResult(result?.bestTranscription.formattedString, result?.bestTranscription.segments.first?.timestamp,
                     result?.isFinal ?? false, (error as NSError?)?.code, error?.localizedDescription)
        }
    }

    private func resumeFinalWaiterIfNeeded() {
        let c = finalResultContinuation; finalResultContinuation = nil; c?.resume()
    }

    private func tearDownSession(clearTranscript: Bool) {
        let wasActive = isListening || activeSession != nil
        sessionGeneration &+= 1; startTask?.cancel(); startTask = nil
        resumeFinalWaiterIfNeeded(); observerBag.removeAll()
        activeSession?.invalidate(); activeSession = nil; activeErrorHandler = nil
        didReceiveFinalResult = false; isFinishingGracefully = false
        isListening = false; audioLevel = 0
        if clearTranscript { transcriptAccumulator.reset(); liveTranscript = "" }
        if sessionLease.consumeRestoreNeeded(restoreAudioSession: true) || wasActive { onAudioSessionNeedsRestore?() }
    }

    private nonisolated static func requestSpeechAuthorization() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .denied, .restricted: return false
        default: return await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
        }
    }
}

// MARK: - Pause-Safe Utterance Accumulator

public struct VoiceTranscriptAccumulator: Sendable, Equatable {
    public private(set) var committedPrefix = ""
    public private(set) var currentUtterance = ""
    private var currentStartTimestamp: TimeInterval?
    private var lastUpdateWallTime: CFAbsoluteTime?

    public init() {}
    public var combinedText: String { Self.join(committedPrefix, currentUtterance) }

    public mutating func reset() { committedPrefix = ""; currentUtterance = ""; currentStartTimestamp = nil; lastUpdateWallTime = nil }
    public mutating func commitCurrent() {
        guard !currentUtterance.isEmpty else { return }
        committedPrefix = Self.join(committedPrefix, currentUtterance)
        currentUtterance = ""; currentStartTimestamp = nil; lastUpdateWallTime = nil
    }

    @discardableResult
    public mutating func ingest(rawText: String, firstSegmentTimestamp: TimeInterval? = nil,
                                isFinal: Bool = false, now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> String {
        let cleaned = VoiceDictationEngine.sanitizeTranscript(rawText)
        if cleaned.isEmpty { commitCurrent(); return combinedText }
        if !committedPrefix.isEmpty, cleaned.hasPrefix(committedPrefix) {
            currentUtterance = VoiceDictationEngine.sanitizeTranscript(String(cleaned.dropFirst(committedPrefix.count)))
            lastUpdateWallTime = now
            if isFinal { commitCurrent() }
            return combinedText
        }
        if !currentUtterance.isEmpty {
            let tsRolled = currentStartTimestamp.flatMap { prev in
                firstSegmentTimestamp.map { prev > 0 && $0 > 0 && (($0 - prev > 0.8) || ($0 < prev - 0.5)) }
            } ?? false
            let gap = lastUpdateWallTime.map { now - $0 } ?? 0
            if tsRolled || !Self.isLikelyRevision(older: currentUtterance, newer: cleaned, wallClockGap: gap) { commitCurrent() }
        }
        currentUtterance = cleaned; lastUpdateWallTime = now
        if let ts = firstSegmentTimestamp, ts > 0, currentStartTimestamp == nil { currentStartTimestamp = ts }
        if isFinal { commitCurrent() }
        return combinedText
    }

    public static func join(_ prefix: String, _ suffix: String) -> String {
        let a = VoiceDictationEngine.sanitizeTranscript(prefix), b = VoiceDictationEngine.sanitizeTranscript(suffix)
        guard !a.isEmpty else { return b }
        guard !b.isEmpty else { return a }
        if a.hasSuffix(b) { return a }
        let cjkPunct: Set<Character> = ["，", "。", "！", "？", "、", "；", "："]
        return a.last.map { cjkPunct.contains($0) } == true ? a + b : a + " " + b
    }

    private static func isLikelyRevision(older: String, newer: String, wallClockGap: CFAbsoluteTime) -> Bool {
        let a = older.lowercased(), b = newer.lowercased()
        if b.hasPrefix(a) { return true }
        let terminators: Set<Character> = ["。", "！", "？", ".", "!", "?"]
        let ended = a.last.map { terminators.contains($0) } ?? false
        let charsA = Array(a.filter { !$0.isWhitespace && !$0.isPunctuation }.prefix(64))
        let charsB = Array(b.filter { !$0.isWhitespace && !$0.isPunctuation }.prefix(64))
        guard !charsA.isEmpty else { return true }
        guard !charsB.isEmpty else { return false }
        let overlap = Double(lcsLength(charsA, charsB)) / Double(charsA.count)
        if ended && wallClockGap >= 0.8 && !((charsA.count >= 2 && charsB.starts(with: charsA)) || overlap >= 0.75) { return false }
        if wallClockGap >= 1.0 { return overlap >= 0.55 }
        if charsA.count <= 2 && wallClockGap < 0.8 && !ended { return true }
        if charsA.count <= 3 { return overlap >= 0.5 || (charsA.first == charsB.first && charsB.count >= charsA.count && wallClockGap < 0.8) }
        return overlap >= 0.45
    }

    private static func lcsLength(_ a: [Character], _ b: [Character]) -> Int {
        var prev = [Int](repeating: 0, count: b.count + 1), curr = prev
        for chA in a {
            for j in 0..<b.count { curr[j + 1] = chA == b[j] ? prev[j] + 1 : max(prev[j + 1], curr[j]) }
            swap(&prev, &curr)
            for j in 0...b.count { curr[j] = 0 }
        }
        return prev[b.count]
    }
}

// MARK: - Realtime Audio Tap Bridge

private final class AudioTapBridge: @unchecked Sendable {
    private let requestLock: OSAllocatedUnfairLock<SFSpeechAudioBufferRecognitionRequest>
    private let onLevel: @Sendable (Float) -> Void
    private let lastMeterLock = OSAllocatedUnfairLock(initialState: CFAbsoluteTime(0))

    init(request: SFSpeechAudioBufferRecognitionRequest, onLevel: @escaping @Sendable (Float) -> Void) {
        self.requestLock = OSAllocatedUnfairLock(initialState: request); self.onLevel = onLevel
    }

    func replaceRequest(_ newRequest: SFSpeechAudioBufferRecognitionRequest) { requestLock.withLock { $0 = newRequest } }

    func handle(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        requestLock.withLock { $0 }.append(buffer)
        let now = CFAbsoluteTimeGetCurrent()
        let shouldEmit = lastMeterLock.withLock { last -> Bool in
            guard now - last >= 0.065 else { return false }; last = now; return true
        }
        guard shouldEmit, let ch = buffer.floatChannelData?[0] else { return }
        let n = Int(buffer.frameLength)
        var sumSq: Float = 0
        for i in 0..<n { let s = ch[i]; sumSq += s * s }
        onLevel(min(max((sqrt(sumSq / Float(n)) - 0.004) / 0.14, 0), 1))
    }
}
