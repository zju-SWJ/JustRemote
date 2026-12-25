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

public final class CoreAudioVirtualMicBackend: VirtualMicHardwareBackend, @unchecked Sendable {
    public static let sinkDeviceUID = "com.sunwujie.JustRemoteMic.sink"
    public static let micDeviceUID = "com.sunwujie.JustRemoteMic.input"
    public static let installedDriverPath = "/Library/Audio/Plug-Ins/HAL/JustRemoteMic.driver"

    private final class RenderContext: @unchecked Sendable {
        let callback: @Sendable (UnsafeMutablePointer<Float>, Int) -> Void
        init(callback: @escaping @Sendable (UnsafeMutablePointer<Float>, Int) -> Void) { self.callback = callback }
    }

    private final class ActiveAudioUnitBox: @unchecked Sendable {
        let unit: AudioUnit
        let context: RenderContext
        init(unit: AudioUnit, context: RenderContext) { self.unit = unit; self.context = context }
        func stopAndDispose() { AudioOutputUnitStop(unit); AudioUnitUninitialize(unit); AudioComponentInstanceDispose(unit) }
    }

    private let unitLock = OSAllocatedUnfairLock<ActiveAudioUnitBox?>(initialState: nil)

    public init() {}
    deinit { stopSinkOutput() }

    public func isDriverInstalled() -> Bool {
        Self.translateUIDToDeviceID(Self.micDeviceUID) != kAudioObjectUnknown
            && Self.translateUIDToDeviceID(Self.sinkDeviceUID) != kAudioObjectUnknown
    }

    public func currentDefaultInputDeviceUID() -> String? {
        CoreAudioProperty.defaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
            .flatMap { CoreAudioProperty.copyDeviceUID(for: $0) }
    }

    @discardableResult
    public func setDefaultInputDevice(uid: String) -> Bool {
        let devID = Self.translateUIDToDeviceID(uid)
        guard devID != kAudioObjectUnknown else { return false }
        return CoreAudioProperty.set(objectID: AudioObjectID(kAudioObjectSystemObject),
                                     selector: kAudioHardwarePropertyDefaultInputDevice, value: devID)
    }

    public func fallbackInputDeviceUID(excludingUIDs: Set<String>) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioDeviceID>.size) else { return nil }
        var devices = [AudioDeviceID](repeating: kAudioObjectUnknown, count: Int(dataSize) / MemoryLayout<AudioDeviceID>.size)
        guard devices.withUnsafeMutableBufferPointer({
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, $0.baseAddress!)
        }) == noErr else { return nil }

        var firstCandidate: String?
        for devID in devices where devID != kAudioObjectUnknown {
            if let isHidden: UInt32 = CoreAudioProperty.get(objectID: devID, selector: kAudioDevicePropertyIsHidden), isHidden != 0 { continue }
            guard Self.hasInputChannels(deviceID: devID), let uid = CoreAudioProperty.copyDeviceUID(for: devID), !excludingUIDs.contains(uid) else { continue }
            if let transport: UInt32 = CoreAudioProperty.get(objectID: devID, selector: kAudioDevicePropertyTransportType),
               transport == kAudioDeviceTransportTypeBuiltIn { return uid }
            if firstCandidate == nil { firstCandidate = uid }
        }
        return firstCandidate
    }

    private static func hasInputChannels(deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioBufferList>.size) else { return false }
        return withUnsafeTemporaryAllocation(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment) { raw in
            guard let ptr = raw.baseAddress, AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, ptr) == noErr else { return false }
            return UnsafeMutableAudioBufferListPointer(ptr.assumingMemoryBound(to: AudioBufferList.self)).contains { $0.mNumberChannels > 0 }
        }
    }

    public func startSinkOutput(renderCallback: @escaping @Sendable (UnsafeMutablePointer<Float>, Int) -> Void) throws {
        stopSinkOutput()
        var sinkID = Self.translateUIDToDeviceID(Self.sinkDeviceUID)
        guard sinkID != kAudioObjectUnknown else { throw VirtualMicError.sinkDeviceUnavailable }

        var desc = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let comp = AudioComponentFindNext(nil, &desc) else { throw VirtualMicError.audioUnitInitFailed(kAudioUnitErr_InvalidProperty) }
        var maybeUnit: AudioUnit?
        let createSt = AudioComponentInstanceNew(comp, &maybeUnit)
        guard createSt == noErr, let unit = maybeUnit else { throw VirtualMicError.audioUnitInitFailed(createSt) }

        var succeeded = false
        defer { if !succeeded { AudioOutputUnitStop(unit); AudioUnitUninitialize(unit); AudioComponentInstanceDispose(unit) } }
        func check(_ st: OSStatus) throws { guard st == noErr else { throw VirtualMicError.audioUnitInitFailed(st) } }

        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &sinkID, UInt32(MemoryLayout<AudioDeviceID>.size)))
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000.0, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &asbd, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)))

        let context = RenderContext(callback: renderCallback)
        var cb = AURenderCallbackStruct(inputProc: Self.auRenderProc, inputProcRefCon: Unmanaged.passUnretained(context).toOpaque())
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, UInt32(MemoryLayout<AURenderCallbackStruct>.size)))
        try check(AudioUnitInitialize(unit))
        try check(AudioOutputUnitStart(unit))

        succeeded = true
        let box = ActiveAudioUnitBox(unit: unit, context: context)
        unitLock.withLock { $0 = box }
    }

    public func stopSinkOutput() {
        unitLock.withLock { s -> ActiveAudioUnitBox? in defer { s = nil }; return s }?.stopAndDispose()
    }

    private static let auRenderProc: AURenderCallback = { inRefCon, _, _, _, inNumberFrames, ioData in
        guard let ioData, let rawPtr = UnsafeMutableAudioBufferListPointer(ioData).first?.mData else { return noErr }
        Unmanaged<RenderContext>.fromOpaque(inRefCon).takeUnretainedValue()
            .callback(rawPtr.assumingMemoryBound(to: Float.self), Int(inNumberFrames))
        return noErr
    }

    public static func translateUIDToDeviceID(_ uid: String) -> AudioDeviceID {
        CoreAudioProperty.translateUIDToDeviceID(uid)
    }
}

public final class VirtualMicBridge: @unchecked Sendable {
    public static let sampleRate = 48_000
    public static let channels = 1
    public static let ringCapacity = 32_768
    private static let ringMask = ringCapacity - 1
    private static let maxQueuedFrames = 14_400
    private static let targetCatchupFrames = 7_200
    public static let primingFrames = 5_760

    private static let failSafeLock = OSAllocatedUnfairLock<(uid: String?, backend: (any VirtualMicHardwareBackend)?)>(initialState: (nil, nil))

    public static func emergencyRestoreDefaultInput() {
        let saved = failSafeLock.withLock { s -> (String?, (any VirtualMicHardwareBackend)?) in
            let pair = (s.uid, s.backend); s.uid = nil; s.backend = nil; return pair
        }
        if let uid = saved.0 { restoreDefaultInput(savedUID: uid, using: saved.1 ?? CoreAudioVirtualMicBackend()) }
    }

    private static func restoreDefaultInput(savedUID: String, using backend: any VirtualMicHardwareBackend) {
        if backend.setDefaultInputDevice(uid: savedUID) { return }
        guard backend.currentDefaultInputDeviceUID() == CoreAudioVirtualMicBackend.micDeviceUID else { return }
        if let fallback = backend.fallbackInputDeviceUID(excludingUIDs: [CoreAudioVirtualMicBackend.micDeviceUID, CoreAudioVirtualMicBackend.sinkDeviceUID]) {
            _ = backend.setDefaultInputDevice(uid: fallback)
        }
    }

    private final class AudioRingBuffer: @unchecked Sendable {
        private struct RingState {
            var readPos = 0, writePos = 0, isPriming = true
            var totalEnqueuedSamples: UInt64 = 0
            var lastPacketPeak: Float = 0, maxPacketPeak: Float = 0
        }
        private let storage: UnsafeMutablePointer<Float>
        private let stateLock = OSAllocatedUnfairLock(initialState: RingState())

        init() {
            storage = UnsafeMutablePointer<Float>.allocate(capacity: VirtualMicBridge.ringCapacity)
            storage.initialize(repeating: 0, count: VirtualMicBridge.ringCapacity)
        }
        deinit { storage.deinitialize(count: VirtualMicBridge.ringCapacity); storage.deallocate() }

        func reset() { stateLock.withLock { $0 = RingState() } }
        var enqueuedSampleCount: UInt64 { stateLock.withLock { $0.totalEnqueuedSamples } }
        var recentPeakAmplitude: Float { stateLock.withLock { $0.lastPacketPeak } }
        var maxPeakAmplitude: Float { stateLock.withLock { $0.maxPacketPeak } }

        func enqueuePCMS16LE(_ data: Data) {
            let sampleCount = data.count / 2
            guard sampleCount > 0 else { return }
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                stateLock.withLockUnchecked { s in
                    var avail = s.writePos - s.readPos
                    if avail + sampleCount > VirtualMicBridge.maxQueuedFrames {
                        let dropTarget = max(0, VirtualMicBridge.targetCatchupFrames - sampleCount)
                        if avail > dropTarget { s.readPos = s.writePos - dropTarget; avail = dropTarget }
                    }
                    let count = min(sampleCount, max(0, VirtualMicBridge.ringCapacity - avail))
                    var peak: Float = 0
                    for i in 0..<count {
                        let s16 = Int16(bitPattern: UInt16(base[i * 2]) | (UInt16(base[i * 2 + 1]) << 8))
                        let f = max(-1.0 as Float, min(1.0 as Float, Float(s16) / 32768.0))
                        if abs(f) > peak { peak = abs(f) }
                        storage[(s.writePos + i) & VirtualMicBridge.ringMask] = f
                    }
                    s.writePos += count
                    s.totalEnqueuedSamples += UInt64(count)
                    s.lastPacketPeak = peak
                    if peak > s.maxPacketPeak { s.maxPacketPeak = peak }
                }
            }
        }

        func pullInto(_ outPtr: UnsafeMutablePointer<Float>, frameCount: Int) {
            guard frameCount > 0 else { return }
            let take = stateLock.withLockIfAvailableUnchecked { s -> Int in
                let avail = s.writePos - s.readPos
                if s.isPriming {
                    guard avail >= min(VirtualMicBridge.targetCatchupFrames, max(VirtualMicBridge.primingFrames, frameCount)) else { return 0 }
                    s.isPriming = false
                }
                let n = min(frameCount, max(0, avail))
                for i in 0..<n { outPtr[i] = storage[(s.readPos + i) & VirtualMicBridge.ringMask] }
                s.readPos += n
                if n < frameCount { s.isPriming = true }
                return n
            } ?? 0
            if take < frameCount { outPtr.advanced(by: take).initialize(repeating: 0, count: frameCount - take) }
        }
    }

    private struct BridgeState: Sendable { var enabled = false; var savedPreviousDefaultInputUID: String? }

    private let backend: any VirtualMicHardwareBackend
    private let ring = AudioRingBuffer()
    private let stateLock = OSAllocatedUnfairLock(initialState: BridgeState())

    public init(backend: any VirtualMicHardwareBackend = CoreAudioVirtualMicBackend()) {
        self.backend = backend
        if backend is CoreAudioVirtualMicBackend { ProcessFailSafe.installIfNeeded() }
    }
    deinit { disable() }

    public var isEnabled: Bool { stateLock.withLock { $0.enabled } }
    public var isDriverInstalled: Bool { backend.isDriverInstalled() }
    public var totalEnqueuedSamples: UInt64 { ring.enqueuedSampleCount }
    public var recentPeak: Float { ring.recentPeakAmplitude }
    public var maxPeak: Float { ring.maxPeakAmplitude }

    public func enable(switchDefaultInput: Bool = true) throws {
        guard backend.isDriverInstalled() else { throw VirtualMicError.driverNotInstalled }
        if stateLock.withLock({ $0.enabled }) { return }
        ring.reset()
        let ringRef = ring
        try backend.startSinkOutput { ringRef.pullInto($0, frameCount: $1) }

        let savedUID: String? = {
            guard switchDefaultInput else { return nil }
            let current = backend.currentDefaultInputDeviceUID()
            _ = backend.setDefaultInputDevice(uid: CoreAudioVirtualMicBackend.micDeviceUID)
            return (current != nil && current != CoreAudioVirtualMicBackend.micDeviceUID) ? current : nil
        }()
        stateLock.withLock { $0.enabled = true; if let savedUID { $0.savedPreviousDefaultInputUID = savedUID } }
        if let savedUID { Self.failSafeLock.withLock { $0.uid = savedUID; $0.backend = backend } }
    }

    public func disable() {
        let savedUID = stateLock.withLock { s -> String? in
            let prev = s.savedPreviousDefaultInputUID; s.enabled = false; s.savedPreviousDefaultInputUID = nil; return prev
        }
        backend.stopSinkOutput()
        ring.reset()
        if let savedUID {
            Self.failSafeLock.withLock { if $0.uid == savedUID { $0.uid = nil; $0.backend = nil } }
            Self.restoreDefaultInput(savedUID: savedUID, using: backend)
        }
    }

    public func enqueuePCMS16LE(_ data: Data) { if isEnabled { ring.enqueuePCMS16LE(data) } }

    public func pullSamplesForTesting(frameCount: Int) -> [Float] {
        var out = [Float](repeating: 0, count: max(0, frameCount))
        out.withUnsafeMutableBufferPointer { if let b = $0.baseAddress { ring.pullInto(b, frameCount: $0.count) } }
        return out
    }

    // MARK: - Driver Install / Uninstall

    public static func locateBundledDriverURL() -> URL? {
        if let res = Bundle.main.resourceURL?.appendingPathComponent("JustRemoteMic.driver"), FileManager.default.fileExists(atPath: res.path) { return res }
        let sibling = URL(fileURLWithPath: CommandLine.arguments.first ?? "").deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/JustRemoteMic.driver")
        return FileManager.default.fileExists(atPath: sibling.path) ? sibling : nil
    }

    private static func shellSingleQuoted(_ raw: String) -> String { "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    private static func runAdminShellCommand(_ shellScript: String) throws {
        let escaped = shellScript.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", "do shell script \"\(escaped)\" with administrator privileges"]
        let errPipe = Pipe(); proc.standardError = errPipe; proc.standardOutput = Pipe()
        try proc.run(); proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "osascript exit \(proc.terminationStatus)"
            throw VirtualMicError.installFailed(msg)
        }
    }

    private static let coreAudioReloadCommand =
        "(/usr/bin/killall -9 coreaudiod || /bin/launchctl kickstart -kp system/com.apple.audio.coreaudiod || true)"

    public static func buildInstallDriverShellCommand(sourcePath: String, destinationPath: String = CoreAudioVirtualMicBackend.installedDriverPath) -> String {
        let qSrc = shellSingleQuoted(sourcePath), qDst = shellSingleQuoted(destinationPath)
        return ["rm -rf \(qDst)", "ditto \(qSrc) \(qDst)", "(xattr -cr \(qDst) 2>/dev/null || true)",
                "chown -R root:wheel \(qDst)", "chmod -R go-w \(qDst)", coreAudioReloadCommand].joined(separator: " && ")
    }

    public static func buildUninstallDriverShellCommand(destinationPath: String = CoreAudioVirtualMicBackend.installedDriverPath) -> String {
        ["rm -rf \(shellSingleQuoted(destinationPath))", coreAudioReloadCommand].joined(separator: " && ")
    }

    public static func isUserAuthorizationCanceledError(_ error: Error) -> Bool {
        let desc = if case VirtualMicError.installFailed(let msg) = error { msg } else { String(describing: error) }
        return desc.contains("-128") || desc.localizedCaseInsensitiveContains("User canceled")
    }

    public static func installBundledDriver() throws {
        guard let srcURL = locateBundledDriverURL() else { throw VirtualMicError.bundledDriverMissing }
        try runAdminShellCommand(buildInstallDriverShellCommand(sourcePath: srcURL.path))
    }

    public static func uninstallSystemDriver() throws {
        try runAdminShellCommand(buildUninstallDriverShellCommand())
    }
}
