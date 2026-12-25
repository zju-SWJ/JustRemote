import CryptoKit
import Foundation
import Network
@preconcurrency import Security
import os

/// Generates an ephemeral EC P-256 self-signed X.509 v3 TLS 1.3 identity purely in memory
/// (zero file keychains, zero Keychain password prompts).
public final class QUICCertificateManager: @unchecked Sendable {
    public enum CertError: Error, Sendable {
        case certificateCreationFailed, keyCreationFailed, identityCreationFailed
    }

    public let certDER: Data
    public let certSHA256Hex: String
    public let secIdentity: sec_identity_t

    public init() throws {
        let privateKey = P256.Signing.PrivateKey()
        var serial = [UInt8](repeating: 0, count: 8)
        _ = SecRandomCopyBytes(kSecRandomDefault, serial.count, &serial)
        serial[0] = (serial[0] & 0x7F) | 0x01

        let alg = Self.derSeq([Self.derOID([1, 2, 840, 10045, 4, 3, 2])])
        let cn = Self.derSeq([Self.derSet([Self.derSeq([Self.derOID([2, 5, 4, 3]), Self.derTLV(0x0C, Array("JustRemote".utf8))])])])
        let now = Date()
        let validity = Self.derSeq([Self.derUTCTime(now.addingTimeInterval(-3600)), Self.derUTCTime(now.addingTimeInterval(365 * 86_400))])
        let spki = Self.derSeq([
            Self.derSeq([Self.derOID([1, 2, 840, 10045, 2, 1]), Self.derOID([1, 2, 840, 10045, 3, 1, 7])]),
            Self.derTLV(0x03, [0x00] + Array(privateKey.publicKey.x963Representation))
        ])
        let exts = Self.derTLV(0xA3, Self.derSeq([
            Self.derSeq([Self.derOID([2, 5, 29, 19]), Self.derTLV(0x01, [0xFF]), Self.derTLV(0x04, Self.derSeq([]))]),
            Self.derSeq([Self.derOID([2, 5, 29, 15]), Self.derTLV(0x01, [0xFF]), Self.derTLV(0x04, Self.derTLV(0x03, [0x07, 0x80]))]),
            Self.derSeq([Self.derOID([2, 5, 29, 37]), Self.derTLV(0x04, Self.derSeq([Self.derOID([1, 3, 6, 1, 5, 5, 7, 3, 1])]))])
        ]))
        let tbs = Self.derSeq([Self.derTLV(0xA0, Self.derInt([2])), Self.derInt(serial), alg, cn, validity, cn, spki, exts])
        let sigDER = try privateKey.signature(for: Data(tbs)).derRepresentation
        let certData = Data(Self.derSeq([tbs, alg, Self.derTLV(0x03, [0x00] + Array(sigDER))]))

        guard let secCert = SecCertificateCreateWithData(nil, certData as CFData) else { throw CertError.certificateCreationFailed }
        let keyAttrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 256
        ]
        var keyErr: Unmanaged<CFError>?
        guard let secPrivKey = SecKeyCreateWithData(privateKey.x963Representation as CFData, keyAttrs as CFDictionary, &keyErr) else {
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

    private static func derTLV(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        let len: [UInt8]
        if content.count < 0x80 {
            len = [UInt8(content.count)]
        } else {
            var v = content.count
            var bytes: [UInt8] = []
            while v > 0 { bytes.insert(UInt8(v & 0xFF), at: 0); v >>= 8 }
            len = [UInt8(0x80 | bytes.count)] + bytes
        }
        return [tag] + len + content
    }

    private static func derSeq(_ items: [[UInt8]]) -> [UInt8] { derTLV(0x30, items.flatMap { $0 }) }
    private static func derSet(_ items: [[UInt8]]) -> [UInt8] { derTLV(0x31, items.flatMap { $0 }) }

    private static func derInt(_ bytes: [UInt8]) -> [UInt8] {
        var b = bytes
        while b.count > 1 && b[0] == 0 && (b[1] & 0x80) == 0 { b.removeFirst() }
        if let first = b.first, (first & 0x80) != 0 { b.insert(0, at: 0) }
        return derTLV(0x02, b)
    }

    private static func derOID(_ comps: [UInt32]) -> [UInt8] {
        var out: [UInt8] = [UInt8(comps[0] * 40 + comps[1])]
        for c in comps.dropFirst(2) {
            var v = c
            var tmp: [UInt8] = [UInt8(v & 0x7F)]
            v >>= 7
            while v > 0 { tmp.insert(UInt8((v & 0x7F) | 0x80), at: 0); v >>= 7 }
            out.append(contentsOf: tmp)
        }
        return derTLV(0x06, out)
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
/// `0x01` Control, `0x02` Video, `0x03` Crisp/File, `0x04` Audio.
public final class QUICClientSession: ClientSession, @unchecked Sendable {
    public let id: UUID
    public let remoteIP: String
    public let transport: ClientTransport
    public let wireTransport: String
    public let wireProtocol: String = "quic"
    public let connectedAt: Date

    private struct StreamSlot {
        var connection: NWConnection?
        var sending: Bool = false
    }

    private struct StreamState {
        var core = SessionQueueCore<Data>()
        var slots: [QUICFraming.StreamRole: StreamSlot] = [:]

        mutating func popNext(for role: QUICFraming.StreamRole) -> (QUICFraming.FrameKind, Data)? {
            switch role {
            case .control:
                return core.pendingControl.isEmpty ? nil : (.textJSON, core.pendingControl.removeFirst())
            case .video:
                guard let payload = core.pendingVideo else { return nil }
                core.pendingVideo = nil
                return (.binaryJR, payload)
            case .crisp:
                guard let payload = core.pendingCrisp else { return nil }
                core.pendingCrisp = nil
                return (.binaryJR, payload)
            case .audio:
                return core.pendingAudio.isEmpty ? nil : (.binaryJR, core.pendingAudio.removeFirst())
            }
        }

        mutating func detachAndClear() -> (control: NWConnection?, others: [NWConnection]) {
            core.closed = true
            let ctrl = slots[.control]?.connection
            let others = slots.compactMap { $0.key == .control ? nil : $0.value.connection }
            slots.removeAll()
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
        self.stateLock.withLock { $0.slots[.control] = StreamSlot(connection: controlConnection) }
    }

    public var isEncrypted: Bool { true }
    public var hasPendingVideo: Bool { stateLock.withLock { $0.core.pendingVideo != nil } }
    public var hasPendingCrisp: Bool { stateLock.withLock { $0.core.pendingCrisp != nil } }
    public var isOutboundQueueSaturated: Bool { stateLock.withLock { $0.core.pendingVideo != nil || $0.core.pendingControl.count >= 12 } }
    public var overwrittenCrispFrames: UInt64 { stateLock.withLock { $0.core.overwrittenCrispCount } }
    public var lastRTTMs: Double? { stateLock.withLock { $0.core.lastRTTMs } }
    public var lastActivityAt: Date { stateLock.withLock { $0.core.lastActivityAt } }
    public var didCloseCleanly: Bool { stateLock.withLock { $0.core.closedCleanly } }

    public func recordActivity() { let now = Date(); stateLock.withLock { $0.core.lastActivityAt = now } }
    public func recordRTT(ms: Double) { stateLock.withLock { $0.core.lastRTTMs = ms } }
    public func sendPing() {}

    func attachStream(role: QUICFraming.StreamRole, connection: NWConnection) {
        let flush: (NWConnection, QUICFraming.FrameKind, Data)? = stateLock.withLock { state in
            guard !state.core.closed else { return nil }
            var slot = state.slots[role] ?? StreamSlot()
            slot.connection = connection
            guard !slot.sending, let (kind, payload) = state.popNext(for: role) else {
                state.slots[role] = slot
                return nil
            }
            slot.sending = true
            state.slots[role] = slot
            return (connection, kind, payload)
        }
        if let (conn, kind, payload) = flush {
            performSend(on: conn, kind: kind, payload: payload, role: role)
        }
    }

    public func sendText(_ text: String) {
        let data = Data(text.utf8)
        let immediate: NWConnection? = stateLock.withLock { state in
            guard !state.core.closed else { return nil }
            if var slot = state.slots[.control], let conn = slot.connection, !slot.sending {
                slot.sending = true
                state.slots[.control] = slot
                return conn
            }
            state.core.enqueueControl(data, maxCount: 128)
            return nil
        }
        if let conn = immediate {
            performSend(on: conn, kind: .textJSON, payload: data, role: .control)
        }
    }

    @discardableResult
    public func sendBinary(_ payload: Data, priority: BinaryFramePriority) -> Bool {
        sendBinaryWithOutcome(payload, priority: priority).accepted
    }

    @discardableResult
    public func sendBinaryWithOutcome(_ payload: Data, priority: BinaryFramePriority) -> BinarySendOutcome {
        let role: QUICFraming.StreamRole = switch priority {
        case .video: .video
        case .crisp, .crispPatch: .crisp
        case .audio: .audio
        }
        let (dispatchConn, outcome): (NWConnection?, BinarySendOutcome) = stateLock.withLock { state in
            guard !state.core.closed else { return (nil, BinarySendOutcome(accepted: false)) }
            if var slot = state.slots[role], let conn = slot.connection, !slot.sending {
                slot.sending = true
                state.slots[role] = slot
                return (conn, BinarySendOutcome(accepted: true))
            }
            switch priority {
            case .video: return (nil, state.core.enqueueVideo(payload))
            case .crisp: return (nil, state.core.enqueueCrisp(payload))
            case .crispPatch: return (nil, state.core.enqueueCrispPatch(payload))
            case .audio:
                state.core.enqueueAudio(payload)
                return (nil, BinarySendOutcome(accepted: true))
            }
        }
        if let conn = dispatchConn {
            performSend(on: conn, kind: .binaryJR, payload: payload, role: role)
        }
        return outcome
    }

    @discardableResult
    public func discardPendingCrisp() -> Bool {
        stateLock.withLock { $0.core.discardPendingCrisp() }
    }

    public func close(code: UInt16, reason: String) {
        guard code == 1008 || code == 4001 || code == 4029 else {
            markClosed("close")
            return
        }
        let (shouldNotify, controlConn, otherConns): (Bool, NWConnection?, [NWConnection]) = stateLock.withLock { state in
            guard !state.core.closed else { return (false, nil, []) }
            let detached = state.detachAndClear()
            return (true, detached.control, detached.others)
        }
        guard shouldNotify else { return }
        onClosed(id)

        let tornDown = OSAllocatedUnfairLock(initialState: false)
        let tearDown: @Sendable () -> Void = { [group] in
            guard tornDown.withLock({ let d = $0; $0 = true; return !d }) else { return }
            otherConns.forEach { $0.cancel() }
            controlConn?.cancel()
            group.cancel()
        }
        guard let controlConn, let frame = QUICFraming.encodeJSONFrame(QUICCloseMessage(code: code, reason: reason)) else {
            tearDown()
            return
        }
        controlConn.send(content: frame, completion: .contentProcessed { _ in tearDown() })
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(250), execute: tearDown)
    }

    public func markClosedCleanly() {
        stateLock.withLock { if !$0.core.closed { $0.core.closedCleanly = true } }
        markClosed("peerCleanEOF")
    }

    public func markClosed(_ cause: StaticString) {
        let (shouldNotify, conns): (Bool, [NWConnection]) = stateLock.withLock { state in
            guard !state.core.closed else { return (false, []) }
            let detached = state.detachAndClear()
            return (true, [detached.control].compactMap { $0 } + detached.others)
        }
        guard shouldNotify else { return }
        conns.forEach { $0.cancel() }
        group.cancel()
        onClosed(id)
    }

    private func performSend(on connection: NWConnection, kind: QUICFraming.FrameKind, payload: Data, role: QUICFraming.StreamRole) {
        let header = QUICFraming.encodeHeader(kind: kind, payloadLength: payload.count)
        connection.batch {
            connection.send(content: header, completion: .idempotent)
            connection.send(content: payload, completion: .contentProcessed { [weak self] error in
                self?.handleStreamSendCompleted(role: role, error: error)
            })
        }
    }

    private func handleStreamSendCompleted(role: QUICFraming.StreamRole, error: NWError?) {
        if error != nil { markClosed("sendError"); return }
        let next: (NWConnection, QUICFraming.FrameKind, Data)? = stateLock.withLock { state in
            guard !state.core.closed, var slot = state.slots[role] else { return nil }
            if let conn = slot.connection, let (kind, payload) = state.popNext(for: role) {
                return (conn, kind, payload)
            }
            slot.sending = false
            state.slots[role] = slot
            return nil
        }
        if let (conn, kind, payload) = next {
            performSend(on: conn, kind: kind, payload: payload, role: role)
        }
    }
}

/// Pure-Apple `NWProtocolQUIC` UDP listener accepting multiplexed 4-stream client connections
/// with mutual HMAC-SHA256 authentication bound to the ephemeral TLS 1.3 leaf certificate.
public final class QUICServer: @unchecked Sendable {
    private static let log = Logger(subsystem: "com.sunwujie.JustRemote", category: "QUIC")

    public var onSessionAuthenticated: (@Sendable (QUICClientSession) -> Void)?
    public var onSessionClosed: (@Sendable (UUID) -> Void)?
    public var onTextMessage: (@Sendable (any ClientSession, String) -> Void)?
    public var onBinaryMessage: (@Sendable (any ClientSession, Data) -> Void)?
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
            self.group = group; self.serverNonce = serverNonce; self.certSHA256 = certSHA256
        }

        func cancel() {
            let (timer, early, session) = lock.withLock { state -> (DispatchSourceTimer?, [NWConnection], QUICClientSession?) in
                state.finished = true
                let t = state.authTimer; state.authTimer = nil
                let e = Array(state.earlyStreams.values); state.earlyStreams.removeAll()
                return (t, e, state.authenticatedSession)
            }
            timer?.cancel()
            early.forEach { $0.cancel() }
            if let session { session.markClosed("groupCancelled") } else { group.cancel() }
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

    public init(authStore: AuthStore, rateLimiter: AuthRateLimiter, authTimeoutSeconds: TimeInterval = 5.0) {
        self.authStore = authStore
        self.rateLimiter = rateLimiter
        self.authTimeoutSeconds = max(0.25, authTimeoutSeconds)
    }

    public var isRunning: Bool { stateLock.withLock { $0.isRunning } }

    public var discoveryInfo: (port: UInt16, certSHA256: String)? {
        stateLock.withLock { s in
            guard s.isRunning, s.boundPort > 0, let hash = s.certManager?.certSHA256Hex else { return nil }
            return (s.boundPort, hash)
        }
    }

    @discardableResult
    public func start(preferredPort: UInt16) async throws -> (port: UInt16, certSHA256: String) {
        stop()
        let certManager = try QUICCertificateManager()
        do {
            return (try await startListener(certManager: certManager, port: preferredPort), certManager.certSHA256Hex)
        } catch {
            guard preferredPort != 0 else { throw error }
            return (try await startListener(certManager: certManager, port: 0), certManager.certSHA256Hex)
        }
    }

    public func stop() {
        let (listener, groups) = stateLock.withLock { s -> (NWListener?, [PendingGroupContext]) in
            let l = s.listener
            let g = Array(s.pendingGroups.values)
            s.listener = nil; s.certManager = nil; s.boundPort = 0; s.isRunning = false; s.pendingGroups.removeAll()
            return (l, g)
        }
        groups.forEach { $0.cancel() }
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
        listener.newConnectionGroupHandler = { [weak self] group in
            self?.handleNewConnectionGroup(group, certSHA256: certManager.certSHA256Hex)
        }

        return try await startNWListener(
            listener, queue: queue, fallbackPort: port, label: "QUIC listener",
            onReady: { [weak self] actualPort in
                self?.stateLock.withLock {
                    $0.listener = listener; $0.certManager = certManager; $0.boundPort = actualPort; $0.isRunning = true
                }
            },
            onRuntimeFailure: { [weak self] reason in
                let wasRunning = self?.stateLock.withLock { s -> Bool in
                    guard s.listener === listener else { return false }
                    let prev = s.isRunning
                    s.listener = nil; s.certManager = nil; s.boundPort = 0; s.isRunning = false
                    return prev
                } ?? false
                if wasRunning { self?.onListenerFailed?(reason) }
            }
        )
    }

    private func handleNewConnectionGroup(_ group: NWConnectionGroup, certSHA256: String) {
        let ctx = PendingGroupContext(group: group, serverNonce: QUICFraming.randomNonceHex(), certSHA256: certSHA256)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + authTimeoutSeconds)
        timer.setEventHandler { [weak self, weak ctx] in
            guard let self, let ctx, ctx.lock.withLock({ $0.authenticatedSession == nil && !$0.finished }) else { return }
            self.removePendingGroup(id: ctx.id)
            ctx.cancel()
        }
        ctx.lock.withLock { $0.authTimer = timer }
        timer.resume()
        stateLock.withLock { $0.pendingGroups[ctx.id] = ctx }

        group.stateUpdateHandler = { [weak self, weak ctx] state in
            guard let self, let ctx else { return }
            if case .failed = state { self.removePendingGroup(id: ctx.id); ctx.cancel() }
            else if case .cancelled = state { self.removePendingGroup(id: ctx.id); ctx.cancel() }
        }
        group.newConnectionHandler = { [weak self, weak ctx] conn in
            guard let self, let ctx else { conn.cancel(); return }
            self.handleIncomingStream(conn, in: ctx)
        }
        group.start(queue: queue)
    }

    private func removePendingGroup(id: UUID) {
        _ = stateLock.withLock { $0.pendingGroups.removeValue(forKey: id) }
    }

    private func handleIncomingStream(_ connection: NWConnection, in ctx: PendingGroupContext) {
        let ip = NetworkDiscovery.extractRemoteIP(from: connection.endpoint)
        ctx.lock.withLock { if $0.remoteIP == "unknown" && ip != "unknown" { $0.remoteIP = ip } }

        connection.stateUpdateHandler = { [weak self, weak ctx] state in
            guard let self, let ctx else { return }
            switch state {
            case .ready:
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self, weak ctx] data, _, _, error in
                    guard let self, let ctx, error == nil, let roleByte = data?.first,
                          let role = QUICFraming.StreamRole(rawValue: roleByte) else {
                        connection.cancel()
                        return
                    }
                    self.routeStreamRole(role, connection: connection, in: ctx)
                }
            case .failed, .cancelled:
                ctx.lock.withLock { $0.authenticatedSession }?.markClosed("streamEnded")
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func routeStreamRole(_ role: QUICFraming.StreamRole, connection: NWConnection, in ctx: PendingGroupContext) {
        if role == .control {
            guard ctx.lock.withLock({ s -> Bool in
                guard !s.finished, !s.controlClaimed else { return false }
                s.controlClaimed = true
                return true
            }) else { connection.cancel(); return }

            guard let frame = QUICFraming.encodeJSONFrame(QUICChallengeMessage(nonce: ctx.serverNonce, certSHA256: ctx.certSHA256)) else {
                ctx.cancel()
                return
            }
            connection.send(content: frame, completion: .contentProcessed { [weak self, weak ctx] error in
                guard let self, let ctx else { return }
                guard error == nil else { self.removePendingGroup(id: ctx.id); ctx.cancel(); return }
                self.readNextFrame(on: connection) { result in
                    if case .success((.textJSON, let authPayload)) = result {
                        self.handleAuthResponse(authPayload, controlConnection: connection, in: ctx)
                    } else {
                        self.removePendingGroup(id: ctx.id)
                        ctx.cancel()
                    }
                }
            })
            return
        }

        let session = ctx.lock.withLock { s -> QUICClientSession? in
            if let active = s.authenticatedSession { return active }
            if !s.finished { s.earlyStreams[role] = connection }
            return nil
        }
        if let session {
            session.attachStream(role: role, connection: connection)
            startSessionReadLoop(on: connection, session: session)
        }
    }

    private func handleAuthResponse(_ payload: Data, controlConnection: NWConnection, in ctx: PendingGroupContext) {
        let remoteIP = ctx.lock.withLock { $0.remoteIP }
        let rejectAuth: (Int, String) -> Void = { code, reason in
            let frame = QUICFraming.encodeJSONFrame(QUICAuthErrorMessage(code: code, reason: reason)) ?? Data()
            controlConnection.send(content: frame, completion: .contentProcessed { _ in
                self.removePendingGroup(id: ctx.id)
                ctx.cancel()
            })
        }
        if rateLimiter.isBlocked(ip: remoteIP) {
            rejectAuth(4029, "Too many authentication failures")
            return
        }

        guard let auth = try? JSONDecoder().decode(QUICAuthMessage.self, from: payload),
              auth.type == "quicAuth",
              (16...128).contains(auth.clientNonce.count),
              auth.proof.count == 64 else {
            rejectAuth(rateLimiter.recordFailure(ip: remoteIP) ? 4029 : 4001, "Invalid quicAuth message")
            return
        }

        let token = authStore.currentToken
        let expected = QUICFraming.clientProof(pairingToken: token, serverNonce: ctx.serverNonce, clientNonce: auth.clientNonce, certSHA256: ctx.certSHA256)
        guard QUICFraming.constantTimeEqual(auth.proof.lowercased(), expected) else {
            Self.log.warning("Rejected QUIC auth proof mismatch")
            rejectAuth(rateLimiter.recordFailure(ip: remoteIP) ? 4029 : 4001, "Invalid pairing token")
            return
        }

        let serverProof = QUICFraming.serverProof(pairingToken: token, clientNonce: auth.clientNonce, serverNonce: ctx.serverNonce, certSHA256: ctx.certSHA256)
        guard let okFrame = QUICFraming.encodeJSONFrame(QUICAuthOkMessage(serverProof: serverProof)) else {
            removePendingGroup(id: ctx.id); ctx.cancel(); return
        }

        let session = QUICClientSession(
            group: ctx.group, controlConnection: controlConnection,
            remoteIP: remoteIP, transportHint: auth.transportHint,
            onClosed: { [weak self, weak ctx] sessionID in
                if let ctx { self?.removePendingGroup(id: ctx.id) }
                self?.onSessionClosed?(sessionID)
            }
        )
        let (timer, earlyStreams, accepted) = ctx.lock.withLock { s -> (DispatchSourceTimer?, [QUICFraming.StreamRole: NWConnection], Bool) in
            guard !s.finished else { return (nil, [:], false) }
            s.authenticatedSession = session
            let t = s.authTimer; s.authTimer = nil
            let early = s.earlyStreams; s.earlyStreams.removeAll()
            return (t, early, true)
        }
        timer?.cancel()
        guard accepted else { session.markClosed("cancelledDuringAuth"); return }

        controlConnection.send(content: okFrame, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            guard error == nil else { session.markClosed("authOkSendError"); return }
            for (role, conn) in earlyStreams {
                session.attachStream(role: role, connection: conn)
                self.startSessionReadLoop(on: conn, session: session)
            }
            self.startSessionReadLoop(on: controlConnection, session: session)
            self.onSessionAuthenticated?(session)
        })
    }

    private func startSessionReadLoop(on connection: NWConnection, session: QUICClientSession) {
        readNextFrame(on: connection) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success((let kind, let payload)):
                session.recordActivity()
                if kind == .textJSON, let text = String(data: payload, encoding: .utf8) {
                    self.onTextMessage?(session, text)
                } else if kind == .binaryJR {
                    self.onBinaryMessage?(session, payload)
                }
                self.startSessionReadLoop(on: connection, session: session)
            case .failure(let err):
                if (err as? QUICReadError) == .cleanEOF { session.markClosedCleanly() }
                else { session.markClosed("streamReadClosed") }
            }
        }
    }

    private enum QUICReadError: Error, Equatable { case cleanEOF }

    private func readNextFrame(on connection: NWConnection, completion: @escaping @Sendable (Result<(QUICFraming.FrameKind, Data), Error>) -> Void) {
        readExact(on: connection, count: QUICFraming.headerSize, allowCleanEOFAtStart: true) { headerResult in
            switch headerResult {
            case .failure(let err):
                completion(.failure(err))
            case .success(let headerData):
                guard let (length, kind) = QUICFraming.decodeHeader(headerData) else {
                    completion(.failure(WebSocketServerError.listenerFailed("Invalid QUIC frame header")))
                    return
                }
                if length == 0 { completion(.success((kind, Data()))); return }
                self.readExact(on: connection, count: length, allowCleanEOFAtStart: false) { bodyResult in
                    completion(bodyResult.map { (kind, $0) })
                }
            }
        }
    }

    private final class ReadBuffer: @unchecked Sendable {
        var data: Data
        init(capacity: Int) { var d = Data(); d.reserveCapacity(capacity); self.data = d }
    }

    private func readExact(
        on connection: NWConnection,
        count: Int,
        buffer: ReadBuffer? = nil,
        allowCleanEOFAtStart: Bool = false,
        completion: @escaping @Sendable (Result<Data, Error>) -> Void
    ) {
        let currentCount = buffer?.data.count ?? 0
        let remaining = count - currentCount
        guard remaining > 0 else { completion(.success(buffer?.data ?? Data())); return }
        let minChunk = min(remaining, QUICFraming.receiveChunkBytes)
        connection.receive(minimumIncompleteLength: minChunk, maximumLength: remaining) { [weak self] data, _, isComplete, error in
            if let error { completion(.failure(error)); return }
            if buffer == nil, let data, data.count == count {
                completion(.success(data))
                return
            }
            let box = buffer ?? ReadBuffer(capacity: count)
            if let data, !data.isEmpty { box.data.append(data) }
            if box.data.count >= count { completion(.success(box.data)); return }
            if isComplete {
                completion(.failure(allowCleanEOFAtStart && box.data.isEmpty ? QUICReadError.cleanEOF : WebSocketServerError.listenerFailed("Stream EOF")))
                return
            }
            self?.readExact(on: connection, count: count, buffer: box, allowCleanEOFAtStart: false, completion: completion)
        }
    }
}
