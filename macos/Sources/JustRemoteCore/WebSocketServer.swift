import CryptoKit
import Foundation
import Network
import os

public enum WebSocketCodecError: Error, Equatable, Sendable {
    case invalidOpcode(UInt8), payloadTooLarge(UInt64), protocolViolation(String)
}

/// Pure RFC 6455 WebSocket frame encoder/decoder and handshake helper.
public enum WebSocketCodec {
    public enum Opcode: UInt8, Sendable, Equatable {
        case continuation = 0x0, text = 0x1, binary = 0x2, close = 0x8, ping = 0x9, pong = 0xA
        public var isControl: Bool { rawValue >= 0x8 }
    }

    public struct Frame: Sendable, Equatable {
        public let fin: Bool
        public let opcode: Opcode
        public let payload: Data
        public init(fin: Bool = true, opcode: Opcode, payload: Data = Data()) {
            self.fin = fin; self.opcode = opcode; self.payload = payload
        }
    }

    public static let maxPayloadBytes: UInt64 = 32 * 1024 * 1024
    private static let websocketGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    public static func computeAcceptKey(for clientKey: String) -> String {
        let combined = Data((clientKey.trimmingCharacters(in: .whitespacesAndNewlines) + websocketGUID).utf8)
        return Data(Insecure.SHA1.hash(data: combined)).base64EncodedString()
    }

    /// Encodes the 2–10 byte RFC 6455 header (`masked == false` for server->client zero-copy `NWConnection.batch`).
    public static func encodeHeader(opcode: Opcode, payloadLength: Int, fin: Bool = true, masked: Bool = false) -> Data {
        var header = Data()
        header.reserveCapacity(10)
        header.append((fin ? 0x80 : 0x00) | (opcode.rawValue & 0x0F))
        let maskBit: UInt8 = masked ? 0x80 : 0x00
        if payloadLength < 126 {
            header.append(maskBit | UInt8(payloadLength))
        } else if payloadLength <= Int(UInt16.max) {
            header.append(maskBit | 126)
            var len = UInt16(payloadLength).bigEndian
            withUnsafeBytes(of: &len) { header.append(contentsOf: $0) }
        } else {
            header.append(maskBit | 127)
            var len = UInt64(payloadLength).bigEndian
            withUnsafeBytes(of: &len) { header.append(contentsOf: $0) }
        }
        return header
    }

    public static func encode(opcode: Opcode, payload: Data, fin: Bool = true, maskKey: [UInt8]? = nil) -> Data {
        let useMask = maskKey?.count == 4
        var out = encodeHeader(opcode: opcode, payloadLength: payload.count, fin: fin, masked: useMask)
        if useMask, let mask = maskKey {
            out.append(contentsOf: mask)
            var masked = Data(count: payload.count)
            masked.withUnsafeMutableBytes { dstRaw in
                payload.withUnsafeBytes { srcRaw in
                    guard let dst = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let src = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                    for i in 0..<payload.count { dst[i] = src[i] ^ mask[i & 3] }
                }
            }
            out.append(masked)
        } else {
            out.append(payload)
        }
        return out
    }

    public static func decode(from buffer: inout Data, maxPayloadBytes: UInt64 = WebSocketCodec.maxPayloadBytes) throws -> [Frame] {
        var frames: [Frame] = []
        var offset = 0
        let total = buffer.count

        try buffer.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            while total - offset >= 2 {
                let b0 = ptr[offset], b1 = ptr[offset + 1]
                if (b0 & 0x70) != 0 { throw WebSocketCodecError.protocolViolation("Non-zero RSV bits without negotiated extension") }
                let fin = (b0 & 0x80) != 0
                let rawOpcode = b0 & 0x0F
                guard let opcode = Opcode(rawValue: rawOpcode) else { throw WebSocketCodecError.invalidOpcode(rawOpcode) }
                let masked = (b1 & 0x80) != 0
                var payloadLen = UInt64(b1 & 0x7F)
                var cursor = offset + 2

                if opcode.isControl {
                    if !fin { throw WebSocketCodecError.protocolViolation("Fragmented control frame") }
                    if payloadLen > 125 { throw WebSocketCodecError.protocolViolation("Control frame payload exceeds 125 bytes") }
                }
                if payloadLen == 126 {
                    guard total - cursor >= 2 else { break }
                    payloadLen = (UInt64(ptr[cursor]) << 8) | UInt64(ptr[cursor + 1])
                    cursor += 2
                } else if payloadLen == 127 {
                    guard total - cursor >= 8 else { break }
                    var len64: UInt64 = 0
                    for i in 0..<8 { len64 = (len64 << 8) | UInt64(ptr[cursor + i]) }
                    if (len64 & (UInt64(1) << 63)) != 0 { throw WebSocketCodecError.protocolViolation("64-bit payload length MSB must be 0") }
                    payloadLen = len64
                    cursor += 8
                }
                if payloadLen > maxPayloadBytes { throw WebSocketCodecError.payloadTooLarge(payloadLen) }
                guard UInt64(total - cursor) >= UInt64(masked ? 4 : 0) + payloadLen else { break }

                var mask: [UInt8] = [0, 0, 0, 0]
                if masked { mask = [ptr[cursor], ptr[cursor + 1], ptr[cursor + 2], ptr[cursor + 3]]; cursor += 4 }

                let intLen = Int(payloadLen)
                var payload = Data(count: intLen)
                if intLen > 0 {
                    payload.withUnsafeMutableBytes { dstRaw in
                        guard let dst = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                        if masked { for i in 0..<intLen { dst[i] = ptr[cursor + i] ^ mask[i & 3] } }
                        else { dst.update(from: ptr.advanced(by: cursor), count: intLen) }
                    }
                }
                frames.append(Frame(fin: fin, opcode: opcode, payload: payload))
                offset = cursor + intLen
            }
        }
        if offset > 0 { buffer.removeSubrange(0..<offset) }
        return frames
    }
}

/// Pure RFC 6455 Section 5.4 fragmented message assembler with interleaved control frame support.
public struct WebSocketFrameAssembler: Sendable {
    public enum Event: Sendable, Equatable {
        case text(String), binary(Data), ping(Data), pong(Data), close(Data)
    }

    private var fragmentedOpcode: WebSocketCodec.Opcode?
    private var fragmentedBuffer = Data()
    private let maxMessageBytes: Int

    public init(maxMessageBytes: Int = Int(WebSocketCodec.maxPayloadBytes)) { self.maxMessageBytes = maxMessageBytes }

    public mutating func ingest(_ frame: WebSocketCodec.Frame) throws -> Event? {
        switch frame.opcode {
        case .ping: return .ping(frame.payload)
        case .pong: return .pong(frame.payload)
        case .close: return .close(frame.payload)
        case .text, .binary:
            guard fragmentedOpcode == nil else { throw WebSocketCodecError.protocolViolation("New data frame while fragmented message in progress") }
            if frame.fin { return try makeDataEvent(opcode: frame.opcode, payload: frame.payload) }
            guard frame.payload.count <= maxMessageBytes else { throw WebSocketCodecError.payloadTooLarge(UInt64(frame.payload.count)) }
            fragmentedOpcode = frame.opcode
            fragmentedBuffer = frame.payload
            return nil
        case .continuation:
            guard let op = fragmentedOpcode else { throw WebSocketCodecError.protocolViolation("Unexpected continuation frame") }
            guard fragmentedBuffer.count + frame.payload.count <= maxMessageBytes else {
                let size = UInt64(fragmentedBuffer.count + frame.payload.count)
                fragmentedOpcode = nil; fragmentedBuffer.removeAll(keepingCapacity: false)
                throw WebSocketCodecError.payloadTooLarge(size)
            }
            fragmentedBuffer.append(frame.payload)
            guard frame.fin else { return nil }
            let complete = fragmentedBuffer
            fragmentedBuffer.removeAll(keepingCapacity: false); fragmentedOpcode = nil
            return try makeDataEvent(opcode: op, payload: complete)
        }
    }

    private func makeDataEvent(opcode: WebSocketCodec.Opcode, payload: Data) throws -> Event {
        if opcode == .text {
            guard let str = String(data: payload, encoding: .utf8) else { throw WebSocketCodecError.protocolViolation("Invalid UTF-8 text payload") }
            return .text(str)
        }
        return .binary(payload)
    }
}

public struct HTTPRequestHead: Sendable {
    public let method: String
    public let rawTarget: String
    public let path: String
    public let queryItems: [String: String]
    public let headers: [String: String]

    public func header(_ name: String) -> String? { headers[name.lowercased()] }

    public static func parse(from headerData: Data) -> HTTPRequestHead? {
        guard let raw = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = raw.components(separatedBy: "\r\n")
        guard let reqLine = lines.first, !reqLine.isEmpty else { return nil }
        let parts = reqLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        var path = rawTarget
        var queryItems: [String: String] = [:]
        if let comps = URLComponents(string: "http://localhost" + rawTarget) {
            path = comps.path.isEmpty ? "/" : comps.path
            for item in comps.queryItems ?? [] { queryItems[item.name] = item.value ?? "" }
        } else if let q = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<q])
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()] =
                String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        return HTTPRequestHead(method: method, rawTarget: rawTarget, path: path, queryItems: queryItems, headers: headers)
    }
}

public enum BinaryFramePriority: Sendable { case video, audio, crisp, crispPatch }

public struct BinarySendOutcome: Sendable, Equatable {
    public let accepted: Bool
    public let queuedInPendingCrisp: Bool
    public let overwrotePendingCrisp: Bool

    public init(accepted: Bool, queuedInPendingCrisp: Bool = false, overwrotePendingCrisp: Bool = false) {
        self.accepted = accepted; self.queuedInPendingCrisp = queuedInPendingCrisp; self.overwrotePendingCrisp = overwrotePendingCrisp
    }
}

public protocol ClientSession: AnyObject, Sendable {
    var id: UUID { get }
    var remoteIP: String { get }
    var transport: ClientTransport { get }
    var wireTransport: String { get }
    var wireProtocol: String { get }
    var connectedAt: Date { get }
    var isEncrypted: Bool { get }
    var hasPendingVideo: Bool { get }
    var hasPendingCrisp: Bool { get }
    var isOutboundQueueSaturated: Bool { get }
    var overwrittenCrispFrames: UInt64 { get }
    var lastRTTMs: Double? { get }
    var lastActivityAt: Date { get }
    var didCloseCleanly: Bool { get }
    func recordRTT(ms: Double)
    func sendText(_ text: String)
    @discardableResult func sendBinary(_ payload: Data, priority: BinaryFramePriority) -> Bool
    @discardableResult func sendBinaryWithOutcome(_ payload: Data, priority: BinaryFramePriority) -> BinarySendOutcome
    @discardableResult func discardPendingCrisp() -> Bool
    func close(code: UInt16, reason: String)
    func markClosed(_ cause: StaticString)
    func sendPing()
}

public extension ClientSession { var didCloseCleanly: Bool { false } }

/// Shared per-session outbound priority queue & liveness state reused by `WebSocketClientSession` and `QUICClientSession`.
struct SessionQueueCore<Item: Sendable>: Sendable {
    var closed = false
    var closedCleanly = false
    var pendingControl: [Item] = []
    var pendingAudio: [Item] = []
    var pendingVideo: Item?
    var pendingCrisp: Item?
    var overwrittenCrispCount: UInt64 = 0
    var lastRTTMs: Double?
    var lastActivityAt = Date()

    mutating func enqueueControl(_ item: Item, maxCount: Int) { if pendingControl.count < maxCount { pendingControl.append(item) } }
    mutating func enqueueVideo(_ item: Item) -> BinarySendOutcome {
        guard pendingVideo == nil else { return BinarySendOutcome(accepted: false) }
        pendingVideo = item
        return BinarySendOutcome(accepted: true)
    }
    mutating func enqueueCrisp(_ item: Item) -> BinarySendOutcome {
        let overwrote = pendingCrisp != nil
        if overwrote { overwrittenCrispCount += 1 }
        pendingCrisp = item
        return BinarySendOutcome(accepted: true, queuedInPendingCrisp: true, overwrotePendingCrisp: overwrote)
    }
    mutating func enqueueCrispPatch(_ item: Item) -> BinarySendOutcome {
        guard pendingCrisp == nil else { return BinarySendOutcome(accepted: false) }
        pendingCrisp = item
        return BinarySendOutcome(accepted: true, queuedInPendingCrisp: true, overwrotePendingCrisp: false)
    }
    @discardableResult mutating func discardPendingCrisp() -> Bool {
        guard pendingCrisp != nil else { return false }
        pendingCrisp = nil
        return true
    }
    mutating func enqueueAudio(_ item: Item, maxCount: Int = 3) {
        if pendingAudio.count >= maxCount { pendingAudio.removeFirst() }
        pendingAudio.append(item)
    }
    mutating func clearQueues() {
        pendingControl.removeAll(); pendingAudio.removeAll(); pendingVideo = nil; pendingCrisp = nil
    }
}

/// Shared `NWListener` startup & runtime-failure helper reused by `WebSocketServer` and `QUICServer`.
func startNWListener(
    _ listener: NWListener, queue: DispatchQueue, fallbackPort: UInt16, label: String,
    onReady: @escaping @Sendable (UInt16) -> Void,
    onRuntimeFailure: @escaping @Sendable (String) -> Void
) async throws -> UInt16 {
    try await withCheckedThrowingContinuation { continuation in
        let resumed = OSAllocatedUnfairLock(initialState: false)
        let resumeOnce: @Sendable (Result<UInt16, Error>) -> Bool = { result in
            guard resumed.withLock({ let d = $0; $0 = true; return !d }) else { return false }
            continuation.resume(with: result)
            return true
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                let actualPort = listener.port?.rawValue ?? fallbackPort
                onReady(actualPort)
                _ = resumeOnce(.success(actualPort))
            case .failed(let err):
                listener.cancel()
                if !resumeOnce(.failure(WebSocketServerError.listenerFailed(err.localizedDescription))) { onRuntimeFailure(err.localizedDescription) }
            case .cancelled:
                if !resumeOnce(.failure(WebSocketServerError.listenerFailed("\(label) cancelled"))) { onRuntimeFailure("\(label) cancelled") }
            default: break
            }
        }
        listener.start(queue: queue)
    }
}

/// Authenticated WebSocket client session with v1.3 `AES-256-GCM` E2EE and strict backpressure.
public final class WebSocketClientSession: ClientSession, @unchecked Sendable {
    fileprivate static let log = Logger(subsystem: "com.sunwujie.JustRemote", category: "WebSocket")
    public let id: UUID
    public let remoteIP: String
    public let transport: ClientTransport
    public let wireTransport: String
    public let wireProtocol: String = "ws"
    public let connectedAt: Date

    private enum OutboundItem: Sendable { case rawFrame(Data), appText(Data), appBinary(Data) }

    private struct SendState {
        var core = SessionQueueCore<OutboundItem>()
        var isSending = false
        var e2eeSession: E2EESession?
        var lastPingSentAt: Date?
    }

    private let connection: NWConnection
    private let outboundQueue: DispatchQueue
    private let onClosed: @Sendable (UUID) -> Void
    private let stateLock = OSAllocatedUnfairLock(initialState: SendState())

    init(id: UUID = UUID(), connection: NWConnection, remoteIP: String, transportHint: String?, onClosed: @escaping @Sendable (UUID) -> Void) {
        self.id = id
        self.connection = connection
        self.outboundQueue = DispatchQueue(label: "com.sunwujie.justremote.ws-out.\(id.uuidString.prefix(8))", qos: .userInteractive)
        self.remoteIP = remoteIP
        let detected = NetworkDiscovery.classifyClientAddress(remoteIP)
        self.transport = detected
        self.wireTransport = NetworkDiscovery.resolveWireTransport(for: detected, hint: transportHint)
        self.connectedAt = Date()
        self.onClosed = onClosed
    }

    fileprivate var isClosed: Bool { stateLock.withLock { $0.core.closed } }
    public var isEncrypted: Bool { stateLock.withLock { $0.e2eeSession != nil } }
    public var didCloseCleanly: Bool { stateLock.withLock { $0.core.closedCleanly } }
    public var hasPendingVideo: Bool { stateLock.withLock { $0.core.pendingVideo != nil } }
    public var hasPendingCrisp: Bool { stateLock.withLock { $0.core.pendingCrisp != nil } }
    public var isOutboundQueueSaturated: Bool { stateLock.withLock { $0.core.pendingVideo != nil || $0.core.pendingControl.count >= 8 } }
    public var overwrittenCrispFrames: UInt64 { stateLock.withLock { $0.core.overwrittenCrispCount } }
    public var lastRTTMs: Double? { stateLock.withLock { $0.core.lastRTTMs } }
    public var lastActivityAt: Date { stateLock.withLock { $0.core.lastActivityAt } }

    func recordActivity() { let now = Date(); stateLock.withLock { $0.core.lastActivityAt = now } }
    public func recordRTT(ms: Double) { stateLock.withLock { $0.core.lastRTTMs = ms } }
    func activateE2EE(_ session: E2EESession) { stateLock.withLock { $0.e2eeSession = session } }
    func e2eeSession() -> E2EESession? { stateLock.withLock { $0.e2eeSession } }

    func sendHandshakeText(_ text: String) {
        enqueueReliable(.rawFrame(WebSocketCodec.encode(opcode: .text, payload: Data(text.utf8))))
    }

    public func sendText(_ text: String) { enqueueReliable(.appText(Data(text.utf8))) }

    @discardableResult
    public func sendBinary(_ payload: Data, priority: BinaryFramePriority) -> Bool {
        sendBinaryWithOutcome(payload, priority: priority).accepted
    }

    @discardableResult
    public func sendBinaryWithOutcome(_ payload: Data, priority: BinaryFramePriority) -> BinarySendOutcome {
        let (immediate, outcome): ((OutboundItem, E2EESession?)?, BinarySendOutcome) = stateLock.withLock { s in
            guard !s.core.closed else { return (nil, BinarySendOutcome(accepted: false)) }
            let item = OutboundItem.appBinary(payload)
            if !s.isSending { s.isSending = true; return ((item, s.e2eeSession), BinarySendOutcome(accepted: true)) }
            switch priority {
            case .video: return (nil, s.core.enqueueVideo(item))
            case .audio: s.core.enqueueAudio(item); return (nil, BinarySendOutcome(accepted: true))
            case .crisp: return (nil, s.core.enqueueCrisp(item))
            case .crispPatch: return (nil, s.core.enqueueCrispPatch(item))
            }
        }
        if let (item, e2ee) = immediate { scheduleSealAndSend(item, e2ee: e2ee) }
        return outcome
    }

    @discardableResult public func discardPendingCrisp() -> Bool { stateLock.withLock { $0.core.discardPendingCrisp() } }

    public func sendPing() {
        let now = Date()
        stateLock.withLock { $0.lastPingSentAt = now }
        enqueueReliable(.rawFrame(WebSocketCodec.encode(opcode: .ping, payload: Data("jr".utf8))))
    }

    func sendPong(payload: Data) { enqueueReliable(.rawFrame(WebSocketCodec.encode(opcode: .pong, payload: payload))) }

    func handlePong() {
        stateLock.withLock { s in
            if let sent = s.lastPingSentAt { s.core.lastRTTMs = max(0.1, Date().timeIntervalSince(sent) * 1000.0) }
        }
    }

    public func close(code: UInt16 = 1000, reason: String = "") {
        var payload = Data()
        var bigCode = code.bigEndian
        withUnsafeBytes(of: &bigCode) { payload.append(contentsOf: $0) }
        if !reason.isEmpty { payload.append(Data(reason.utf8)) }
        let closeFrame = WebSocketCodec.encode(opcode: .close, payload: payload)

        let alreadyClosed = stateLock.withLock { s -> Bool in
            if s.core.closed { return true }
            s.core.closed = true; s.core.closedCleanly = (code == 1000 || code == 1001); s.core.clearQueues()
            return false
        }
        guard !alreadyClosed else { return }
        Self.log.notice("WebSocket closed code=\(code) encrypted=\(self.isEncrypted) age=\(Int(-self.connectedAt.timeIntervalSinceNow))s")

        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let cancelOnce: @Sendable () -> Void = { [connection] in
            if cancelled.withLock({ let d = $0; $0 = true; return !d }) { connection.cancel() }
        }
        connection.send(content: closeFrame, completion: .contentProcessed { _ in cancelOnce() })
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(250), execute: cancelOnce)
        onClosed(id)
    }

    public func markClosed(_ cause: StaticString) {
        let shouldNotify = stateLock.withLock { s -> Bool in
            guard !s.core.closed else { return false }
            s.core.closed = true; s.core.clearQueues()
            return true
        }
        guard shouldNotify else { return }
        Self.log.notice("Transport ended cause=\(String(describing: cause), privacy: .public) encrypted=\(self.isEncrypted) age=\(Int(-self.connectedAt.timeIntervalSinceNow))s")
        connection.cancel()
        onClosed(id)
    }

    private func enqueueReliable(_ item: OutboundItem) {
        let immediate: (OutboundItem, E2EESession?)? = stateLock.withLock { s in
            guard !s.core.closed else { return nil }
            if s.isSending { s.core.enqueueControl(item, maxCount: 64); return nil }
            s.isSending = true
            return (item, s.e2eeSession)
        }
        if let (next, e2ee) = immediate { scheduleSealAndSend(next, e2ee: e2ee) }
    }

    private func scheduleSealAndSend(_ item: OutboundItem, e2ee: E2EESession?) {
        outboundQueue.async { [weak self] in
            guard let self else { return }
            guard let (header, payload) = Self.encodeWireItem(item, e2ee: e2ee) else {
                self.handleSendCompleted(error: nil)
                return
            }
            if payload.isEmpty {
                self.connection.send(content: header, completion: .contentProcessed { [weak self] in self?.handleSendCompleted(error: $0) })
            } else {
                self.connection.batch {
                    self.connection.send(content: header, completion: .idempotent)
                    self.connection.send(content: payload, completion: .contentProcessed { [weak self] in self?.handleSendCompleted(error: $0) })
                }
            }
        }
    }

    private static func encodeWireItem(_ item: OutboundItem, e2ee: E2EESession?) -> (header: Data, payload: Data)? {
        switch item {
        case .rawFrame(let frame): return (frame, Data())
        case .appText(let utf8):
            guard let e2ee else { return (Data(), Data()) }
            guard let env = try? e2ee.seal(opcode: .textJSON, plaintext: utf8) else { return nil }
            return (WebSocketCodec.encodeHeader(opcode: .binary, payloadLength: env.count), env)
        case .appBinary(let jr):
            guard let e2ee else { return (Data(), Data()) }
            guard let env = try? e2ee.seal(opcode: .binaryJR, plaintext: jr) else { return nil }
            return (WebSocketCodec.encodeHeader(opcode: .binary, payloadLength: env.count), env)
        }
    }

    private func handleSendCompleted(error: NWError?) {
        if error != nil { markClosed("sendError"); return }
        let next: (OutboundItem, E2EESession?)? = stateLock.withLock { s in
            guard !s.core.closed else { s.isSending = false; return nil }
            if !s.core.pendingControl.isEmpty { return (s.core.pendingControl.removeFirst(), s.e2eeSession) }
            if !s.core.pendingAudio.isEmpty { return (s.core.pendingAudio.removeFirst(), s.e2eeSession) }
            if let v = s.core.pendingVideo { s.core.pendingVideo = nil; return (v, s.e2eeSession) }
            if let c = s.core.pendingCrisp { s.core.pendingCrisp = nil; return (c, s.e2eeSession) }
            s.isSending = false
            return nil
        }
        if let (item, e2ee) = next { scheduleSealAndSend(item, e2ee: e2ee) }
    }
}

public enum WebSocketServerError: Error, Sendable {
    case alreadyRunning, invalidPort(UInt16), listenerFailed(String)
}

/// Zero-dependency HTTP/1.1 + RFC 6455 WebSocket server with v1.3 E2EE, rate limiting, and Bonjour discovery.
public final class WebSocketServer: @unchecked Sendable {
    public struct Configuration: Sendable {
        public var port: UInt16
        public var hostName: String
        public var appVersion: String
        public var pingIntervalSeconds: TimeInterval
        public var idleTimeoutSeconds: TimeInterval
        public var authTimeoutSeconds: TimeInterval
        public var advertiseBonjour: Bool

        public init(
            port: UInt16 = 9876,
            hostName: String = Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
            appVersion: String = JustRemoteProtocol.appVersion,
            pingIntervalSeconds: TimeInterval = 8.0,
            idleTimeoutSeconds: TimeInterval = 22.0,
            authTimeoutSeconds: TimeInterval = 5.0,
            advertiseBonjour: Bool = true
        ) {
            self.port = port; self.hostName = hostName; self.appVersion = appVersion
            self.pingIntervalSeconds = max(0.05, pingIntervalSeconds)
            self.idleTimeoutSeconds = max(0.15, idleTimeoutSeconds)
            self.authTimeoutSeconds = max(0.25, authTimeoutSeconds)
            self.advertiseBonjour = advertiseBonjour
        }
    }

    public var quicDiscoveryInfo: (@Sendable () -> (port: UInt16, certSHA256: String)?)?
    public var onActiveSessionChanged: (@Sendable () -> Void)?
    public var onTextMessage: (@Sendable (any ClientSession, String) -> Void)?
    public var onBinaryMessage: (@Sendable (any ClientSession, Data) -> Void)?
    public var onListenerFailed: (@Sendable (_ errorDescription: String) -> Void)?

    public let rateLimiter: AuthRateLimiter
    private let authStore: AuthStore
    private let queue = DispatchQueue(label: "com.sunwujie.justremote.ws-server", qos: .userInteractive)

    private struct ServerState {
        var config: Configuration
        var listener: NWListener?
        var boundPort: UInt16 = 0
        var isRunning = false
        var session: (any ClientSession)?
        var pingTimer: DispatchSourceTimer?
    }

    private let stateLock: OSAllocatedUnfairLock<ServerState>

    public init(configuration: Configuration = Configuration(), authStore: AuthStore, rateLimiter: AuthRateLimiter = AuthRateLimiter()) {
        self.authStore = authStore
        self.rateLimiter = rateLimiter
        self.stateLock = OSAllocatedUnfairLock(initialState: ServerState(config: configuration))
    }

    public var isRunning: Bool { stateLock.withLock { $0.isRunning } }
    public var boundPort: UInt16 { stateLock.withLock { $0.boundPort } }
    var activeSession: (any ClientSession)? { stateLock.withLock { $0.session } }
    public var connectedSessions: [any ClientSession] { activeSession.map { [$0] } ?? [] }

    @discardableResult
    public func start() async throws -> UInt16 {
        let (requestedPort, advertiseBonjour, serviceName) = try stateLock.withLock { s -> (UInt16, Bool, String) in
            if s.isRunning { throw WebSocketServerError.alreadyRunning }
            return (s.config.port, s.config.advertiseBonjour, s.config.hostName)
        }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.serviceClass = .interactiveVideo
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true; tcp.disableAckStretching = true; tcp.enableKeepalive = true; tcp.keepaliveIdle = 15
        }

        let listener: NWListener
        if requestedPort == 0 {
            listener = try NWListener(using: params)
        } else {
            guard let nwPort = NWEndpoint.Port(rawValue: requestedPort) else { throw WebSocketServerError.invalidPort(requestedPort) }
            listener = try NWListener(using: params, on: nwPort)
        }

        if advertiseBonjour {
            var txt = NWTXTRecord()
            txt["host"] = serviceName; txt["v"] = "\(JustRemoteProtocol.version)"; txt["e2ee"] = "1.3"; txt["app"] = "JustRemote"
            if requestedPort > 0 { txt["port"] = "\(requestedPort)" }
            listener.service = NWListener.Service(name: serviceName, type: "_justremote._tcp", txtRecord: txt)
        }
        listener.newConnectionHandler = { [weak self] in self?.handleNewConnection($0) }

        return try await startNWListener(
            listener, queue: queue, fallbackPort: requestedPort, label: "Listener",
            onReady: { [weak self] actualPort in
                self?.stateLock.withLock { $0.listener = listener; $0.boundPort = actualPort; $0.isRunning = true }
                self?.startPingTimer()
            },
            onRuntimeFailure: { [weak self] reason in
                let wasRunning = self?.stateLock.withLock { s -> Bool in
                    guard s.listener === listener else { return false }
                    let prev = s.isRunning; s.isRunning = false; s.listener = nil
                    return prev
                } ?? false
                if wasRunning { self?.onListenerFailed?(reason) }
            }
        )
    }

    public func stop() {
        let (listener, session, timer) = stateLock.withLock { s -> (NWListener?, (any ClientSession)?, DispatchSourceTimer?) in
            defer { s.listener = nil; s.isRunning = false; s.boundPort = 0; s.session = nil; s.pingTimer = nil }
            return (s.listener, s.session, s.pingTimer)
        }
        timer?.cancel(); listener?.cancel()
        session?.close(code: 1001, reason: "Server stopped")
    }

    public func broadcastText(_ text: String) { activeSession?.sendText(text) }

    @discardableResult
    public func disconnectClient(id: UUID, reason: String = "Disconnected by host") -> Bool {
        guard let target = activeSession, target.id == id else { return false }
        target.close(code: 1008, reason: reason)
        return true
    }

    public func disconnectAllClients(reason: String = "Token regenerated") { activeSession?.close(code: 4001, reason: reason) }
    public func activateExternalSession(_ session: any ClientSession) { activate(session) }

    public func removeExternalSession(id: UUID) {
        let removed = stateLock.withLock { s -> Bool in
            guard s.session?.id == id else { return false }
            s.session = nil
            return true
        }
        if removed { onActiveSessionChanged?() }
    }

    private func activate(_ session: any ClientSession) {
        let (accepted, previous) = stateLock.withLock { s -> (Bool, (any ClientSession)?) in
            guard s.isRunning else { return (false, nil) }
            let prev = s.session; s.session = session
            return (true, prev)
        }
        guard accepted else { session.close(code: 1001, reason: "Server stopped"); return }
        previous?.close(code: 1008, reason: "Replaced by another device")
        onActiveSessionChanged?()
    }

    private func startPingTimer() {
        let (pingInterval, idleTimeout) = stateLock.withLock { ($0.config.pingIntervalSeconds, $0.config.idleTimeoutSeconds) }
        let checkInterval = max(0.05, min(pingInterval / 2.0, 4.0))
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + checkInterval, repeating: checkInterval)
        timer.setEventHandler { [weak self] in
            guard let session = self?.activeSession else { return }
            let silent = Date().timeIntervalSince(session.lastActivityAt)
            if silent >= idleTimeout { session.markClosed("idleTimeout") }
            else if silent >= pingInterval { session.sendPing() }
        }
        stateLock.withLock { $0.pingTimer?.cancel(); $0.pingTimer = timer }
        timer.resume()
    }

    private func handleNewConnection(_ connection: NWConnection) {
        let remoteIP = NetworkDiscovery.extractRemoteIP(from: connection.endpoint)
        connection.start(queue: queue)
        let headerTimeout = DispatchSource.makeTimerSource(queue: queue)
        headerTimeout.schedule(deadline: .now() + .seconds(5))
        headerTimeout.setEventHandler { [weak headerTimeout] in headerTimeout?.cancel(); connection.cancel() }
        headerTimeout.resume()
        readHTTPRequest(connection: connection, remoteIP: remoteIP, buffer: Data(), headerTimeout: headerTimeout)
    }

    private func readHTTPRequest(connection: NWConnection, remoteIP: String, buffer: Data, headerTimeout: DispatchSourceTimer) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else { headerTimeout.cancel(); connection.cancel(); return }
            var acc = buffer
            if let data, !data.isEmpty { acc.append(data) }
            if let range = acc.range(of: Data([0x0D, 0x0A, 0x0D, 0x0A])) {
                headerTimeout.cancel()
                guard let req = HTTPRequestHead.parse(from: acc.subdata(in: 0..<range.lowerBound)) else {
                    self.sendJSON(connection, status: "400 Bad Request", json: #"{"error":"bad_request"}"#)
                    return
                }
                self.routeHTTPRequest(req, trailingData: Data(acc[range.upperBound...]), connection: connection, remoteIP: remoteIP)
                return
            }
            if acc.count > 65536 {
                headerTimeout.cancel()
                self.sendJSON(connection, status: "431 Request Header Fields Too Large", json: #"{"error":"headers_too_large"}"#)
                return
            }
            if isComplete { headerTimeout.cancel(); connection.cancel(); return }
            self.readHTTPRequest(connection: connection, remoteIP: remoteIP, buffer: acc, headerTimeout: headerTimeout)
        }
    }

    private func routeHTTPRequest(_ request: HTTPRequestHead, trailingData: Data, connection: NWConnection, remoteIP: String) {
        let cors: [String: String] = [
            "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Methods": "GET, OPTIONS",
            "Access-Control-Allow-Headers": "Content-Type, Authorization", "Cache-Control": "no-store"
        ]
        if request.method == "OPTIONS" {
            sendHTTPResponse(connection: connection, status: "204 No Content", contentType: "text/plain", extraHeaders: cors.merging(["Access-Control-Max-Age": "600"]) { $1 }, body: Data())
            return
        }
        guard request.method == "GET" || request.method == "HEAD" else {
            sendJSON(connection, status: "405 Method Not Allowed", json: #"{"error":"method_not_allowed"}"#)
            return
        }
        let cfg = stateLock.withLock { $0.config }
        switch request.path {
        case "/":
            let obj: [String: Any] = ["ok": true, "app": "JustRemote", "version": cfg.appVersion, "protocolVersion": JustRemoteProtocol.version, "e2ee": "1.3", "hostName": cfg.hostName, "nativeOnly": true]
            sendJSONObject(connection, obj, extraHeaders: ["Cache-Control": "no-store"], headOnly: request.method == "HEAD")
        case "/api/ping":
            var obj: [String: Any] = ["ok": true, "app": "JustRemote", "version": cfg.appVersion, "protocolVersion": JustRemoteProtocol.version, "e2ee": "1.3", "hostName": cfg.hostName, "ts": Int64(Date().timeIntervalSince1970 * 1000)]
            if let q = quicDiscoveryInfo?() { obj["quicPort"] = Int(q.port); obj["quicCertSHA256"] = q.certSHA256 }
            sendJSONObject(connection, obj, extraHeaders: cors, headOnly: request.method == "HEAD")
        case "/api/info":
            sendJSON(connection, status: "403 Forbidden", extraHeaders: cors, json: #"{"error":"e2ee_required","message":"Plaintext token endpoints are disabled; connect via /ws?v=1.3"}"#)
        case "/ws":
            handleWebSocketUpgrade(request, trailingData: trailingData, connection: connection, remoteIP: remoteIP)
        default:
            sendJSON(connection, status: "404 Not Found", json: #"{"error":"not_found"}"#)
        }
    }

    private func handleWebSocketUpgrade(_ request: HTTPRequestHead, trailingData: Data, connection: NWConnection, remoteIP: String) {
        if rateLimiter.isBlocked(ip: remoteIP) {
            sendJSON(connection, status: "429 Too Many Requests", extraHeaders: ["Access-Control-Allow-Origin": "*", "Retry-After": "60"], json: #"{"error":"rate_limited","message":"Too many failed authentication attempts"}"#)
            return
        }
        guard request.queryItems["v"] == "1.3" else {
            sendJSON(connection, status: "403 Forbidden", extraHeaders: ["Access-Control-Allow-Origin": "*"], json: #"{"error":"e2ee_required","message":"Plaintext WebSocket auth is disabled; use /ws?v=1.3"}"#)
            return
        }
        guard request.header("upgrade")?.lowercased() == "websocket", let key = request.header("sec-websocket-key"), !key.isEmpty else {
            sendJSON(connection, status: "400 Bad Request", json: #"{"error":"invalid_websocket_upgrade"}"#)
            return
        }

        let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(WebSocketCodec.computeAcceptKey(for: key))\r\n\r\n"
        let session = WebSocketClientSession(connection: connection, remoteIP: remoteIP, transportHint: request.queryItems["transport"]) { [weak self] closedID in
            self?.removeExternalSession(id: closedID)
        }
        let authTimeout = stateLock.withLock { $0.config.authTimeoutSeconds }

        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { connection.cancel(); return }
            let handshake = E2EESession.ServerHandshake()
            let reader = WebSocketFrameReader(
                session: session, connection: connection, queue: self.queue, initialBuffer: trailingData,
                handshake: handshake, authTimeoutSeconds: authTimeout, authStore: self.authStore, rateLimiter: self.rateLimiter,
                onAuthenticated: { [weak self] in self?.activate($0) },
                onText: { [weak self] in self?.onTextMessage?(session, $0) },
                onBinary: { [weak self] in self?.onBinaryMessage?(session, $0) }
            )
            if let data = try? JSONEncoder().encode(handshake.challengeMessage), let text = String(data: data, encoding: .utf8) {
                session.sendHandshakeText(text)
            }
            reader.start()
        })
    }

    private func sendJSON(_ connection: NWConnection, status: String, extraHeaders: [String: String] = [:], json: String) {
        sendHTTPResponse(connection: connection, status: status, contentType: "application/json; charset=utf-8", extraHeaders: extraHeaders, body: Data(json.utf8))
    }

    private func sendJSONObject(_ connection: NWConnection, _ obj: [String: Any], extraHeaders: [String: String], headOnly: Bool) {
        let body = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8)
        sendHTTPResponse(connection: connection, status: "200 OK", contentType: "application/json; charset=utf-8", extraHeaders: extraHeaders, body: headOnly ? Data() : body)
    }

    private func sendHTTPResponse(connection: NWConnection, status: String, contentType: String, extraHeaders: [String: String] = [:], body: Data) {
        var lines = ["HTTP/1.1 \(status)", "Content-Type: \(contentType)", "Content-Length: \(body.count)", "Connection: close"]
        extraHeaders.forEach { lines.append("\($0.key): \($0.value)") }
        var packet = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        packet.append(body)
        connection.send(content: packet, completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// Per-connection WebSocket frame reader, RFC 6455 assembler, and v1.3 E2EE auth/decrypt pipeline.
private final class WebSocketFrameReader: @unchecked Sendable {
    private static let maxPreAuthFrameBytes: UInt64 = 65_536
    private let session: WebSocketClientSession
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var buffer: Data
    private var assembler = WebSocketFrameAssembler()
    private var pendingHandshake: E2EESession.ServerHandshake?
    private let authTimeoutSeconds: TimeInterval
    private var authTimer: DispatchSourceTimer?
    private let authStore: AuthStore
    private let rateLimiter: AuthRateLimiter
    private let onAuthenticated: @Sendable (WebSocketClientSession) -> Void
    private let onText: @Sendable (String) -> Void
    private let onBinary: @Sendable (Data) -> Void

    init(
        session: WebSocketClientSession, connection: NWConnection, queue: DispatchQueue, initialBuffer: Data,
        handshake: E2EESession.ServerHandshake, authTimeoutSeconds: TimeInterval, authStore: AuthStore, rateLimiter: AuthRateLimiter,
        onAuthenticated: @escaping @Sendable (WebSocketClientSession) -> Void,
        onText: @escaping @Sendable (String) -> Void, onBinary: @escaping @Sendable (Data) -> Void
    ) {
        self.session = session; self.connection = connection; self.queue = queue; self.buffer = initialBuffer
        self.pendingHandshake = handshake; self.authTimeoutSeconds = authTimeoutSeconds
        self.authStore = authStore; self.rateLimiter = rateLimiter
        self.onAuthenticated = onAuthenticated; self.onText = onText; self.onBinary = onBinary
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + authTimeoutSeconds)
        timer.setEventHandler { [weak self] in
            guard let self, self.pendingHandshake != nil else { return }
            self.pendingHandshake = nil
            self.cancelAuthTimer()
            self.session.close(code: 4008, reason: "Auth timeout")
        }
        authTimer = timer
        timer.resume()
        if !buffer.isEmpty, !processBuffer() { return }
        receiveNext()
    }

    private func cancelAuthTimer() { authTimer?.cancel(); authTimer = nil }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
            guard !session.isClosed else { return }
            if error != nil { cancelAuthTimer(); session.markClosed("receiveError"); return }
            if let data, !data.isEmpty {
                let maxBuf = Int(pendingHandshake != nil ? Self.maxPreAuthFrameBytes : WebSocketCodec.maxPayloadBytes) + 64
                if buffer.count + data.count > maxBuf { cancelAuthTimer(); session.close(code: 1009, reason: "Frame too large"); return }
                buffer.append(data)
                if !processBuffer() { return }
            }
            if isComplete { cancelAuthTimer(); session.markClosed("peerClosed"); return }
            receiveNext()
        }
    }

    private func processBuffer() -> Bool {
        do {
            let maxLen = pendingHandshake != nil ? Self.maxPreAuthFrameBytes : WebSocketCodec.maxPayloadBytes
            for frame in try WebSocketCodec.decode(from: &buffer, maxPayloadBytes: maxLen) {
                session.recordActivity()
                guard let event = try assembler.ingest(frame) else { continue }
                switch event {
                case .ping(let p): session.sendPong(payload: p)
                case .pong: session.handlePong()
                case .close: cancelAuthTimer(); session.close(code: 1000); return false
                case .text(let str):
                    if let handshake = pendingHandshake {
                        if !handleAuthResponse(str, handshake: handshake) { return false }
                    } else {
                        session.close(code: 1002, reason: "Plaintext frame forbidden after E2EE auth")
                        return false
                    }
                case .binary(let bin):
                    guard pendingHandshake == nil, let e2ee = session.e2eeSession() else {
                        cancelAuthTimer(); session.close(code: 1002, reason: "Expected authResponse"); return false
                    }
                    do {
                        let (innerOp, plaintext) = try e2ee.open(envelope: bin)
                        if innerOp == .textJSON {
                            guard let text = String(data: plaintext, encoding: .utf8) else {
                                session.close(code: 1002, reason: "Invalid decrypted UTF-8"); return false
                            }
                            onText(text)
                        } else {
                            onBinary(plaintext)
                        }
                    } catch {
                        WebSocketClientSession.log.error("Rejected invalid encrypted frame")
                        session.close(code: 1002, reason: "Invalid encrypted frame")
                        return false
                    }
                }
            }
            return true
        } catch {
            cancelAuthTimer(); session.close(code: 1002, reason: "Protocol error"); return false
        }
    }

    private func handleAuthResponse(_ jsonText: String, handshake: E2EESession.ServerHandshake) -> Bool {
        cancelAuthTimer()
        pendingHandshake = nil
        guard let data = jsonText.data(using: .utf8),
              let response = try? JSONDecoder().decode(AuthResponseMessage.self, from: data),
              response.type == "authResponse" else {
            let tripped = rateLimiter.recordFailure(ip: session.remoteIP)
            session.close(code: tripped ? 4029 : 4001, reason: tripped ? "Rate limited" : "Invalid authResponse")
            return false
        }
        do {
            let (e2eeSession, okMsg) = try handshake.complete(response: response, pairingToken: authStore.currentToken)
            if let okData = try? JSONEncoder().encode(okMsg), let okText = String(data: okData, encoding: .utf8) {
                session.sendHandshakeText(okText)
            }
            session.activateE2EE(e2eeSession)
            onAuthenticated(session)
            return !session.isClosed
        } catch {
            let tripped = rateLimiter.recordFailure(ip: session.remoteIP)
            session.close(code: tripped ? 4029 : 4001, reason: tripped ? "Rate limited" : "Unauthorized")
            return false
        }
    }
}
