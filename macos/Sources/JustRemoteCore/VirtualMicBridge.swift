import AudioToolbox
import CoreAudio
import Foundation
import os

public enum VirtualMicError: Error, Sendable, Equatable {
    case driverNotInstalled
    case sinkDeviceUnavailable
    case audioUnitInitFailed(OSStatus)
    case bundledDriverMissing
    case installFailed(String)
}

/// Hardware abstraction for `VirtualMicBridge` so unit tests exercise full enable/disable,
/// PCM ring-buffer playback, and default-input restoration without touching real CoreAudio devices or `osascript`.
public protocol VirtualMicHardwareBackend: AnyObject, Sendable {
    func isDriverInstalled() -> Bool
    func currentDefaultInputDeviceUID() -> String?
    @discardableResult func setDefaultInputDevice(uid: String) -> Bool
    func fallbackInputDeviceUID(excludingUIDs: Set<String>) -> String?
    func startSinkOutput(renderCallback: @escaping @Sendable (UnsafeMutablePointer<Float>, Int) -> Void) throws
    func stopSinkOutput()
}

public extension VirtualMicHardwareBackend {
    func fallbackInputDeviceUID(excludingUIDs: Set<String>) -> String? { nil }
}

/// Real CoreAudio + AUHAL backend targeting the hidden `JustRemoteMic.driver` Output Sink (`com.sunwujie.JustRemoteMic.sink`)
/// and visible Input Virtual Microphone (`com.sunwujie.JustRemoteMic.input`).
public final class CoreAudioVirtualMicBackend: VirtualMicHardwareBackend, @unchecked Sendable {
    public static let sinkDeviceUID = "com.sunwujie.JustRemoteMic.sink"
    public static let micDeviceUID = "com.sunwujie.JustRemoteMic.input"
    public static let installedDriverPath = "/Library/Audio/Plug-Ins/HAL/JustRemoteMic.driver"

    private final class RenderContext: @unchecked Sendable {
        let callback: @Sendable (UnsafeMutablePointer<Float>, Int) -> Void
        init(callback: @escaping @Sendable (UnsafeMutablePointer<Float>, Int) -> Void) {
            self.callback = callback
        }
    }

    private final class ActiveAudioUnitBox: @unchecked Sendable {
        let unit: AudioUnit
        let context: RenderContext
        init(unit: AudioUnit, context: RenderContext) {
            self.unit = unit
            self.context = context
        }
        func stopAndDispose() {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
    }

    private let unitLock = OSAllocatedUnfairLock<ActiveAudioUnitBox?>(initialState: nil)

    public init() {}

    deinit {
        stopSinkOutput()
    }

    public func isDriverInstalled() -> Bool {
        Self.translateUIDToDeviceID(Self.micDeviceUID) != kAudioObjectUnknown
            && Self.translateUIDToDeviceID(Self.sinkDeviceUID) != kAudioObjectUnknown
    }

    public func currentDefaultInputDeviceUID() -> String? {
        guard let devID = CoreAudioProperty.defaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice) else {
            return nil
        }
        return CoreAudioProperty.copyDeviceUID(for: devID)
    }

    @discardableResult
    public func setDefaultInputDevice(uid: String) -> Bool {
        let devID = Self.translateUIDToDeviceID(uid)
        guard devID != kAudioObjectUnknown else { return false }
        return CoreAudioProperty.set(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultInputDevice,
            value: devID
        )
    }

    public func fallbackInputDeviceUID(excludingUIDs: Set<String>) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioDeviceID>.size) else {
            return nil
        }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        let status = devices.withUnsafeMutableBufferPointer { buf in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, buf.baseAddress!)
        }
        guard status == noErr else { return nil }

        var firstCandidateUID: String?
        for devID in devices where devID != kAudioObjectUnknown {
            if let isHidden: UInt32 = CoreAudioProperty.get(objectID: devID, selector: kAudioDevicePropertyIsHidden),
               isHidden != 0 {
                continue
            }
            guard Self.hasInputChannels(deviceID: devID),
                  let uid = CoreAudioProperty.copyDeviceUID(for: devID),
                  !excludingUIDs.contains(uid) else {
                continue
            }
            if let transport: UInt32 = CoreAudioProperty.get(objectID: devID, selector: kAudioDevicePropertyTransportType),
               transport == kAudioDeviceTransportTypeBuiltIn {
                return uid
            }
            if firstCandidateUID == nil {
                firstCandidateUID = uid
            }
        }
        return firstCandidateUID
    }

    private static func hasInputChannels(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return false
        }
        return withUnsafeTemporaryAllocation(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment) { raw in
            guard let ptr = raw.baseAddress,
                  AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, ptr) == noErr else {
                return false
            }
            let abl = UnsafeMutableAudioBufferListPointer(ptr.assumingMemoryBound(to: AudioBufferList.self))
            return abl.contains { $0.mNumberChannels > 0 }
        }
    }

    public func startSinkOutput(
        renderCallback: @escaping @Sendable (UnsafeMutablePointer<Float>, Int) -> Void
    ) throws {
        stopSinkOutput()

        var sinkID = Self.translateUIDToDeviceID(Self.sinkDeviceUID)
        guard sinkID != kAudioObjectUnknown else {
            throw VirtualMicError.sinkDeviceUnavailable
        }

        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let comp = AudioComponentFindNext(nil, &desc) else {
            throw VirtualMicError.audioUnitInitFailed(kAudioUnitErr_InvalidProperty)
        }
        var maybeUnit: AudioUnit?
        let createStatus = AudioComponentInstanceNew(comp, &maybeUnit)
        guard createStatus == noErr, let unit = maybeUnit else {
            throw VirtualMicError.audioUnitInitFailed(createStatus)
        }

        var succeeded = false
        defer {
            if !succeeded {
                AudioOutputUnitStop(unit)
                AudioUnitUninitialize(unit)
                AudioComponentInstanceDispose(unit)
            }
        }
        func check(_ status: OSStatus) throws {
            guard status == noErr else { throw VirtualMicError.audioUnitInitFailed(status) }
        }

        try check(AudioUnitSetProperty(
            unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
            &sinkID, UInt32(MemoryLayout<AudioDeviceID>.size)
        ))

        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000.0,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        try check(AudioUnitSetProperty(
            unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
            &asbd, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        ))

        let context = RenderContext(callback: renderCallback)
        var cbStruct = AURenderCallbackStruct(
            inputProc: Self.auRenderProc,
            inputProcRefCon: Unmanaged.passUnretained(context).toOpaque()
        )
        try check(AudioUnitSetProperty(
            unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
            &cbStruct, UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        ))
        try check(AudioUnitInitialize(unit))
        try check(AudioOutputUnitStart(unit))

        succeeded = true
        let box = ActiveAudioUnitBox(unit: unit, context: context)
        unitLock.withLock { $0 = box }
    }

    public func stopSinkOutput() {
        let box = unitLock.withLock { state -> ActiveAudioUnitBox? in
            let current = state
            state = nil
            return current
        }
        box?.stopAndDispose()
    }

    private static let auRenderProc: AURenderCallback = { inRefCon, _, _, _, inNumberFrames, ioData in
        guard let ioData else { return noErr }
        let abl = UnsafeMutableAudioBufferListPointer(ioData)
        guard let first = abl.first, let rawPtr = first.mData else { return noErr }
        let outFloats = rawPtr.assumingMemoryBound(to: Float.self)
        let frameCount = Int(inNumberFrames)
        let ctx = Unmanaged<RenderContext>.fromOpaque(inRefCon).takeUnretainedValue()
        ctx.callback(outFloats, frameCount)
        return noErr
    }

    public static func translateUIDToDeviceID(_ uid: String) -> AudioDeviceID {
        CoreAudioProperty.translateUIDToDeviceID(uid)
    }
}

/// Real-time-safe Float32 ring buffer (48 kHz Mono, 32768 samples ≈ 682 ms) bridged into `JustRemoteMic.driver`'s
/// hidden AUHAL sink, with process-level fail-safe restoration of the user's original default input device.
public final class VirtualMicBridge: @unchecked Sendable {
    public static let sampleRate: Int = 48_000
    public static let channels: Int = 1
    public static let ringCapacity: Int = 32_768
    private static let ringMask: Int = 32_767
    private static let maxQueuedFrames: Int = 14_400 // 300 ms jitter ceiling
    private static let targetCatchupFrames: Int = 7_200 // 150 ms catch-up target
    public static let primingFrames: Int = 5_760 // 120 ms cushion (> 100 ms iOS installTap burst interval)

    // Process-wide fail-safe tracking (invoked from VirtualDisplayManager SIGTERM/SIGINT/willTerminate hooks)
    private static let failSafeLock = OSAllocatedUnfairLock<(uid: String?, backend: (any VirtualMicHardwareBackend)?)>(
        initialState: (nil, nil)
    )

    public static func emergencyRestoreDefaultInput() {
        let saved = failSafeLock.withLock { state -> (String?, (any VirtualMicHardwareBackend)?) in
            let pair = (state.uid, state.backend)
            state.uid = nil
            state.backend = nil
            return pair
        }
        if let uid = saved.0 {
            restoreDefaultInput(savedUID: uid, using: saved.1 ?? CoreAudioVirtualMicBackend())
        }
    }

    private static func restoreDefaultInput(savedUID: String, using backend: any VirtualMicHardwareBackend) {
        if backend.setDefaultInputDevice(uid: savedUID) {
            return
        }
        guard backend.currentDefaultInputDeviceUID() == CoreAudioVirtualMicBackend.micDeviceUID else {
            return
        }
        let excluded: Set<String> = [
            CoreAudioVirtualMicBackend.micDeviceUID,
            CoreAudioVirtualMicBackend.sinkDeviceUID
        ]
        if let fallbackUID = backend.fallbackInputDeviceUID(excludingUIDs: excluded) {
            _ = backend.setDefaultInputDevice(uid: fallbackUID)
        }
    }

    private final class AudioRingBuffer: @unchecked Sendable {
        private struct RingState {
            var readPos: Int = 0
            var writePos: Int = 0
            var isPriming: Bool = true
            var totalEnqueuedSamples: UInt64 = 0
            var lastPacketPeak: Float = 0
            var maxPacketPeak: Float = 0
        }

        private let storage: UnsafeMutablePointer<Float>
        private let stateLock = OSAllocatedUnfairLock(initialState: RingState())

        init() {
            storage = UnsafeMutablePointer<Float>.allocate(capacity: VirtualMicBridge.ringCapacity)
            storage.initialize(repeating: 0, count: VirtualMicBridge.ringCapacity)
        }

        deinit {
            storage.deinitialize(count: VirtualMicBridge.ringCapacity)
            storage.deallocate()
        }

        func reset() {
            stateLock.withLock { state in
                state.readPos = 0
                state.writePos = 0
                state.isPriming = true
                state.lastPacketPeak = 0
                state.maxPacketPeak = 0
            }
        }

        var enqueuedSampleCount: UInt64 {
            stateLock.withLock { $0.totalEnqueuedSamples }
        }

        var recentPeakAmplitude: Float {
            stateLock.withLock { $0.lastPacketPeak }
        }

        var maxPeakAmplitude: Float {
            stateLock.withLock { $0.maxPacketPeak }
        }

        func enqueuePCMS16LE(_ data: Data) {
            let sampleCount = data.count / 2
            guard sampleCount > 0 else { return }
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                stateLock.withLockUnchecked { state in
                    var avail = state.writePos - state.readPos
                    if avail + sampleCount > VirtualMicBridge.maxQueuedFrames {
                        let dropTarget = max(0, VirtualMicBridge.targetCatchupFrames - sampleCount)
                        if avail > dropTarget {
                            state.readPos = state.writePos - dropTarget
                            avail = dropTarget
                        }
                    }
                    let freeSpace = VirtualMicBridge.ringCapacity - avail
                    let count = min(sampleCount, max(0, freeSpace))
                    var peak: Float = 0
                    for i in 0..<count {
                        let lo = UInt16(base[i * 2])
                        let hi = UInt16(base[i * 2 + 1])
                        let s16 = Int16(bitPattern: lo | (hi << 8))
                        let f = max(-1.0 as Float, min(1.0 as Float, Float(s16) / 32768.0))
                        let mag = abs(f)
                        if mag > peak { peak = mag }
                        storage[(state.writePos + i) & VirtualMicBridge.ringMask] = f
                    }
                    state.writePos += count
                    state.totalEnqueuedSamples += UInt64(count)
                    state.lastPacketPeak = peak
                    if peak > state.maxPacketPeak { state.maxPacketPeak = peak }
                }
            }
        }

        /// Real-time audio thread pull: strictly non-blocking (`withLockIfAvailable`), zero allocations.
        /// Holds silence while priming until `primingFrames` (120 ms) accumulate to absorb 100 ms iOS tap bursts + jitter.
        func pullInto(_ outPtr: UnsafeMutablePointer<Float>, frameCount: Int) {
            guard frameCount > 0 else { return }
            let pulled: Int? = stateLock.withLockIfAvailableUnchecked { state in
                let avail = state.writePos - state.readPos
                if state.isPriming {
                    let threshold = min(VirtualMicBridge.targetCatchupFrames, max(VirtualMicBridge.primingFrames, frameCount))
                    if avail < threshold {
                        return 0
                    }
                    state.isPriming = false
                }
                let take = min(frameCount, max(0, avail))
                for i in 0..<take {
                    outPtr[i] = storage[(state.readPos + i) & VirtualMicBridge.ringMask]
                }
                state.readPos += take
                if take < frameCount {
                    state.isPriming = true
                }
                return take
            }
            let take = pulled ?? 0
            if take < frameCount {
                outPtr.advanced(by: take).initialize(repeating: 0, count: frameCount - take)
            }
        }
    }

    private struct BridgeState: Sendable {
        var enabled: Bool = false
        var savedPreviousDefaultInputUID: String?
    }

    private let backend: any VirtualMicHardwareBackend
    private let ring = AudioRingBuffer()
    private let stateLock = OSAllocatedUnfairLock(initialState: BridgeState())

    public init(backend: any VirtualMicHardwareBackend = CoreAudioVirtualMicBackend()) {
        self.backend = backend
    }

    deinit {
        disable()
    }

    public var isEnabled: Bool {
        stateLock.withLock { $0.enabled }
    }

    public var isDriverInstalled: Bool {
        backend.isDriverInstalled()
    }

    public var totalEnqueuedSamples: UInt64 {
        ring.enqueuedSampleCount
    }

    public var recentPeak: Float {
        ring.recentPeakAmplitude
    }

    public var maxPeak: Float {
        ring.maxPeakAmplitude
    }

    /// Enables AUHAL output to the hidden `JustRemoteMic.sink` and optionally switches macOS default input
    /// to `JustRemoteMic.input` while recording the previous default input UID for guaranteed restoration.
    public func enable(switchDefaultInput: Bool = true) throws {
        guard backend.isDriverInstalled() else {
            throw VirtualMicError.driverNotInstalled
        }
        if stateLock.withLock({ $0.enabled }) {
            return
        }

        ring.reset()
        let ringRef = ring
        try backend.startSinkOutput { outPtr, frameCount in
            ringRef.pullInto(outPtr, frameCount: frameCount)
        }

        let capturedSavedUID: String? = {
            guard switchDefaultInput else { return nil }
            let currentUID = backend.currentDefaultInputDeviceUID()
            _ = backend.setDefaultInputDevice(uid: CoreAudioVirtualMicBackend.micDeviceUID)
            if let currentUID, currentUID != CoreAudioVirtualMicBackend.micDeviceUID {
                return currentUID
            }
            return nil
        }()

        stateLock.withLock { state in
            state.enabled = true
            if let capturedSavedUID {
                state.savedPreviousDefaultInputUID = capturedSavedUID
            }
        }
        if let capturedSavedUID {
            Self.failSafeLock.withLock { fs in
                fs.uid = capturedSavedUID
                fs.backend = backend
            }
        }
    }

    /// Stops AUHAL output, clears buffered audio, and restores the user's previous default input device.
    public func disable() {
        let savedUID = stateLock.withLock { state -> String? in
            let prev = state.savedPreviousDefaultInputUID
            state.enabled = false
            state.savedPreviousDefaultInputUID = nil
            return prev
        }
        backend.stopSinkOutput()
        ring.reset()

        if let savedUID {
            Self.failSafeLock.withLock { fs in
                if fs.uid == savedUID {
                    fs.uid = nil
                    fs.backend = nil
                }
            }
            Self.restoreDefaultInput(savedUID: savedUID, using: backend)
        }
    }

    /// Feeds a 48 kHz Mono Int16 LE PCM payload (`BinaryFrameType.micAudio`, `BinaryFrameEncoding.pcmS16LE`) into the sink.
    public func enqueuePCMS16LE(_ data: Data) {
        guard isEnabled else { return }
        ring.enqueuePCMS16LE(data)
    }

    /// Helper used by tests to inspect/pull buffered Float32 samples without live AUHAL.
    public func pullSamplesForTesting(frameCount: Int) -> [Float] {
        var out = [Float](repeating: 0, count: max(0, frameCount))
        out.withUnsafeMutableBufferPointer { buf in
            if let base = buf.baseAddress {
                ring.pullInto(base, frameCount: buf.count)
            }
        }
        return out
    }

    // MARK: - User-Initiated One-Click Driver Install / Uninstall (macOS Administrator Prompt)

    public static func locateBundledDriverURL() -> URL? {
        if let resURL = Bundle.main.resourceURL?.appendingPathComponent("JustRemoteMic.driver"),
           FileManager.default.fileExists(atPath: resURL.path) {
            return resURL
        }
        let execDir = URL(fileURLWithPath: CommandLine.arguments.first ?? "").deletingLastPathComponent()
        let sibling = execDir.deletingLastPathComponent().appendingPathComponent("Resources/JustRemoteMic.driver")
        if FileManager.default.fileExists(atPath: sibling.path) {
            return sibling
        }
        return nil
    }

    private static func shellSingleQuoted(_ raw: String) -> String {
        "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func runAdminShellCommand(_ shellScript: String) throws {
        let escaped = shellScript
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let appleScript = "do shell script \"\(escaped)\" with administrator privileges"

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", appleScript]
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = Pipe()

        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "osascript exit \(proc.terminationStatus)"
            throw VirtualMicError.installFailed(errMsg)
        }
    }

    private static let coreAudioReloadCommand =
        "(/usr/bin/killall -9 coreaudiod || /bin/launchctl kickstart -kp system/com.apple.audio.coreaudiod || true)"

    /// Builds the privileged shell command that installs `JustRemoteMic.driver` into `/Library/Audio/Plug-Ins/HAL`,
    /// strips quarantine extended attributes, and restarts `coreaudiod` cleanly under SIP (`killall -9 coreaudiod`).
    public static func buildInstallDriverShellCommand(sourcePath: String, destinationPath: String = CoreAudioVirtualMicBackend.installedDriverPath) -> String {
        let qSrc = shellSingleQuoted(sourcePath)
        let qDst = shellSingleQuoted(destinationPath)
        return [
            "rm -rf \(qDst)",
            "ditto \(qSrc) \(qDst)",
            "(xattr -cr \(qDst) 2>/dev/null || true)",
            "chown -R root:wheel \(qDst)",
            "chmod -R go-w \(qDst)",
            coreAudioReloadCommand
        ].joined(separator: " && ")
    }

    /// Builds the privileged shell command that removes `JustRemoteMic.driver` and restarts `coreaudiod` under SIP.
    public static func buildUninstallDriverShellCommand(destinationPath: String = CoreAudioVirtualMicBackend.installedDriverPath) -> String {
        let qDst = shellSingleQuoted(destinationPath)
        return ["rm -rf \(qDst)", coreAudioReloadCommand].joined(separator: " && ")
    }

    /// Returns true if an `osascript` failure represents explicit user cancellation (`-128`).
    public static func isUserAuthorizationCanceledError(_ error: Error) -> Bool {
        let desc: String
        if case VirtualMicError.installFailed(let msg) = error {
            desc = msg
        } else {
            desc = String(describing: error)
        }
        return desc.contains("-128") || desc.localizedCaseInsensitiveContains("User canceled")
    }

    /// Installs the bundled `JustRemoteMic.driver` into `/Library/Audio/Plug-Ins/HAL` and restarts `coreaudiod`.
    /// Must ONLY be called from an explicit user action in the Mac menu bar UI.
    public static func installBundledDriver() throws {
        guard let srcURL = locateBundledDriverURL() else {
            throw VirtualMicError.bundledDriverMissing
        }
        let cmd = buildInstallDriverShellCommand(sourcePath: srcURL.path)
        try runAdminShellCommand(cmd)
    }

    /// Uninstalls `/Library/Audio/Plug-Ins/HAL/JustRemoteMic.driver` and restarts `coreaudiod`.
    /// Caller must call `disable()` first to restore the user's default input device.
    public static func uninstallSystemDriver() throws {
        let cmd = buildUninstallDriverShellCommand()
        try runAdminShellCommand(cmd)
    }
}
