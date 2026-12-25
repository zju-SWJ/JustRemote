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

    @discardableResult
    static func set<T>(objectID: AudioObjectID, selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                       value: T, requireSettableCheck: Bool = false) -> Bool {
        var mutable = value
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        if requireSettableCheck {
            guard AudioObjectHasProperty(objectID, &address) else { return false }
            var isSettable: DarwinBoolean = false
            guard AudioObjectIsPropertySettable(objectID, &address, &isSettable) == noErr, isSettable.boolValue else { return false }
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

public final class MacAudioMuter: @unchecked Sendable {
    private enum SavedControl: Sendable {
        case mute(elements: [AudioObjectPropertyElement], previous: [UInt32])
        case volume(elements: [AudioObjectPropertyElement], previous: [Float32])
    }
    private struct State {
        var didMute = false
        var savedDeviceID: AudioDeviceID = kAudioObjectUnknown
        var savedControl: SavedControl?
    }

    private static let processMutedDevicesLock = OSAllocatedUnfairLock<[AudioDeviceID: SavedControl]>(initialState: [:])
    private let isDryRun: Bool
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(isDryRun: Bool = false) {
        self.isDryRun = isDryRun
        if !isDryRun { ProcessFailSafe.installIfNeeded() }
    }
    deinit { restoreIfNeeded() }

    public static func emergencyRestoreAllMutedDevices() {
        let saved = processMutedDevicesLock.withLock { map -> [AudioDeviceID: SavedControl] in
            let copy = map; map.removeAll(); return copy
        }
        for (id, ctrl) in saved where id != kAudioObjectUnknown { restoreControl(deviceID: id, control: ctrl) }
    }

    public var isMutedByEngine: Bool { lock.withLock { $0.didMute } }

    public func muteIfNeeded() {
        if isDryRun { lock.withLock { $0.didMute = true }; return }
        guard !lock.withLock({ $0.didMute }),
              let deviceID = CoreAudioProperty.defaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice),
              let savedControl = Self.applySilentControl(deviceID: deviceID) else { return }
        lock.withLock { $0.didMute = true; $0.savedDeviceID = deviceID; $0.savedControl = savedControl }
        Self.processMutedDevicesLock.withLock { $0[deviceID] = savedControl }
    }

    public func restoreIfNeeded() {
        let saved: (AudioDeviceID, SavedControl?)? = lock.withLock { s in
            guard s.didMute else { return nil }
            let pair = (s.savedDeviceID, s.savedControl)
            s.didMute = false; s.savedDeviceID = kAudioObjectUnknown; s.savedControl = nil
            return pair
        }
        guard !isDryRun, let (deviceID, control) = saved, deviceID != kAudioObjectUnknown else { return }
        Self.processMutedDevicesLock.withLock { _ = $0.removeValue(forKey: deviceID) }
        if let control { Self.restoreControl(deviceID: deviceID, control: control) }
    }

    private static func applySilentControl(deviceID: AudioDeviceID) -> SavedControl? {
        let candidates: [[AudioObjectPropertyElement]] = [[kAudioObjectPropertyElementMain], [1, 2]]
        for elements in candidates {
            let prev: [UInt32] = elements.compactMap {
                CoreAudioProperty.get(objectID: deviceID, selector: kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput, element: $0)
            }
            if prev.count == elements.count,
               elements.reduce(false, { $0 || CoreAudioProperty.set(objectID: deviceID, selector: kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput, element: $1, value: UInt32(1), requireSettableCheck: true) }) {
                return .mute(elements: elements, previous: prev)
            }
        }
        for elements in candidates {
            let prev: [Float32] = elements.compactMap {
                CoreAudioProperty.get(objectID: deviceID, selector: kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput, element: $0)
            }
            if prev.count == elements.count,
               elements.reduce(false, { $0 || CoreAudioProperty.set(objectID: deviceID, selector: kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput, element: $1, value: Float32(0.0), requireSettableCheck: true) }) {
                return .volume(elements: elements, previous: prev)
            }
        }
        return nil
    }

    private static func restoreControl(deviceID: AudioDeviceID, control: SavedControl) {
        switch control {
        case .mute(let elements, let previous):
            for (el, val) in zip(elements, previous) {
                CoreAudioProperty.set(objectID: deviceID, selector: kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput, element: el, value: val, requireSettableCheck: true)
            }
        case .volume(let elements, let previous):
            for (el, val) in zip(elements, previous) {
                CoreAudioProperty.set(objectID: deviceID, selector: kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput, element: el, value: val, requireSettableCheck: true)
            }
        }
    }
}
