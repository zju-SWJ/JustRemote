import CryptoKit
import Foundation
import Network
import os

public enum WebSocketCodecError: Error, Equatable, Sendable {
    case invalidOpcode(UInt8)
    case payloadTooLarge(UInt64)
    case protocolViolation(String)
}

/// Pure RFC 6455 WebSocket frame encoder/decoder and handshake helper.
public enum WebSocketCodec {
    public enum Opcode: UInt8, Sendable, Equatable {
        case continuation = 0x0
        case text = 0x1
        case binary = 0x2
        case close = 0x8
        case ping = 0x9
        case pong = 0xA

        public var isControl: Bool {
            rawValue >= 0x8
        }
    }

    public struct Frame: Sendable, Equatable {
        public let fin: Bool
        public let opcode: Opcode
        public let payload: Data

        public init(fin: Bool = true, opcode: Opcode, payload: Data = Data()) {
            self.fin = fin
            self.opcode = opcode
            self.payload = payload
        }
    }

    public static let maxPayloadBytes: UInt64 = 32 * 1024 * 1024
    private static let websocketGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    /// Computes RFC 6455 `Sec-WebSocket-Accept` from `Sec-WebSocket-Key`.
    public static func computeAcceptKey(for clientKey: String) -> String {
        let combined = Data((clientKey.trimmingCharacters(in: .whitespacesAndNewlines) + websocketGUID).utf8)
        let digest = Insecure.SHA1.hash(data: combined)
        return Data(digest).base64EncodedString()
    }

    /// Encodes only the 2–10 byte unmasked RFC 6455 frame header so server->client sends can pair
    /// `[header, payload]` in `NWConnection.batch` with zero full-frame heap copy!
    public static func encodeHeader(
        opcode: Opcode,
        payloadLength: Int,
        fin: Bool = true
    ) -> Data {
        var header = Data()
        header.reserveCapacity(10)

        let firstByte: UInt8 = (fin ? 0x80 : 0x00) | (opcode.rawValue & 0x0F)
        header.append(firstByte)

        if payloadLength < 126 {
            header.append(UInt8(payloadLength))
        } else if payloadLength <= Int(UInt16.max) {
            header.append(126)
            var len = UInt16(payloadLength).bigEndian
            withUnsafeBytes(of: &len) { header.append(contentsOf: $0) }
        } else {
            header.append(127)
            var len = UInt64(payloadLength).bigEndian
            withUnsafeBytes(of: &len) { header.append(contentsOf: $0) }
        }
        return header
    }

    /// Encodes a single RFC 6455 WebSocket frame.
    public static func encode(
        opcode: Opcode,
        payload: Data,
        fin: Bool = true,
        maskKey: [UInt8]? = nil
    ) -> Data {
        var header = Data()
        header.reserveCapacity(14 + payload.count)

        let firstByte: UInt8 = (fin ? 0x80 : 0x00) | (opcode.rawValue & 0x0F)
        header.append(firstByte)

        let maskBit: UInt8 = (maskKey != nil) ? 0x80 : 0x00
        let count = payload.count

        if count < 126 {
            header.append(maskBit | UInt8(count))
        } else if count <= Int(UInt16.max) {
            header.append(maskBit | 126)
            var len = UInt16(count).bigEndian
            withUnsafeBytes(of: &len) { header.append(contentsOf: $0) }
        } else {
            header.append(maskBit | 127)
            var len = UInt64(count).bigEndian
            withUnsafeBytes(of: &len) { header.append(contentsOf: $0) }
        }

        if let mask = maskKey, mask.count == 4 {
            header.append(contentsOf: mask)
            var masked = Data(count: count)
            masked.withUnsafeMutableBytes { dstRaw in
                payload.withUnsafeBytes { srcRaw in
                    guard let dst = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let src = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        return
                    }
                    for i in 0..<count {
                        dst[i] = src[i] ^ mask[i & 3]
                    }
                }
            }
            header.append(masked)
        } else {
            header.append(payload)
        }

        return header
    }

    /// Decodes zero or more complete frames from `buffer`, consuming only decoded bytes.
    public static func decode(
        from buffer: inout Data,
        maxPayloadBytes: UInt64 = WebSocketCodec.maxPayloadBytes
    ) throws -> [Frame] {
        var frames: [Frame] = []
        var offset = 0
        let total = buffer.count

        try buffer.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }

            while total - offset >= 2 {
                let b0 = ptr[offset]
                let b1 = ptr[offset + 1]

                if (b0 & 0x70) != 0 {
                    throw WebSocketCodecError.protocolViolation("Non-zero RSV bits without negotiated extension")
                }

                let fin = (b0 & 0x80) != 0
                let rawOpcode = b0 & 0x0F
                guard let opcode = Opcode(rawValue: rawOpcode) else {
                    throw WebSocketCodecError.invalidOpcode(rawOpcode)
                }

                let masked = (b1 & 0x80) != 0
                var payloadLen = UInt64(b1 & 0x7F)
                var cursor = offset + 2

                if opcode.isControl {
                    if !fin {
                        throw WebSocketCodecError.protocolViolation("Fragmented control frame")
                    }
                    if payloadLen > 125 {
                        throw WebSocketCodecError.protocolViolation("Control frame payload exceeds 125 bytes")
                    }
                }

                if payloadLen == 126 {
                    guard total - cursor >= 2 else { break }
                    payloadLen = (UInt64(ptr[cursor]) << 8) | UInt64(ptr[cursor + 1])
                    cursor += 2
                } else if payloadLen == 127 {
                    guard total - cursor >= 8 else { break }
                    var len64: UInt64 = 0
                    for i in 0..<8 {
                        len64 = (len64 << 8) | UInt64(ptr[cursor + i])
                    }
                    if (len64 & (UInt64(1) << 63)) != 0 {
                        throw WebSocketCodecError.protocolViolation("64-bit payload length MSB must be 0")
                    }
                    payloadLen = len64
                    cursor += 8
                }

                if payloadLen > maxPayloadBytes {
                    throw WebSocketCodecError.payloadTooLarge(payloadLen)
                }

                let maskBytes = masked ? 4 : 0
                let needed = UInt64(maskBytes) + payloadLen
                if UInt64(total - cursor) < needed {
                    break
                }

                var mask: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
                if masked {
                    mask = (ptr[cursor], ptr[cursor + 1], ptr[cursor + 2], ptr[cursor + 3])
                    cursor += 4
                }

                let intLen = Int(payloadLen)
                var payload = Data(count: intLen)
                if intLen > 0 {
                    payload.withUnsafeMutableBytes { dstRaw in
                        guard let dst = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                        if masked {
                            let maskArr = [mask.0, mask.1, mask.2, mask.3]
                            for i in 0..<intLen {
                                dst[i] = ptr[cursor + i] ^ maskArr[i & 3]
                            }
                        } else {
                            dst.update(from: ptr.advanced(by: cursor), count: intLen)
                        }
                    }
                }

                frames.append(Frame(fin: fin, opcode: opcode, payload: payload))
                offset = cursor + intLen
            }
        }

        if offset > 0 {
            buffer.removeSubrange(0..<offset)
        }
        return frames
    }
}

/// Pure RFC 6455 Section 5.4 fragmented message assembler with bounded memory and interleaved control frame support.
public struct WebSocketFrameAssembler: Sendable {
    public enum Event: Sendable, Equatable {
        case text(String)
        case binary(Data)
        case ping(Data)
        case pong(Data)
        case close(Data)
    }

    private var fragmentedOpcode: WebSocketCodec.Opcode?
    private var fragmentedBuffer = Data()
    private let maxMessageBytes: Int

    public init(maxMessageBytes: Int = Int(WebSocketCodec.maxPayloadBytes)) {
        self.maxMessageBytes = maxMessageBytes
    }

    public mutating func ingest(_ frame: WebSocketCodec.Frame) throws -> Event? {
        switch frame.opcode {
        case .ping:
            return .ping(frame.payload)
        case .pong:
            return .pong(frame.payload)
        case .close:
            return .close(frame.payload)
        case .text, .binary:
            if fragmentedOpcode != nil {
                throw WebSocketCodecError.protocolViolation("New data frame started while fragmented message in progress")
            }
            if frame.fin {
                return try makeDataEvent(opcode: frame.opcode, payload: frame.payload)
            } else {
                if frame.payload.count > maxMessageBytes {
                    throw WebSocketCodecError.payloadTooLarge(UInt64(frame.payload.count))
                }
                fragmentedOpcode = frame.opcode
                fragmentedBuffer = frame.payload
                return nil
            }
        case .continuation:
            guard let op = fragmentedOpcode else {
                throw WebSocketCodecError.protocolViolation("Unexpected continuation frame")
            }
            if fragmentedBuffer.count + frame.payload.count > maxMessageBytes {
                fragmentedOpcode = nil
                fragmentedBuffer.removeAll(keepingCapacity: false)
                throw WebSocketCodecError.payloadTooLarge(UInt64(fragmentedBuffer.count + frame.payload.count))
            }
            fragmentedBuffer.append(frame.payload)
            if frame.fin {
                let complete = fragmentedBuffer
                fragmentedBuffer.removeAll(keepingCapacity: false)
                fragmentedOpcode = nil
                return try makeDataEvent(opcode: op, payload: complete)
            }
            return nil
        }
    }

    private func makeDataEvent(opcode: WebSocketCodec.Opcode, payload: Data) throws -> Event {
        switch opcode {
        case .text:
            guard let str = String(data: payload, encoding: .utf8) else {
                throw WebSocketCodecError.protocolViolation("Invalid UTF-8 text payload")
            }
            return .text(str)
        case .binary:
            return .binary(payload)
        default:
            throw WebSocketCodecError.protocolViolation("Unexpected data opcode")
        }
    }
}

public struct HTTPRequestHead: Sendable {
    public let method: String
    public let rawTarget: String
    public let path: String
    public let queryItems: [String: String]
    public let headers: [String: String]

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    public static func parse(from headerData: Data) -> HTTPRequestHead? {
        guard let raw = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = raw.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var path = rawTarget
        var queryItems: [String: String] = [:]
        if let components = URLComponents(string: "http://localhost" + rawTarget) {
            path = components.path.isEmpty ? "/" : components.path
            for item in components.queryItems ?? [] {
                queryItems[item.name] = item.value ?? ""
            }
        } else if let qIdx = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<qIdx])
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        return HTTPRequestHead(
            method: method,
            rawTarget: rawTarget,
            path: path,
            queryItems: queryItems,
            headers: headers
        )
    }
}

public enum BinaryFramePriority: Sendable {
    /// Dynamic JPEG / dirty-rect frame — dropped immediately if connection is busy.
    case dynamic
    /// Inter-frame H.264/HEVC access unit — buffers up to 1 pending slot so transient control/crisp packets never break the DPB P-frame chain.
    case video
    /// Low-latency AAC-LC audio packet — tiny drop-oldest ring (max 3 packets ≈ 64ms) so audio never stalls video or drifts.
    case audio
    /// High-clarity viewport crisp tile — latest-wins queued if connection is currently sending.
    case crisp
    /// Reliable binary payload (e.g., clipboard image frameType=6) — queued cleanly without colliding with crisp tiles.
    case reliable
}

/// Detailed result of enqueuing a binary frame on `WebSocketClientSession`.
public struct BinarySendOutcome: Sendable, Equatable {
    public let accepted: Bool
    /// True when `.crisp` was parked in `pendingCrisp` (instead of dispatched immediately onto the socket).
    public let queuedInPendingCrisp: Bool
    /// True when `.crisp` replaced an unsent `pendingCrisp` slot under outbound congestion
    /// (signaling `RemoteEngine` to evict any overwritten micro-dirty `frameId` and schedule a full crisp recovery tile).
    public let overwrotePendingCrisp: Bool

    public init(accepted: Bool, queuedInPendingCrisp: Bool = false, overwrotePendingCrisp: Bool = false) {
        self.accepted = accepted
        self.queuedInPendingCrisp = queuedInPendingCrisp
        self.overwrotePendingCrisp = overwrotePendingCrisp
    }
}

/// Represents a single connected WebSocket client with optional v1.3 `AES-256-GCM` E2EE and strict backpressure.
public final class WebSocketClientSession: @unchecked Sendable {
    public let id: UUID
    public let remoteIP: String
    public let transport: ClientTransport
    public let wireTransport: String
    public let connectedAt: Date
    public let userAgent: String?

    private enum OutboundItem: Sendable {
        case rawFrame(Data)
        case appText(Data)
        case appBinary(Data)
    }

    /// Split wire frame allowing `NWConnection.batch` to transmit `[header, payload]` with zero full-frame memcpy.
    private struct WirePacket: Sendable {
        let header: Data
        let payload: Data
    }

    private struct SendState {
        var closed: Bool = false
        var isSending: Bool = false
        var e2eeSession: E2EESession?
        var pendingControl: [OutboundItem] = []
        var pendingAudio: [OutboundItem] = []
        var pendingVideo: OutboundItem?
        var pendingCrisp: OutboundItem?
        var droppedDynamicCount: UInt64 = 0
        var overwrittenCrispCount: UInt64 = 0
        var sentFrameCount: UInt64 = 0
        var lastRTTMs: Double?
        var lastPingSentAt: Date?
        var lastActivityAt: Date = Date()
    }

    private let connection: NWConnection
    private let queue: DispatchQueue
    /// Dedicated per-session serial queue for lock-free `AES.GCM.seal` so 2.4 MB crisp PNG encryption
    /// never blocks `stateLock` for concurrent capture, audio, or ping/pong threads.
    private let outboundQueue: DispatchQueue
    private let onClosed: @Sendable (UUID) -> Void
    private let stateLock = OSAllocatedUnfairLock(initialState: SendState())

    init(
        id: UUID = UUID(),
        connection: NWConnection,
        queue: DispatchQueue,
        remoteIP: String,
        transportHint: String?,
        userAgent: String?,
        onClosed: @escaping @Sendable (UUID) -> Void
    ) {
        self.id = id
        self.connection = connection
        self.queue = queue
        self.outboundQueue = DispatchQueue(
            label: "com.sunwujie.justremote.ws-out.\(id.uuidString.prefix(8))",
            qos: .userInteractive
        )
        self.remoteIP = remoteIP
        let detected = NetworkDiscovery.classifyClientAddress(remoteIP)
        self.transport = detected
        switch detected {
        case .tailscale:
            self.wireTransport = "tailscale"
        case .lan, .loopback:
            self.wireTransport = "lan"
        case .unknown:
            self.wireTransport = (transportHint?.lowercased() == "tailscale") ? "tailscale" : "lan"
        }
        self.connectedAt = Date()
        self.userAgent = userAgent
        self.onClosed = onClosed
    }

    public var isEncrypted: Bool {
        stateLock.withLock { $0.e2eeSession != nil }
    }

    public var isBusy: Bool {
        stateLock.withLock { $0.isSending }
    }

    public var isOutboundQueueSaturated: Bool {
        stateLock.withLock { $0.pendingVideo != nil || $0.pendingControl.count >= 8 }
    }

    public var droppedDynamicFrames: UInt64 {
        stateLock.withLock { $0.droppedDynamicCount }
    }

    public var overwrittenCrispFrames: UInt64 {
        stateLock.withLock { $0.overwrittenCrispCount }
    }

    public var sentFrames: UInt64 {
        stateLock.withLock { $0.sentFrameCount }
    }

    public var lastRTTMs: Double? {
        stateLock.withLock { $0.lastRTTMs }
    }

    public var lastActivityAt: Date {
        stateLock.withLock { $0.lastActivityAt }
    }

    func recordActivity() {
        let now = Date()
        stateLock.withLock { $0.lastActivityAt = now }
    }

    public func recordRTT(ms: Double) {
        stateLock.withLock { $0.lastRTTMs = ms }
    }

    /// Activates post-auth `AES-256-GCM` encryption (all subsequent `sendText`/`sendBinary` are sealed in wire order).
    func activateE2EE(_ session: E2EESession) {
        stateLock.withLock { $0.e2eeSession = session }
    }

    func e2eeSession() -> E2EESession? {
        stateLock.withLock { $0.e2eeSession }
    }

    /// Sends an unencrypted plaintext JSON frame strictly for pre-auth v1.3 handshake (`authChallenge`, `authOk`).
    func sendHandshakeText(_ text: String) {
        let frame = WebSocketCodec.encode(opcode: .text, payload: Data(text.utf8))
        enqueueReliable(.rawFrame(frame))
    }

    /// Sends a UTF-8 JSON/text control message (transparently AES-256-GCM encrypted in v1.3 sessions).
    public func sendText(_ text: String) {
        enqueueReliable(.appText(Data(text.utf8)))
    }

    /// Sends a binary JR frame with backpressure (transparently AES-256-GCM encrypted lock-free on `outboundQueue`).
    @discardableResult
    public func sendBinary(_ payload: Data, priority: BinaryFramePriority) -> Bool {
        sendBinaryWithOutcome(payload, priority: priority).accepted
    }

    /// Sends a binary JR frame and reports whether an unsent `.crisp` slot was overwritten under congestion.
    @discardableResult
    public func sendBinaryWithOutcome(_ payload: Data, priority: BinaryFramePriority) -> BinarySendOutcome {
        let (immediate, outcome): ((OutboundItem, E2EESession?)?, BinarySendOutcome) = stateLock.withLock { state in
            guard !state.closed else { return (nil, BinarySendOutcome(accepted: false)) }
            switch priority {
            case .dynamic:
                if state.isSending || state.pendingCrisp != nil || !state.pendingControl.isEmpty {
                    state.droppedDynamicCount += 1
                    return (nil, BinarySendOutcome(accepted: false))
                }
                state.isSending = true
                state.sentFrameCount += 1
                return ((.appBinary(payload), state.e2eeSession), BinarySendOutcome(accepted: true))
            case .video:
                if !state.isSending {
                    state.isSending = true
                    state.sentFrameCount += 1
                    return ((.appBinary(payload), state.e2eeSession), BinarySendOutcome(accepted: true))
                }
                // Keep 1-slot buffer so transient control/pong/audio/crisp writes never break H.264/HEVC P-frame chains!
                if state.pendingVideo == nil {
                    state.pendingVideo = .appBinary(payload)
                    return (nil, BinarySendOutcome(accepted: true))
                }
                state.droppedDynamicCount += 1
                return (nil, BinarySendOutcome(accepted: false))
            case .audio:
                if !state.isSending {
                    state.isSending = true
                    return ((.appBinary(payload), state.e2eeSession), BinarySendOutcome(accepted: true))
                }
                if state.pendingAudio.count >= 3 {
                    state.pendingAudio.removeFirst()
                }
                state.pendingAudio.append(.appBinary(payload))
                return (nil, BinarySendOutcome(accepted: true))
            case .crisp:
                if state.isSending {
                    let overwrote = (state.pendingCrisp != nil)
                    if overwrote {
                        state.overwrittenCrispCount += 1
                    }
                    // Latest-wins unsealed crisp tile so seq order is ALWAYS strictly monotonic when dequeued!
                    state.pendingCrisp = .appBinary(payload)
                    return (nil, BinarySendOutcome(accepted: true, queuedInPendingCrisp: true, overwrotePendingCrisp: overwrote))
                }
                state.isSending = true
                state.sentFrameCount += 1
                return ((.appBinary(payload), state.e2eeSession), BinarySendOutcome(accepted: true))
            case .reliable:
                if state.isSending {
                    if state.pendingControl.count < 64 {
                        state.pendingControl.append(.appBinary(payload))
                        return (nil, BinarySendOutcome(accepted: true))
                    }
                    return (nil, BinarySendOutcome(accepted: false))
                }
                state.isSending = true
                return ((.appBinary(payload), state.e2eeSession), BinarySendOutcome(accepted: true))
            }
        }

        if let (item, e2ee) = immediate {
            scheduleSealAndSend(item, e2ee: e2ee)
        }
        return outcome
    }

    public func sendPing() {
        let now = Date()
        stateLock.withLock { $0.lastPingSentAt = now }
        let frame = WebSocketCodec.encode(opcode: .ping, payload: Data("jr".utf8))
        enqueueReliable(.rawFrame(frame))
    }

    func sendPong(payload: Data) {
        let frame = WebSocketCodec.encode(opcode: .pong, payload: payload)
        enqueueReliable(.rawFrame(frame))
    }

    func handlePong() {
        stateLock.withLock { state in
            if let sent = state.lastPingSentAt {
                state.lastRTTMs = max(0.1, Date().timeIntervalSince(sent) * 1000.0)
            }
        }
    }

    public func close(code: UInt16 = 1000, reason: String = "") {
        var payload = Data()
        var bigCode = code.bigEndian
        withUnsafeBytes(of: &bigCode) { payload.append(contentsOf: $0) }
        if !reason.isEmpty {
            payload.append(Data(reason.utf8))
        }
        let closeFrame = WebSocketCodec.encode(opcode: .close, payload: payload)

        let alreadyClosed: Bool = stateLock.withLock { state in
            if state.closed { return true }
            state.closed = true
            state.pendingControl.removeAll()
            state.pendingAudio.removeAll()
            state.pendingVideo = nil
            state.pendingCrisp = nil
            return false
        }
        if alreadyClosed { return }

        connection.send(content: closeFrame, completion: .contentProcessed { [connection] _ in
            connection.cancel()
        })
        onClosed(id)
    }

    func markClosed() {
        let shouldNotify: Bool = stateLock.withLock { state in
            if state.closed { return false }
            state.closed = true
            state.pendingControl.removeAll()
            state.pendingAudio.removeAll()
            state.pendingVideo = nil
            state.pendingCrisp = nil
            return true
        }
        if shouldNotify {
            connection.cancel()
            onClosed(id)
        }
    }

    private func enqueueReliable(_ item: OutboundItem) {
        let immediate: (OutboundItem, E2EESession?)? = stateLock.withLock { state in
            guard !state.closed else { return nil }
            if state.isSending {
                if state.pendingControl.count < 64 {
                    state.pendingControl.append(item)
                }
                return nil
            }
            state.isSending = true
            return (item, state.e2eeSession)
        }
        if let (nextItem, e2ee) = immediate {
            scheduleSealAndSend(nextItem, e2ee: e2ee)
        }
    }

    /// Seals and frames an item on the dedicated serial `outboundQueue` (completely outside `stateLock`!)
    /// so encrypted `seq` hits the TCP wire strictly in order with zero lock contention and zero full-frame memcpy.
    private func scheduleSealAndSend(_ item: OutboundItem, e2ee: E2EESession?) {
        outboundQueue.async { [weak self] in
            guard let self else { return }
            guard let packet = Self.encodeWireItem(item, e2ee: e2ee) else {
                self.handleSendCompleted(error: nil)
                return
            }
            self.performSend(packet)
        }
    }

    private static func encodeWireItem(_ item: OutboundItem, e2ee: E2EESession?) -> WirePacket? {
        switch item {
        case .rawFrame(let frame):
            return WirePacket(header: frame, payload: Data())
        case .appText(let utf8Data):
            if let e2ee {
                guard let envelope = try? e2ee.seal(opcode: .textJSON, plaintext: utf8Data) else { return nil }
                return WirePacket(
                    header: WebSocketCodec.encodeHeader(opcode: .binary, payloadLength: envelope.count),
                    payload: envelope
                )
            }
            return WirePacket(
                header: WebSocketCodec.encodeHeader(opcode: .text, payloadLength: utf8Data.count),
                payload: utf8Data
            )
        case .appBinary(let jrData):
            if let e2ee {
                guard let envelope = try? e2ee.seal(opcode: .binaryJR, plaintext: jrData) else { return nil }
                return WirePacket(
                    header: WebSocketCodec.encodeHeader(opcode: .binary, payloadLength: envelope.count),
                    payload: envelope
                )
            }
            return WirePacket(
                header: WebSocketCodec.encodeHeader(opcode: .binary, payloadLength: jrData.count),
                payload: jrData
            )
        }
    }

    private func performSend(_ packet: WirePacket) {
        if packet.payload.isEmpty {
            connection.send(content: packet.header, completion: .contentProcessed { [weak self] error in
                self?.handleSendCompleted(error: error)
            })
        } else {
            connection.batch {
                connection.send(content: packet.header, completion: .idempotent)
                connection.send(content: packet.payload, completion: .contentProcessed { [weak self] error in
                    self?.handleSendCompleted(error: error)
                })
            }
        }
    }

    private func handleSendCompleted(error: NWError?) {
        if error != nil {
            markClosed()
            return
        }
        let next: (OutboundItem, E2EESession?)? = stateLock.withLock { state in
            guard !state.closed else {
                state.isSending = false
                return nil
            }
            if !state.pendingControl.isEmpty {
                let item = state.pendingControl.removeFirst()
                return (item, state.e2eeSession)
            }
            if !state.pendingAudio.isEmpty {
                let item = state.pendingAudio.removeFirst()
                return (item, state.e2eeSession)
            }
            if let video = state.pendingVideo {
                state.pendingVideo = nil
                state.sentFrameCount += 1
                return (video, state.e2eeSession)
            }
            if let crisp = state.pendingCrisp {
                state.pendingCrisp = nil
                state.sentFrameCount += 1
                return (crisp, state.e2eeSession)
            }
            state.isSending = false
            return nil
        }
        if let (item, e2ee) = next {
            scheduleSealAndSend(item, e2ee: e2ee)
        }
    }
}

public enum WebSocketServerError: Error, Sendable {
    case alreadyRunning
    case invalidPort(UInt16)
    case listenerFailed(String)
}

/// Lean, zero-dependency pure-native HTTP/1.1 + RFC 6455 WebSocket server on `Network.framework`
/// with v1.3 Zero-Cert `CryptoKit` E2EE, per-IP rate limiting, Bonjour `_justremote._tcp`, and backpressure.
public final class WebSocketServer: @unchecked Sendable {
    public struct Configuration: Sendable {
        public var port: UInt16
        public var hostName: String
        public var appVersion: String
        public var pingIntervalSeconds: TimeInterval
        public var idleTimeoutSeconds: TimeInterval
        public var authTimeoutSeconds: TimeInterval
        public var advertiseBonjour: Bool
        /// Strictly disabled by default so production hosts require v1.3 Curve25519+AES-256-GCM E2EE (never plaintext `?token=`).
        public var allowLegacyPlaintextAuth: Bool

        public init(
            port: UInt16 = 9876,
            hostName: String = Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
            appVersion: String = JustRemoteProtocol.appVersion,
            pingIntervalSeconds: TimeInterval = 8.0,
            idleTimeoutSeconds: TimeInterval = 22.0,
            authTimeoutSeconds: TimeInterval = 5.0,
            advertiseBonjour: Bool = true,
            allowLegacyPlaintextAuth: Bool = false
        ) {
            self.port = port
            self.hostName = hostName
            self.appVersion = appVersion
            self.pingIntervalSeconds = max(0.05, pingIntervalSeconds)
            self.idleTimeoutSeconds = max(0.15, idleTimeoutSeconds)
            self.authTimeoutSeconds = max(0.25, authTimeoutSeconds)
            self.advertiseBonjour = advertiseBonjour
            self.allowLegacyPlaintextAuth = allowLegacyPlaintextAuth
        }
    }

    public var onInfoRequest: (@Sendable (_ clientIP: String) -> Data)?
    public var onClientConnected: (@Sendable (WebSocketClientSession) -> Void)?
    public var onClientDisconnected: (@Sendable (UUID) -> Void)?
    public var onTextMessage: (@Sendable (WebSocketClientSession, String) -> Void)?
    public var onBinaryMessage: (@Sendable (WebSocketClientSession, Data) -> Void)?
    /// Invoked if an already-running `NWListener` fails later (e.g. after macOS sleep/wake or network stack reset).
    public var onListenerFailed: (@Sendable (_ errorDescription: String) -> Void)?

    public let rateLimiter: AuthRateLimiter
    private let authStore: AuthStore
    private let queue = DispatchQueue(label: "com.sunwujie.justremote.ws-server", qos: .userInteractive)

    private struct ServerState {
        var config: Configuration
        var listener: NWListener?
        var boundPort: UInt16 = 0
        var isRunning: Bool = false
        var sessions: [UUID: WebSocketClientSession] = [:]
        var pingTimer: DispatchSourceTimer?
    }

    private let stateLock: OSAllocatedUnfairLock<ServerState>

    public init(
        configuration: Configuration = Configuration(),
        authStore: AuthStore,
        rateLimiter: AuthRateLimiter = AuthRateLimiter()
    ) {
        self.authStore = authStore
        self.rateLimiter = rateLimiter
        self.stateLock = OSAllocatedUnfairLock(initialState: ServerState(config: configuration))
    }

    public var isRunning: Bool {
        stateLock.withLock { $0.isRunning }
    }

    public var boundPort: UInt16 {
        stateLock.withLock { $0.boundPort }
    }

    public var connectedSessions: [WebSocketClientSession] {
        stateLock.withLock { Array($0.sessions.values) }
    }

    public func updatePort(_ port: UInt16) {
        stateLock.withLock { $0.config.port = port }
    }

    @discardableResult
    public func start() async throws -> UInt16 {
        let (requestedPort, advertiseBonjour, serviceName): (UInt16, Bool, String) = try stateLock.withLock { state in
            if state.isRunning { throw WebSocketServerError.alreadyRunning }
            return (state.config.port, state.config.advertiseBonjour, state.config.hostName)
        }

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        // Tag Wi-Fi WMM AC_VI interactive-video QoS so real-time frames & input beat background bulk traffic!
        params.serviceClass = .interactiveVideo
        if let tcpOptions = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcpOptions.noDelay = true
            tcpOptions.enableKeepalive = true
            tcpOptions.keepaliveIdle = 15
        }

        let listener: NWListener
        if requestedPort == 0 {
            listener = try NWListener(using: params)
        } else {
            guard let nwPort = NWEndpoint.Port(rawValue: requestedPort) else {
                throw WebSocketServerError.invalidPort(requestedPort)
            }
            listener = try NWListener(using: params, on: nwPort)
        }

        if advertiseBonjour {
            var txt = NWTXTRecord()
            txt["host"] = serviceName
            txt["v"] = "\(JustRemoteProtocol.version)"
            txt["e2ee"] = "1.3"
            txt["app"] = "JustRemote"
            if requestedPort > 0 {
                txt["port"] = "\(requestedPort)"
            }
            listener.service = NWListener.Service(name: serviceName, type: "_justremote._tcp", txtRecord: txt)
        }

        listener.newConnectionHandler = { [weak self] connection in
            self?.handleNewConnection(connection)
        }

        let resolvedPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)

            listener.stateUpdateHandler = { [weak self] newState in
                switch newState {
                case .ready:
                    let actualPort = listener.port?.rawValue ?? requestedPort
                    self?.stateLock.withLock { state in
                        state.listener = listener
                        state.boundPort = actualPort
                        state.isRunning = true
                    }
                    self?.startPingTimer()
                    let shouldResume = resumed.withLock { done -> Bool in
                        if done { return false }
                        done = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(returning: actualPort)
                    }
                case .failed(let error):
                    listener.cancel()
                    let shouldResume = resumed.withLock { done -> Bool in
                        if done { return false }
                        done = true
                        return true
                    }
                    let wasRunning = self?.stateLock.withLock { state -> Bool in
                        let prev = state.isRunning
                        state.isRunning = false
                        state.listener = nil
                        return prev
                    } ?? false
                    if shouldResume {
                        continuation.resume(throwing: WebSocketServerError.listenerFailed(error.localizedDescription))
                    } else if wasRunning {
                        self?.onListenerFailed?(error.localizedDescription)
                    }
                case .cancelled:
                    let shouldResume = resumed.withLock { done -> Bool in
                        if done { return false }
                        done = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: WebSocketServerError.listenerFailed("Listener cancelled"))
                    }
                default:
                    break
                }
            }

            listener.start(queue: queue)
        }

        return resolvedPort
    }

    public func stop() {
        let (listener, sessions, timer) = stateLock.withLock { state -> (NWListener?, [WebSocketClientSession], DispatchSourceTimer?) in
            let l = state.listener
            let s = Array(state.sessions.values)
            let t = state.pingTimer
            state.listener = nil
            state.isRunning = false
            state.boundPort = 0
            state.sessions.removeAll()
            state.pingTimer = nil
            return (l, s, t)
        }
        timer?.cancel()
        listener?.cancel()
        for session in sessions {
            session.close(code: 1001, reason: "Server stopped")
        }
    }

    public func broadcastText(_ text: String) {
        for session in connectedSessions {
            session.sendText(text)
        }
    }

    public func broadcastBinary(_ data: Data, priority: BinaryFramePriority) {
        for session in connectedSessions {
            session.sendBinary(data, priority: priority)
        }
    }

    @discardableResult
    public func disconnectClient(id: UUID, reason: String = "Disconnected by host") -> Bool {
        let target = stateLock.withLock { $0.sessions[id] }
        guard let target else { return false }
        target.close(code: 1000, reason: reason)
        return true
    }

    public func disconnectAllClients(reason: String = "Token regenerated") {
        for session in connectedSessions {
            session.close(code: 4001, reason: reason)
        }
    }

    private func startPingTimer() {
        let (pingInterval, idleTimeout) = stateLock.withLock { ($0.config.pingIntervalSeconds, $0.config.idleTimeoutSeconds) }
        let checkInterval = max(0.05, min(pingInterval / 2.0, 4.0))

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + checkInterval, repeating: checkInterval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = Date()
            for session in self.connectedSessions {
                let silentFor = now.timeIntervalSince(session.lastActivityAt)
                if silentFor >= idleTimeout {
                    session.markClosed()
                } else if silentFor >= pingInterval {
                    session.sendPing()
                }
            }
        }
        stateLock.withLock { state in
            state.pingTimer?.cancel()
            state.pingTimer = timer
        }
        timer.resume()
    }

    private func handleNewConnection(_ connection: NWConnection) {
        let remoteIP = Self.extractRemoteIP(from: connection.endpoint)
        connection.start(queue: queue)
        // Guard against half-open / Slowloris HTTP sockets that never finish sending `\r\n\r\n`.
        let headerTimeout = DispatchSource.makeTimerSource(queue: queue)
        headerTimeout.schedule(deadline: .now() + .seconds(5))
        headerTimeout.setEventHandler { [weak headerTimeout] in
            headerTimeout?.cancel()
            connection.cancel()
        }
        headerTimeout.resume()
        readHTTPRequest(connection: connection, remoteIP: remoteIP, buffer: Data(), headerTimeout: headerTimeout)
    }

    private func readHTTPRequest(
        connection: NWConnection,
        remoteIP: String,
        buffer: Data,
        headerTimeout: DispatchSourceTimer
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else {
                headerTimeout.cancel()
                connection.cancel()
                return
            }
            if error != nil {
                headerTimeout.cancel()
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }

            let delimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])
            if let range = accumulated.range(of: delimiter) {
                headerTimeout.cancel()
                let headerData = accumulated.subdata(in: 0..<range.lowerBound)
                let trailingData = Data(accumulated[range.upperBound...])
                guard let request = HTTPRequestHead.parse(from: headerData) else {
                    self.sendHTTPResponse(
                        connection: connection,
                        status: "400 Bad Request",
                        contentType: "application/json",
                        body: Data(#"{"error":"bad_request"}"#.utf8)
                    )
                    return
                }
                self.routeHTTPRequest(request, trailingData: trailingData, connection: connection, remoteIP: remoteIP)
                return
            }

            if accumulated.count > 65536 {
                headerTimeout.cancel()
                self.sendHTTPResponse(
                    connection: connection,
                    status: "431 Request Header Fields Too Large",
                    contentType: "application/json",
                    body: Data(#"{"error":"headers_too_large"}"#.utf8)
                )
                return
            }

            if isComplete {
                headerTimeout.cancel()
                connection.cancel()
                return
            }

            self.readHTTPRequest(connection: connection, remoteIP: remoteIP, buffer: accumulated, headerTimeout: headerTimeout)
        }
    }

    private func routeHTTPRequest(
        _ request: HTTPRequestHead,
        trailingData: Data,
        connection: NWConnection,
        remoteIP: String
    ) {
        let apiCORSHeaders: [String: String] = [
            "Access-Control-Allow-Origin": "*",
            "Access-Control-Allow-Methods": "GET, OPTIONS",
            "Access-Control-Allow-Headers": "Content-Type, Authorization",
            "Cache-Control": "no-store"
        ]

        if request.method == "OPTIONS" {
            var headers = apiCORSHeaders
            headers["Access-Control-Max-Age"] = "600"
            sendHTTPResponse(connection: connection, status: "204 No Content", contentType: "text/plain", extraHeaders: headers, body: Data())
            return
        }

        guard request.method == "GET" || request.method == "HEAD" else {
            sendHTTPResponse(
                connection: connection,
                status: "405 Method Not Allowed",
                contentType: "application/json",
                body: Data(#"{"error":"method_not_allowed"}"#.utf8)
            )
            return
        }

        switch request.path {
        case "/":
            let cfg = stateLock.withLock { $0.config }
            let infoObj: [String: Any] = [
                "ok": true,
                "app": "JustRemote",
                "version": cfg.appVersion,
                "protocolVersion": JustRemoteProtocol.version,
                "e2ee": "1.3",
                "hostName": cfg.hostName,
                "nativeOnly": true
            ]
            let body = (try? JSONSerialization.data(withJSONObject: infoObj, options: [.sortedKeys]))
                ?? Data(#"{"ok":true,"app":"JustRemote","nativeOnly":true}"#.utf8)
            sendHTTPResponse(
                connection: connection,
                status: "200 OK",
                contentType: "application/json; charset=utf-8",
                extraHeaders: ["Cache-Control": "no-store"],
                body: request.method == "HEAD" ? Data() : body
            )

        case "/api/ping":
            let cfg = stateLock.withLock { $0.config }
            let tsMs = Int64(Date().timeIntervalSince1970 * 1000)
            let pingObj: [String: Any] = [
                "ok": true,
                "app": "JustRemote",
                "version": cfg.appVersion,
                "protocolVersion": JustRemoteProtocol.version,
                "e2ee": "1.3",
                "hostName": cfg.hostName,
                "ts": tsMs
            ]
            let body = (try? JSONSerialization.data(withJSONObject: pingObj, options: [.sortedKeys]))
                ?? Data(#"{"ok":true,"app":"JustRemote","version":"1.0.0","protocolVersion":1,"e2ee":"1.3","ts":\#(tsMs)}"#.utf8)
            sendHTTPResponse(
                connection: connection,
                status: "200 OK",
                contentType: "application/json; charset=utf-8",
                extraHeaders: apiCORSHeaders,
                body: request.method == "HEAD" ? Data() : body
            )

        case "/api/info":
            let allowLegacy = stateLock.withLock { $0.config.allowLegacyPlaintextAuth }
            guard allowLegacy else {
                sendHTTPResponse(
                    connection: connection,
                    status: "403 Forbidden",
                    contentType: "application/json; charset=utf-8",
                    extraHeaders: apiCORSHeaders,
                    body: Data(#"{"error":"e2ee_required","message":"Plaintext token endpoints are disabled; connect via /ws?v=1.3"}"#.utf8)
                )
                return
            }
            if rateLimiter.isBlocked(ip: remoteIP) {
                var headers = apiCORSHeaders
                headers["Retry-After"] = "60"
                sendHTTPResponse(
                    connection: connection,
                    status: "429 Too Many Requests",
                    contentType: "application/json; charset=utf-8",
                    extraHeaders: headers,
                    body: Data(#"{"error":"rate_limited","message":"Too many failed authentication attempts"}"#.utf8)
                )
                return
            }
            let token = extractToken(from: request)
            guard authStore.validate(token: token) else {
                let tripped = rateLimiter.recordFailure(ip: remoteIP)
                var headers = apiCORSHeaders
                if tripped { headers["Retry-After"] = "60" }
                sendHTTPResponse(
                    connection: connection,
                    status: tripped ? "429 Too Many Requests" : "401 Unauthorized",
                    contentType: "application/json; charset=utf-8",
                    extraHeaders: headers,
                    body: Data((tripped
                        ? #"{"error":"rate_limited","message":"Too many failed authentication attempts"}"#
                        : #"{"error":"unauthorized","message":"Invalid or missing pairing token"}"#).utf8)
                )
                return
            }
            let payload = onInfoRequest?(remoteIP) ?? Data(#"{"ok":true}"#.utf8)
            sendHTTPResponse(
                connection: connection,
                status: "200 OK",
                contentType: "application/json; charset=utf-8",
                extraHeaders: apiCORSHeaders,
                body: request.method == "HEAD" ? Data() : payload
            )

        case "/ws":
            handleWebSocketUpgrade(request, trailingData: trailingData, connection: connection, remoteIP: remoteIP)

        default:
            sendHTTPResponse(
                connection: connection,
                status: "404 Not Found",
                contentType: "application/json; charset=utf-8",
                body: Data(#"{"error":"not_found"}"#.utf8)
            )
        }
    }

    private func extractToken(from request: HTTPRequestHead) -> String? {
        if let q = request.queryItems["token"], !q.isEmpty {
            return q
        }
        if let custom = request.header("x-justremote-token"), !custom.isEmpty {
            return custom
        }
        if let auth = request.header("authorization"), auth.lowercased().hasPrefix("bearer ") {
            return String(auth.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private func handleWebSocketUpgrade(
        _ request: HTTPRequestHead,
        trailingData: Data,
        connection: NWConnection,
        remoteIP: String
    ) {
        if rateLimiter.isBlocked(ip: remoteIP) {
            sendHTTPResponse(
                connection: connection,
                status: "429 Too Many Requests",
                contentType: "application/json; charset=utf-8",
                extraHeaders: ["Access-Control-Allow-Origin": "*", "Retry-After": "60"],
                body: Data(#"{"error":"rate_limited","message":"Too many failed authentication attempts"}"#.utf8)
            )
            return
        }

        let isE2EEv13 = (request.queryItems["v"] == "1.3")
        if !isE2EEv13 {
            let allowLegacy = stateLock.withLock { $0.config.allowLegacyPlaintextAuth }
            guard allowLegacy else {
                sendHTTPResponse(
                    connection: connection,
                    status: "403 Forbidden",
                    contentType: "application/json; charset=utf-8",
                    extraHeaders: ["Access-Control-Allow-Origin": "*"],
                    body: Data(#"{"error":"e2ee_required","message":"Plaintext WebSocket auth is disabled; use /ws?v=1.3"}"#.utf8)
                )
                return
            }
            let token = extractToken(from: request)
            guard authStore.validate(token: token) else {
                let tripped = rateLimiter.recordFailure(ip: remoteIP)
                sendHTTPResponse(
                    connection: connection,
                    status: tripped ? "429 Too Many Requests" : "401 Unauthorized",
                    contentType: "application/json; charset=utf-8",
                    extraHeaders: tripped
                        ? ["Access-Control-Allow-Origin": "*", "Retry-After": "60"]
                        : ["Access-Control-Allow-Origin": "*"],
                    body: Data((tripped
                        ? #"{"error":"rate_limited","message":"Too many failed authentication attempts"}"#
                        : #"{"error":"unauthorized","message":"Invalid or missing pairing token"}"#).utf8)
                )
                return
            }
        }

        guard let upgrade = request.header("upgrade"), upgrade.lowercased() == "websocket",
              let key = request.header("sec-websocket-key"), !key.isEmpty else {
            sendHTTPResponse(
                connection: connection,
                status: "400 Bad Request",
                contentType: "application/json; charset=utf-8",
                body: Data(#"{"error":"invalid_websocket_upgrade"}"#.utf8)
            )
            return
        }

        let acceptKey = WebSocketCodec.computeAcceptKey(for: key)
        let response =
            "HTTP/1.1 101 Switching Protocols\r\n" +
            "Upgrade: websocket\r\n" +
            "Connection: Upgrade\r\n" +
            "Sec-WebSocket-Accept: \(acceptKey)\r\n\r\n"

        let session = WebSocketClientSession(
            connection: connection,
            queue: queue,
            remoteIP: remoteIP,
            transportHint: request.queryItems["transport"],
            userAgent: request.header("user-agent")
        ) { [weak self] closedID in
            guard let self else { return }
            let removed = self.stateLock.withLock { $0.sessions.removeValue(forKey: closedID) }
            if removed != nil {
                self.onClientDisconnected?(closedID)
            }
        }

        let authTimeout = stateLock.withLock { $0.config.authTimeoutSeconds }

        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil {
                connection.cancel()
                return
            }

            if isE2EEv13 {
                let handshake = E2EESession.ServerHandshake()
                let reader = WebSocketFrameReader(
                    session: session,
                    connection: connection,
                    queue: self.queue,
                    initialBuffer: trailingData,
                    pendingHandshake: handshake,
                    authTimeoutSeconds: authTimeout,
                    authStore: self.authStore,
                    rateLimiter: self.rateLimiter,
                    onAuthenticated: { [weak self] authedSession in
                        guard let self else { return }
                        self.stateLock.withLock { $0.sessions[authedSession.id] = authedSession }
                        self.onClientConnected?(authedSession)
                    },
                    onText: { [weak self] text in
                        self?.onTextMessage?(session, text)
                    },
                    onBinary: { [weak self] binary in
                        self?.onBinaryMessage?(session, binary)
                    }
                )
                if let challengeData = try? JSONEncoder().encode(handshake.challengeMessage),
                   let challengeText = String(data: challengeData, encoding: .utf8) {
                    session.sendHandshakeText(challengeText)
                }
                reader.start()
            } else {
                self.stateLock.withLock { $0.sessions[session.id] = session }
                self.onClientConnected?(session)

                let reader = WebSocketFrameReader(
                    session: session,
                    connection: connection,
                    queue: self.queue,
                    initialBuffer: trailingData,
                    pendingHandshake: nil,
                    authTimeoutSeconds: authTimeout,
                    authStore: self.authStore,
                    rateLimiter: self.rateLimiter,
                    onAuthenticated: nil,
                    onText: { [weak self] text in
                        self?.onTextMessage?(session, text)
                    },
                    onBinary: { [weak self] binary in
                        self?.onBinaryMessage?(session, binary)
                    }
                )
                reader.start()
            }
        })
    }

    private func sendHTTPResponse(
        connection: NWConnection,
        status: String,
        contentType: String,
        extraHeaders: [String: String] = [:],
        body: Data,
        contentLengthOverride: Int? = nil
    ) {
        var headerLines = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(contentLengthOverride ?? body.count)",
            "Connection: close"
        ]
        for (k, v) in extraHeaders {
            headerLines.append("\(k): \(v)")
        }
        var packet = Data((headerLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        packet.append(body)

        connection.send(content: packet, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func extractRemoteIP(from endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .hostPort(let host, _):
            switch host {
            case .ipv4(let addr):
                return NetworkDiscovery.normalizeIPAddress("\(addr)")
            case .ipv6(let addr):
                return NetworkDiscovery.normalizeIPAddress("\(addr)")
            case .name(let name, _):
                return NetworkDiscovery.normalizeIPAddress(name)
            @unknown default:
                return "unknown"
            }
        default:
            return "unknown"
        }
    }
}

/// Stateful per-connection WebSocket frame reader, RFC 6455 fragment assembler, and v1.3 E2EE auth/decrypt pipeline.
private final class WebSocketFrameReader: @unchecked Sendable {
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
    private let onAuthenticated: (@Sendable (WebSocketClientSession) -> Void)?
    private let onText: @Sendable (String) -> Void
    private let onBinary: @Sendable (Data) -> Void

    init(
        session: WebSocketClientSession,
        connection: NWConnection,
        queue: DispatchQueue,
        initialBuffer: Data,
        pendingHandshake: E2EESession.ServerHandshake?,
        authTimeoutSeconds: TimeInterval,
        authStore: AuthStore,
        rateLimiter: AuthRateLimiter,
        onAuthenticated: (@Sendable (WebSocketClientSession) -> Void)?,
        onText: @escaping @Sendable (String) -> Void,
        onBinary: @escaping @Sendable (Data) -> Void
    ) {
        self.session = session
        self.connection = connection
        self.queue = queue
        self.buffer = initialBuffer
        self.pendingHandshake = pendingHandshake
        self.authTimeoutSeconds = authTimeoutSeconds
        self.authStore = authStore
        self.rateLimiter = rateLimiter
        self.onAuthenticated = onAuthenticated
        self.onText = onText
        self.onBinary = onBinary
    }

    func start() {
        if pendingHandshake != nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + authTimeoutSeconds)
            timer.setEventHandler { [weak self] in
                guard let self, self.pendingHandshake != nil else { return }
                self.pendingHandshake = nil
                self.authTimer?.cancel()
                self.authTimer = nil
                self.session.close(code: 4001, reason: "Auth timeout")
            }
            self.authTimer = timer
            timer.resume()
        }

        if !buffer.isEmpty {
            if !processBuffer() { return }
        }
        receiveNext()
    }

    private static let maxPreAuthFrameBytes: UInt64 = 65_536

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
            if error != nil {
                cancelAuthTimer()
                session.markClosed()
                return
            }
            if let data, !data.isEmpty {
                let maxBufBytes = (pendingHandshake != nil)
                    ? Int(Self.maxPreAuthFrameBytes) + 64
                    : Int(WebSocketCodec.maxPayloadBytes) + 64
                if buffer.count + data.count > maxBufBytes {
                    cancelAuthTimer()
                    session.close(code: 1009, reason: "Frame too large")
                    return
                }
                buffer.append(data)
                if !processBuffer() { return }
            }
            if isComplete {
                cancelAuthTimer()
                session.markClosed()
                return
            }
            receiveNext()
        }
    }

    private func cancelAuthTimer() {
        authTimer?.cancel()
        authTimer = nil
    }

    private func processBuffer() -> Bool {
        do {
            let activeMaxPayload = (pendingHandshake != nil) ? Self.maxPreAuthFrameBytes : WebSocketCodec.maxPayloadBytes
            let frames = try WebSocketCodec.decode(from: &buffer, maxPayloadBytes: activeMaxPayload)
            for frame in frames {
                session.recordActivity()
                guard let event = try assembler.ingest(frame) else { continue }
                switch event {
                case .ping(let payload):
                    session.sendPong(payload: payload)
                case .pong:
                    session.handlePong()
                case .close:
                    cancelAuthTimer()
                    session.close(code: 1000)
                    return false
                case .text(let str):
                    if let handshake = pendingHandshake {
                        if !handleAuthResponse(str, handshake: handshake) {
                            return false
                        }
                    } else if session.isEncrypted {
                        // Post-auth v1.3 sessions MUST NOT accept plaintext text frames!
                        session.close(code: 1002, reason: "Plaintext frame forbidden after E2EE auth")
                        return false
                    } else {
                        onText(str)
                    }
                case .binary(let bin):
                    if pendingHandshake != nil {
                        cancelAuthTimer()
                        session.close(code: 4001, reason: "Expected authResponse")
                        return false
                    }
                    if let e2ee = session.e2eeSession() {
                        do {
                            let (innerOp, plaintext) = try e2ee.open(envelope: bin)
                            switch innerOp {
                            case .textJSON:
                                guard let text = String(data: plaintext, encoding: .utf8) else {
                                    session.close(code: 1002, reason: "Invalid decrypted UTF-8")
                                    return false
                                }
                                onText(text)
                            case .binaryJR:
                                onBinary(plaintext)
                            }
                        } catch {
                            session.close(code: 4001, reason: "E2EE decryption or replay check failed")
                            return false
                        }
                    } else {
                        onBinary(bin)
                    }
                }
            }
            return true
        } catch {
            cancelAuthTimer()
            session.close(code: 1002, reason: "Protocol error")
            return false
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
            // Send plaintext `authOk` BEFORE activating E2EE so client receives `authOk` unencrypted, then switch!
            if let okData = try? JSONEncoder().encode(okMsg),
               let okText = String(data: okData, encoding: .utf8) {
                session.sendHandshakeText(okText)
            }
            session.activateE2EE(e2eeSession)
            onAuthenticated?(session)
            return true
        } catch {
            let tripped = rateLimiter.recordFailure(ip: session.remoteIP)
            session.close(code: tripped ? 4029 : 4001, reason: tripped ? "Rate limited" : "Unauthorized")
            return false
        }
    }
}
