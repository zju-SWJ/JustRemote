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

    public static func clamp01(_ value: Double) -> Double {
        min(max(value, 0.0), 1.0)
    }

    /// Physical desktop text-legibility bitrate floor aligned with macOS `HardwareVideoEncoder.minLegibleBitrateBps`
    /// (`0.80 bps/px`, clamped `[400 kbps, 2.5 Mbps]`).
    public static func minLegibleBitrateBps(width: Int, height: Int) -> Int {
        let pixels = max(1, width * height)
        return min(2_500_000, max(400_000, Int((Double(pixels) * 0.80).rounded())))
    }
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
}

public struct WindowInfo: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: UInt32
    public let title: String
    public let appName: String
    public let bundleId: String
    public let displayId: UInt32
    public let width: Int
    public let height: Int
}

public enum CaptureTargetType: String, Codable, Sendable, Equatable, Hashable {
    case display
    case window
}

public struct ActiveTarget: Codable, Sendable, Equatable, Hashable {
    public let type: CaptureTargetType
    public let id: UInt32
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

    public var allGranted: Bool {
        screenRecording && accessibility
    }
}

public struct ViewportRect: Codable, Sendable, Equatable {
    public var x: Double = 0
    public var y: Double = 0
    public var w: Double = 1
    public var h: Double = 1
    public var cssW: Double? = nil
    public var cssH: Double? = nil
    public var dpr: Double? = nil
    public var zoom: Double? = nil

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
    case activateApp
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
    case focusWindow
    case exitFocusWindow
    case setWindowFocusMode
    case getDiagnostics
    case setAutoLockOnDisconnect
    case setCursorVisible
    case setMic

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
        case .focusWindow: return L10n.tr("窗口专注", "Focus Window")
        case .exitFocusWindow: return L10n.tr("退出专注", "Exit Focus")
        case .setWindowFocusMode: return L10n.tr("单窗专注", "Window Focus")
        case .getDiagnostics: return L10n.tr("诊断日志", "Diagnostics")
        case .setAutoLockOnDisconnect: return L10n.tr("断线自动锁屏", "Auto-Lock on Disconnect")
        case .setCursorVisible: return L10n.tr("远程光标", "Remote Cursor")
        case .setMic: return L10n.tr("手机麦克风", "Phone Mic")
        }
    }

    public var systemImage: String {
        switch self {
        case .wakeDisplay: return "sun.max"
        case .activateApp: return "square.grid.2x2"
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
        case .focusWindow: return "macwindow"
        case .exitFocusWindow: return "rectangle.expand.vertical"
        case .setWindowFocusMode: return "macwindow"
        case .getDiagnostics: return "doc.text.magnifyingglass"
        case .setAutoLockOnDisconnect: return "lock.rotation"
        case .setCursorVisible: return "cursorarrow"
        case .setMic: return "waveform.and.mic"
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
    case micAudio = 7
}

public enum BinaryFrameEncoding: UInt8, Sendable, Equatable {
    case jpeg = 1
    case png = 2
    // 3 = reserved (legacy webp)
    case h264AnnexB = 4
    case hevcAnnexB = 5
    case aacADTS = 6
    case qoiLzfse = 7
    case pcmS16LE = 8
}

public struct BinaryFrameHeader: Sendable, Equatable {
    public var version: UInt8 = UInt8(JustRemoteProtocol.version)
    public let frameType: BinaryFrameType
    public let encoding: BinaryFrameEncoding
    public var flags: UInt8 = 0
    public let frameId: UInt32
    public let displayW: UInt16
    public let displayH: UInt16
    public let tileX: UInt16
    public let tileY: UInt16
    public let tileW: UInt16
    public let tileH: UInt16
    public let timestampMs: UInt64

    /// For `frameType == .h264Video`: `flags & 0x01 != 0`.
    public var isKeyframe: Bool {
        frameType == .h264Video && (flags & 0x01) != 0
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

            if frameType == .audioFrame || frameType == .clipboardImage || frameType == .micAudio {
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
    public let quicPort: UInt16?
    public let quicCertSHA256: String?
}

// MARK: - Server -> Client JSON Control Messages

public struct ServerCapabilities: Codable, Sendable, Equatable {
    public var codecs: [String] = []
    public var features: [String] = []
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
    public let wireProtocol: String?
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
    public let autoLockOnDisconnect: Bool?
    public let micDriverInstalled: Bool?
    public let micEnabled: Bool?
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
    public let wireProtocol: String?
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

public struct ClipboardAckMessage: Codable, Sendable, Equatable {
    public let type: String
    public let ok: Bool
    public let length: Int
}

public struct AppsUpdateMessage: Decodable, Sendable, Equatable {
    public let apps: [SwitchableApp]
}

public struct SwitchableApp: Codable, Identifiable, Equatable, Sendable {
    public let id: Int32
    public let name: String
    public let icon: Data?
}

public struct ActionResultMessage: Codable, Sendable, Equatable {
    public let type: String
    public let name: String
    public let ok: Bool
    public let message: String
    public let keepAwake: Bool?
    public let audioEnabled: Bool?
    public let privacyModeEnabled: Bool?
    public let autoLockOnDisconnect: Bool?
    public let micDriverInstalled: Bool?
    public let micEnabled: Bool?
}

public struct PrivacyStateMessage: Codable, Sendable, Equatable {
    public let type: String
    public let enabled: Bool
    public let reason: String?
}

public struct ScreenLockStateMessage: Codable, Sendable, Equatable {
    public var type: String = "screenLockState"
    public let locked: Bool
}

public struct InputFocusMessage: Codable, Sendable, Equatable {
    public var type: String = "inputFocus"
    public let editable: Bool
    public let secure: Bool
    public let trigger: String
}

public struct FileDropResultMessage: Codable, Sendable, Equatable {
    public let type: String
    public let id: String
    public let ok: Bool
    public let savedName: String?
    public let message: String
}

public struct ClipboardFileOfferMessage: Codable, Sendable, Equatable, Identifiable {
    public var type: String = "clipboardFileOffer"
    public let id: String
    public let fileName: String
    public let totalBytes: Int
    public var ts: Int64? = nil
}

public struct FileFetchChunkMessage: Codable, Sendable, Equatable {
    public let type: String
    public let id: String
    public let index: Int
    public let totalChunks: Int
    public let dataBase64: String
}

public struct FileFetchResultMessage: Codable, Sendable, Equatable {
    public var type: String = "fileFetchResult"
    public let id: String
    public let ok: Bool
    public let message: String
    public var sha256: String? = nil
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
    case clipboardAck(ClipboardAckMessage)
    case appsUpdate(AppsUpdateMessage)
    case actionResult(ActionResultMessage)
    case privacyState(PrivacyStateMessage)
    case screenLockState(ScreenLockStateMessage)
    case inputFocus(InputFocusMessage)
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
        case "clipboardAck":
            return (try? decoder.decode(ClipboardAckMessage.self, from: data)).map(ServerMessage.clipboardAck)
        case "appsUpdate":
            return (try? decoder.decode(AppsUpdateMessage.self, from: data)).map(ServerMessage.appsUpdate)
        case "actionResult":
            return (try? decoder.decode(ActionResultMessage.self, from: data)).map(ServerMessage.actionResult)
        case "privacyState":
            return (try? decoder.decode(PrivacyStateMessage.self, from: data)).map(ServerMessage.privacyState)
        case "screenLockState":
            return (try? decoder.decode(ScreenLockStateMessage.self, from: data)).map(ServerMessage.screenLockState)
        case "inputFocus":
            return (try? decoder.decode(InputFocusMessage.self, from: data)).map(ServerMessage.inputFocus)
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
    public var webcodecs: Bool = true
    public var hevc: Bool = true
    public var hevc444: Bool = false
    public var hevc42210: Bool = false
    public var crispQoiLzfse: Bool = true
    public var h264Profiles: [String] = ["avc1.640032", "avc1.640028"]
    public var decoupledCursor: Bool = true
    public var dirtyRects: Bool = true
}

public enum ClientMessageEncoder {
    private static let encoder = JSONEncoder()

    public static func encodeJSON<T: Encodable>(_ message: T) -> String? {
        guard let data = try? encoder.encode(message) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public struct ClientHelloMessage: Encodable, Sendable {
        public let type = "clientHello"
        public let protocolVersion = JustRemoteProtocol.version
        public var capabilities: ClientHelloCapabilitiesPayload = ClientHelloCapabilitiesPayload()
    }

    public struct AckMessage: Encodable, Sendable {
        public let type = "ack"
        public let frameId: UInt32
        public let frameType: UInt8
        public let receivedAt: Int64
        public let decodeMs: Double?
        public var recvTimeUs: UInt64? = nil
    }

    public struct PingMessage: Encodable, Sendable {
        public let type = "ping"
        public var ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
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
        public var deleteCount: Int? = nil
    }

    public struct TypePasswordMessage: Encodable, Sendable {
        public let type = "typePassword"
        public let password: String
        public var submit: Bool = true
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
        public var paste: Bool = true
    }

    public struct ClipboardImageSetMessage: Encodable, Sendable {
        public let type = "clipboardImageSet"
        public let dataBase64: String
        public var paste: Bool = true
    }

    public struct FileDropStartMessage: Encodable, Sendable {
        public let type = "fileDropStart"
        public let id: String
        public let fileName: String
        public let totalBytes: Int
    }

    public struct FileDropChunkMessage: Encodable, Sendable {
        public let type = "fileDropChunk"
        public let id: String
        public let index: Int
        public let dataBase64: String
    }

    public struct FileDropFinishMessage: Encodable, Sendable {
        public let type = "fileDropFinish"
        public let id: String
        public var revealInFinder: Bool = false
        public var sha256: String? = nil
    }

    public struct FileFetchRequestMessage: Encodable, Sendable {
        public let type = "fileFetchRequest"
        public let id: String
    }

    public struct ActionMessage: Encodable, Sendable {
        public let type = "action"
        public let name: String
        public let params: [String: String]
    }
}
