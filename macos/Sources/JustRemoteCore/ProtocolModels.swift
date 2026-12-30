import CoreGraphics
import CoreImage
@preconcurrency import CoreMedia
import CoreVideo
import Foundation
import os

// MARK: - Protocol Constants

public enum JustRemoteProtocol {
    public static let version: Int = 1
    public static let appVersion: String = "1.0.0"
    public static let defaultPort: UInt16 = 9876
    public static let binaryHeaderSize: Int = 32
    public static let magicBytes: (UInt8, UInt8) = (0x4A, 0x52) // "JR"
    public static let maxFileTransferBytes: Int = 50 * 1024 * 1024
    public static let fileTransferChunkBytes: Int = 512 * 1024
    public static let maxClipboardImageBytes: Int = 6 * 1024 * 1024
    /// Live main display bounds when attached, falling back to standard 1440×900 when headless.
    public static var fallbackDisplayBounds: CGRect {
        let live = CGDisplayBounds(CGMainDisplayID())
        return (live.width > 0 && live.height > 0) ? live : CGRect(x: 0, y: 0, width: 1440, height: 900)
    }
}

// MARK: - Domain Models

public struct DisplayInfo: Codable, Sendable, Equatable, Identifiable {
    public let id: UInt32
    public let name: String
    public let width: Int
    public let height: Int
    public let logicalWidth: Int
    public let logicalHeight: Int
    public let scale: Double
    public let isMain: Bool
    public let originX: Int
    public let originY: Int

    public init(id: UInt32, name: String, width: Int, height: Int, logicalWidth: Int, logicalHeight: Int, scale: Double, isMain: Bool, originX: Int, originY: Int) {
        self.id = id; self.name = name; self.width = width; self.height = height
        self.logicalWidth = logicalWidth; self.logicalHeight = logicalHeight
        self.scale = scale; self.isMain = isMain; self.originX = originX; self.originY = originY
    }

    public var logicalBounds: CGRect { CGRect(x: originX, y: originY, width: logicalWidth, height: logicalHeight) }
}

public struct WindowInfo: Codable, Sendable, Equatable, Identifiable {
    public let id: UInt32
    public let title: String
    public let appName: String
    public let bundleId: String
    public let displayId: UInt32
    public let width: Int
    public let height: Int
    public private(set) var originX: Int?
    public private(set) var originY: Int?
    public private(set) var ownerPID: Int32?

    enum CodingKeys: String, CodingKey { case id, title, appName, bundleId, displayId, width, height }

    public init(id: UInt32, title: String, appName: String, bundleId: String, displayId: UInt32, width: Int, height: Int, originX: Int? = nil, originY: Int? = nil, ownerPID: Int32? = nil) {
        self.id = id; self.title = title; self.appName = appName; self.bundleId = bundleId
        self.displayId = displayId; self.width = width; self.height = height
        self.originX = originX; self.originY = originY; self.ownerPID = ownerPID
    }

    public var logicalBounds: CGRect { CGRect(x: originX ?? 0, y: originY ?? 0, width: width, height: height) }
}

public enum CaptureTargetType: String, Codable, Sendable, Equatable { case display, window }

public struct ActiveTarget: Codable, Sendable, Equatable {
    public let type: CaptureTargetType
    public let id: UInt32
    public init(type: CaptureTargetType, id: UInt32) { self.type = type; self.id = id }
}

public enum QualityMode: String, Codable, Sendable, Equatable { case auto, crisp }

public struct PermissionsSnapshot: Codable, Sendable, Equatable {
    public let screenRecording: Bool
    public let accessibility: Bool
    public init(screenRecording: Bool, accessibility: Bool) { self.screenRecording = screenRecording; self.accessibility = accessibility }
    public var allGranted: Bool { screenRecording && accessibility }
}

public struct ViewportRect: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var cssW: Double?
    public var cssH: Double?
    public var dpr: Double?
    public var zoom: Double?

    public init(x: Double = 0, y: Double = 0, w: Double = 1, h: Double = 1, cssW: Double? = nil, cssH: Double? = nil, dpr: Double? = nil, zoom: Double? = nil) {
        self.x = x; self.y = y; self.w = w; self.h = h; self.cssW = cssW; self.cssH = cssH; self.dpr = dpr; self.zoom = zoom
    }

    public static let full = ViewportRect()
    public var isZoomed: Bool { w < 0.99 || h < 0.99 }

    public func clamped() -> ViewportRect {
        let cx = min(max(x, 0.0), 0.999), cy = min(max(y, 0.0), 0.999)
        return ViewportRect(x: cx, y: cy, w: min(max(w, 0.001), 1.0 - cx), h: min(max(h, 0.001), 1.0 - cy), cssW: cssW, cssH: cssH, dpr: dpr, zoom: zoom)
    }
}

public struct ConnectedClientInfo: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let remoteIP: String
    public let transport: ClientTransport
    public let connectedAt: Date
    public let rttMs: Double?
    public let isEncrypted: Bool

    public init(id: UUID, remoteIP: String, transport: ClientTransport, connectedAt: Date, rttMs: Double?, isEncrypted: Bool = false) {
        self.id = id; self.remoteIP = remoteIP; self.transport = transport
        self.connectedAt = connectedAt; self.rttMs = rttMs; self.isEncrypted = isEncrypted
    }
}

// MARK: - Capture & Core Interfaces

public final class CapturedFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer?
    public let nativeWidth: Int
    public let nativeHeight: Int
    public let target: ActiveTarget
    public let logicalBounds: CGRect
    public let dirtyRects: [CGRect]
    public let timestampMs: UInt64

    private let imageLock: OSAllocatedUnfairLock<CGImage?>
    private let ciContext: CIContext?

    public init(
        image: CGImage? = nil, pixelBuffer: CVPixelBuffer? = nil, ciContext: CIContext? = nil,
        nativeWidth: Int, nativeHeight: Int, target: ActiveTarget, logicalBounds: CGRect,
        dirtyRects: [CGRect] = [], timestampMs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.pixelBuffer = pixelBuffer; self.ciContext = ciContext
        self.nativeWidth = nativeWidth; self.nativeHeight = nativeHeight
        self.target = target; self.logicalBounds = logicalBounds
        self.dirtyRects = dirtyRects; self.timestampMs = timestampMs
        self.imageLock = OSAllocatedUnfairLock(initialState: image)
    }

    public var image: CGImage? {
        if let cached = imageLock.withLock({ $0 }) { return cached }
        guard let pb = pixelBuffer else { return nil }
        let ciImage = CIImage(cvPixelBuffer: pb)
        guard ciImage.extent.width > 1, ciImage.extent.height > 1,
              let created = (ciContext ?? Self.sharedFallbackCIContext).createCGImage(ciImage, from: ciImage.extent) else { return nil }
        imageLock.withLock { if $0 == nil { $0 = created } }
        return created
    }

    private static let sharedFallbackCIContext: CIContext = {
        CIContext(options: [.useSoftwareRenderer: false, .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()])
    }()
}

public struct TargetCatalog: Sendable, Equatable {
    public let displays: [DisplayInfo]
    public let windows: [WindowInfo]
    public let activeTarget: ActiveTarget
    public let activeLogicalBounds: CGRect

    public init(displays: [DisplayInfo], windows: [WindowInfo], activeTarget: ActiveTarget, activeLogicalBounds: CGRect) {
        self.displays = displays; self.windows = windows; self.activeTarget = activeTarget; self.activeLogicalBounds = activeLogicalBounds
    }
}

public protocol CaptureSource: AnyObject, Sendable {
    var isMock: Bool { get }
    var onFrame: (@Sendable (CapturedFrame) -> Void)? { get set }
    var onAudio: (@Sendable (CMSampleBuffer) -> Void)? { get set }
    var onStreamInterrupted: (@Sendable (ActiveTarget, Error?) -> Void)? { get set }
    var onDiagnosticEvent: (@Sendable (String, String) -> Void)? { get set }

    func refreshTargets() async throws -> TargetCatalog
    func start(target: ActiveTarget?) async throws -> TargetCatalog
    func selectTarget(_ target: ActiveTarget) async throws -> TargetCatalog
    func stop() async
    func latestFrame() -> CapturedFrame?
    func syncLiveBounds(for target: ActiveTarget) -> CGRect?
    func focusWindowIfNeeded(for target: ActiveTarget) async
    func setShowsCursor(_ shows: Bool) async
    func setAudioEnabled(_ enabled: Bool) async
    func setExcludedWindowIDs(_ ids: Set<CGWindowID>) async
    func noteUserInput()
}

public extension CaptureSource {
    var onDiagnosticEvent: (@Sendable (String, String) -> Void)? { get { nil } set {} }
    func noteUserInput() {}
}

public protocol FrameEncoder: Sendable {
    func encodeViewportCrisp(frame: CapturedFrame, frameId: UInt32, viewport: ViewportRect, maxLongEdge: Int, minLongEdge: Int, pngByteBudget: Int, jpegFallbackQuality: Double, forced: Bool, preferQOILZFSE: Bool) -> Data?
    func encodeLosslessDirtyRectPatch(frame: CapturedFrame, frameId: UInt32, dirtyRect: CGRect, maxBytes: Int, preferQOILZFSE: Bool) -> Data?
}

public protocol InputHandler: AnyObject, Sendable {
    var isDryRun: Bool { get }
    func updateTargetBounds(_ bounds: CGRect)
    func moveMouse(nx: Double?, ny: Double?, dx: Double?, dy: Double?)
    func mouseDown(button: RemoteMouseButton, nx: Double?, ny: Double?)
    func mouseUp(button: RemoteMouseButton, nx: Double?, ny: Double?)
    func click(button: RemoteMouseButton, nx: Double?, ny: Double?, clickCount: Int)
    func scroll(dx: Double, dy: Double, nx: Double?, ny: Double?, phase: RemoteScrollPhase, momentumPhase: RemoteMomentumScrollPhase)
    func keyDown(code: String, modifiers: KeyModifiers)
    func keyUp(code: String, modifiers: KeyModifiers)
    func keyCombo(code: String, modifiers: KeyModifiers)
    func injectPrompt(text: String, submit: Bool, deleteCount: Int, onComplete: (@Sendable () -> Void)?)
    func typePassword(_ password: String, submit: Bool)
    func releaseAllInputs()
    func writeClipboard(_ text: String, paste: Bool) async
    func writeClipboardImage(_ pngData: Data, paste: Bool) async -> Bool
    func isInternalClipboardChangeCount(_ changeCount: Int) -> Bool
}

// MARK: - Server -> Client Wire Messages

public struct ServerCapabilities: Codable, Sendable, Equatable {
    public let codecs: [String]
    public let features: [String]

    public init(
        codecs: [String] = ["hevc", "h264", "jpeg", "png", "aac-adts"],
        features: [String] = [
            "e2eeV1_3", "hardwareHEVC", "virtualDisplay", "pipMode", "systemAudio", "privacyMode",
            "webcodecsH264", "dirtyRects", "decoupledCursor", "nativeScrollPhases", "viewportCrisp",
            "multiDisplay", "singleWindow", "windowAutoFocus", "windowFocusMode",
            "appSwitcher", "clipboardSync", "clipboardImage", "typePassword", "fileDrop", "fileFetch",
            "wolMacAddress", "promptInject", "inputFocus", "autoLockOnDisconnect", "cursorVisibility",
            "micForwarding", "hostActions", "keepAwake", "bonjour"
        ]
    ) {
        self.codecs = codecs; self.features = features
    }
}

public struct HelloPayload: Codable, Sendable {
    public let type: String?
    public let protocolVersion: Int
    public let hostName: String
    public let lanUrl: String?
    public let bonjourUrl: String?
    public let tsUrl: String?
    public let macAddress: String?
    public let tailscaleIP: String?
    public let tailscaleRelay: String
    public let tailscaleRelayRegion: String
    public let transport: String
    public let mockMode: Bool
    public let displays: [DisplayInfo]
    public let windows: [WindowInfo]
    public let activeTarget: ActiveTarget
    public let qualityMode: QualityMode
    public let permissions: PermissionsSnapshot
    public let capabilities: ServerCapabilities
    public let keepAwake: Bool
    public let audioEnabled: Bool?
    public let privacyModeEnabled: Bool?
    public let macNaturalScroll: Bool?
    public let macThreeFingerDrag: Bool?
    public let screenLocked: Bool?
    public let wireProtocol: String?
    public let autoLockOnDisconnect: Bool?
    public let micDriverInstalled: Bool?
    public let micEnabled: Bool?

    public init(
        protocolVersion: Int = JustRemoteProtocol.version, hostName: String,
        lanUrl: String?, bonjourUrl: String? = nil, tsUrl: String?, macAddress: String? = nil, tailscaleIP: String? = nil,
        tailscaleRelay: String, tailscaleRelayRegion: String, transport: String, mockMode: Bool,
        displays: [DisplayInfo], windows: [WindowInfo], activeTarget: ActiveTarget,
        qualityMode: QualityMode, permissions: PermissionsSnapshot, capabilities: ServerCapabilities = ServerCapabilities(),
        keepAwake: Bool = true, audioEnabled: Bool? = nil, privacyModeEnabled: Bool? = nil,
        macNaturalScroll: Bool? = nil, macThreeFingerDrag: Bool? = nil, screenLocked: Bool? = nil,
        wireProtocol: String? = nil, autoLockOnDisconnect: Bool? = nil,
        micDriverInstalled: Bool? = nil, micEnabled: Bool? = nil
    ) {
        self.type = "hello"; self.protocolVersion = protocolVersion; self.hostName = hostName
        self.lanUrl = lanUrl; self.bonjourUrl = bonjourUrl; self.tsUrl = tsUrl; self.macAddress = macAddress; self.tailscaleIP = tailscaleIP
        self.tailscaleRelay = tailscaleRelay; self.tailscaleRelayRegion = tailscaleRelayRegion; self.transport = transport; self.mockMode = mockMode
        self.displays = displays; self.windows = windows; self.activeTarget = activeTarget; self.qualityMode = qualityMode
        self.permissions = permissions; self.capabilities = capabilities; self.keepAwake = keepAwake
        self.audioEnabled = audioEnabled; self.privacyModeEnabled = privacyModeEnabled
        self.macNaturalScroll = macNaturalScroll; self.macThreeFingerDrag = macThreeFingerDrag
        self.screenLocked = screenLocked; self.wireProtocol = wireProtocol
        self.autoLockOnDisconnect = autoLockOnDisconnect; self.micDriverInstalled = micDriverInstalled; self.micEnabled = micEnabled
    }
}

public struct ScreenLockStateMessage: Codable, Sendable, Equatable {
    public var type = "screenLockState"
    public let locked: Bool
    public init(locked: Bool) { self.locked = locked }
}

public enum InputFocusTrigger: String, Codable, Sendable, Equatable { case click, poll }

public struct InputFocusMessage: Codable, Sendable, Equatable {
    public var type = "inputFocus"
    public let editable: Bool
    public let secure: Bool
    public let trigger: InputFocusTrigger
    public init(editable: Bool, secure: Bool, trigger: InputFocusTrigger) {
        self.editable = editable; self.secure = secure; self.trigger = trigger
    }
}

public struct TargetsUpdateMessage: Codable, Sendable {
    public var type = "targetsUpdate"
    public let displays: [DisplayInfo]
    public let windows: [WindowInfo]
    public let activeTarget: ActiveTarget
    public init(displays: [DisplayInfo], windows: [WindowInfo], activeTarget: ActiveTarget) {
        self.displays = displays; self.windows = windows; self.activeTarget = activeTarget
    }
}

public struct StatsMessage: Encodable, Sendable {
    public let type = "stats"
    public let fps: Double?
    public let rttMs: Int?
    public let bitrateKbps: Int?
    public let targetBitrateKbps: Int?
    public let lastFrameBytes: Int?
    public let lastCrispBytes: Int?
    public let droppedFrames: UInt64
    public let transport: String
    public let tailscaleRelay: String
    public let qualityMode: QualityMode
    public let keepAwake: Bool
    public let codec: String
    public let encodeMs: Double?
    public let crispMs: Double?
    public let wireProtocol: String?

    enum CodingKeys: String, CodingKey {
        case type, fps, rttMs, bitrateKbps, targetBitrateKbps, lastFrameBytes, lastCrispBytes, droppedFrames, transport, tailscaleRelay, qualityMode, keepAwake, codec, encodeMs, crispMs, wireProtocol
    }

    public init(fps: Double?, rttMs: Int?, bitrateKbps: Int?, targetBitrateKbps: Int? = nil, lastFrameBytes: Int?, lastCrispBytes: Int?, droppedFrames: UInt64, transport: String, tailscaleRelay: String, qualityMode: QualityMode, keepAwake: Bool, codec: String, encodeMs: Double?, crispMs: Double?, wireProtocol: String? = nil) {
        self.fps = fps; self.rttMs = rttMs; self.bitrateKbps = bitrateKbps; self.targetBitrateKbps = targetBitrateKbps
        self.lastFrameBytes = lastFrameBytes; self.lastCrispBytes = lastCrispBytes; self.droppedFrames = droppedFrames
        self.transport = transport; self.tailscaleRelay = tailscaleRelay; self.qualityMode = qualityMode
        self.keepAwake = keepAwake; self.codec = codec; self.encodeMs = encodeMs; self.crispMs = crispMs
        self.wireProtocol = wireProtocol
    }

    // Explicitly encode nil as JSON `null` per PROTOCOL.md Section 4.2.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type); try c.encode(fps, forKey: .fps); try c.encode(rttMs, forKey: .rttMs)
        try c.encode(bitrateKbps, forKey: .bitrateKbps); try c.encodeIfPresent(targetBitrateKbps, forKey: .targetBitrateKbps)
        try c.encode(lastFrameBytes, forKey: .lastFrameBytes)
        try c.encode(lastCrispBytes, forKey: .lastCrispBytes); try c.encode(droppedFrames, forKey: .droppedFrames)
        try c.encode(transport, forKey: .transport); try c.encode(tailscaleRelay, forKey: .tailscaleRelay)
        try c.encode(qualityMode, forKey: .qualityMode); try c.encode(keepAwake, forKey: .keepAwake)
        try c.encode(codec, forKey: .codec); try c.encode(encodeMs, forKey: .encodeMs)
        try c.encode(crispMs, forKey: .crispMs); try c.encodeIfPresent(wireProtocol, forKey: .wireProtocol)
    }
}

public struct CursorUpdateMessage: Codable, Sendable, Equatable {
    public var type = "cursor"
    public let x: Double
    public let y: Double
    public let shape: CursorShape
    public let visible: Bool
    public init(x: Double, y: Double, shape: CursorShape, visible: Bool = true) {
        self.x = x; self.y = y; self.shape = shape; self.visible = visible
    }
}

public struct PrivacyStateMessage: Codable, Sendable, Equatable {
    public var type = "privacyState"
    public let enabled: Bool
    public let reason: String
    public init(enabled: Bool, reason: String) { self.enabled = enabled; self.reason = reason }
}

public struct ClientHelloCapabilities: Codable, Sendable, Equatable {
    public let webcodecs: Bool
    public let hevc: Bool
    public let hevc444: Bool
    public let hevc42210: Bool
    public let crispQoiLzfse: Bool
    public let h264Profiles: [String]
    public let decoupledCursor: Bool
    public let dirtyRects: Bool

    public init(webcodecs: Bool = false, hevc: Bool = false, hevc444: Bool = false, hevc42210: Bool = false, crispQoiLzfse: Bool = false, h264Profiles: [String] = [], decoupledCursor: Bool = false, dirtyRects: Bool = false) {
        self.webcodecs = webcodecs; self.hevc = hevc; self.hevc444 = hevc444; self.hevc42210 = hevc42210
        self.crispQoiLzfse = crispQoiLzfse; self.h264Profiles = h264Profiles
        self.decoupledCursor = decoupledCursor; self.dirtyRects = dirtyRects
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        webcodecs = (try? c.decode(Bool.self, forKey: .webcodecs)) ?? false
        hevc = (try? c.decode(Bool.self, forKey: .hevc)) ?? false
        hevc444 = (try? c.decode(Bool.self, forKey: .hevc444)) ?? false
        hevc42210 = (try? c.decode(Bool.self, forKey: .hevc42210)) ?? false
        crispQoiLzfse = (try? c.decode(Bool.self, forKey: .crispQoiLzfse)) ?? false
        h264Profiles = (try? c.decode([String].self, forKey: .h264Profiles)) ?? []
        decoupledCursor = (try? c.decode(Bool.self, forKey: .decoupledCursor)) ?? false
        dirtyRects = (try? c.decode(Bool.self, forKey: .dirtyRects)) ?? false
    }
}

public struct PongMessage: Codable, Sendable {
    public var type = "pong"
    public let ts: Int64
    public let serverTs: Int64
    public init(ts: Int64, serverTs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) { self.ts = ts; self.serverTs = serverTs }
}

public struct PromptAckMessage: Codable, Sendable {
    public var type = "promptAck"
    public let ok: Bool; public let length: Int; public let submitted: Bool
    public init(ok: Bool, length: Int, submitted: Bool) { self.ok = ok; self.length = length; self.submitted = submitted }
}

public struct ClipboardAckMessage: Codable, Sendable {
    public var type = "clipboardAck"
    public let ok: Bool; public let length: Int
    public init(ok: Bool, length: Int) { self.ok = ok; self.length = length }
}

public struct ClipboardFileOfferMessage: Codable, Sendable, Equatable {
    public var type = "clipboardFileOffer"
    public let id: String; public let fileName: String; public let totalBytes: Int; public let ts: Int64
    public init(id: String, fileName: String, totalBytes: Int, ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        self.id = id; self.fileName = fileName; self.totalBytes = totalBytes; self.ts = ts
    }
}

public struct FileFetchChunkMessage: Codable, Sendable, Equatable {
    public var type = "fileFetchChunk"
    public let id: String; public let index: Int; public let totalChunks: Int; public let dataBase64: String
    public init(id: String, index: Int, totalChunks: Int, dataBase64: String) {
        self.id = id; self.index = index; self.totalChunks = totalChunks; self.dataBase64 = dataBase64
    }
}

public struct FileFetchResultMessage: Codable, Sendable, Equatable {
    public var type = "fileFetchResult"
    public let id: String; public let ok: Bool; public let message: String; public let sha256: String?
    public init(id: String, ok: Bool, message: String, sha256: String? = nil) {
        self.id = id; self.ok = ok; self.message = message; self.sha256 = sha256
    }
}

struct AppsUpdateMessage: Codable {
    private(set) var type = "appsUpdate"
    let apps: [SwitchableApp]
}

public struct SwitchableApp: Codable, Identifiable, Equatable, Sendable {
    public let id: Int32; public let name: String; public let icon: Data?
}

public struct ActionResultMessage: Codable, Sendable {
    public var type = "actionResult"
    public let name: String; public let ok: Bool; public let message: String; public let keepAwake: Bool
    public let audioEnabled: Bool?; public let privacyModeEnabled: Bool?
    public let autoLockOnDisconnect: Bool?; public let micDriverInstalled: Bool?; public let micEnabled: Bool?

    public init(name: String, ok: Bool, message: String, keepAwake: Bool, audioEnabled: Bool? = nil, privacyModeEnabled: Bool? = nil, autoLockOnDisconnect: Bool? = nil, micDriverInstalled: Bool? = nil, micEnabled: Bool? = nil) {
        self.name = name; self.ok = ok; self.message = message; self.keepAwake = keepAwake
        self.audioEnabled = audioEnabled; self.privacyModeEnabled = privacyModeEnabled
        self.autoLockOnDisconnect = autoLockOnDisconnect; self.micDriverInstalled = micDriverInstalled; self.micEnabled = micEnabled
    }
}

public struct ErrorMessage: Codable, Sendable {
    public var type = "error"
    public let code: String; public let message: String
    public init(code: String, message: String) { self.code = code; self.message = message }
}

public struct FileDropResultMessage: Codable, Sendable, Equatable {
    public var type = "fileDropResult"
    public let id: String; public let ok: Bool; public let savedName: String?; public let message: String
    public init(id: String, ok: Bool, savedName: String? = nil, message: String = "") {
        self.id = id; self.ok = ok; self.savedName = savedName; self.message = message
    }
}

// MARK: - Client -> Server Wire Messages

public enum ClientControlMessage: Sendable, Equatable {
    case clientHello(ClientHelloCapabilities)
    case ack(frameId: UInt32, frameType: UInt8?, receivedAt: Int64?, decodeMs: Double?, recvTimeUs: UInt64? = nil)
    case ping(ts: Int64)
    case viewport(ViewportRect)
    case mouseMove(x: Double, y: Double)
    case mouseDown(x: Double, y: Double, button: RemoteMouseButton)
    case mouseUp(x: Double, y: Double, button: RemoteMouseButton)
    case click(x: Double, y: Double, button: RemoteMouseButton, clickCount: Int)
    case rightClick(x: Double, y: Double)
    case scroll(x: Double, y: Double, dx: Double, dy: Double, phase: RemoteScrollPhase, momentumPhase: RemoteMomentumScrollPhase)
    case keyDown(key: String?, code: String?, modifiers: [String])
    case keyUp(key: String?, code: String?, modifiers: [String])
    case keyCombo(key: String?, code: String?, modifiers: [String])
    case promptInject(text: String, submit: Bool, deleteCount: Int)
    case typePassword(password: String, submit: Bool)
    case selectTarget(ActiveTarget)
    case setQuality(QualityMode)
    case requestCrisp(viewport: ViewportRect?)
    case clipboardSet(text: String, paste: Bool)
    case clipboardImageSet(dataBase64: String, paste: Bool)
    case fileDropStart(id: String, fileName: String, totalBytes: Int)
    case fileDropChunk(id: String, index: Int, dataBase64: String)
    case fileDropFinish(id: String, revealInFinder: Bool, sha256: String?)
    case fileFetchRequest(id: String)
    case action(name: String, params: [String: String])

    private struct RawEnvelope: Decodable {
        let type: String
        let capabilities: ClientHelloCapabilities?
        let frameId: Int?; let frameType: Int?; let receivedAt: Int64?; let decodeMs: Double?; let recvTimeUs: Int64?
        let ts: Int64?
        let x: Double?; let y: Double?; let w: Double?; let h: Double?
        let cssW: Double?; let cssH: Double?; let dpr: Double?; let zoom: Double?
        let dx: Double?; let dy: Double?; let button: String?; let clickCount: Int?
        let phase: String?; let momentumPhase: String?
        let key: String?; let code: String?; let modifiers: [String]?
        let text: String?; let submit: Bool?; let deleteCount: Int?; let password: String?
        let target: ActiveTarget?; let targetType: CaptureTargetType?; let id: StringOrUInt32?
        let mode: QualityMode?; let viewport: ViewportRect?
        let paste: Bool?; let dataBase64: String?
        let fileName: String?; let totalBytes: Int?; let index: Int?; let revealInFinder: Bool?; let sha256: String?
        let name: String?; let params: [String: ParamValue]?

        var flatViewport: ViewportRect? {
            guard let x, let y, let w, let h else { return nil }
            return ViewportRect(x: x, y: y, w: w, h: h, cssW: cssW, cssH: cssH, dpr: dpr, zoom: zoom).clamped()
        }
        var parsedButton: RemoteMouseButton { button.flatMap { RemoteMouseButton(rawValue: $0.lowercased()) } ?? .left }
    }

    private enum StringOrUInt32: Decodable {
        case string(String), uint32(UInt32)
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { self = .string(s) }
            else if let u = try? c.decode(UInt32.self) { self = .uint32(u) }
            else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Expected String or UInt32") }
        }
        var stringValue: String? { if case .string(let s) = self { return s }; return nil }
        var uint32Value: UInt32? { if case .uint32(let u) = self { return u }; return nil }
    }

    private enum ParamValue: Decodable {
        case string(String)
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { self = .string(s) }
            else if let b = try? c.decode(Bool.self) { self = .string(b ? "true" : "false") }
            else if let i = try? c.decode(Int64.self) { self = .string("\(i)") }
            else if let d = try? c.decode(Double.self) { self = .string("\(d)") }
            else { self = .string("") }
        }
        var raw: String { if case .string(let s) = self { return s }; return "" }
    }

    public static func parse(jsonText: String) -> ClientControlMessage? {
        guard let data = jsonText.data(using: .utf8),
              let env = try? JSONDecoder().decode(RawEnvelope.self, from: data) else { return nil }

        switch env.type {
        case "clientHello":
            let caps = env.capabilities ?? (try? JSONDecoder().decode(ClientHelloCapabilities.self, from: data)) ?? ClientHelloCapabilities()
            return .clientHello(caps)
        case "ack":
            guard let fid = env.frameId, fid >= 0 else { return nil }
            let recvUs = env.recvTimeUs.flatMap { $0 > 0 ? UInt64($0) : nil }
            return .ack(frameId: UInt32(clamping: fid), frameType: env.frameType.map { UInt8(clamping: $0) }, receivedAt: env.receivedAt, decodeMs: env.decodeMs, recvTimeUs: recvUs)
        case "ping":
            return .ping(ts: env.ts ?? Int64(Date().timeIntervalSince1970 * 1000))
        case "viewport":
            return env.flatViewport.map(Self.viewport)
        case "mouseMove":
            guard let x = env.x, let y = env.y else { return nil }
            return .mouseMove(x: x, y: y)
        case "mouseDown":
            guard let x = env.x, let y = env.y else { return nil }
            return .mouseDown(x: x, y: y, button: env.parsedButton)
        case "mouseUp":
            guard let x = env.x, let y = env.y else { return nil }
            return .mouseUp(x: x, y: y, button: env.parsedButton)
        case "click":
            guard let x = env.x, let y = env.y else { return nil }
            return .click(x: x, y: y, button: env.parsedButton, clickCount: env.clickCount ?? 1)
        case "rightClick":
            guard let x = env.x, let y = env.y else { return nil }
            return .rightClick(x: x, y: y)
        case "scroll":
            return .scroll(
                x: env.x ?? 0.5, y: env.y ?? 0.5, dx: env.dx ?? 0, dy: env.dy ?? 0,
                phase: env.phase.flatMap(RemoteScrollPhase.init(rawValue:)) ?? .none,
                momentumPhase: env.momentumPhase.flatMap(RemoteMomentumScrollPhase.init(rawValue:)) ?? .none
            )
        case "keyDown": return .keyDown(key: env.key, code: env.code, modifiers: env.modifiers ?? [])
        case "keyUp": return .keyUp(key: env.key, code: env.code, modifiers: env.modifiers ?? [])
        case "keyCombo": return .keyCombo(key: env.key, code: env.code, modifiers: env.modifiers ?? [])
        case "promptInject":
            let deletes = max(0, min(512, env.deleteCount ?? 0))
            guard let text = env.text ?? (deletes > 0 ? "" : nil) else { return nil }
            return .promptInject(text: text, submit: env.submit ?? false, deleteCount: deletes)
        case "typePassword":
            guard let password = env.password else { return nil }
            return .typePassword(password: password, submit: env.submit ?? false)
        case "selectTarget":
            if let t = env.target { return .selectTarget(t) }
            if let tt = env.targetType, let id = env.id?.uint32Value { return .selectTarget(ActiveTarget(type: tt, id: id)) }
            return nil
        case "setQuality":
            return env.mode.map(Self.setQuality)
        case "requestCrisp":
            return .requestCrisp(viewport: env.viewport?.clamped() ?? env.flatViewport)
        case "clipboardSet":
            guard let text = env.text else { return nil }
            return .clipboardSet(text: text, paste: env.paste ?? false)
        case "clipboardImageSet":
            guard let b64 = env.dataBase64 else { return nil }
            return .clipboardImageSet(dataBase64: b64, paste: env.paste ?? false)
        case "fileDropStart":
            guard let id = env.id?.stringValue, let name = env.fileName else { return nil }
            return .fileDropStart(id: id, fileName: name, totalBytes: env.totalBytes ?? 0)
        case "fileDropChunk":
            guard let id = env.id?.stringValue, let idx = env.index, let b64 = env.dataBase64 else { return nil }
            return .fileDropChunk(id: id, index: idx, dataBase64: b64)
        case "fileDropFinish":
            guard let id = env.id?.stringValue else { return nil }
            return .fileDropFinish(id: id, revealInFinder: env.revealInFinder ?? false, sha256: env.sha256)
        case "fileFetchRequest":
            guard let id = env.id?.stringValue, !id.isEmpty else { return nil }
            return .fileFetchRequest(id: id)
        case "action":
            guard let name = env.name else { return nil }
            return .action(name: name, params: env.params?.mapValues(\.raw) ?? [:])
        default:
            return nil
        }
    }
}
