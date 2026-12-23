import CryptoKit
import Foundation
import Network
@preconcurrency import Security
import os

/// Generates an ephemeral EC P-256 self-signed X.509 v3 TLS 1.3 identity purely in memory
/// via `SecKeyCreateWithData` + `SecIdentityCreate` — ZERO file keychains, ZERO `.keychain-db` files,
/// ZERO macOS Keychain auto-lock password prompts, and ZERO login keychain pollution.
public final class QUICCertificateManager: @unchecked Sendable {
    public enum CertError: Error, Sendable {
        case certificateCreationFailed
        case keyCreationFailed
        case identityCreationFailed
    }

    public let certDER: Data
    public let certSHA256Hex: String
    public let secIdentity: sec_identity_t

    public init() throws {
        let privateKey = P256.Signing.PrivateKey()
        let pubX963 = Array(privateKey.publicKey.x963Representation)
        let privX963 = privateKey.x963Representation

        // Minimal valid X.509 v3 self-signed certificate (CN=JustRemote, valid 1 year)
        var serialBytes = [UInt8](repeating: 0, count: 8)
        _ = SecRandomCopyBytes(kSecRandomDefault, serialBytes.count, &serialBytes)
        serialBytes[0] = (serialBytes[0] & 0x7F) | 0x01

        let ecdsaWithSHA256 = Self.derSeq([Self.derOID([1, 2, 840, 10045, 4, 3, 2])])
        let cn = Self.derSeq([Self.derSet([Self.derSeq([Self.derOID([2, 5, 4, 3]), Self.derUTF8("JustRemote")])])])
        let now = Date()
        let validity = Self.derSeq([
            Self.derUTCTime(now.addingTimeInterval(-3600)),
            Self.derUTCTime(now.addingTimeInterval(365 * 86_400))
        ])
        let spki = Self.derSeq([
            Self.derSeq([Self.derOID([1, 2, 840, 10045, 2, 1]), Self.derOID([1, 2, 840, 10045, 3, 1, 7])]),
            Self.derBitString(pubX963)
        ])
        let extBC = Self.derSeq([Self.derOID([2, 5, 29, 19]), Self.derTLV(0x01, [0xFF]), Self.derTLV(0x04, Self.derSeq([]))])
        let extKU = Self.derSeq([Self.derOID([2, 5, 29, 15]), Self.derTLV(0x01, [0xFF]), Self.derTLV(0x04, Self.derTLV(0x03, [0x07, 0x80]))])
        let extEKU = Self.derSeq([Self.derOID([2, 5, 29, 37]), Self.derTLV(0x04, Self.derSeq([Self.derOID([1, 3, 6, 1, 5, 5, 7, 3, 1])]))])
        let extensions = Self.derTLV(0xA3, Self.derSeq([extBC, extKU, extEKU]))

        let tbs = Self.derSeq([
            Self.derTLV(0xA0, Self.derInt([2])),
            Self.derInt(serialBytes),
            ecdsaWithSHA256,
            cn,
            validity,
            cn,
            spki,
            extensions
        ])
        let sigDER = try privateKey.signature(for: Data(tbs)).derRepresentation
        let certData = Data(Self.derSeq([tbs, ecdsaWithSHA256, Self.derBitString(Array(sigDER))]))
        guard let secCert = SecCertificateCreateWithData(nil, certData as CFData) else {
            throw CertError.certificateCreationFailed
        }

        // Pure in-memory SecKey + SecIdentity (never touches disk or legacy file keychains!)
        let keyAttrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 256
        ]
        var keyErr: Unmanaged<CFError>?
        guard let secPrivKey = SecKeyCreateWithData(privX963 as CFData, keyAttrs as CFDictionary, &keyErr) else {
            throw CertError.keyCreationFailed
        }
        guard let identity = SecIdentityCreate(nil, secCert, secPrivKey),
              let secId = sec_identity_create(identity) else {
            throw CertError.identityCreationFailed
        }

        self.certDER = certData
        self.certSHA256Hex = QUICFraming.hexEncode(SHA256.hash(data: certData))
        self.secIdentity = secId
    }

    // MARK: - Minimal ASN.1 DER Helpers

    private static func derLen(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var v = n
        var bytes: [UInt8] = []
        while v > 0 {
            bytes.insert(UInt8(v & 0xFF), at: 0)
            v >>= 8
        }
        return [UInt8(0x80 | bytes.count)] + bytes
    }

    private static func derTLV(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        [tag] + derLen(content.count) + content
    }

    private static func derSeq(_ items: [[UInt8]]) -> [UInt8] {
        derTLV(0x30, items.flatMap { $0 })
    }

    private static func derSet(_ items: [[UInt8]]) -> [UInt8] {
        derTLV(0x31, items.flatMap { $0 })
    }

    private static func derInt(_ bytes: [UInt8]) -> [UInt8] {
        var b = bytes
        while b.count > 1 && b[0] == 0 && (b[1] & 0x80) == 0 { b.removeFirst() }
        if let first = b.first, (first & 0x80) != 0 { b.insert(0, at: 0) }
        return derTLV(0x02, b)
    }

    private static func derBitString(_ bytes: [UInt8]) -> [UInt8] {
        derTLV(0x03, [0x00] + bytes)
    }

    private static func derOID(_ comps: [UInt32]) -> [UInt8] {
        var out: [UInt8] = [UInt8(comps[0] * 40 + comps[1])]
        for c in comps.dropFirst(2) {
            var v = c
            var tmp: [UInt8] = [UInt8(v & 0x7F)]
            v >>= 7
            while v > 0 {
                tmp.insert(UInt8((v & 0x7F) | 0x80), at: 0)
                v >>= 7
            }
            out.append(contentsOf: tmp)
        }
        return derTLV(0x06, out)
    }

    private static func derUTF8(_ s: String) -> [UInt8] {
        derTLV(0x0C, Array(s.utf8))
    }

    private static func derUTCTime(_ d: Date) -> [UInt8] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyMMddHHmmss'Z'"
        return derTLV(0x17, Array(f.string(from: d).utf8))
    }
}

/// Authenticated 4-stream `NWProtocolQUIC` client session with independent per-stream send queues:
/// - Stream `0x01` (Control): JSON control/input/ACK/ping/stats/actions — NEVER blocked by Video/Crisp/Audio!
/// - Stream `0x02` (Video): 60fps HEVC/H.264 with single-slot latest-frame replacement — NEVER blocked by Crisp/Audio!
/// - Stream `0x03` (Crisp / File): QOI+LZFSE/PNG/JPEG crisp tiles, micro-dirty patches, & reliable chunks!
/// - Stream `0x04` (Audio): 48kHz AAC-LC ADTS with 3-packet drop-oldest ring — NEVER blocked by Video/Crisp!
public final class QUICClientSession: ClientSession, @unchecked Sendable {
    public let id: UUID
    public let remoteIP: String
    public let transport: ClientTransport
    public let wireTransport: String
    public let wireProtocol: String = "quic"
    public let connectedAt: Date

    private struct StreamState {
        var core = SessionQueueCore<Data>()

        var controlConn: NWConnection?
        var controlSending: Bool = false

        var videoConn: NWConnection?
        var videoSending: Bool = false

        var crispConn: NWConnection?
        var crispSending: Bool = false

        var audioConn: NWConnection?
        var audioSending: Bool = false

        mutating func detachAndClear() -> (control: NWConnection?, others: [NWConnection]) {
            core.closed = true
            let ctrl = controlConn
            let others = [videoConn, crispConn, audioConn].compactMap { $0 }
            controlConn = nil
            videoConn = nil
            crispConn = nil
            audioConn = nil
            core.clearQueues()
            return (ctrl, others)
        }
    }

    private let group: NWConnectionGroup
    private let onClosed: @Sendable (UUID) -> Void
    private let stateLock = OSAllocatedUnfairLock(initialState: StreamState())

    init(
        id: UUID = UUID(),
        group: NWConnectionGroup,
        controlConnection: NWConnection,
        remoteIP: String,
        transportHint: String?,
        onClosed: @escaping @Sendable (UUID) -> Void
    ) {
        self.id = id
        self.group = group
        self.remoteIP = remoteIP
        let detected = NetworkDiscovery.classifyClientAddress(remoteIP)
        self.transport = detected
        self.wireTransport = NetworkDiscovery.resolveWireTransport(for: detected, hint: transportHint)
        self.connectedAt = Date()
        self.onClosed = onClosed
        self.stateLock.withLock { $0.controlConn = controlConnection }
    }

    public var isEncrypted: Bool { true }
    public var hasPendingVideo: Bool { stateLock.withLock { $0.core.pendingVideo != nil } }
    public var hasPendingCrisp: Bool { stateLock.withLock { $0.core.pendingCrisp != nil } }
    public var isOutboundQueueSaturated: Bool { stateLock.withLock { $0.core.pendingVideo != nil || $0.core.pendingControl.count >= 12 } }
    public var overwrittenCrispFrames: UInt64 { stateLock.withLock { $0.core.overwrittenCrispCount } }
    public var lastRTTMs: Double? { stateLock.withLock { $0.core.lastRTTMs } }
    public var lastActivityAt: Date { stateLock.withLock { $0.core.lastActivityAt } }
    public var didCloseCleanly: Bool { stateLock.withLock { $0.core.closedCleanly } }

    public func recordActivity() {
        let now = Date()
        stateLock.withLock { $0.core.lastActivityAt = now }
    }

    public func recordRTT(ms: Double) {
        stateLock.withLock { $0.core.lastRTTMs = ms }
    }

    public func sendPing() {
        // QUIC idle timeout + client JSON ping keepalive already maintain liveness without extra WS Ping frames.
    }

    /// Attaches a newly opened client bidirectional stream (`0x02..0x04`) and immediately flushes any buffered frame.
    func attachStream(role: QUICFraming.StreamRole, connection: NWConnection) {
        let flush: (NWConnection, QUICFraming.FrameKind, Data, QUICFraming.StreamRole)? = stateLock.withLock { state in
            guard !state.core.closed else { return nil }
            switch role {
            case .control:
                state.controlConn = connection
                if !state.controlSending, !state.core.pendingControl.isEmpty {
                    state.controlSending = true
                    return (connection, .textJSON, state.core.pendingControl.removeFirst(), .control)
                }
            case .video:
                state.videoConn = connection
                if !state.videoSending, let payload = state.core.pendingVideo {
                    state.core.pendingVideo = nil
                    state.videoSending = true
                    return (connection, .binaryJR, payload, .video)
                }
            case .crisp:
                state.crispConn = connection
                if !state.crispSending, let payload = state.core.pendingCrisp {
                    state.core.pendingCrisp = nil
                    state.crispSending = true
                    return (connection, .binaryJR, payload, .crisp)
                }
            case .audio:
                state.audioConn = connection
                if !state.audioSending, !state.core.pendingAudio.isEmpty {
                    state.audioSending = true
                    return (connection, .binaryJR, state.core.pendingAudio.removeFirst(), .audio)
                }
            }
            return nil
        }
        if let (conn, kind, payload, streamRole) = flush {
            performSend(on: conn, kind: kind, payload: payload, role: streamRole)
        }
    }

    public func sendText(_ text: String) {
        let data = Data(text.utf8)
        let immediate: (NWConnection, Data)? = stateLock.withLock { state in
            guard !state.core.closed else { return nil }
            if let conn = state.controlConn, !state.controlSending {
                state.controlSending = true
                return (conn, data)
            }
            state.core.enqueueControl(data, maxCount: 128)
            return nil
        }
        if let (conn, payload) = immediate {
            performSend(on: conn, kind: .textJSON, payload: payload, role: .control)
        }
    }

    @discardableResult
    public func sendBinary(_ payload: Data, priority: BinaryFramePriority) -> Bool {
        sendBinaryWithOutcome(payload, priority: priority).accepted
    }

    @discardableResult
    public func sendBinaryWithOutcome(_ payload: Data, priority: BinaryFramePriority) -> BinarySendOutcome {
        let (dispatch, outcome): ((NWConnection, QUICFraming.StreamRole)?, BinarySendOutcome) = stateLock.withLock { state in
            guard !state.core.closed else { return (nil, BinarySendOutcome(accepted: false)) }
            switch priority {
            case .video:
                if let conn = state.videoConn, !state.videoSending {
                    state.videoSending = true
                    return ((conn, .video), BinarySendOutcome(accepted: true))
                }
                return (nil, state.core.enqueueVideo(payload))

            case .crisp:
                if let conn = state.crispConn, !state.crispSending {
                    state.crispSending = true
                    return ((conn, .crisp), BinarySendOutcome(accepted: true))
                }
                return (nil, state.core.enqueueCrisp(payload))

            case .crispPatch:
                if let conn = state.crispConn, !state.crispSending {
                    state.crispSending = true
                    return ((conn, .crisp), BinarySendOutcome(accepted: true))
                }
                return (nil, state.core.enqueueCrispPatch(payload))

            case .audio:
                if let conn = state.audioConn, !state.audioSending {
                    state.audioSending = true
                    return ((conn, .audio), BinarySendOutcome(accepted: true))
                }
                state.core.enqueueAudio(payload)
                return (nil, BinarySendOutcome(accepted: true))
            }
        }
        if let (conn, role) = dispatch {
            performSend(on: conn, kind: .binaryJR, payload: payload, role: role)
        }
        return outcome
    }

    @discardableResult
    public func discardPendingCrisp() -> Bool {
        stateLock.withLock { $0.core.discardPendingCrisp() }
    }

    public func close(code: UInt16, reason: String) {
        let shouldSendNotice = (code == 1008 || code == 4001 || code == 4029)
        guard shouldSendNotice else {
            markClosed("close")
            return
        }
        let (shouldNotify, controlConn, otherConns): (Bool, NWConnection?, [NWConnection]) = stateLock.withLock { state in
            if state.core.closed { return (false, nil, []) }
            let detached = state.detachAndClear()
            return (true, detached.control, detached.others)
        }
        guard shouldNotify else { return }
        onClosed(id)

        guard let controlConn else {
            for conn in otherConns { conn.cancel() }
            group.cancel()
            return
        }
        let noticeObj: [String: Any] = [
            "type": "quicClose",
            "code": Int(code),
            "reason": reason
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: noticeObj, options: [.sortedKeys]) else {
            for conn in otherConns { conn.cancel() }
            controlConn.cancel()
            group.cancel()
            return
        }
        let frame = QUICFraming.encodeFrame(kind: .textJSON, payload: payload)
        let tornDown = OSAllocatedUnfairLock(initialState: false)
        let tearDown: @Sendable () -> Void = { [group] in
            if tornDown.withLock({ let d = $0; $0 = true; return !d }) {
                for conn in otherConns { conn.cancel() }
                controlConn.cancel()
                group.cancel()
            }
        }
        controlConn.send(content: frame, completion: .contentProcessed { _ in
            tearDown()
        })
        // Fallback deadline so an unresponsive peer can never stall group teardown.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(250), execute: tearDown)
    }

    public func markClosedCleanly() {
        stateLock.withLock { state in
            if !state.core.closed {
                state.core.closedCleanly = true
            }
        }
        markClosed("peerCleanEOF")
    }

    public func markClosed(_ cause: StaticString) {
        let (shouldNotify, conns): (Bool, [NWConnection]) = stateLock.withLock { state in
            if state.core.closed { return (false, []) }
            let detached = state.detachAndClear()
            return (true, [detached.control].compactMap { $0 } + detached.others)
        }
        guard shouldNotify else { return }
        for conn in conns {
            conn.cancel()
        }
        group.cancel()
        onClosed(id)
    }

    private func performSend(
        on connection: NWConnection,
        kind: QUICFraming.FrameKind,
        payload: Data,
        role: QUICFraming.StreamRole
    ) {
        let header = QUICFraming.encodeHeader(kind: kind, payloadLength: payload.count)
        connection.batch {
            connection.send(content: header, completion: .idempotent)
            connection.send(content: payload, completion: .contentProcessed { [weak self] error in
                self?.handleStreamSendCompleted(role: role, error: error)
            })
        }
    }

    private func handleStreamSendCompleted(role: QUICFraming.StreamRole, error: NWError?) {
        if error != nil {
            markClosed("sendError")
            return
        }
        let next: (NWConnection, QUICFraming.FrameKind, Data)? = stateLock.withLock { state in
            guard !state.core.closed else { return nil }
            switch role {
            case .control:
                if let conn = state.controlConn, !state.core.pendingControl.isEmpty {
                    return (conn, .textJSON, state.core.pendingControl.removeFirst())
                }
                state.controlSending = false
                return nil
            case .video:
                if let conn = state.videoConn, let payload = state.core.pendingVideo {
                    state.core.pendingVideo = nil
                    return (conn, .binaryJR, payload)
                }
                state.videoSending = false
                return nil
            case .crisp:
                if let conn = state.crispConn, let payload = state.core.pendingCrisp {
                    state.core.pendingCrisp = nil
                    return (conn, .binaryJR, payload)
                }
                state.crispSending = false
                return nil
            case .audio:
                if let conn = state.audioConn, !state.core.pendingAudio.isEmpty {
                    return (conn, .binaryJR, state.core.pendingAudio.removeFirst())
                }
                state.audioSending = false
                return nil
            }
        }
        if let (conn, kind, payload) = next {
            performSend(on: conn, kind: kind, payload: payload, role: role)
        }
    }
}

/// Pure-Apple `NWProtocolQUIC` UDP listener accepting multiplexed 4-stream client connections,
/// performing mutual HMAC-SHA256 authentication bound to the ephemeral TLS 1.3 leaf certificate,
/// and handing authenticated `QUICClientSession` instances into `RemoteEngine` / `WebSocketServer`.
public final class QUICServer: @unchecked Sendable {
    private static let log = Logger(subsystem: "com.sunwujie.JustRemote", category: "QUIC")

    public var onSessionAuthenticated: (@Sendable (QUICClientSession) -> Void)?
    public var onSessionClosed: (@Sendable (UUID) -> Void)?
    public var onTextMessage: (@Sendable (any ClientSession, String) -> Void)?
    public var onBinaryMessage: (@Sendable (any ClientSession, Data) -> Void)?
    /// Invoked if an already-running QUIC `NWListener` fails or cancels unexpectedly (e.g. after sleep/wake).
    public var onListenerFailed: (@Sendable (_ errorDescription: String) -> Void)?

    private let authStore: AuthStore
    private let rateLimiter: AuthRateLimiter
    private let authTimeoutSeconds: TimeInterval
    private let queue = DispatchQueue(label: "com.sunwujie.justremote.quic-server", qos: .userInteractive)

    private final class PendingGroupContext: @unchecked Sendable {
        let id = UUID()
        let group: NWConnectionGroup
        let serverNonce: String
        let certSHA256: String
        let lock = OSAllocatedUnfairLock(initialState: State())

        struct State {
            var remoteIP: String = "unknown"
            var authTimer: DispatchSourceTimer?
            var authenticatedSession: QUICClientSession?
            var earlyStreams: [QUICFraming.StreamRole: NWConnection] = [:]
            var controlClaimed: Bool = false
            var finished: Bool = false
        }

        init(group: NWConnectionGroup, serverNonce: String, certSHA256: String) {
            self.group = group
            self.serverNonce = serverNonce
            self.certSHA256 = certSHA256
        }

        func cancel() {
            let (timer, early, session) = lock.withLock { state -> (DispatchSourceTimer?, [NWConnection], QUICClientSession?) in
                state.finished = true
                let t = state.authTimer
                state.authTimer = nil
                let e = Array(state.earlyStreams.values)
                state.earlyStreams.removeAll()
                let s = state.authenticatedSession
                return (t, e, s)
            }
            timer?.cancel()
            for conn in early { conn.cancel() }
            if let session {
                session.markClosed("groupCancelled")
            } else {
                group.cancel()
            }
        }
    }

    private struct ServerState {
        var listener: NWListener?
        var certManager: QUICCertificateManager?
        var boundPort: UInt16 = 0
        var isRunning: Bool = false
        var pendingGroups: [UUID: PendingGroupContext] = [:]
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: ServerState())

    public init(
        authStore: AuthStore,
        rateLimiter: AuthRateLimiter,
        authTimeoutSeconds: TimeInterval = 5.0
    ) {
        self.authStore = authStore
        self.rateLimiter = rateLimiter
        self.authTimeoutSeconds = max(0.25, authTimeoutSeconds)
    }

    public var isRunning: Bool {
        stateLock.withLock { $0.isRunning }
    }

    public var discoveryInfo: (port: UInt16, certSHA256: String)? {
        stateLock.withLock { state in
            guard state.isRunning, state.boundPort > 0, let hash = state.certManager?.certSHA256Hex else {
                return nil
            }
            return (state.boundPort, hash)
        }
    }

    @discardableResult
    public func start(preferredPort: UInt16) async throws -> (port: UInt16, certSHA256: String) {
        stop()
        let certManager = try QUICCertificateManager()
        do {
            let bound = try await startListener(certManager: certManager, port: preferredPort)
            return (bound, certManager.certSHA256Hex)
        } catch {
            // If exact UDP port is already taken, fall back cleanly to an ephemeral UDP port and advertise it in `/api/ping`.
            if preferredPort != 0 {
                let bound = try await startListener(certManager: certManager, port: 0)
                return (bound, certManager.certSHA256Hex)
            }
            throw error
        }
    }

    public func stop() {
        let (listener, groups) = stateLock.withLock { state -> (NWListener?, [PendingGroupContext]) in
            let l = state.listener
            let g = Array(state.pendingGroups.values)
            state.listener = nil
            state.certManager = nil
            state.boundPort = 0
            state.isRunning = false
            state.pendingGroups.removeAll()
            return (l, g)
        }
        for ctx in groups {
            ctx.cancel()
        }
        listener?.cancel()
    }

    private func startListener(certManager: QUICCertificateManager, port: UInt16) async throws -> UInt16 {
        let quicOptions = NWProtocolQUIC.Options(alpn: [QUICFraming.alpn])
        quicOptions.initialMaxStreamsBidirectional = 16
        quicOptions.initialMaxData = 16_000_000
        quicOptions.initialMaxStreamDataBidirectionalLocal = 4_000_000
        quicOptions.initialMaxStreamDataBidirectionalRemote = 4_000_000
        quicOptions.idleTimeout = 30_000
        sec_protocol_options_set_local_identity(quicOptions.securityProtocolOptions, certManager.secIdentity)

        let params = NWParameters(quic: quicOptions)
        params.serviceClass = .interactiveVideo
        params.allowLocalEndpointReuse = true

        let nwPort: NWEndpoint.Port = (port == 0) ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
        let listener = try NWListener(using: params, on: nwPort)

        // IMPORTANT: On macOS Network.framework, setting BOTH newConnectionGroupHandler and newConnectionHandler
        // fails with EINVAL. Only attach newConnectionGroupHandler for multiplexed QUIC!
        listener.newConnectionGroupHandler = { [weak self] group in
            self?.handleNewConnectionGroup(group, certSHA256: certManager.certSHA256Hex)
        }

        return try await startNWListener(
            listener,
            queue: queue,
            fallbackPort: port,
            label: "QUIC listener",
            onReady: { [weak self] actualPort in
                self?.stateLock.withLock { s in
                    s.listener = listener
                    s.certManager = certManager
                    s.boundPort = actualPort
                    s.isRunning = true
                }
            },
            onRuntimeFailure: { [weak self] reason in
                let wasRunning = self?.stateLock.withLock { s -> Bool in
                    guard s.listener === listener else { return false }
                    let prev = s.isRunning
                    s.listener = nil
                    s.certManager = nil
                    s.boundPort = 0
                    s.isRunning = false
                    return prev
                } ?? false
                if wasRunning {
                    self?.onListenerFailed?(reason)
                }
            }
        )
    }

    private func handleNewConnectionGroup(_ group: NWConnectionGroup, certSHA256: String) {
        let ctx = PendingGroupContext(
            group: group,
            serverNonce: QUICFraming.randomNonceHex(byteCount: 16),
            certSHA256: certSHA256
        )

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + authTimeoutSeconds)
        timer.setEventHandler { [weak self, weak ctx] in
            guard let self, let ctx else { return }
            let stillPending = ctx.lock.withLock { $0.authenticatedSession == nil && !$0.finished }
            if stillPending {
                self.removePendingGroup(id: ctx.id)
                ctx.cancel()
            }
        }
        ctx.lock.withLock { $0.authTimer = timer }
        timer.resume()

        stateLock.withLock { $0.pendingGroups[ctx.id] = ctx }

        group.stateUpdateHandler = { [weak self, weak ctx] state in
            guard let self, let ctx else { return }
            switch state {
            case .failed, .cancelled:
                self.removePendingGroup(id: ctx.id)
                ctx.cancel()
            default:
                break
            }
        }

        group.newConnectionHandler = { [weak self, weak ctx] conn in
            guard let self, let ctx else {
                conn.cancel()
                return
            }
            self.handleIncomingStream(conn, in: ctx)
        }

        group.start(queue: queue)
    }

    private func removePendingGroup(id: UUID) {
        _ = stateLock.withLock { $0.pendingGroups.removeValue(forKey: id) }
    }

    private func handleIncomingStream(_ connection: NWConnection, in ctx: PendingGroupContext) {
        let ip = NetworkDiscovery.extractRemoteIP(from: connection.endpoint)
        ctx.lock.withLock { state in
            if state.remoteIP == "unknown" && ip != "unknown" {
                state.remoteIP = ip
            }
        }

        connection.stateUpdateHandler = { [weak self, weak ctx] state in
            guard let self, let ctx else { return }
            switch state {
            case .ready:
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self, weak ctx] data, _, _, error in
                    guard let self, let ctx else {
                        connection.cancel()
                        return
                    }
                    guard error == nil, let roleByte = data?.first, let role = QUICFraming.StreamRole(rawValue: roleByte) else {
                        connection.cancel()
                        return
                    }
                    self.routeStreamRole(role, connection: connection, in: ctx)
                }
            case .failed, .cancelled:
                let active = ctx.lock.withLock { $0.authenticatedSession }
                if let active {
                    // Only tear down the whole session if a live authenticated stream fails unexpectedly.
                    active.markClosed("streamEnded")
                }
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func routeStreamRole(_ role: QUICFraming.StreamRole, connection: NWConnection, in ctx: PendingGroupContext) {
        if role == .control {
            let claimed = ctx.lock.withLock { state -> Bool in
                guard !state.finished, !state.controlClaimed else { return false }
                state.controlClaimed = true
                return true
            }
            guard claimed else {
                connection.cancel()
                return
            }
            // Send challenge immediately on Control Stream 0x01
            let challengeObj: [String: Any] = [
                "type": "quicChallenge",
                "nonce": ctx.serverNonce,
                "certSHA256": ctx.certSHA256
            ]
            guard let challengeData = try? JSONSerialization.data(withJSONObject: challengeObj, options: [.sortedKeys]) else {
                ctx.cancel()
                return
            }
            let frame = QUICFraming.encodeFrame(kind: .textJSON, payload: challengeData)
            connection.send(content: frame, completion: .contentProcessed { [weak self, weak ctx] error in
                guard let self, let ctx else { return }
                if error != nil {
                    self.removePendingGroup(id: ctx.id)
                    ctx.cancel()
                    return
                }
                self.readNextFrame(on: connection) { result in
                    switch result {
                    case .success((.textJSON, let authPayload)):
                        self.handleAuthResponse(authPayload, controlConnection: connection, in: ctx)
                    default:
                        self.removePendingGroup(id: ctx.id)
                        ctx.cancel()
                    }
                }
            })
            return
        }

        // Media streams (0x02 Video, 0x03 Crisp/File, 0x04 Audio)
        let session = ctx.lock.withLock { state -> QUICClientSession? in
            if let active = state.authenticatedSession {
                return active
            }
            if !state.finished {
                state.earlyStreams[role] = connection
            }
            return nil
        }
        if let session {
            session.attachStream(role: role, connection: connection)
            startSessionReadLoop(on: connection, session: session)
        }
    }

    private func handleAuthResponse(
        _ payload: Data,
        controlConnection: NWConnection,
        in ctx: PendingGroupContext
    ) {
        let remoteIP = ctx.lock.withLock { $0.remoteIP }
        let rejectAuth: (Int, String) -> Void = { code, reason in
            self.sendAuthError(on: controlConnection, code: code, reason: reason) {
                self.removePendingGroup(id: ctx.id)
                ctx.cancel()
            }
        }
        if rateLimiter.isBlocked(ip: remoteIP) {
            rejectAuth(4029, "Too many authentication failures")
            return
        }

        guard let obj = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              (obj["type"] as? String) == "quicAuth",
              let clientNonce = obj["clientNonce"] as? String,
              clientNonce.count >= 16, clientNonce.count <= 128,
              let proof = obj["proof"] as? String,
              proof.count == 64 else {
            let tripped = rateLimiter.recordFailure(ip: remoteIP)
            rejectAuth(tripped ? 4029 : 4001, "Invalid quicAuth message")
            return
        }

        let token = authStore.currentToken
        let expected = QUICFraming.clientProof(
            pairingToken: token,
            serverNonce: ctx.serverNonce,
            clientNonce: clientNonce,
            certSHA256: ctx.certSHA256
        )
        guard QUICFraming.constantTimeEqual(proof.lowercased(), expected) else {
            let tripped = rateLimiter.recordFailure(ip: remoteIP)
            Self.log.warning("Rejected QUIC auth proof mismatch")
            rejectAuth(tripped ? 4029 : 4001, "Invalid pairing token")
            return
        }

        let serverProof = QUICFraming.serverProof(
            pairingToken: token,
            clientNonce: clientNonce,
            serverNonce: ctx.serverNonce,
            certSHA256: ctx.certSHA256
        )
        let okObj: [String: Any] = [
            "type": "quicAuthOk",
            "serverProof": serverProof
        ]
        guard let okData = try? JSONSerialization.data(withJSONObject: okObj, options: [.sortedKeys]) else {
            removePendingGroup(id: ctx.id)
            ctx.cancel()
            return
        }

        let transportHint = obj["transportHint"] as? String
        let session = QUICClientSession(
            group: ctx.group,
            controlConnection: controlConnection,
            remoteIP: remoteIP,
            transportHint: transportHint,
            onClosed: { [weak self, weak ctx] sessionID in
                if let ctx {
                    self?.removePendingGroup(id: ctx.id)
                }
                self?.onSessionClosed?(sessionID)
            }
        )

        let (timer, earlyStreams, accepted) = ctx.lock.withLock { state -> (DispatchSourceTimer?, [QUICFraming.StreamRole: NWConnection], Bool) in
            guard !state.finished else { return (nil, [:], false) }
            state.authenticatedSession = session
            let t = state.authTimer
            state.authTimer = nil
            let early = state.earlyStreams
            state.earlyStreams.removeAll()
            return (t, early, true)
        }
        timer?.cancel()
        guard accepted else {
            session.markClosed("cancelledDuringAuth")
            return
        }

        // Send quicAuthOk FIRST on Control stream before handing session to RemoteEngine (which immediately sends `hello`).
        let okFrame = QUICFraming.encodeFrame(kind: .textJSON, payload: okData)
        controlConnection.send(content: okFrame, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil {
                session.markClosed("authOkSendError")
                return
            }
            for (role, conn) in earlyStreams {
                session.attachStream(role: role, connection: conn)
                self.startSessionReadLoop(on: conn, session: session)
            }
            self.startSessionReadLoop(on: controlConnection, session: session)
            self.onSessionAuthenticated?(session)
        })
    }

    private func sendAuthError(
        on connection: NWConnection,
        code: Int,
        reason: String,
        completion: @escaping @Sendable () -> Void
    ) {
        let errObj: [String: Any] = ["type": "quicAuthError", "code": code, "reason": reason]
        let payload = (try? JSONSerialization.data(withJSONObject: errObj, options: [.sortedKeys])) ?? Data()
        let frame = QUICFraming.encodeFrame(kind: .textJSON, payload: payload)
        connection.send(content: frame, completion: .contentProcessed { _ in
            completion()
        })
    }

    private func startSessionReadLoop(on connection: NWConnection, session: QUICClientSession) {
        readNextFrame(on: connection) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success((let kind, let payload)):
                session.recordActivity()
                switch kind {
                case .textJSON:
                    if let text = String(data: payload, encoding: .utf8) {
                        self.onTextMessage?(session, text)
                    }
                case .binaryJR:
                    self.onBinaryMessage?(session, payload)
                }
                self.startSessionReadLoop(on: connection, session: session)
            case .failure(let err):
                if (err as? QUICReadError) == .cleanEOF {
                    session.markClosedCleanly()
                } else {
                    session.markClosed("streamReadClosed")
                }
            }
        }
    }

    private enum QUICReadError: Error, Equatable {
        case cleanEOF
    }

    private func readNextFrame(
        on connection: NWConnection,
        completion: @escaping @Sendable (Result<(QUICFraming.FrameKind, Data), Error>) -> Void
    ) {
        readExact(on: connection, count: QUICFraming.headerSize, accumulated: Data(), allowCleanEOFAtStart: true) { headerResult in
            switch headerResult {
            case .failure(let err):
                completion(.failure(err))
            case .success(let headerData):
                guard let (length, kind) = QUICFraming.decodeHeader(headerData) else {
                    completion(.failure(WebSocketServerError.listenerFailed("Invalid QUIC frame header")))
                    return
                }
                if length == 0 {
                    completion(.success((kind, Data())))
                    return
                }
                self.readExact(on: connection, count: length, accumulated: Data(), allowCleanEOFAtStart: false) { bodyResult in
                    switch bodyResult {
                    case .failure(let err):
                        completion(.failure(err))
                    case .success(let body):
                        completion(.success((kind, body)))
                    }
                }
            }
        }
    }

    private func readExact(
        on connection: NWConnection,
        count: Int,
        accumulated: Data,
        allowCleanEOFAtStart: Bool = false,
        completion: @escaping @Sendable (Result<Data, Error>) -> Void
    ) {
        let remaining = count - accumulated.count
        guard remaining > 0 else {
            completion(.success(accumulated))
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: remaining) { [weak self] data, _, isComplete, error in
            if let error {
                completion(.failure(error))
                return
            }
            var next = accumulated
            if let data, !data.isEmpty {
                next.append(data)
            }
            if next.count >= count {
                completion(.success(next))
                return
            }
            if isComplete {
                if allowCleanEOFAtStart && next.isEmpty {
                    completion(.failure(QUICReadError.cleanEOF))
                } else {
                    completion(.failure(WebSocketServerError.listenerFailed("Stream EOF")))
                }
                return
            }
            self?.readExact(on: connection, count: count, accumulated: next, allowCleanEOFAtStart: false, completion: completion)
        }
    }
}
