@preconcurrency import AudioToolbox
@preconcurrency import CoreAudio
@preconcurrency import CoreMedia
import AppKit
import Darwin
import Foundation
import os

public final class AudioEncoder: @unchecked Sendable {
    public static let sampleRate: Double = 48_000
    public static let channelCount: UInt32 = 2
    public static let samplesPerAACFrame: Int = 1024
    public static let floatsPerAACFrame: Int = 1024 * 2

    private let queue = DispatchQueue(label: "com.sunwujie.justremote.audio-encoder", qos: .userInteractive)
    private var converter: AudioConverterRef?
    private var pcmAccumulator: [Float] = []
    private var outputBuffer = [UInt8](repeating: 0, count: 4096)
    private let inputScratchPtr: UnsafeMutablePointer<Float>
    private var currentInputFloatCount = 0
    private var currentInputConsumed = false

    public init() {
        self.inputScratchPtr = UnsafeMutablePointer<Float>.allocate(capacity: Self.floatsPerAACFrame)
        self.inputScratchPtr.initialize(repeating: 0, count: Self.floatsPerAACFrame)
    }

    deinit {
        if let converter { AudioConverterDispose(converter) }
        inputScratchPtr.deinitialize(count: Self.floatsPerAACFrame)
        inputScratchPtr.deallocate()
    }

    public func reset() {
        queue.sync {
            pcmAccumulator.removeAll(keepingCapacity: false)
            if let existing = converter { AudioConverterReset(existing) }
        }
    }

    public func encode(sampleBuffer: CMSampleBuffer) -> [Data] {
        guard CMSampleBufferDataIsReady(sampleBuffer),
              let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else { return [] }
        let asbd = asbdPtr.pointee
        let numFrames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numFrames > 0, asbd.mFormatID == kAudioFormatLinearPCM,
              (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0, asbd.mBitsPerChannel == 32 else { return [] }

        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let channels = Int(max(1, asbd.mChannelsPerFrame))
        var blockBuffer: CMBlockBuffer?
        let listSize = MemoryLayout<AudioBufferList>.size + max(0, channels - 1) * MemoryLayout<AudioBuffer>.size
        let rawListPtr = UnsafeMutableRawPointer.allocate(byteCount: listSize, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawListPtr.deallocate() }
        let audioBufferList = rawListPtr.assumingMemoryBound(to: AudioBufferList.self)

        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: audioBufferList, bufferListSize: listSize,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &blockBuffer
        ) == noErr else { return [] }

        let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
        guard !abl.isEmpty, let ch0Data = abl[0].mData else { return [] }
        let src0 = ch0Data.assumingMemoryBound(to: Float.self)
        var interleaved = [Float](repeating: 0, count: numFrames * 2)

        if isNonInterleaved {
            let right = (abl.count >= 2 ? abl[1].mData?.assumingMemoryBound(to: Float.self) : nil) ?? src0
            for i in 0..<numFrames { interleaved[i * 2] = src0[i]; interleaved[i * 2 + 1] = right[i] }
        } else if channels == 2 {
            interleaved.withUnsafeMutableBufferPointer { $0.baseAddress?.update(from: src0, count: numFrames * 2) }
        } else {
            for i in 0..<numFrames {
                let s = src0[i * channels]
                interleaved[i * 2] = s
                interleaved[i * 2 + 1] = channels >= 2 ? src0[i * channels + 1] : s
            }
        }
        return encodeInterleavedFloat32(interleaved)
    }

    public func encodeInterleavedFloat32(_ samples: [Float]) -> [Data] {
        queue.sync {
            guard !samples.isEmpty else { return [] }
            if converter == nil, !setupConverterLocked() { return [] }
            pcmAccumulator.append(contentsOf: samples)
            let maxBuffered = Int(Self.sampleRate) * Int(Self.channelCount) / 2
            if pcmAccumulator.count > maxBuffered { pcmAccumulator.removeFirst(pcmAccumulator.count - maxBuffered) }
            var packets: [Data] = []
            while pcmAccumulator.count >= Self.floatsPerAACFrame {
                let chunk = Array(pcmAccumulator.prefix(Self.floatsPerAACFrame))
                pcmAccumulator.removeFirst(Self.floatsPerAACFrame)
                if let adts = encodeSingleAACFrameLocked(chunk) { packets.append(adts) }
            }
            return packets
        }
    }

    public static func packAudioFrame(
        adtsData: Data, frameId: UInt32, sampleRate: Int = 48_000, channels: Int = 2,
        timestampMs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)
    ) -> Data {
        FrameCodec.pack(
            header: BinaryFrameHeader(frameType: .audioFrame, encoding: .aacADTS, flags: [], frameId: frameId,
                                      displayW: UInt16(clamping: sampleRate), displayH: UInt16(clamping: channels),
                                      tileX: 0, tileY: 0, tileW: 0, tileH: 0, timestampMs: timestampMs),
            payload: adtsData
        )
    }

    public static func makeADTSHeader(rawAACLength: Int, sampleRateIndex: UInt8 = 3, channelConfig: UInt8 = 2) -> [UInt8] {
        let fullLen = 7 + rawAACLength
        let profile: UInt8 = 1
        return [
            0xFF, 0xF1,
            (profile << 6) | ((sampleRateIndex & 0x0F) << 2) | ((channelConfig >> 2) & 0x01),
            ((channelConfig & 0x03) << 6) | UInt8((fullLen >> 11) & 0x03),
            UInt8((fullLen >> 3) & 0xFF),
            UInt8(((fullLen & 0x07) << 5) | 0x1F),
            0xFC
        ]
    }

    private func setupConverterLocked() -> Bool {
        var inDesc = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
            mChannelsPerFrame: Self.channelCount, mBitsPerChannel: 32, mReserved: 0
        )
        var outDesc = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate, mFormatID: kAudioFormatMPEG4AAC,
            mFormatFlags: UInt32(MPEG4ObjectID.AAC_LC.rawValue),
            mBytesPerPacket: 0, mFramesPerPacket: UInt32(Self.samplesPerAACFrame),
            mBytesPerFrame: 0, mChannelsPerFrame: Self.channelCount, mBitsPerChannel: 0, mReserved: 0
        )
        var created: AudioConverterRef?
        guard AudioConverterNew(&inDesc, &outDesc, &created) == noErr, let created else { return false }
        var bitRate: UInt32 = 128_000
        _ = AudioConverterSetProperty(created, kAudioConverterEncodeBitRate, UInt32(MemoryLayout<UInt32>.size), &bitRate)
        converter = created
        return true
    }

    private func encodeSingleAACFrameLocked(_ interleavedFloats: [Float]) -> Data? {
        guard let converter else { return nil }
        let count = min(interleavedFloats.count, Self.floatsPerAACFrame)
        guard count > 0 else { return nil }
        interleavedFloats.withUnsafeBufferPointer { if let base = $0.baseAddress { inputScratchPtr.update(from: base, count: count) } }
        currentInputFloatCount = count
        currentInputConsumed = false
        defer { currentInputFloatCount = 0 }

        var packetCount: UInt32 = 1
        var outPacketDesc = AudioStreamPacketDescription()
        let maxOutBytes = UInt32(outputBuffer.count)
        let status: OSStatus = outputBuffer.withUnsafeMutableBytes { outRaw in
            var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: Self.channelCount, mDataByteSize: maxOutBytes, mData: outRaw.baseAddress))
            return AudioConverterFillComplexBuffer(converter, Self.inputDataProc, Unmanaged.passUnretained(self).toOpaque(), &packetCount, &outList, &outPacketDesc)
        }
        guard status == noErr, packetCount == 1 else { return nil }
        let rawCount = Int(outPacketDesc.mDataByteSize)
        guard rawCount > 0, rawCount <= outputBuffer.count else { return nil }

        var adts = Data()
        adts.reserveCapacity(7 + rawCount)
        adts.append(contentsOf: Self.makeADTSHeader(rawAACLength: rawCount))
        adts.append(contentsOf: outputBuffer[0..<rawCount])
        return adts
    }

    private static let inputDataProc: AudioConverterComplexInputDataProc = { _, ioNumberDataPackets, ioData, _, inUserData in
        guard let inUserData else { ioNumberDataPackets.pointee = 0; return -1 }
        let encoder = Unmanaged<AudioEncoder>.fromOpaque(inUserData).takeUnretainedValue()
        if encoder.currentInputConsumed || encoder.currentInputFloatCount == 0 { ioNumberDataPackets.pointee = 0; return noErr }
        encoder.currentInputConsumed = true
        ioNumberDataPackets.pointee = UInt32(encoder.currentInputFloatCount / 2)
        ioData.pointee.mNumberBuffers = 1
        ioData.pointee.mBuffers.mNumberChannels = AudioEncoder.channelCount
        ioData.pointee.mBuffers.mDataByteSize = UInt32(encoder.currentInputFloatCount * MemoryLayout<Float>.size)
        ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(encoder.inputScratchPtr)
        return noErr
    }
}

enum CoreAudioProperty {
    static func get<T>(objectID: AudioObjectID, selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        guard AudioObjectHasProperty(objectID, &address) else { return nil }
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeTemporaryAllocation(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment) { buf in
            guard let ptr = buf.baseAddress, AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, ptr) == noErr else { return nil }
            return ptr.load(as: T.self)
        }
    }

    static func isSettable(objectID: AudioObjectID, selector: AudioObjectPropertySelector,
                           scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                           element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        guard AudioObjectHasProperty(objectID, &address) else { return false }
        var isSettable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(objectID, &address, &isSettable) == noErr && isSettable.boolValue
    }

    @discardableResult
    static func set<T>(objectID: AudioObjectID, selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                       value: T, requireSettableCheck: Bool = false) -> Bool {
        var mutable = value
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        if requireSettableCheck, !isSettable(objectID: objectID, selector: selector, scope: scope, element: element) {
            return false
        }
        return withUnsafePointer(to: &mutable) {
            AudioObjectSetPropertyData(objectID, &address, 0, nil, UInt32(MemoryLayout<T>.size), $0) == noErr
        }
    }

    static func defaultDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        guard let id: AudioDeviceID = get(objectID: AudioObjectID(kAudioObjectSystemObject), selector: selector),
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    static func allDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioDeviceID>.size) else { return [] }
        var devices = [AudioDeviceID](repeating: kAudioObjectUnknown, count: Int(dataSize) / MemoryLayout<AudioDeviceID>.size)
        guard devices.withUnsafeMutableBufferPointer({
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, $0.baseAddress!)
        }) == noErr else { return [] }
        return devices.filter { $0 != kAudioObjectUnknown }
    }

    static func hasChannels(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioBufferList>.size) else { return false }
        return withUnsafeTemporaryAllocation(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment) { raw in
            guard let ptr = raw.baseAddress, AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, ptr) == noErr else { return false }
            return UnsafeMutableAudioBufferListPointer(ptr.assumingMemoryBound(to: AudioBufferList.self)).contains { $0.mNumberChannels > 0 }
        }
    }

    static func transportLabel(for deviceID: AudioDeviceID) -> String {
        guard let transport: UInt32 = get(objectID: deviceID, selector: kAudioDevicePropertyTransportType) else { return "unknown" }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "builtIn"
        case kAudioDeviceTransportTypeDisplayPort: return "displayPort"
        case kAudioDeviceTransportTypeHDMI: return "hdmi"
        case kAudioDeviceTransportTypeUSB: return "usb"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "bluetooth"
        case kAudioDeviceTransportTypeAirPlay: return "airPlay"
        case kAudioDeviceTransportTypeVirtual: return "virtual"
        case kAudioDeviceTransportTypeAggregate: return "aggregate"
        default: return "other"
        }
    }

    static func copyDeviceUID(for deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var cfUID: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfUID) == noErr, let cfUID else { return nil }
        return cfUID.takeRetainedValue() as String
    }

    static func translateUIDToDeviceID(_ uid: String) -> AudioDeviceID {
        var cfUID: CFString = uid as CFString
        var devID = AudioDeviceID(kAudioObjectUnknown)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var outSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let st = withUnsafePointer(to: &cfUID) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), $0, &outSize, &devID)
        }
        return st == noErr ? devID : AudioDeviceID(kAudioObjectUnknown)
    }
}

public struct AudioOutputDeviceDescriptor: Sendable, Equatable {
    public let id: AudioDeviceID
    public let uid: String
    public let transport: String
    public let isBuiltIn: Bool
    public let isHidden: Bool
    public let hasOutputChannels: Bool

    public init(id: AudioDeviceID, uid: String, transport: String, isBuiltIn: Bool, isHidden: Bool, hasOutputChannels: Bool) {
        self.id = id; self.uid = uid; self.transport = transport
        self.isBuiltIn = isBuiltIn; self.isHidden = isHidden; self.hasOutputChannels = hasOutputChannels
    }
}

public protocol MacAudioOutputBackend: AnyObject, Sendable {
    func defaultOutputDeviceID() -> AudioDeviceID?
    func defaultSystemOutputDeviceID() -> AudioDeviceID?
    @discardableResult func setDefaultOutputDevice(id: AudioDeviceID) -> Bool
    @discardableResult func setDefaultSystemOutputDevice(id: AudioDeviceID) -> Bool
    func outputDevices() -> [AudioOutputDeviceDescriptor]
    func deviceUID(for id: AudioDeviceID) -> String?
    func deviceID(forUID uid: String) -> AudioDeviceID?
    func transportLabel(for id: AudioDeviceID) -> String
    func isMuteSettable(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool
    func getMute(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> UInt32?
    @discardableResult func setMute(deviceID: AudioDeviceID, element: AudioObjectPropertyElement, value: UInt32) -> Bool
    func isVolumeSettable(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool
    func getVolume(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Float32?
    @discardableResult func setVolume(deviceID: AudioDeviceID, element: AudioObjectPropertyElement, value: Float32) -> Bool
    func startObservingDefaultOutputChanges(_ handler: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)?
}

public extension MacAudioOutputBackend {
    func startObservingDefaultOutputChanges(_ handler: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? { nil }
}

public final class CoreAudioOutputBackend: MacAudioOutputBackend, @unchecked Sendable {
    private let observerQueue = DispatchQueue(label: "com.sunwujie.justremote.audio-muter-observer", qos: .utility)

    public init() {}

    public func defaultOutputDeviceID() -> AudioDeviceID? {
        CoreAudioProperty.defaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
    }

    public func defaultSystemOutputDeviceID() -> AudioDeviceID? {
        CoreAudioProperty.defaultDeviceID(selector: kAudioHardwarePropertyDefaultSystemOutputDevice)
    }

    @discardableResult
    public func setDefaultOutputDevice(id: AudioDeviceID) -> Bool {
        CoreAudioProperty.set(objectID: AudioObjectID(kAudioObjectSystemObject),
                              selector: kAudioHardwarePropertyDefaultOutputDevice, value: id)
    }

    @discardableResult
    public func setDefaultSystemOutputDevice(id: AudioDeviceID) -> Bool {
        CoreAudioProperty.set(objectID: AudioObjectID(kAudioObjectSystemObject),
                              selector: kAudioHardwarePropertyDefaultSystemOutputDevice, value: id)
    }

    public func outputDevices() -> [AudioOutputDeviceDescriptor] {
        CoreAudioProperty.allDeviceIDs().compactMap { devID in
            guard let uid = CoreAudioProperty.copyDeviceUID(for: devID) else { return nil }
            let isHidden = (CoreAudioProperty.get(objectID: devID, selector: kAudioDevicePropertyIsHidden) as UInt32? ?? 0) != 0
            let transport: UInt32? = CoreAudioProperty.get(objectID: devID, selector: kAudioDevicePropertyTransportType)
            return AudioOutputDeviceDescriptor(
                id: devID, uid: uid, transport: CoreAudioProperty.transportLabel(for: devID),
                isBuiltIn: transport == kAudioDeviceTransportTypeBuiltIn, isHidden: isHidden,
                hasOutputChannels: CoreAudioProperty.hasChannels(deviceID: devID, scope: kAudioDevicePropertyScopeOutput)
            )
        }
    }

    public func deviceUID(for id: AudioDeviceID) -> String? { CoreAudioProperty.copyDeviceUID(for: id) }

    public func deviceID(forUID uid: String) -> AudioDeviceID? {
        let id = CoreAudioProperty.translateUIDToDeviceID(uid)
        return id == kAudioObjectUnknown ? nil : id
    }

    public func transportLabel(for id: AudioDeviceID) -> String { CoreAudioProperty.transportLabel(for: id) }

    public func isMuteSettable(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
        CoreAudioProperty.isSettable(objectID: deviceID, selector: kAudioDevicePropertyMute,
                                     scope: kAudioDevicePropertyScopeOutput, element: element)
    }

    public func getMute(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> UInt32? {
        CoreAudioProperty.get(objectID: deviceID, selector: kAudioDevicePropertyMute,
                              scope: kAudioDevicePropertyScopeOutput, element: element)
    }

    @discardableResult
    public func setMute(deviceID: AudioDeviceID, element: AudioObjectPropertyElement, value: UInt32) -> Bool {
        CoreAudioProperty.set(objectID: deviceID, selector: kAudioDevicePropertyMute,
                              scope: kAudioDevicePropertyScopeOutput, element: element, value: value, requireSettableCheck: true)
    }

    public func isVolumeSettable(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
        CoreAudioProperty.isSettable(objectID: deviceID, selector: kAudioDevicePropertyVolumeScalar,
                                     scope: kAudioDevicePropertyScopeOutput, element: element)
    }

    public func getVolume(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Float32? {
        CoreAudioProperty.get(objectID: deviceID, selector: kAudioDevicePropertyVolumeScalar,
                              scope: kAudioDevicePropertyScopeOutput, element: element)
    }

    @discardableResult
    public func setVolume(deviceID: AudioDeviceID, element: AudioObjectPropertyElement, value: Float32) -> Bool {
        CoreAudioProperty.set(objectID: deviceID, selector: kAudioDevicePropertyVolumeScalar,
                              scope: kAudioDevicePropertyScopeOutput, element: element, value: value, requireSettableCheck: true)
    }

    private final class ListenerBlockBox: @unchecked Sendable {
        let block: AudioObjectPropertyListenerBlock
        init(_ block: @escaping AudioObjectPropertyListenerBlock) { self.block = block }
    }

    public func startObservingDefaultOutputChanges(_ handler: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let box = ListenerBlockBox { _, _ in handler() }
        guard AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, observerQueue, box.block) == noErr else {
            return nil
        }
        let queue = observerQueue
        return {
            var removeAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            _ = AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &removeAddress, queue, box.block)
        }
    }
}

public final class MacAudioMuter: @unchecked Sendable {
    public enum MuteOutcome: Sendable, Equatable {
        case direct(transport: String)
        case redirected(fromTransport: String, toTransport: String)
        case alreadyMuted
        case unavailable(transport: String)
        case dryRun
    }

    private enum SavedControl: Sendable {
        case mute(elements: [AudioObjectPropertyElement], previous: [UInt32])
        case volume(elements: [AudioObjectPropertyElement], previous: [Float32])
    }

    private struct RestoreRecord: Sendable {
        let mutedDeviceID: AudioDeviceID
        let mutedDeviceUID: String?
        let savedControl: SavedControl
        let redirectedFromOutputID: AudioDeviceID?
        let redirectedFromOutputUID: String?
        let redirectedSystemOutput: Bool
    }

    private struct State {
        var didMute = false
        var record: RestoreRecord?
        var cancelObserver: (@Sendable () -> Void)?
        var onOutcome: (@Sendable (MuteOutcome) -> Void)?
    }

    private static let processMutedRecordsLock = OSAllocatedUnfairLock<[UUID: (RestoreRecord, any MacAudioOutputBackend)]>(initialState: [:])
    private let instanceID = UUID()
    private let isDryRun: Bool
    private let backend: any MacAudioOutputBackend
    private let registerFailSafe: Bool
    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let operationLock = NSLock()

    public var onOutcome: (@Sendable (MuteOutcome) -> Void)? {
        get { lock.withLock { $0.onOutcome } }
        set { lock.withLock { $0.onOutcome = newValue } }
    }

    public init(isDryRun: Bool = false, backend: any MacAudioOutputBackend = CoreAudioOutputBackend()) {
        self.isDryRun = isDryRun
        self.backend = backend
        self.registerFailSafe = !isDryRun && (backend is CoreAudioOutputBackend)
        if registerFailSafe { ProcessFailSafe.installIfNeeded() }
    }
    deinit { restoreIfNeeded() }

    public static func emergencyRestoreAllMutedDevices() {
        let saved = processMutedRecordsLock.withLock { map -> [(RestoreRecord, any MacAudioOutputBackend)] in
            let copy = Array(map.values); map.removeAll(); return copy
        }
        for (record, backend) in saved { restoreRecord(record, backend: backend) }
    }

    public var isMutedByEngine: Bool { lock.withLock { $0.didMute } }

    @discardableResult
    public func muteIfNeeded() -> MuteOutcome {
        operationLock.lock()
        defer { operationLock.unlock() }
        return muteIfNeededLocked()
    }

    public func restoreIfNeeded() {
        operationLock.lock()
        defer { operationLock.unlock() }
        restoreIfNeededLocked()
    }

    private func muteIfNeededLocked() -> MuteOutcome {
        if isDryRun {
            let already = lock.withLock { s -> Bool in defer { s.didMute = true }; return s.didMute }
            return already ? .alreadyMuted : .dryRun
        }
        if let existing = lock.withLock({ $0.didMute ? $0.record : nil }) {
            let expectedID = existing.mutedDeviceUID.flatMap { backend.deviceID(forUID: $0) } ?? existing.mutedDeviceID
            if backend.defaultOutputDeviceID() == expectedID { return .alreadyMuted }
            restoreIfNeededLocked()
        }
        guard let deviceID = backend.defaultOutputDeviceID() else { return .unavailable(transport: "none") }
        let transport = backend.transportLabel(for: deviceID)

        if let savedControl = Self.applySilentControl(deviceID: deviceID, backend: backend) {
            let record = RestoreRecord(
                mutedDeviceID: deviceID, mutedDeviceUID: backend.deviceUID(for: deviceID),
                savedControl: savedControl, redirectedFromOutputID: nil, redirectedFromOutputUID: nil,
                redirectedSystemOutput: false
            )
            installRecord(record)
            return .direct(transport: transport)
        }

        // Fixed-volume outputs (e.g. DisplayPort/HDMI monitors) expose no hardware mute/volume.
        // Pre-mute a muteable fallback device (preferring built-in speaker), then redirect output there.
        let excludedUIDs: Set<String> = [CoreAudioVirtualMicBackend.sinkDeviceUID, CoreAudioVirtualMicBackend.micDeviceUID]
        let candidates = backend.outputDevices()
            .filter { $0.id != deviceID && !$0.isHidden && $0.hasOutputChannels && !excludedUIDs.contains($0.uid) }
            .sorted { $0.isBuiltIn && !$1.isBuiltIn }
        let origUID = backend.deviceUID(for: deviceID)
        let origSystemID = backend.defaultSystemOutputDeviceID()

        for fallback in candidates {
            guard let savedControl = Self.applySilentControl(deviceID: fallback.id, backend: backend) else { continue }
            guard backend.setDefaultOutputDevice(id: fallback.id) else {
                Self.restoreControl(deviceID: fallback.id, control: savedControl, backend: backend)
                continue
            }
            let redirectedSys = (origSystemID == deviceID) && backend.setDefaultSystemOutputDevice(id: fallback.id)
            let record = RestoreRecord(
                mutedDeviceID: fallback.id, mutedDeviceUID: fallback.uid, savedControl: savedControl,
                redirectedFromOutputID: deviceID, redirectedFromOutputUID: origUID,
                redirectedSystemOutput: redirectedSys
            )
            installRecord(record)
            return .redirected(fromTransport: transport, toTransport: fallback.transport)
        }
        return .unavailable(transport: transport)
    }

    private func restoreIfNeededLocked() {
        let (saved, cancelObserver): (RestoreRecord?, (@Sendable () -> Void)?) = lock.withLock { s in
            guard s.didMute else { return (nil, nil) }
            let record = s.record
            let cancel = s.cancelObserver
            s.didMute = false; s.record = nil; s.cancelObserver = nil
            return (record, cancel)
        }
        cancelObserver?()
        guard !isDryRun, let record = saved else { return }
        if registerFailSafe { Self.processMutedRecordsLock.withLock { _ = $0.removeValue(forKey: instanceID) } }
        Self.restoreRecord(record, backend: backend)
    }

    private func handleExternalDefaultOutputChange() {
        operationLock.lock()
        var reportedOutcome: MuteOutcome?
        defer {
            operationLock.unlock()
            if let reportedOutcome { lock.withLock({ $0.onOutcome })?(reportedOutcome) }
        }
        guard !isDryRun, let existing = lock.withLock({ $0.didMute ? $0.record : nil }),
              let currentDefault = backend.defaultOutputDeviceID() else { return }
        let expectedID = existing.mutedDeviceUID.flatMap { backend.deviceID(forUID: $0) } ?? existing.mutedDeviceID
        guard currentDefault != expectedID else { return }

        let newTransport = backend.transportLabel(for: currentDefault)
        // Fast path 1: newly active device supports hardware mute/volume (e.g. AirPods plugged in)
        if let newControl = Self.applySilentControl(deviceID: currentDefault, backend: backend) {
            let newRecord = RestoreRecord(
                mutedDeviceID: currentDefault, mutedDeviceUID: backend.deviceUID(for: currentDefault),
                savedControl: newControl, redirectedFromOutputID: nil, redirectedFromOutputUID: nil,
                redirectedSystemOutput: false
            )
            updateRecordKeepingObserver(newRecord)
            if expectedID != kAudioObjectUnknown {
                Self.restoreControl(deviceID: expectedID, control: existing.savedControl, backend: backend)
            }
            reportedOutcome = .direct(transport: newTransport)
            return
        }

        // Fast path 2: newly active device is unmuteable (e.g. DisplayPort/HDMI monitor woken or clicked).
        // Redirect immediately back to our already-muted fallback device without unmuting it.
        if expectedID != kAudioObjectUnknown,
           let fallbackDesc = backend.outputDevices().first(where: { $0.id == expectedID && $0.hasOutputChannels && !$0.isHidden }),
           backend.setDefaultOutputDevice(id: expectedID) {
            let origSysID = backend.defaultSystemOutputDeviceID()
            let redirectedSys = (origSysID == currentDefault) && backend.setDefaultSystemOutputDevice(id: expectedID)
            let updated = RestoreRecord(
                mutedDeviceID: expectedID, mutedDeviceUID: fallbackDesc.uid, savedControl: existing.savedControl,
                redirectedFromOutputID: currentDefault, redirectedFromOutputUID: backend.deviceUID(for: currentDefault),
                redirectedSystemOutput: existing.redirectedSystemOutput || redirectedSys
            )
            updateRecordKeepingObserver(updated)
            reportedOutcome = .redirected(fromTransport: newTransport, toTransport: fallbackDesc.transport)
            return
        }

        // Fallback if previously muted device disappeared: restore and pick a fresh muteable fallback.
        restoreIfNeededLocked()
        reportedOutcome = muteIfNeededLocked()
    }

    private func installRecord(_ record: RestoreRecord) {
        let needsObserver = lock.withLock { s -> Bool in
            s.didMute = true; s.record = record
            return s.cancelObserver == nil
        }
        if registerFailSafe { Self.processMutedRecordsLock.withLock { $0[instanceID] = (record, backend) } }
        if needsObserver, let cancel = backend.startObservingDefaultOutputChanges({ [weak self] in
            self?.handleExternalDefaultOutputChange()
        }) {
            let stillMuted = lock.withLock { s -> Bool in
                guard s.didMute else { return false }
                s.cancelObserver = cancel
                return true
            }
            if !stillMuted { cancel() }
        }
    }

    private func updateRecordKeepingObserver(_ record: RestoreRecord) {
        lock.withLock { $0.didMute = true; $0.record = record }
        if registerFailSafe { Self.processMutedRecordsLock.withLock { $0[instanceID] = (record, backend) } }
    }

    private static func applySilentControl(deviceID: AudioDeviceID, backend: any MacAudioOutputBackend) -> SavedControl? {
        let candidates: [[AudioObjectPropertyElement]] = [[kAudioObjectPropertyElementMain], [1, 2]]
        for elements in candidates {
            guard elements.allSatisfy({ backend.isMuteSettable(deviceID: deviceID, element: $0) }) else { continue }
            let prev = elements.compactMap { backend.getMute(deviceID: deviceID, element: $0) }
            guard prev.count == elements.count else { continue }
            var setCount = 0
            for el in elements where backend.setMute(deviceID: deviceID, element: el, value: 1) { setCount += 1 }
            if setCount == elements.count { return .mute(elements: elements, previous: prev) }
            for (el, val) in zip(elements, prev) { backend.setMute(deviceID: deviceID, element: el, value: val) }
        }
        for elements in candidates {
            guard elements.allSatisfy({ backend.isVolumeSettable(deviceID: deviceID, element: $0) }) else { continue }
            let prev = elements.compactMap { backend.getVolume(deviceID: deviceID, element: $0) }
            guard prev.count == elements.count else { continue }
            var setCount = 0
            for el in elements where backend.setVolume(deviceID: deviceID, element: el, value: 0.0) { setCount += 1 }
            if setCount == elements.count { return .volume(elements: elements, previous: prev) }
            for (el, val) in zip(elements, prev) { backend.setVolume(deviceID: deviceID, element: el, value: val) }
        }
        return nil
    }

    private static func restoreRecord(_ record: RestoreRecord, backend: any MacAudioOutputBackend) {
        let mutedID = record.mutedDeviceUID.flatMap { backend.deviceID(forUID: $0) } ?? record.mutedDeviceID
        if let origID = record.redirectedFromOutputID {
            let restoreID = record.redirectedFromOutputUID.flatMap { backend.deviceID(forUID: $0) } ?? origID
            if restoreID != kAudioObjectUnknown {
                if backend.defaultOutputDeviceID() == mutedID { _ = backend.setDefaultOutputDevice(id: restoreID) }
                if record.redirectedSystemOutput, backend.defaultSystemOutputDeviceID() == mutedID {
                    _ = backend.setDefaultSystemOutputDevice(id: restoreID)
                }
            }
        }
        if mutedID != kAudioObjectUnknown {
            restoreControl(deviceID: mutedID, control: record.savedControl, backend: backend)
        }
    }

    private static func restoreControl(deviceID: AudioDeviceID, control: SavedControl, backend: any MacAudioOutputBackend) {
        switch control {
        case .mute(let elements, let previous):
            for (el, val) in zip(elements, previous) { backend.setMute(deviceID: deviceID, element: el, value: val) }
        case .volume(let elements, let previous):
            for (el, val) in zip(elements, previous) { backend.setVolume(deviceID: deviceID, element: el, value: val) }
        }
    }
}
