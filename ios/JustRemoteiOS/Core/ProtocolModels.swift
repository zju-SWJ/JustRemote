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
}

// MARK: - Transport & Domain Models

public enum TransportRoute: String, Codable, Sendable, Equatable, CaseIterable {
    case lan
    case bonjour
    case tailscale

    public var displayName: String {
        switch self {
        case .lan: return L10n.tr("局域网直连", "LAN Direct")
        case .bonjour: return L10n.tr("Bonjour 直连", "Bonjour Direct")
        case .tailscale: return "Tailscale"
        }
    }

    public var wireTransportHint: String {
        switch self {
        case .lan, .bonjour: return "lan"
        case .tailscale: return "tailscale"
        }
    }
}

public struct DisplayInfo: Codable, Sendable, Equatable, Identifiable, Hashable {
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

    public init(
        id: UInt32,
        name: String,
        width: Int,
        height: Int,
        logicalWidth: Int,
        logicalHeight: Int,
        scale: Double,
        isMain: Bool,
        originX: Int,
        originY: Int
    ) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.scale = scale
        self.isMain = isMain
        self.originX = originX
        self.originY = originY
    }
}

public struct WindowInfo: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: UInt32
    public let title: String
    public let appName: String
    public let bundleId: String
    public let displayId: UInt32
    public let width: Int
    public let height: Int

    public init(
        id: UInt32,
        title: String,
        appName: String,
        bundleId: String,
        displayId: UInt32,
        width: Int,
        height: Int
    ) {
        self.id = id
        self.title = title
        self.appName = appName
        self.bundleId = bundleId
        self.displayId = displayId
        self.width = width
        self.height = height
    }
}

public enum CaptureTargetType: String, Codable, Sendable, Equatable, Hashable {
    case display
    case window
}

public struct ActiveTarget: Codable, Sendable, Equatable, Hashable {
    public let type: CaptureTargetType
    public let id: UInt32

    public init(type: CaptureTargetType, id: UInt32) {
        self.type = type
        self.id = id
    }
}

public enum QualityMode: String, Codable, Sendable, Equatable, CaseIterable {
    case auto
    case crisp

    public var displayName: String {
        switch self {
        case .auto: return L10n.tr("自动清晰", "Auto")
        case .crisp: return L10n.tr("极清优先", "Crisp")
        }
    }
}

public struct PermissionsSnapshot: Codable, Sendable, Equatable {
    public let screenRecording: Bool
    public let accessibility: Bool

    public init(screenRecording: Bool, accessibility: Bool) {
        self.screenRecording = screenRecording
        self.accessibility = accessibility
    }

    public var allGranted: Bool {
        screenRecording && accessibility
    }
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

    public init(
        x: Double = 0,
        y: Double = 0,
        w: Double = 1,
        h: Double = 1,
        cssW: Double? = nil,
        cssH: Double? = nil,
        dpr: Double? = nil,
        zoom: Double? = nil
    ) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.cssW = cssW
        self.cssH = cssH
        self.dpr = dpr
        self.zoom = zoom
    }

    public static let full = ViewportRect(x: 0, y: 0, w: 1, h: 1)

    public func clamped() -> ViewportRect {
        let cx = min(max(x, 0.0), 0.999)
        let cy = min(max(y, 0.0), 0.999)
        let cw = min(max(w, 0.001), 1.0 - cx)
        let ch = min(max(h, 0.001), 1.0 - cy)
        return ViewportRect(x: cx, y: cy, w: cw, h: ch, cssW: cssW, cssH: cssH, dpr: dpr, zoom: zoom)
    }
}

public enum RemoteMouseButton: String, Codable, Sendable, Equatable {
    case left
    case right
    case middle
}

public enum RemoteScrollPhase: String, Codable, Sendable, Equatable {
    case none
    case mayBegin
    case began
    case changed
    case ended
    case cancelled
}

public enum RemoteMomentumScrollPhase: String, Codable, Sendable, Equatable {
    case none
    case begin
    case `continue`
    case end
}

public enum CursorShape: String, Codable, Sendable, Equatable {
    case arrow
    case ibeam
    case pointer
    case crosshair
    case resizeEW
    case resizeNS
    case grab
    case grabbing
}

/// Backward-compatible v1.1 + v1.2 safe macOS host actions.
public enum HostAction: String, Codable, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case wakeDisplay
    case refreshTargets
    case setKeepAwake
    case missionControl
    case appExpose
    case spaceLeft
    case spaceRight
    case showDesktop
    case launchpad
    case zoomIn
    case zoomOut
    case lockScreen
    case requestKeyframe
    case setVirtualDisplay
    case setAudio
    case setPrivacyMode
    case setPiPMode

    public var id: String { rawValue }

    /// User-assignable macOS actions suitable for multi-finger trackpad gesture pickers.
    public static let gestureAssignable: [HostAction] = [
        .missionControl,
        .appExpose,
        .showDesktop,
        .launchpad,
        .spaceLeft,
        .spaceRight,
        .zoomIn,
        .zoomOut,
        .lockScreen
    ]

    public var displayName: String {
        switch self {
        case .wakeDisplay: return L10n.tr("唤醒屏幕", "Wake Display")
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
        }
    }

    public var systemImage: String {
        switch self {
        case .wakeDisplay: return "sun.max"
        case .refreshTargets: return "arrow.clockwise"
        case .setKeepAwake: return "bolt.fill"
        case .missionControl: return "rectangle.3.group"
        case .appExpose: return "square.stack.3d.down.right"
        case .spaceLeft: return "chevron.left.square"
        case .spaceRight: return "chevron.right.square"
        case .showDesktop: return "menubar.dock.rectangle"
        case .launchpad: return "square.grid.3x3"
        case .zoomIn: return "plus.magnifyingglass"
        case .zoomOut: return "minus.magnifyingglass"
        case .lockScreen: return "lock.fill"
        case .requestKeyframe: return "arrow.trianglehead.2.clockwise"
        case .setVirtualDisplay: return "display.2"
        case .setAudio: return "speaker.wave.2"
        case .setPrivacyMode: return "eye.slash"
        case .setPiPMode: return "pip"
        }
    }
}

// MARK: - Binary 32-Byte Big-Endian Frame Format (Server -> Client)

public enum BinaryFrameType: UInt8, Sendable, Equatable {
    case crispTile = 2
    case h264Video = 3
    case dirtyRectPatch = 4
    case audioFrame = 5
    case clipboardImage = 6
}

public enum BinaryFrameEncoding: UInt8, Sendable, Equatable {
    case jpeg = 1
    case png = 2
    case webp = 3
    case h264AnnexB = 4
    case hevcAnnexB = 5
    case aacADTS = 6
}

public struct BinaryFrameHeader: Sendable, Equatable {
    public let version: UInt8
    public let frameType: BinaryFrameType
    public let encoding: BinaryFrameEncoding
    public let flags: UInt8
    public let frameId: UInt32
    public let displayW: UInt16
    public let displayH: UInt16
    public let tileX: UInt16
    public let tileY: UInt16
    public let tileW: UInt16
    public let tileH: UInt16
    public let timestampMs: UInt64

    public init(
        version: UInt8 = UInt8(JustRemoteProtocol.version),
        frameType: BinaryFrameType,
        encoding: BinaryFrameEncoding,
        flags: UInt8 = 0,
        frameId: UInt32,
        displayW: UInt16,
        displayH: UInt16,
        tileX: UInt16,
        tileY: UInt16,
        tileW: UInt16,
        tileH: UInt16,
        timestampMs: UInt64
    ) {
        self.version = version
        self.frameType = frameType
        self.encoding = encoding
        self.flags = flags
        self.frameId = frameId
        self.displayW = displayW
        self.displayH = displayH
        self.tileX = tileX
        self.tileY = tileY
        self.tileW = tileW
        self.tileH = tileH
        self.timestampMs = timestampMs
    }

    /// For `frameType == .h264Video`: `flags & 0x01 != 0`.
    public var isKeyframe: Bool {
        frameType == .h264Video && (flags & 0x01) != 0
    }

    /// For `frameType == .h264Video`: `flags & 0x02 != 0`.
    public var isHardwareEncoded: Bool {
        frameType == .h264Video && (flags & 0x02) != 0
    }

    /// For `frameType 1/2/4`: `flags & 0x01 != 0`.
    public var isRetinaNativeCrop: Bool {
        frameType != .h264Video && (flags & 0x01) != 0
    }

    /// For `frameType 1/2/4`: `flags & 0x02 != 0`.
    public var isForcedCrisp: Bool {
        frameType != .h264Video && (flags & 0x02) != 0
    }

    /// Normalized tile rectangle in `[0, 1] x [0, 1]` relative to canonical `displayW x displayH`.
    public var normalizedTileRect: CGRect {
        guard displayW > 0, displayH > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return CGRect(
            x: Double(tileX) / Double(displayW),
            y: Double(tileY) / Double(displayH),
            width: Double(tileW) / Double(displayW),
            height: Double(tileH) / Double(displayH)
        )
    }
}

public struct ParsedBinaryFrame: Sendable, Equatable {
    public let header: BinaryFrameHeader
    public let payload: Data

    public init(header: BinaryFrameHeader, payload: Data) {
        self.header = header
        self.payload = payload
    }
}

public enum BinaryFrameParser {
    /// Parses a 32-byte Big-Endian `JR` wire frame into its header and raw payload slice.
    public static func parse(_ data: Data) -> ParsedBinaryFrame? {
        guard data.count > JustRemoteProtocol.binaryHeaderSize else { return nil }

        let header: BinaryFrameHeader? = data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return nil
            }
            guard ptr[0] == JustRemoteProtocol.magicByte0,
                  ptr[1] == JustRemoteProtocol.magicByte1 else {
                return nil
            }

            let version = ptr[2]
            guard version == UInt8(JustRemoteProtocol.version) else { return nil }

            guard let frameType = BinaryFrameType(rawValue: ptr[3]),
                  let encoding = BinaryFrameEncoding(rawValue: ptr[4]) else {
                return nil
            }

            let flags = ptr[5]

            func readU16(_ offset: Int) -> UInt16 {
                (UInt16(ptr[offset]) << 8) | UInt16(ptr[offset + 1])
            }
            func readU32(_ offset: Int) -> UInt32 {
                (UInt32(ptr[offset]) << 24)
                    | (UInt32(ptr[offset + 1]) << 16)
                    | (UInt32(ptr[offset + 2]) << 8)
                    | UInt32(ptr[offset + 3])
            }
            func readU64(_ offset: Int) -> UInt64 {
                (UInt64(readU32(offset)) << 32) | UInt64(readU32(offset + 4))
            }

            let frameId = readU32(8)
            let displayW = readU16(12)
            let displayH = readU16(14)
            let tileX = readU16(16)
            let tileY = readU16(18)
            let tileW = readU16(20)
            let tileH = readU16(22)
            let timestampMs = readU64(24)

            if frameType == .audioFrame || frameType == .clipboardImage {
                guard displayW > 0, displayH > 0 else {
                    return nil
                }
            } else {
                guard displayW > 0, displayH > 0,
                      tileW > 0, tileH > 0,
                      Int(tileX) + Int(tileW) <= Int(displayW),
                      Int(tileY) + Int(tileH) <= Int(displayH) else {
                    return nil
                }
            }

            return BinaryFrameHeader(
                version: version,
                frameType: frameType,
                encoding: encoding,
                flags: flags,
                frameId: frameId,
                displayW: displayW,
                displayH: displayH,
                tileX: tileX,
                tileY: tileY,
                tileW: tileW,
                tileH: tileH,
                timestampMs: timestampMs
            )
        }

        guard let header else { return nil }
        // Zero-copy Data slice sharing backing storage with the decrypted frame buffer.
        let payloadStart = data.index(data.startIndex, offsetBy: JustRemoteProtocol.binaryHeaderSize)
        let payload = data[payloadStart..<data.endIndex]
        return ParsedBinaryFrame(header: header, payload: payload)
    }

    /// Builds a 32-byte Big-Endian `JR` frame (primarily useful for unit tests and local loopback tools).
    public static func encode(header: BinaryFrameHeader, payload: Data) -> Data {
        var out = Data(capacity: JustRemoteProtocol.binaryHeaderSize + payload.count)
        out.append(JustRemoteProtocol.magicByte0)
        out.append(JustRemoteProtocol.magicByte1)
        out.append(header.version)
        out.append(header.frameType.rawValue)
        out.append(header.encoding.rawValue)
        out.append(header.flags)
        out.append(0x00)
        out.append(0x00)

        var frameIdBE = header.frameId.bigEndian
        var displayWBE = header.displayW.bigEndian
        var displayHBE = header.displayH.bigEndian
        var tileXBE = header.tileX.bigEndian
        var tileYBE = header.tileY.bigEndian
        var tileWBE = header.tileW.bigEndian
        var tileHBE = header.tileH.bigEndian
        var tsBE = header.timestampMs.bigEndian

        withUnsafeBytes(of: &frameIdBE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &displayWBE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &displayHBE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &tileXBE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &tileYBE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &tileWBE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &tileHBE) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &tsBE) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }
}

// MARK: - HTTP API Models

public struct PingAPIResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let app: String?
    public let version: String?
    public let protocolVersion: Int?
    public let hostName: String?
    public let ts: Int64?
}

// MARK: - Server -> Client JSON Control Messages

public struct ServerCapabilities: Codable, Sendable, Equatable {
    public let codecs: [String]
    public let features: [String]

    public init(codecs: [String] = [], features: [String] = []) {
        self.codecs = codecs
        self.features = features
    }
}

public struct HelloMessage: Codable, Sendable, Equatable {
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
    public let capabilities: ServerCapabilities?
    public let keepAwake: Bool?
    public let macNaturalScroll: Bool?
    public let macThreeFingerDrag: Bool?
    public let audioEnabled: Bool?
    public let privacyModeEnabled: Bool?
    public let screenLocked: Bool?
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
    public let rttMs: Int?
    public let bitrateKbps: Int?
    public let lastFrameBytes: Int?
    public let lastCrispBytes: Int?
    public let droppedFrames: UInt64
    public let transport: String
    public let tailscaleRelay: String
    public let qualityMode: QualityMode
    public let keepAwake: Bool?
    public let codec: String?
    public let encodeMs: Double?
    public let crispMs: Double?
}

public struct CursorMessage: Codable, Sendable, Equatable {
    public let type: String
    public let x: Double
    public let y: Double
    public let shape: CursorShape
    public let visible: Bool
}

public struct PongMessage: Codable, Sendable, Equatable {
    public let type: String
    public let ts: Int64
    public let serverTs: Int64
}

public struct PromptAckMessage: Codable, Sendable, Equatable {
    public let type: String
    public let ok: Bool
    public let length: Int
    public let submitted: Bool
}

public struct ClipboardSyncMessage: Codable, Sendable, Equatable {
    public let type: String
    public let text: String
    public let ts: Int64?
}

public struct ClipboardAckMessage: Codable, Sendable, Equatable {
    public let type: String
    public let ok: Bool
    public let length: Int
}

public struct ActionResultMessage: Codable, Sendable, Equatable {
    public let type: String
    public let name: String
    public let ok: Bool
    public let message: String
    public let keepAwake: Bool?
    public let audioEnabled: Bool?
    public let privacyModeEnabled: Bool?
    public let screenLocked: Bool?
}

public struct PrivacyStateMessage: Codable, Sendable, Equatable {
    public let type: String
    public let enabled: Bool
    public let reason: String?
}

public struct ScreenLockStateMessage: Codable, Sendable, Equatable {
    public let type: String
    public let locked: Bool

    public init(type: String = "screenLockState", locked: Bool) {
        self.type = type
        self.locked = locked
    }
}

public struct FileDropResultMessage: Codable, Sendable, Equatable {
    public let type: String
    public let id: String
    public let ok: Bool
    public let savedName: String?
    public let message: String
}

public struct ClipboardFileOfferMessage: Codable, Sendable, Equatable, Identifiable {
    public let type: String
    public let id: String
    public let fileName: String
    public let totalBytes: Int
    public let ts: Int64?

    public init(
        type: String = "clipboardFileOffer",
        id: String,
        fileName: String,
        totalBytes: Int,
        ts: Int64? = nil
    ) {
        self.type = type
        self.id = id
        self.fileName = fileName
        self.totalBytes = totalBytes
        self.ts = ts
    }
}

public struct FileFetchChunkMessage: Codable, Sendable, Equatable {
    public let type: String
    public let id: String
    public let index: Int
    public let totalChunks: Int
    public let dataBase64: String
}

public struct FileFetchResultMessage: Codable, Sendable, Equatable {
    public let type: String
    public let id: String
    public let ok: Bool
    public let message: String
    public let sha256: String?

    public init(type: String = "fileFetchResult", id: String, ok: Bool, message: String, sha256: String? = nil) {
        self.type = type
        self.id = id
        self.ok = ok
        self.message = message
        self.sha256 = sha256
    }
}

public struct AuthChallengeMessage: Codable, Sendable, Equatable {
    public let type: String
    public let protocolVersion: Int
    public let e2eeVersion: String
    public let nonce: String
    public let serverPubKey: String
}

public struct AuthOkMessage: Codable, Sendable, Equatable {
    public let type: String
    public let cipher: String
    public let serverProof: String
}

public struct ServerErrorMessage: Codable, Sendable, Equatable {
    public let type: String
    public let code: String
    public let message: String
}

public enum ServerMessage: Sendable, Equatable {
    case authChallenge(AuthChallengeMessage)
    case authOk(AuthOkMessage)
    case hello(HelloMessage)
    case targetsUpdate(TargetsUpdateMessage)
    case stats(StatsMessage)
    case cursor(CursorMessage)
    case pong(PongMessage)
    case promptAck(PromptAckMessage)
    case clipboardSync(ClipboardSyncMessage)
    case clipboardAck(ClipboardAckMessage)
    case actionResult(ActionResultMessage)
    case privacyState(PrivacyStateMessage)
    case screenLockState(ScreenLockStateMessage)
    case fileDropResult(FileDropResultMessage)
    case clipboardFileOffer(ClipboardFileOfferMessage)
    case fileFetchChunk(FileFetchChunkMessage)
    case fileFetchResult(FileFetchResultMessage)
    case error(ServerErrorMessage)
    case unknown(String)

    private struct TypeEnvelope: Decodable {
        let type: String
    }

    public static func decode(from text: String) -> ServerMessage? {
        guard let data = text.data(using: .utf8) else { return nil }
        return decode(from: data)
    }

    public static func decode(from data: Data) -> ServerMessage? {
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(TypeEnvelope.self, from: data) else {
            return nil
        }

        switch envelope.type {
        case "authChallenge":
            return (try? decoder.decode(AuthChallengeMessage.self, from: data)).map(ServerMessage.authChallenge)
        case "authOk":
            return (try? decoder.decode(AuthOkMessage.self, from: data)).map(ServerMessage.authOk)
        case "hello":
            return (try? decoder.decode(HelloMessage.self, from: data)).map(ServerMessage.hello)
        case "targetsUpdate":
            return (try? decoder.decode(TargetsUpdateMessage.self, from: data)).map(ServerMessage.targetsUpdate)
        case "stats":
            return (try? decoder.decode(StatsMessage.self, from: data)).map(ServerMessage.stats)
        case "cursor":
            return (try? decoder.decode(CursorMessage.self, from: data)).map(ServerMessage.cursor)
        case "pong":
            return (try? decoder.decode(PongMessage.self, from: data)).map(ServerMessage.pong)
        case "promptAck":
            return (try? decoder.decode(PromptAckMessage.self, from: data)).map(ServerMessage.promptAck)
        case "clipboardSync":
            return (try? decoder.decode(ClipboardSyncMessage.self, from: data)).map(ServerMessage.clipboardSync)
        case "clipboardAck":
            return (try? decoder.decode(ClipboardAckMessage.self, from: data)).map(ServerMessage.clipboardAck)
        case "actionResult":
            return (try? decoder.decode(ActionResultMessage.self, from: data)).map(ServerMessage.actionResult)
        case "privacyState":
            return (try? decoder.decode(PrivacyStateMessage.self, from: data)).map(ServerMessage.privacyState)
        case "screenLockState":
            return (try? decoder.decode(ScreenLockStateMessage.self, from: data)).map(ServerMessage.screenLockState)
        case "fileDropResult":
            return (try? decoder.decode(FileDropResultMessage.self, from: data)).map(ServerMessage.fileDropResult)
        case "clipboardFileOffer":
            return (try? decoder.decode(ClipboardFileOfferMessage.self, from: data)).map(ServerMessage.clipboardFileOffer)
        case "fileFetchChunk":
            return (try? decoder.decode(FileFetchChunkMessage.self, from: data)).map(ServerMessage.fileFetchChunk)
        case "fileFetchResult":
            return (try? decoder.decode(FileFetchResultMessage.self, from: data)).map(ServerMessage.fileFetchResult)
        case "error":
            return (try? decoder.decode(ServerErrorMessage.self, from: data)).map(ServerMessage.error)
        default:
            return .unknown(envelope.type)
        }
    }
}

// MARK: - Client -> Server JSON Control Messages

public struct ClientHelloCapabilitiesPayload: Encodable, Sendable {
    public let webcodecs: Bool
    public let hevc: Bool
    public let h264Profiles: [String]
    public let decoupledCursor: Bool
    public let dirtyRects: Bool

    public init(
        webcodecs: Bool = true,
        hevc: Bool = true,
        h264Profiles: [String] = ["avc1.640032", "avc1.640028"],
        decoupledCursor: Bool = true,
        dirtyRects: Bool = true
    ) {
        self.webcodecs = webcodecs
        self.hevc = hevc
        self.h264Profiles = h264Profiles
        self.decoupledCursor = decoupledCursor
        self.dirtyRects = dirtyRects
    }
}

public enum ClientMessageEncoder {
    private static let encoder = JSONEncoder()

    public static func encodeJSON<T: Encodable>(_ message: T) -> String? {
        guard let data = try? encoder.encode(message) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public struct AuthResponseMessage: Encodable, Sendable {
        public let type = "authResponse"
        public let clientNonce: String
        public let clientPubKey: String
        public let proof: String

        public init(clientNonce: String, clientPubKey: String, proof: String) {
            self.clientNonce = clientNonce
            self.clientPubKey = clientPubKey
            self.proof = proof
        }
    }

    public struct ClientHelloMessage: Encodable, Sendable {
        public let type = "clientHello"
        public let protocolVersion = JustRemoteProtocol.version
        public let capabilities: ClientHelloCapabilitiesPayload

        public init(capabilities: ClientHelloCapabilitiesPayload = ClientHelloCapabilitiesPayload()) {
            self.capabilities = capabilities
        }
    }

    public struct AckMessage: Encodable, Sendable {
        public let type = "ack"
        public let frameId: UInt32
        public let frameType: UInt8
        public let receivedAt: Int64
        public let decodeMs: Double?

        public init(frameId: UInt32, frameType: UInt8, receivedAt: Int64, decodeMs: Double?) {
            self.frameId = frameId
            self.frameType = frameType
            self.receivedAt = receivedAt
            self.decodeMs = decodeMs
        }
    }

    public struct PingMessage: Encodable, Sendable {
        public let type = "ping"
        public let ts: Int64

        public init(ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
            self.ts = ts
        }
    }

    public struct ViewportMessage: Encodable, Sendable {
        public let type = "viewport"
        public let x: Double
        public let y: Double
        public let w: Double
        public let h: Double
        public let cssW: Double?
        public let cssH: Double?
        public let dpr: Double?
        public let zoom: Double?

        public init(rect: ViewportRect) {
            let clamped = rect.clamped()
            self.x = clamped.x
            self.y = clamped.y
            self.w = clamped.w
            self.h = clamped.h
            self.cssW = clamped.cssW
            self.cssH = clamped.cssH
            self.dpr = clamped.dpr
            self.zoom = clamped.zoom
        }
    }

    public struct MouseMoveMessage: Encodable, Sendable {
        public let type = "mouseMove"
        public let x: Double
        public let y: Double
    }

    public struct MouseButtonMessage: Encodable, Sendable {
        public let type: String
        public let x: Double
        public let y: Double
        public let button: RemoteMouseButton
    }

    public struct ClickMessage: Encodable, Sendable {
        public let type = "click"
        public let x: Double
        public let y: Double
        public let button: RemoteMouseButton
        public let clickCount: Int
    }

    public struct RightClickMessage: Encodable, Sendable {
        public let type = "rightClick"
        public let x: Double
        public let y: Double
    }

    public struct ScrollMessage: Encodable, Sendable {
        public let type = "scroll"
        public let x: Double
        public let y: Double
        public let dx: Double
        public let dy: Double
        public let phase: RemoteScrollPhase
        public let momentumPhase: RemoteMomentumScrollPhase
    }

    public struct KeyMessage: Encodable, Sendable {
        public let type: String
        public let key: String
        public let code: String
        public let modifiers: [String]
    }

    public struct PromptInjectMessage: Encodable, Sendable {
        public let type = "promptInject"
        public let text: String
        public let submit: Bool
        public let deleteCount: Int?

        public init(text: String, submit: Bool, deleteCount: Int? = nil) {
            self.text = text
            self.submit = submit
            self.deleteCount = deleteCount
        }
    }

    public struct TypePasswordMessage: Encodable, Sendable {
        public let type = "typePassword"
        public let password: String
        public let submit: Bool

        public init(password: String, submit: Bool = true) {
            self.password = password
            self.submit = submit
        }
    }

    public struct SelectTargetMessage: Encodable, Sendable {
        public let type = "selectTarget"
        public let target: ActiveTarget
    }

    public struct SetQualityMessage: Encodable, Sendable {
        public let type = "setQuality"
        public let mode: QualityMode
    }

    public struct RequestCrispMessage: Encodable, Sendable {
        public let type = "requestCrisp"
        public let viewport: ViewportRect?
    }

    public struct ClipboardSetMessage: Encodable, Sendable {
        public let type = "clipboardSet"
        public let text: String
        public let paste: Bool

        public init(text: String, paste: Bool = true) {
            self.text = text
            self.paste = paste
        }
    }

    public struct ClipboardImageSetMessage: Encodable, Sendable {
        public let type = "clipboardImageSet"
        public let dataBase64: String
        public let paste: Bool

        public init(dataBase64: String, paste: Bool = true) {
            self.dataBase64 = dataBase64
            self.paste = paste
        }
    }

    public struct FileDropStartMessage: Encodable, Sendable {
        public let type = "fileDropStart"
        public let id: String
        public let fileName: String
        public let totalBytes: Int

        public init(id: String, fileName: String, totalBytes: Int) {
            self.id = id
            self.fileName = fileName
            self.totalBytes = totalBytes
        }
    }

    public struct FileDropChunkMessage: Encodable, Sendable {
        public let type = "fileDropChunk"
        public let id: String
        public let index: Int
        public let dataBase64: String

        public init(id: String, index: Int, dataBase64: String) {
            self.id = id
            self.index = index
            self.dataBase64 = dataBase64
        }
    }

    public struct FileDropFinishMessage: Encodable, Sendable {
        public let type = "fileDropFinish"
        public let id: String
        public let revealInFinder: Bool
        public let sha256: String?

        public init(id: String, revealInFinder: Bool = false, sha256: String? = nil) {
            self.id = id
            self.revealInFinder = revealInFinder
            self.sha256 = sha256
        }
    }

    public struct FileFetchRequestMessage: Encodable, Sendable {
        public let type = "fileFetchRequest"
        public let id: String

        public init(id: String) {
            self.id = id
        }
    }

    public struct ActionMessage: Encodable, Sendable {
        public let type = "action"
        public let name: String
        public let params: [String: String]
    }
}
