// JustRemoteMic.c — Zero-dependency C11 CoreAudio AudioServerPlugIn
// Single-plugin dual-device loopback inside coreaudiod:
//   - Object 2: Hidden Output-only Sink ("com.sunwujie.JustRemoteMic.sink", kAudioDevicePropertyIsHidden = 1)
//   - Object 3: Visible Input-only Mic  ("com.sunwujie.JustRemoteMic.input", "JustRemote Microphone")
// Both share a 48 kHz Mono Float32 lock-free C11 SPSC ring buffer (16384 frames ≈ 341 ms),
// a single mach_absolute_time() zero-timestamp clock domain (0 ppm drift), and 2 ms click-free fade-out.

#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <stdint.h>
#include <string.h>

enum {
    kObjectID_PlugIn           = kAudioObjectPlugInObject, // 1
    kObjectID_SinkDevice       = 2,
    kObjectID_MicDevice        = 3,
    kObjectID_SinkOutputStream = 4,
    kObjectID_MicInputStream   = 5
};

#define kSampleRate             48000.0
#define kChannelCount           1U
#define kBytesPerSample         4U
#define kClockDomain            0x4A524D43U /* 'JRMC' */
#define kZeroTimeStampPeriod    16384U
#define kRingCapacity           16384U      /* power of two (~341 ms @ 48 kHz) */
#define kRingMask               (kRingCapacity - 1U)
#define kFadeFrames             96U         /* 2 ms @ 48 kHz linear fade-out */
#define kMaxLatencyFrames       9600U       /* 200 ms cushion cap */
#define kTargetCatchupFrames    3840U       /* 80 ms catch-up target */
#define kPrimingFrames          960U        /* 20 ms jitter cushion before continuous ReadInput */
#define kStaleTimeoutNs         300000000ULL /* 300 ms write stall -> fade to silence */

static const AudioStreamBasicDescription kStreamFormat = {
    .mSampleRate       = kSampleRate,
    .mFormatID         = kAudioFormatLinearPCM,
    .mFormatFlags      = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
    .mBytesPerPacket   = kBytesPerSample * kChannelCount,
    .mFramesPerPacket  = 1U,
    .mBytesPerFrame    = kBytesPerSample * kChannelCount,
    .mChannelsPerFrame = kChannelCount,
    .mBitsPerChannel   = 32U,
    .mReserved         = 0U
};

// Plugin lifecycle & clock state (non-RT mutations guarded by gStateLock; RT reads use atomics/immutables)
static os_unfair_lock               gStateLock = OS_UNFAIR_LOCK_INIT;
static _Atomic uint32_t             gRefCount = 0;
static uint32_t                     gSinkIOCount = 0;
static uint32_t                     gMicIOCount = 0;
static _Atomic uint32_t             gMicIOActive = 0;

static Float64                      gHostTicksPerFrame = 1.0;
static uint64_t                     gStaleHostTicks = 0;
static _Atomic uint64_t             gAnchorHostTime = 0;
static _Atomic uint64_t             gClockSeed = 1;

// Lock-free SPSC ring buffer (Sink WriteMix = sole producer of gWritePos; Mic ReadInput = sole consumer of gReadPos)
static float                        gRingBuffer[kRingCapacity];
static _Atomic uint64_t             gWritePos = 0;
static _Atomic uint64_t             gReadPos = 0;
static _Atomic uint64_t             gLastWriteHostTime = 0;
static _Atomic uint32_t             gMicPriming = 1;
static float                        gLastOutputSample = 0.0f;

static void jr_init_clock_constants(void) {
    struct mach_timebase_info tb;
    mach_timebase_info(&tb);
    if (tb.numer == 0 || tb.denom == 0) {
        tb.numer = 1;
        tb.denom = 1;
    }
    Float64 hostFreq = (Float64)tb.denom * 1000000000.0 / (Float64)tb.numer;
    gHostTicksPerFrame = hostFreq / kSampleRate;
    gStaleHostTicks = (uint64_t)(((__uint128_t)kStaleTimeoutNs * tb.denom) / tb.numer);
}

static inline void jr_fade_to_silence(float* outBuf, uint32_t startIdx, uint32_t frameCount) {
    float s = gLastOutputSample;
    uint32_t i = startIdx;
    if (s != 0.0f) {
        uint32_t remaining = frameCount - i;
        uint32_t fadeN = remaining < kFadeFrames ? remaining : kFadeFrames;
        for (uint32_t k = 0; k < fadeN; ++k) {
            float gain = 1.0f - ((float)(k + 1U) / (float)kFadeFrames);
            outBuf[i + k] = s * gain;
        }
        i += fadeN;
        if (fadeN >= kFadeFrames) {
            gLastOutputSample = 0.0f;
        } else {
            gLastOutputSample = s * (1.0f - ((float)fadeN / (float)kFadeFrames));
        }
    }
    if (i < frameCount) {
        memset(&outBuf[i], 0, (size_t)(frameCount - i) * sizeof(float));
    }
}

// MARK: - IUnknown

static AudioServerPlugInDriverInterface gDriverInterface;
static AudioServerPlugInDriverInterface* gDriverInterfacePtr = &gDriverInterface;

static HRESULT jr_QueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface) {
    (void)inDriver;
    if (outInterface == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    if (requested == NULL) {
        *outInterface = NULL;
        return E_NOINTERFACE;
    }
    Boolean matched = CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(requested);
    if (matched) {
        atomic_fetch_add_explicit(&gRefCount, 1U, memory_order_relaxed);
        *outInterface = &gDriverInterfacePtr;
        return S_OK;
    }
    *outInterface = NULL;
    return E_NOINTERFACE;
}

static ULONG jr_AddRef(void* inDriver) {
    (void)inDriver;
    return atomic_fetch_add_explicit(&gRefCount, 1U, memory_order_relaxed) + 1U;
}

static ULONG jr_Release(void* inDriver) {
    (void)inDriver;
    uint32_t prev = atomic_load_explicit(&gRefCount, memory_order_relaxed);
    while (prev > 0) {
        if (atomic_compare_exchange_weak_explicit(&gRefCount, &prev, prev - 1U, memory_order_acq_rel, memory_order_relaxed)) {
            return prev - 1U;
        }
    }
    return 0U;
}

// MARK: - Basic Operations

static OSStatus jr_Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    (void)inDriver; (void)inHost;
    os_unfair_lock_lock(&gStateLock);
    jr_init_clock_constants();
    atomic_store_explicit(&gAnchorHostTime, mach_absolute_time(), memory_order_release);
    atomic_store_explicit(&gClockSeed, 1ULL, memory_order_release);
    atomic_store_explicit(&gWritePos, 0ULL, memory_order_release);
    atomic_store_explicit(&gReadPos, 0ULL, memory_order_release);
    atomic_store_explicit(&gLastWriteHostTime, 0ULL, memory_order_release);
    atomic_store_explicit(&gMicPriming, 1U, memory_order_release);
    os_unfair_lock_unlock(&gStateLock);
    return kAudioHardwareNoError;
}

static OSStatus jr_CreateDevice(
    AudioServerPlugInDriverRef inDriver,
    CFDictionaryRef inDescription,
    const AudioServerPlugInClientInfo* inClientInfo,
    AudioObjectID* outDeviceObjectID
) {
    (void)inDriver; (void)inDescription; (void)inClientInfo; (void)outDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus jr_DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID) {
    (void)inDriver; (void)inDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus jr_AddDeviceClient(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    const AudioServerPlugInClientInfo* inClientInfo
) {
    (void)inDriver; (void)inDeviceObjectID; (void)inClientInfo;
    return kAudioHardwareNoError;
}

static OSStatus jr_RemoveDeviceClient(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    const AudioServerPlugInClientInfo* inClientInfo
) {
    (void)inDriver; (void)inDeviceObjectID; (void)inClientInfo;
    return kAudioHardwareNoError;
}

static OSStatus jr_PerformDeviceConfigurationChange(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt64 inChangeAction,
    void* inChangeInfo
) {
    (void)inDriver; (void)inDeviceObjectID; (void)inChangeAction; (void)inChangeInfo;
    return kAudioHardwareNoError;
}

static OSStatus jr_AbortDeviceConfigurationChange(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt64 inChangeAction,
    void* inChangeInfo
) {
    (void)inDriver; (void)inDeviceObjectID; (void)inChangeAction; (void)inChangeInfo;
    return kAudioHardwareNoError;
}

// MARK: - Property Helpers

static Boolean jr_is_device(AudioObjectID objID) {
    return (objID == kObjectID_SinkDevice || objID == kObjectID_MicDevice);
}

static Boolean jr_is_stream(AudioObjectID objID) {
    return (objID == kObjectID_SinkOutputStream || objID == kObjectID_MicInputStream);
}

static Boolean jr_device_has_stream_in_scope(AudioObjectID devID, AudioObjectPropertyScope scope) {
    if (devID == kObjectID_SinkDevice) {
        return (scope == kAudioObjectPropertyScopeGlobal || scope == kAudioObjectPropertyScopeOutput);
    }
    if (devID == kObjectID_MicDevice) {
        return (scope == kAudioObjectPropertyScopeGlobal || scope == kAudioObjectPropertyScopeInput);
    }
    return false;
}

static OSStatus jr_write_device_list(UInt32 inDataSize, UInt32* outDataSize, void* outData) {
    UInt32 maxItems = inDataSize / sizeof(AudioObjectID);
    UInt32 count = maxItems < 2U ? maxItems : 2U;
    AudioObjectID* list = (AudioObjectID*)outData;
    if (count >= 1U) list[0] = kObjectID_SinkDevice;
    if (count >= 2U) list[1] = kObjectID_MicDevice;
    *outDataSize = count * sizeof(AudioObjectID);
    return kAudioHardwareNoError;
}

#define JR_WRITE_PROP(type, val) \
    do { \
        if (inDataSize < sizeof(type)) return kAudioHardwareBadPropertySizeError; \
        *(type*)outData = (val); \
        *outDataSize = sizeof(type); \
        return kAudioHardwareNoError; \
    } while (0)

static OSStatus jr_GetPropertyDataSize(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress* inAddress,
    UInt32 inQualifierDataSize,
    const void* inQualifierData,
    UInt32* outDataSize
) {
    (void)inDriver; (void)inClientProcessID; (void)inQualifierDataSize; (void)inQualifierData;
    if (inAddress == NULL || outDataSize == NULL) {
        return kAudioHardwareIllegalOperationError;
    }

    if (inObjectID == kObjectID_PlugIn) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
            case kAudioObjectPropertyClass:
                *outDataSize = sizeof(AudioClassID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyOwner:
            case kAudioPlugInPropertyTranslateUIDToDevice:
                *outDataSize = sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyManufacturer:
            case kAudioPlugInPropertyResourceBundle:
                *outDataSize = sizeof(CFStringRef);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyOwnedObjects:
            case kAudioPlugInPropertyDeviceList:
                *outDataSize = 2U * sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            default:
                return kAudioHardwareUnknownPropertyError;
        }
    }

    if (jr_is_device(inObjectID)) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
            case kAudioObjectPropertyClass:
                *outDataSize = sizeof(AudioClassID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyOwner:
                *outDataSize = sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyName:
            case kAudioObjectPropertyManufacturer:
            case kAudioDevicePropertyDeviceUID:
            case kAudioDevicePropertyModelUID:
                *outDataSize = sizeof(CFStringRef);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyTransportType:
            case kAudioDevicePropertyClockDomain:
            case kAudioDevicePropertyDeviceIsAlive:
            case kAudioDevicePropertyDeviceIsRunning:
            case kAudioDevicePropertyDeviceCanBeDefaultDevice:
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset:
            case kAudioDevicePropertyIsHidden:
            case kAudioDevicePropertyZeroTimeStampPeriod:
            case kAudioDevicePropertyClockAlgorithm:
            case kAudioDevicePropertyClockIsStable:
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyRelatedDevices:
                *outDataSize = 2U * sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyOwnedObjects:
            case kAudioDevicePropertyStreams:
                *outDataSize = jr_device_has_stream_in_scope(inObjectID, inAddress->mScope) ? sizeof(AudioObjectID) : 0U;
                return kAudioHardwareNoError;
            case kAudioObjectPropertyControlList:
                *outDataSize = 0U;
                return kAudioHardwareNoError;
            case kAudioDevicePropertyNominalSampleRate:
                *outDataSize = sizeof(Float64);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyAvailableNominalSampleRates:
                *outDataSize = sizeof(AudioValueRange);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyPreferredChannelsForStereo:
                *outDataSize = 2U * sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioDevicePropertyPreferredChannelLayout:
                *outDataSize = offsetof(AudioChannelLayout, mChannelDescriptions) + sizeof(AudioChannelDescription);
                return kAudioHardwareNoError;
            default:
                return kAudioHardwareUnknownPropertyError;
        }
    }

    if (jr_is_stream(inObjectID)) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
            case kAudioObjectPropertyClass:
                *outDataSize = sizeof(AudioClassID);
                return kAudioHardwareNoError;
            case kAudioObjectPropertyOwner:
                *outDataSize = sizeof(AudioObjectID);
                return kAudioHardwareNoError;
            case kAudioStreamPropertyIsActive:
            case kAudioStreamPropertyDirection:
            case kAudioStreamPropertyTerminalType:
            case kAudioStreamPropertyStartingChannel:
            case kAudioStreamPropertyLatency:
                *outDataSize = sizeof(UInt32);
                return kAudioHardwareNoError;
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat:
                *outDataSize = sizeof(AudioStreamBasicDescription);
                return kAudioHardwareNoError;
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats:
                *outDataSize = sizeof(AudioStreamRangedDescription);
                return kAudioHardwareNoError;
            default:
                return kAudioHardwareUnknownPropertyError;
        }
    }

    return kAudioHardwareBadObjectError;
}

static Boolean jr_HasProperty(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress* inAddress
) {
    UInt32 size = 0;
    return jr_GetPropertyDataSize(inDriver, inObjectID, inClientProcessID, inAddress, 0, NULL, &size) == kAudioHardwareNoError;
}

static OSStatus jr_IsPropertySettable(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress* inAddress,
    Boolean* outIsSettable
) {
    (void)inDriver; (void)inObjectID; (void)inClientProcessID; (void)inAddress;
    if (outIsSettable == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    *outIsSettable = false;
    return kAudioHardwareNoError;
}

static OSStatus jr_GetPropertyData(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress* inAddress,
    UInt32 inQualifierDataSize,
    const void* inQualifierData,
    UInt32 inDataSize,
    UInt32* outDataSize,
    void* outData
) {
    (void)inDriver; (void)inClientProcessID;
    if (inAddress == NULL || outDataSize == NULL || (inDataSize > 0 && outData == NULL)) {
        return kAudioHardwareIllegalOperationError;
    }

    if (inObjectID == kObjectID_PlugIn) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:        JR_WRITE_PROP(AudioClassID, kAudioObjectClassID);
            case kAudioObjectPropertyClass:            JR_WRITE_PROP(AudioClassID, kAudioPlugInClassID);
            case kAudioObjectPropertyOwner:            JR_WRITE_PROP(AudioObjectID, kAudioObjectUnknown);
            case kAudioObjectPropertyManufacturer:     JR_WRITE_PROP(CFStringRef, CFSTR("JustRemote"));
            case kAudioPlugInPropertyResourceBundle:   JR_WRITE_PROP(CFStringRef, CFSTR(""));
            case kAudioObjectPropertyOwnedObjects:
            case kAudioPlugInPropertyDeviceList:
                return jr_write_device_list(inDataSize, outDataSize, outData);
            case kAudioPlugInPropertyTranslateUIDToDevice: {
                if (inQualifierDataSize < sizeof(CFStringRef) || inQualifierData == NULL) {
                    return kAudioHardwareBadPropertySizeError;
                }
                CFStringRef uid = *(const CFStringRef*)inQualifierData;
                AudioObjectID found = kAudioObjectUnknown;
                if (uid != NULL) {
                    if (CFEqual(uid, CFSTR("com.sunwujie.JustRemoteMic.sink"))) found = kObjectID_SinkDevice;
                    else if (CFEqual(uid, CFSTR("com.sunwujie.JustRemoteMic.input"))) found = kObjectID_MicDevice;
                }
                JR_WRITE_PROP(AudioObjectID, found);
            }
            default: return kAudioHardwareUnknownPropertyError;
        }
    }

    if (jr_is_device(inObjectID)) {
        Boolean isSink = (inObjectID == kObjectID_SinkDevice);
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:        JR_WRITE_PROP(AudioClassID, kAudioObjectClassID);
            case kAudioObjectPropertyClass:            JR_WRITE_PROP(AudioClassID, kAudioDeviceClassID);
            case kAudioObjectPropertyOwner:            JR_WRITE_PROP(AudioObjectID, kObjectID_PlugIn);
            case kAudioObjectPropertyName:             JR_WRITE_PROP(CFStringRef, isSink ? CFSTR("JustRemote Sink") : CFSTR("JustRemote Microphone"));
            case kAudioObjectPropertyManufacturer:     JR_WRITE_PROP(CFStringRef, CFSTR("JustRemote"));
            case kAudioDevicePropertyDeviceUID:        JR_WRITE_PROP(CFStringRef, isSink ? CFSTR("com.sunwujie.JustRemoteMic.sink") : CFSTR("com.sunwujie.JustRemoteMic.input"));
            case kAudioDevicePropertyModelUID:         JR_WRITE_PROP(CFStringRef, CFSTR("com.sunwujie.JustRemoteMic.model"));
            case kAudioDevicePropertyTransportType:    JR_WRITE_PROP(UInt32, isSink ? kAudioDeviceTransportTypeVirtual : kAudioDeviceTransportTypeUSB);
            case kAudioDevicePropertyRelatedDevices:   return jr_write_device_list(inDataSize, outDataSize, outData);
            case kAudioDevicePropertyClockDomain:      JR_WRITE_PROP(UInt32, kClockDomain);
            case kAudioDevicePropertyDeviceIsAlive:
            case kAudioDevicePropertyClockIsStable:    JR_WRITE_PROP(UInt32, 1U);
            case kAudioDevicePropertyDeviceIsRunning: {
                os_unfair_lock_lock(&gStateLock);
                UInt32 running = isSink ? (gSinkIOCount > 0 ? 1U : 0U) : (gMicIOCount > 0 ? 1U : 0U);
                os_unfair_lock_unlock(&gStateLock);
                JR_WRITE_PROP(UInt32, running);
            }
            case kAudioDevicePropertyDeviceCanBeDefaultDevice: {
                Boolean inputOrGlobal = (inAddress->mScope == kAudioObjectPropertyScopeInput
                                         || inAddress->mScope == kAudioObjectPropertyScopeGlobal);
                JR_WRITE_PROP(UInt32, (!isSink && inputOrGlobal) ? 1U : 0U);
            }
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset:     JR_WRITE_PROP(UInt32, 0U);
            case kAudioDevicePropertyIsHidden:         JR_WRITE_PROP(UInt32, isSink ? 1U : 0U);
            case kAudioDevicePropertyZeroTimeStampPeriod: JR_WRITE_PROP(UInt32, kZeroTimeStampPeriod);
            case kAudioDevicePropertyClockAlgorithm:   JR_WRITE_PROP(UInt32, kAudioDeviceClockAlgorithmSimpleIIR);
            case kAudioObjectPropertyOwnedObjects:
            case kAudioDevicePropertyStreams:
                if (!jr_device_has_stream_in_scope(inObjectID, inAddress->mScope) || inDataSize < sizeof(AudioObjectID)) {
                    *outDataSize = 0U;
                    return kAudioHardwareNoError;
                }
                JR_WRITE_PROP(AudioObjectID, isSink ? kObjectID_SinkOutputStream : kObjectID_MicInputStream);
            case kAudioObjectPropertyControlList:
                *outDataSize = 0U;
                return kAudioHardwareNoError;
            case kAudioDevicePropertyNominalSampleRate: JR_WRITE_PROP(Float64, kSampleRate);
            case kAudioDevicePropertyAvailableNominalSampleRates: {
                AudioValueRange range = { kSampleRate, kSampleRate };
                JR_WRITE_PROP(AudioValueRange, range);
            }
            case kAudioDevicePropertyPreferredChannelsForStereo: {
                if (inDataSize < 2U * sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                UInt32* ch = (UInt32*)outData;
                ch[0] = 1U;
                ch[1] = 1U;
                *outDataSize = 2U * sizeof(UInt32);
                return kAudioHardwareNoError;
            }
            case kAudioDevicePropertyPreferredChannelLayout: {
                UInt32 needed = (UInt32)(offsetof(AudioChannelLayout, mChannelDescriptions) + sizeof(AudioChannelDescription));
                if (inDataSize < needed) return kAudioHardwareBadPropertySizeError;
                AudioChannelLayout* layout = (AudioChannelLayout*)outData;
                memset(layout, 0, needed);
                layout->mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions;
                layout->mNumberChannelDescriptions = 1U;
                layout->mChannelDescriptions[0].mChannelLabel = kAudioChannelLabel_Mono;
                *outDataSize = needed;
                return kAudioHardwareNoError;
            }
            default: return kAudioHardwareUnknownPropertyError;
        }
    }

    if (jr_is_stream(inObjectID)) {
        Boolean isSinkOut = (inObjectID == kObjectID_SinkOutputStream);
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:        JR_WRITE_PROP(AudioClassID, kAudioObjectClassID);
            case kAudioObjectPropertyClass:            JR_WRITE_PROP(AudioClassID, kAudioStreamClassID);
            case kAudioObjectPropertyOwner:            JR_WRITE_PROP(AudioObjectID, isSinkOut ? kObjectID_SinkDevice : kObjectID_MicDevice);
            case kAudioStreamPropertyIsActive:
            case kAudioStreamPropertyStartingChannel:  JR_WRITE_PROP(UInt32, 1U);
            case kAudioStreamPropertyDirection:        JR_WRITE_PROP(UInt32, isSinkOut ? 0U : 1U);
            case kAudioStreamPropertyTerminalType:     JR_WRITE_PROP(UInt32, isSinkOut ? kAudioStreamTerminalTypeSpeaker : kAudioStreamTerminalTypeMicrophone);
            case kAudioStreamPropertyLatency:          JR_WRITE_PROP(UInt32, 0U);
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat:   JR_WRITE_PROP(AudioStreamBasicDescription, kStreamFormat);
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats: {
                AudioStreamRangedDescription ranged = { kStreamFormat, { kSampleRate, kSampleRate } };
                JR_WRITE_PROP(AudioStreamRangedDescription, ranged);
            }
            default: return kAudioHardwareUnknownPropertyError;
        }
    }

    return kAudioHardwareBadObjectError;
}

#undef JR_WRITE_PROP

static OSStatus jr_SetPropertyData(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inObjectID,
    pid_t inClientProcessID,
    const AudioObjectPropertyAddress* inAddress,
    UInt32 inQualifierDataSize,
    const void* inQualifierData,
    UInt32 inDataSize,
    const void* inData
) {
    (void)inDriver; (void)inObjectID; (void)inClientProcessID; (void)inAddress;
    (void)inQualifierDataSize; (void)inQualifierData; (void)inDataSize; (void)inData;
    return kAudioHardwareUnsupportedOperationError;
}

// MARK: - IO Operations (Real-Time Audio Thread Safe: zero locks, zero malloc)

static OSStatus jr_StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inDriver; (void)inClientID;
    if (!jr_is_device(inDeviceObjectID)) {
        return kAudioHardwareBadObjectError;
    }
    os_unfair_lock_lock(&gStateLock);
    Boolean wasIdle = (gSinkIOCount == 0 && gMicIOCount == 0);
    if (inDeviceObjectID == kObjectID_SinkDevice) {
        gSinkIOCount += 1U;
    } else {
        if (gMicIOCount == 0U) {
            atomic_store_explicit(&gMicPriming, 1U, memory_order_release);
        }
        gMicIOCount += 1U;
        atomic_store_explicit(&gMicIOActive, 1U, memory_order_release);
    }
    if (wasIdle) {
        atomic_store_explicit(&gAnchorHostTime, mach_absolute_time(), memory_order_release);
        atomic_fetch_add_explicit(&gClockSeed, 1ULL, memory_order_acq_rel);
    }
    os_unfair_lock_unlock(&gStateLock);
    return kAudioHardwareNoError;
}

static OSStatus jr_StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inDriver; (void)inClientID;
    if (!jr_is_device(inDeviceObjectID)) {
        return kAudioHardwareBadObjectError;
    }
    os_unfair_lock_lock(&gStateLock);
    if (inDeviceObjectID == kObjectID_SinkDevice) {
        if (gSinkIOCount > 0) gSinkIOCount -= 1U;
    } else {
        if (gMicIOCount > 0) gMicIOCount -= 1U;
        if (gMicIOCount == 0) {
            atomic_store_explicit(&gMicIOActive, 0U, memory_order_release);
        }
    }
    os_unfair_lock_unlock(&gStateLock);
    return kAudioHardwareNoError;
}

static OSStatus jr_GetZeroTimeStamp(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt32 inClientID,
    Float64* outSampleTime,
    UInt64* outHostTime,
    UInt64* outSeed
) {
    (void)inDriver; (void)inClientID;
    if (!jr_is_device(inDeviceObjectID) || outSampleTime == NULL || outHostTime == NULL || outSeed == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    uint64_t now = mach_absolute_time();
    uint64_t seed = atomic_load_explicit(&gClockSeed, memory_order_acquire);
    uint64_t anchor = atomic_load_explicit(&gAnchorHostTime, memory_order_acquire);
    uint64_t elapsedHost = (now >= anchor) ? (now - anchor) : 0ULL;
    Float64 ticksPerRing = gHostTicksPerFrame * (Float64)kZeroTimeStampPeriod;
    uint64_t numCycles = (ticksPerRing > 0.0) ? (uint64_t)((Float64)elapsedHost / ticksPerRing) : 0ULL;

    *outSampleTime = (Float64)(numCycles * (uint64_t)kZeroTimeStampPeriod);
    *outHostTime = anchor + (uint64_t)((Float64)numCycles * ticksPerRing);
    *outSeed = seed;
    return kAudioHardwareNoError;
}

static OSStatus jr_WillDoIOOperation(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt32 inClientID,
    UInt32 inOperationID,
    Boolean* outWillDo,
    Boolean* outWillDoInPlace
) {
    (void)inDriver; (void)inClientID;
    if (!jr_is_device(inDeviceObjectID) || outWillDo == NULL || outWillDoInPlace == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    Boolean willDo = false;
    if (inDeviceObjectID == kObjectID_SinkDevice && inOperationID == kAudioServerPlugInIOOperationWriteMix) {
        willDo = true;
    } else if (inDeviceObjectID == kObjectID_MicDevice && inOperationID == kAudioServerPlugInIOOperationReadInput) {
        willDo = true;
    }
    *outWillDo = willDo;
    *outWillDoInPlace = true;
    return kAudioHardwareNoError;
}

static OSStatus jr_BeginIOOperation(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt32 inClientID,
    UInt32 inOperationID,
    UInt32 inIOBufferFrameSize,
    const AudioServerPlugInIOCycleInfo* inIOCycleInfo
) {
    (void)inDriver; (void)inDeviceObjectID; (void)inClientID;
    (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    return kAudioHardwareNoError;
}

static OSStatus jr_DoIOOperation(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    AudioObjectID inStreamObjectID,
    UInt32 inClientID,
    UInt32 inOperationID,
    UInt32 inIOBufferFrameSize,
    const AudioServerPlugInIOCycleInfo* inIOCycleInfo,
    void* ioMainBuffer,
    void* ioSecondaryBuffer
) {
    (void)inDriver; (void)inStreamObjectID; (void)inClientID; (void)inIOCycleInfo; (void)ioSecondaryBuffer;
    if (ioMainBuffer == NULL || inIOBufferFrameSize == 0U) {
        return kAudioHardwareNoError;
    }

    // Sink WriteMix: sole producer of gWritePos (lock-free SPSC)
    if (inDeviceObjectID == kObjectID_SinkDevice && inOperationID == kAudioServerPlugInIOOperationWriteMix) {
        if (atomic_load_explicit(&gMicIOActive, memory_order_acquire) == 0U) {
            return kAudioHardwareNoError;
        }
        const float* inBuf = (const float*)ioMainBuffer;
        uint64_t w = atomic_load_explicit(&gWritePos, memory_order_relaxed);
        uint64_t r = atomic_load_explicit(&gReadPos, memory_order_acquire);
        uint64_t used = (w >= r) ? (w - r) : kRingCapacity;
        uint64_t freeSpace = (used < kRingCapacity) ? (kRingCapacity - used) : 0ULL;
        uint32_t toWrite = (uint32_t)(inIOBufferFrameSize < freeSpace ? inIOBufferFrameSize : freeSpace);
        for (uint32_t i = 0; i < toWrite; ++i) {
            gRingBuffer[(w + i) & kRingMask] = inBuf[i];
        }
        atomic_store_explicit(&gLastWriteHostTime, mach_absolute_time(), memory_order_relaxed);
        if (toWrite > 0U) {
            atomic_store_explicit(&gWritePos, w + toWrite, memory_order_release);
        }
        return kAudioHardwareNoError;
    }

    // Mic ReadInput: sole consumer of gReadPos (lock-free SPSC)
    if (inDeviceObjectID == kObjectID_MicDevice && inOperationID == kAudioServerPlugInIOOperationReadInput) {
        float* outBuf = (float*)ioMainBuffer;
        uint64_t r = atomic_load_explicit(&gReadPos, memory_order_relaxed);
        uint64_t w = atomic_load_explicit(&gWritePos, memory_order_acquire);
        uint64_t lastWrite = atomic_load_explicit(&gLastWriteHostTime, memory_order_relaxed);
        uint64_t now = mach_absolute_time();

        Boolean isStale = (lastWrite == 0ULL) || (now > lastWrite && (now - lastWrite) > gStaleHostTicks);
        if (isStale) {
            if (r != w) {
                atomic_store_explicit(&gReadPos, w, memory_order_release);
            }
            atomic_store_explicit(&gMicPriming, 1U, memory_order_relaxed);
            jr_fade_to_silence(outBuf, 0U, inIOBufferFrameSize);
            return kAudioHardwareNoError;
        }

        uint64_t avail = (w >= r) ? (w - r) : 0ULL;
        if (avail > kMaxLatencyFrames) {
            r = w - kTargetCatchupFrames;
            avail = kTargetCatchupFrames;
        }

        if (atomic_load_explicit(&gMicPriming, memory_order_relaxed) != 0U) {
            uint32_t primeThreshold = (inIOBufferFrameSize > kPrimingFrames) ? inIOBufferFrameSize : kPrimingFrames;
            if (primeThreshold > kTargetCatchupFrames) {
                primeThreshold = kTargetCatchupFrames;
            }
            if (avail < (uint64_t)primeThreshold) {
                if (r != atomic_load_explicit(&gReadPos, memory_order_relaxed)) {
                    atomic_store_explicit(&gReadPos, r, memory_order_release);
                }
                jr_fade_to_silence(outBuf, 0U, inIOBufferFrameSize);
                return kAudioHardwareNoError;
            }
            atomic_store_explicit(&gMicPriming, 0U, memory_order_relaxed);
        }

        uint32_t take = (uint32_t)(inIOBufferFrameSize < avail ? inIOBufferFrameSize : avail);
        for (uint32_t i = 0; i < take; ++i) {
            float sample = gRingBuffer[(r + i) & kRingMask];
            outBuf[i] = sample;
            gLastOutputSample = sample;
        }
        if (take > 0U || r != atomic_load_explicit(&gReadPos, memory_order_relaxed)) {
            atomic_store_explicit(&gReadPos, r + take, memory_order_release);
        }
        if (take < inIOBufferFrameSize) {
            atomic_store_explicit(&gMicPriming, 1U, memory_order_relaxed);
            jr_fade_to_silence(outBuf, take, inIOBufferFrameSize);
        }
        return kAudioHardwareNoError;
    }

    return kAudioHardwareNoError;
}

static OSStatus jr_EndIOOperation(
    AudioServerPlugInDriverRef inDriver,
    AudioObjectID inDeviceObjectID,
    UInt32 inClientID,
    UInt32 inOperationID,
    UInt32 inIOBufferFrameSize,
    const AudioServerPlugInIOCycleInfo* inIOCycleInfo
) {
    (void)inDriver; (void)inDeviceObjectID; (void)inClientID;
    (void)inOperationID; (void)inIOBufferFrameSize; (void)inIOCycleInfo;
    return kAudioHardwareNoError;
}

static AudioServerPlugInDriverInterface gDriverInterface = {
    ._reserved                         = NULL,
    .QueryInterface                    = jr_QueryInterface,
    .AddRef                            = jr_AddRef,
    .Release                           = jr_Release,
    .Initialize                        = jr_Initialize,
    .CreateDevice                      = jr_CreateDevice,
    .DestroyDevice                     = jr_DestroyDevice,
    .AddDeviceClient                   = jr_AddDeviceClient,
    .RemoveDeviceClient                = jr_RemoveDeviceClient,
    .PerformDeviceConfigurationChange  = jr_PerformDeviceConfigurationChange,
    .AbortDeviceConfigurationChange    = jr_AbortDeviceConfigurationChange,
    .HasProperty                       = jr_HasProperty,
    .IsPropertySettable                = jr_IsPropertySettable,
    .GetPropertyDataSize               = jr_GetPropertyDataSize,
    .GetPropertyData                   = jr_GetPropertyData,
    .SetPropertyData                   = jr_SetPropertyData,
    .StartIO                           = jr_StartIO,
    .StopIO                            = jr_StopIO,
    .GetZeroTimeStamp                  = jr_GetZeroTimeStamp,
    .WillDoIOOperation                 = jr_WillDoIOOperation,
    .BeginIOOperation                  = jr_BeginIOOperation,
    .DoIOOperation                     = jr_DoIOOperation,
    .EndIOOperation                    = jr_EndIOOperation
};

__attribute__((visibility("default")))
void* JustRemoteMic_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID) {
    (void)inAllocator;
    if (inRequestedTypeUUID == NULL || !CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) {
        return NULL;
    }
    atomic_fetch_add_explicit(&gRefCount, 1U, memory_order_relaxed);
    return &gDriverInterfacePtr;
}
