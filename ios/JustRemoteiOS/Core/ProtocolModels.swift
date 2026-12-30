import CoreGraphics
import Foundation

// MARK: - Protocol Constants

public enum JustRemoteProtocol {
    public static let version: Int = 1
    public static let binaryHeaderSize: Int = 32
    public static let magicByte0: UInt8 = 0x4A // "J"
    public static let magicByte1: UInt8 = 0x52 // "R"
    public static let bonjourServiceType: String = "_justremote._tcp"
    public static let urlScheme: String = "justremote"
    public static let defaultPort: UInt16 = 9876
    public static let maxFileTransferBytes: Int = 50 * 1024 * 1024
    public static let fileTransferChunkBytes: Int = 512 * 1024
    public static let maxClipboardImageBytes: Int = 6 * 1024 * 1024

    public static func clamp01(_ value: Double) -> Double { min(max(value, 0.0), 1.0) }

    public static func minLegibleBitrateBps(width: Int, height: Int) -> Int {
        min(2_500_000, max(400_000, Int((Double(max(1, width * height)) * 0.80).rounded())))
    }
}

// MARK: - Transport & Domain Models

public enum TransportRoute: String, Codable, Sendable, Equatable, CaseIterable {
    case lan, bonjour, tailscale

    public var displayName: String {
        switch self {
        case .lan: return L10n.tr("局域网直连", "LAN Direct")
        case .bonjour: return L10n.tr("Bonjour 直连", "Bonjour Direct")
        case .tailscale: return "Tailscale"
        }
    }

    public var wireTransportHint: String { self == .tailscale ? "tailscale" : "lan" }
}

public struct DisplayInfo: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: UInt32
    public let name: String
    public let width, height, logicalWidth, logicalHeight, originX, originY: Int
    public let scale: Double
    public let isMain: Bool
}

public struct WindowInfo: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: UInt32
    public let title, appName, bundleId: String
    public let displayId: UInt32
    public let width, height: Int
}

public enum CaptureTargetType: String, Codable, Sendable, Equatable, Hashable { case display, window }

public struct ActiveTarget: Codable, Sendable, Equatable, Hashable {
    public let type: CaptureTargetType
    public let id: UInt32
}

public enum QualityMode: String, Codable, Sendable, Equatable, CaseIterable {
    case auto, crisp
    public var displayName: String { self == .auto ? L10n.tr("自动清晰", "Auto") : L10n.tr("极清优先", "Crisp") }
}

public struct PermissionsSnapshot: Codable, Sendable, Equatable {
    public let screenRecording: Bool
    public let accessibility: Bool
    public var allGranted: Bool { screenRecording && accessibility }
}

public struct ViewportRect: Codable, Sendable, Equatable {
    public var x: Double = 0, y: Double = 0, w: Double = 1, h: Double = 1
    public var cssW: Double?, cssH: Double?, dpr: Double?, zoom: Double?
    public static let full = ViewportRect(x: 0, y: 0, w: 1, h: 1)

    public func clamped() -> ViewportRect {
        let cx = min(max(x, 0.0), 0.999), cy = min(max(y, 0.0), 0.999)
        return ViewportRect(x: cx, y: cy, w: min(max(w, 0.001), 1.0 - cx), h: min(max(h, 0.001), 1.0 - cy),
                            cssW: cssW, cssH: cssH, dpr: dpr, zoom: zoom)
    }
}

public enum RemoteMouseButton: String, Codable, Sendable, Equatable { case left, right, middle }
public enum RemoteScrollPhase: String, Codable, Sendable, Equatable { case none, mayBegin, began, changed, ended, cancelled }
public enum RemoteMomentumScrollPhase: String, Codable, Sendable, Equatable { case none, begin, `continue`, end }
public enum CursorShape: String, Codable, Sendable, Equatable { case arrow, ibeam, pointer, crosshair, resizeEW, resizeNS, grab, grabbing }

public enum HostAction: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case wakeDisplay, refreshTargets, activateApp, setKeepAwake
    case missionControl, appExpose, spaceLeft, spaceRight, showDesktop, launchpad
    case zoomIn, zoomOut, lockScreen, requestKeyframe
    case setVirtualDisplay, setAudio, setPrivacyMode, setPiPMode
    case setWindowFocusMode, getDiagnostics, setAutoLockOnDisconnect, setCursorVisible, setMic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .wakeDisplay: return L10n.tr("唤醒屏幕", "Wake Display")
        case .activateApp: return L10n.tr("切换应用", "Switch App")
        case .refreshTargets: return L10n.tr("刷新窗口", "Refresh Windows")
        case .setKeepAwake: return L10n.tr("保持唤醒", "Keep Awake")
        case .missionControl: return L10n.tr("调度中心", "Mission Control")
        case .appExpose: return L10n.tr("应用窗口", "App Exposé")
        case .spaceLeft: return L10n.tr("左侧桌面", "Left Space")
        case .spaceRight: return L10n.tr("右侧桌面", "Right Space")
        case .showDesktop: return L10n.tr("显示桌面", "Show Desktop")
        case .launchpad: return L10n.tr("启动台", "Launchpad")
        case .zoomIn: return L10n.tr("放大", "Zoom In")
        case .zoomOut: return L10n.tr("缩小", "Zoom Out")
        case .lockScreen: return L10n.tr("锁定屏幕", "Lock Screen")
        case .requestKeyframe: return L10n.tr("刷新关键帧", "Refresh Frame")
        case .setVirtualDisplay: return L10n.tr("自适应虚拟屏", "Virtual Display")
        case .setAudio: return L10n.tr("声音转发", "Audio")
        case .setPrivacyMode: return L10n.tr("隐私模式", "Privacy Mode")
        case .setPiPMode: return L10n.tr("画中画", "Picture in Picture")
        case .setWindowFocusMode: return L10n.tr("单窗专注", "Window Focus")
        case .getDiagnostics: return L10n.tr("诊断日志", "Diagnostics")
        case .setAutoLockOnDisconnect: return L10n.tr("断线自动锁屏", "Auto-Lock on Disconnect")
        case .setCursorVisible: return L10n.tr("远程光标", "Remote Cursor")
        case .setMic: return L10n.tr("手机麦克风", "Phone Mic")
        }
    }
}

// MARK: - Binary 32-Byte Big-Endian Frame Format

public enum BinaryFrameType: UInt8, Sendable, Equatable {
    case crispTile = 2, h264Video = 3, dirtyRectPatch = 4, audioFrame = 5, clipboardImage = 6, micAudio = 7
}

public enum BinaryFrameEncoding: UInt8, Sendable, Equatable {
    case jpeg = 1, png = 2, h264AnnexB = 4, hevcAnnexB = 5, aacADTS = 6, qoiLzfse = 7, pcmS16LE = 8
}

public struct BinaryFrameHeader: Sendable, Equatable {
    public var version: UInt8 = UInt8(JustRemoteProtocol.version)
    public let frameType: BinaryFrameType
    public let encoding: BinaryFrameEncoding
    public var flags: UInt8 = 0
    public let frameId: UInt32
    public let displayW, displayH, tileX, tileY, tileW, tileH: UInt16
    public let timestampMs: UInt64

    public var isKeyframe: Bool { frameType == .h264Video && (flags & 0x01) != 0 }
    public var isForcedCrisp: Bool { frameType != .h264Video && (flags & 0x02) != 0 }

    public var normalizedTileRect: CGRect {
        guard displayW > 0, displayH > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return CGRect(x: Double(tileX) / Double(displayW), y: Double(tileY) / Double(displayH),
                      width: Double(tileW) / Double(displayW), height: Double(tileH) / Double(displayH))
    }
}

public struct ParsedBinaryFrame: Sendable, Equatable {
    public let header: BinaryFrameHeader
    public let payload: Data
}

public enum BinaryFrameParser {
    private static func readBE<T: FixedWidthInteger>(_ ptr: UnsafePointer<UInt8>, _ offset: Int) -> T {
        var v: T = 0
        for i in 0..<MemoryLayout<T>.size { v = (v << 8) | T(ptr[offset + i]) }
        return v
    }

    private static func appendBE<T: FixedWidthInteger>(_ value: T, to out: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { out.append(contentsOf: $0) }
    }

    public static func parse(_ data: Data) -> ParsedBinaryFrame? {
        guard data.count > JustRemoteProtocol.binaryHeaderSize else { return nil }
        let header: BinaryFrameHeader? = data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                  ptr[0] == JustRemoteProtocol.magicByte0, ptr[1] == JustRemoteProtocol.magicByte1,
                  ptr[2] == UInt8(JustRemoteProtocol.version),
                  let frameType = BinaryFrameType(rawValue: ptr[3]),
                  let encoding = BinaryFrameEncoding(rawValue: ptr[4]) else { return nil }

            let displayW: UInt16 = readBE(ptr, 12), displayH: UInt16 = readBE(ptr, 14)
            let tileX: UInt16 = readBE(ptr, 16), tileY: UInt16 = readBE(ptr, 18)
            let tileW: UInt16 = readBE(ptr, 20), tileH: UInt16 = readBE(ptr, 22)
            let nonSpatial = frameType == .audioFrame || frameType == .clipboardImage || frameType == .micAudio
            guard displayW > 0, displayH > 0,
                  nonSpatial || (tileW > 0 && tileH > 0 && Int(tileX) + Int(tileW) <= Int(displayW) && Int(tileY) + Int(tileH) <= Int(displayH)) else { return nil }
            return BinaryFrameHeader(
                version: ptr[2], frameType: frameType, encoding: encoding, flags: ptr[5],
                frameId: readBE(ptr, 8), displayW: displayW, displayH: displayH,
                tileX: tileX, tileY: tileY, tileW: tileW, tileH: tileH, timestampMs: readBE(ptr, 24)
            )
        }
        guard let header else { return nil }
        return ParsedBinaryFrame(header: header, payload: data[data.index(data.startIndex, offsetBy: JustRemoteProtocol.binaryHeaderSize)...])
    }

    public static func encode(header: BinaryFrameHeader, payload: Data) -> Data {
        var out = Data(capacity: JustRemoteProtocol.binaryHeaderSize + payload.count)
        out.append(contentsOf: [JustRemoteProtocol.magicByte0, JustRemoteProtocol.magicByte1,
                                header.version, header.frameType.rawValue, header.encoding.rawValue, header.flags, 0, 0])
        appendBE(header.frameId, to: &out); appendBE(header.displayW, to: &out); appendBE(header.displayH, to: &out)
        appendBE(header.tileX, to: &out); appendBE(header.tileY, to: &out); appendBE(header.tileW, to: &out)
        appendBE(header.tileH, to: &out); appendBE(header.timestampMs, to: &out)
        out.append(payload)
        return out
    }
}

// MARK: - HTTP & Server -> Client JSON Control Messages

public struct PingAPIResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let app, version, hostName, quicCertSHA256: String?
    public let protocolVersion: Int?
    public let ts: Int64?
    public let quicPort: UInt16?
}

public struct ServerCapabilities: Codable, Sendable, Equatable {
    public var codecs: [String] = []
    public var features: [String] = []
}

public struct HelloMessage: Codable, Sendable, Equatable {
    public let type: String?
    public let protocolVersion: Int
    public let hostName, tailscaleRelay, tailscaleRelayRegion, transport: String
    public let lanUrl, bonjourUrl, tsUrl, macAddress, tailscaleIP, wireProtocol: String?
    public let mockMode: Bool
    public let displays: [DisplayInfo]
    public let windows: [WindowInfo]
    public let activeTarget: ActiveTarget
    public let qualityMode: QualityMode
    public let permissions: PermissionsSnapshot
    public let capabilities: ServerCapabilities?
    public let keepAwake, macNaturalScroll, macThreeFingerDrag, audioEnabled, privacyModeEnabled: Bool?
    public let screenLocked, autoLockOnDisconnect, micDriverInstalled, micEnabled: Bool?
}

public struct TargetsUpdateMessage: Codable, Sendable, Equatable {
    public let type: String
    public let displays: [DisplayInfo]
    public let windows: [WindowInfo]
    public let activeTarget: ActiveTarget
}

public struct StatsMessage: Codable, Sendable, Equatable {
    public let type: String
    public let fps: Double?
    public let rttMs, bitrateKbps, targetBitrateKbps, lastFrameBytes, lastCrispBytes: Int?
    public let droppedFrames: UInt64
    public let transport: String
    public let wireProtocol: String?
    public let tailscaleRelay: String
    public let qualityMode: QualityMode
    public let keepAwake: Bool?
    public let codec: String?
    public let encodeMs, crispMs: Double?

    public init(
        type: String, fps: Double?, rttMs: Int?, bitrateKbps: Int?, targetBitrateKbps: Int? = nil,
        lastFrameBytes: Int?, lastCrispBytes: Int?, droppedFrames: UInt64, transport: String,
        wireProtocol: String?, tailscaleRelay: String, qualityMode: QualityMode, keepAwake: Bool?,
        codec: String?, encodeMs: Double?, crispMs: Double?
    ) {
        self.type = type; self.fps = fps; self.rttMs = rttMs; self.bitrateKbps = bitrateKbps
        self.targetBitrateKbps = targetBitrateKbps; self.lastFrameBytes = lastFrameBytes
        self.lastCrispBytes = lastCrispBytes; self.droppedFrames = droppedFrames
        self.transport = transport; self.wireProtocol = wireProtocol
        self.tailscaleRelay = tailscaleRelay; self.qualityMode = qualityMode
        self.keepAwake = keepAwake; self.codec = codec; self.encodeMs = encodeMs; self.crispMs = crispMs
    }
}

public struct CursorMessage: Codable, Sendable, Equatable {
    public let type: String
    public let x, y: Double
    public let shape: CursorShape
    public let visible: Bool
}

public struct PongMessage: Codable, Sendable, Equatable { public let type: String; public let ts, serverTs: Int64 }
public struct PromptAckMessage: Codable, Sendable, Equatable { public let type: String; public let ok, submitted: Bool; public let length: Int }
public struct ClipboardAckMessage: Codable, Sendable, Equatable { public let type: String; public let ok: Bool; public let length: Int }
public struct AppsUpdateMessage: Decodable, Sendable, Equatable { public let apps: [SwitchableApp] }
public struct SwitchableApp: Codable, Identifiable, Equatable, Sendable { public let id: Int32; public let name: String; public let icon: Data? }

public struct ActionResultMessage: Codable, Sendable, Equatable {
    public let type, name, message: String
    public let ok: Bool
    public let keepAwake, audioEnabled, privacyModeEnabled, autoLockOnDisconnect, micDriverInstalled, micEnabled: Bool?
}

public struct PrivacyStateMessage: Codable, Sendable, Equatable { public let type: String; public let enabled: Bool; public let reason: String? }
public struct ScreenLockStateMessage: Codable, Sendable, Equatable { public var type = "screenLockState"; public let locked: Bool }
public struct InputFocusMessage: Codable, Sendable, Equatable { public var type = "inputFocus"; public let editable, secure: Bool; public let trigger: String }
public struct FileDropResultMessage: Codable, Sendable, Equatable { public let type, id, message: String; public let ok: Bool; public let savedName: String? }
public struct ClipboardFileOfferMessage: Codable, Sendable, Equatable, Identifiable {
    public var type = "clipboardFileOffer"; public let id, fileName: String; public let totalBytes: Int; public var ts: Int64?
}
public struct FileFetchChunkMessage: Codable, Sendable, Equatable { public let type, id: String; public let index, totalChunks: Int; public let dataBase64: String }
public struct FileFetchResultMessage: Codable, Sendable, Equatable {
    public var type = "fileFetchResult"; public let id: String; public let ok: Bool; public let message: String; public var sha256: String?
}
public struct ServerErrorMessage: Codable, Sendable, Equatable { public let type, code, message: String }

public enum ServerMessage: Sendable, Equatable {
    case authChallenge(AuthChallengeMessage), authOk(AuthOkMessage), hello(HelloMessage)
    case targetsUpdate(TargetsUpdateMessage), stats(StatsMessage), cursor(CursorMessage), pong(PongMessage)
    case promptAck(PromptAckMessage), clipboardAck(ClipboardAckMessage), appsUpdate(AppsUpdateMessage)
    case actionResult(ActionResultMessage), privacyState(PrivacyStateMessage), screenLockState(ScreenLockStateMessage)
    case inputFocus(InputFocusMessage), fileDropResult(FileDropResultMessage), clipboardFileOffer(ClipboardFileOfferMessage)
    case fileFetchChunk(FileFetchChunkMessage), fileFetchResult(FileFetchResultMessage), error(ServerErrorMessage)
    case unknown(String)

    public static func decode(from text: String) -> ServerMessage? { text.data(using: .utf8).flatMap(decode(from:)) }

    public static func decode(from data: Data) -> ServerMessage? {
        struct TypeOnly: Decodable { let type: String }
        let dec = JSONDecoder()
        guard let kind = (try? dec.decode(TypeOnly.self, from: data))?.type else { return nil }
        func d<T: Decodable>(_ t: T.Type, _ wrap: (T) -> ServerMessage) -> ServerMessage? { (try? dec.decode(t, from: data)).map(wrap) }
        switch kind {
        case "authChallenge": return d(AuthChallengeMessage.self, ServerMessage.authChallenge)
        case "authOk": return d(AuthOkMessage.self, ServerMessage.authOk)
        case "hello": return d(HelloMessage.self, ServerMessage.hello)
        case "targetsUpdate": return d(TargetsUpdateMessage.self, ServerMessage.targetsUpdate)
        case "stats": return d(StatsMessage.self, ServerMessage.stats)
        case "cursor": return d(CursorMessage.self, ServerMessage.cursor)
        case "pong": return d(PongMessage.self, ServerMessage.pong)
        case "promptAck": return d(PromptAckMessage.self, ServerMessage.promptAck)
        case "clipboardAck": return d(ClipboardAckMessage.self, ServerMessage.clipboardAck)
        case "appsUpdate": return d(AppsUpdateMessage.self, ServerMessage.appsUpdate)
        case "actionResult": return d(ActionResultMessage.self, ServerMessage.actionResult)
        case "privacyState": return d(PrivacyStateMessage.self, ServerMessage.privacyState)
        case "screenLockState": return d(ScreenLockStateMessage.self, ServerMessage.screenLockState)
        case "inputFocus": return d(InputFocusMessage.self, ServerMessage.inputFocus)
        case "fileDropResult": return d(FileDropResultMessage.self, ServerMessage.fileDropResult)
        case "clipboardFileOffer": return d(ClipboardFileOfferMessage.self, ServerMessage.clipboardFileOffer)
        case "fileFetchChunk": return d(FileFetchChunkMessage.self, ServerMessage.fileFetchChunk)
        case "fileFetchResult": return d(FileFetchResultMessage.self, ServerMessage.fileFetchResult)
        case "error": return d(ServerErrorMessage.self, ServerMessage.error)
        default: return .unknown(kind)
        }
    }
}

// MARK: - Client -> Server JSON Control Messages

public struct ClientHelloCapabilitiesPayload: Encodable, Sendable {
    public var webcodecs = true, hevc = true, hevc444 = false, hevc42210 = false, crispQoiLzfse = true
    public var h264Profiles = ["avc1.640032", "avc1.640028"]
    public var decoupledCursor = true, dirtyRects = true
}

public enum ClientMessageEncoder {
    private static let encoder = JSONEncoder()
    public static func encodeJSON<T: Encodable>(_ message: T) -> String? {
        (try? encoder.encode(message)).flatMap { String(data: $0, encoding: .utf8) }
    }

    public struct ClientHelloMessage: Encodable, Sendable {
        public let type = "clientHello"; public let protocolVersion = JustRemoteProtocol.version
        public var capabilities = ClientHelloCapabilitiesPayload()
    }
    public struct AckMessage: Encodable, Sendable {
        public let type = "ack"; public let frameId: UInt32; public let frameType: UInt8
        public let receivedAt: Int64; public let decodeMs: Double?; public var recvTimeUs: UInt64?
    }
    public struct PingMessage: Encodable, Sendable { public let type = "ping"; public var ts = Int64(Date().timeIntervalSince1970 * 1000) }
    public struct ViewportMessage: Encodable, Sendable {
        public let type = "viewport"; public let x, y, w, h: Double; public let cssW, cssH, dpr, zoom: Double?
        public init(rect: ViewportRect) {
            let c = rect.clamped()
            x = c.x; y = c.y; w = c.w; h = c.h; cssW = c.cssW; cssH = c.cssH; dpr = c.dpr; zoom = c.zoom
        }
    }
    public struct MouseMoveMessage: Encodable, Sendable { public let type = "mouseMove"; public let x, y: Double }
    public struct MouseButtonMessage: Encodable, Sendable { public let type: String; public let x, y: Double; public let button: RemoteMouseButton }
    public struct ClickMessage: Encodable, Sendable { public let type = "click"; public let x, y: Double; public let button: RemoteMouseButton; public let clickCount: Int }
    public struct RightClickMessage: Encodable, Sendable { public let type = "rightClick"; public let x, y: Double }
    public struct ScrollMessage: Encodable, Sendable {
        public let type = "scroll"; public let x, y, dx, dy: Double
        public let phase: RemoteScrollPhase; public let momentumPhase: RemoteMomentumScrollPhase
    }
    public struct KeyMessage: Encodable, Sendable { public let type, key, code: String; public let modifiers: [String] }
    public struct PromptInjectMessage: Encodable, Sendable { public let type = "promptInject"; public let text: String; public let submit: Bool; public var deleteCount: Int? }
    public struct TypePasswordMessage: Encodable, Sendable { public let type = "typePassword"; public let password: String; public var submit = true }
    public struct SelectTargetMessage: Encodable, Sendable { public let type = "selectTarget"; public let target: ActiveTarget }
    public struct RequestCrispMessage: Encodable, Sendable { public let type = "requestCrisp"; public let viewport: ViewportRect? }
    public struct ClipboardSetMessage: Encodable, Sendable { public let type = "clipboardSet"; public let text: String; public var paste = true }
    public struct ClipboardImageSetMessage: Encodable, Sendable { public let type = "clipboardImageSet"; public let dataBase64: String; public var paste = true }
    public struct FileDropStartMessage: Encodable, Sendable { public let type = "fileDropStart"; public let id, fileName: String; public let totalBytes: Int }
    public struct FileDropChunkMessage: Encodable, Sendable { public let type = "fileDropChunk"; public let id: String; public let index: Int; public let dataBase64: String }
    public struct FileDropFinishMessage: Encodable, Sendable { public let type = "fileDropFinish"; public let id: String; public var revealInFinder = false; public var sha256: String? }
    public struct FileFetchRequestMessage: Encodable, Sendable { public let type = "fileFetchRequest"; public let id: String }
    public struct ActionMessage: Encodable, Sendable { public let type = "action"; public let name: String; public let params: [String: String] }
}
