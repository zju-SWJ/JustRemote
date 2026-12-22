import CryptoKit
import Foundation
import Network
import Security
import os

// MARK: - Apple-Native 4-Stream QUIC Client (`NWProtocolQUIC` + `NWConnectionGroup` + TLS 1.3 Cert Pinning)

/// Bounded drop-oldest FIFO queue for upstream 20 ms mic audio packets (`maxPending = 12` -> 240 ms).
/// Absorbs iOS `AVAudioEngine.installTap`'s ~100 ms (5-packet) hardware callback bursts + cellular jitter
/// with zero drops while capping worst-case voice backlog at 240 ms.
public struct AudioFrameSendQueue: Sendable {
    public let maxPending: Int
    public private(set) var inFlight: Bool = false
    public private(set) var pending: [Data] = []
    public private(set) var droppedCount: Int = 0

    public init(maxPending: Int = QUICTransportClient.maxPendingAudioFrames) {
        self.maxPending = max(1, maxPending)
        self.pending.reserveCapacity(self.maxPending + 1)
    }

    public mutating func enqueue(_ packet: Data) -> Data? {
        if !inFlight {
            inFlight = true
            return packet
        }
        pending.append(packet)
        if pending.count > maxPending {
            let overflow = pending.count - maxPending
            pending.removeFirst(overflow)
            droppedCount += overflow
        }
        return nil
    }

    public mutating func completeInFlight() -> Data? {
        guard !pending.isEmpty else {
            inFlight = false
            return nil
        }
        return pending.removeFirst()
    }

    public mutating func reset() {
        inFlight = false
        pending.removeAll(keepingCapacity: true)
    }
}

public final class QUICTransportClient: RemoteTransportClient, @unchecked Sendable {
    public var wireProtocol: String { "quic" }

    /// 12 × 20 ms = 240 ms bounded upstream mic buffer: absorbs iOS `installTap`'s ~100 ms (5-packet)
    /// hardware bursts + cellular jitter with 0 drops while bounding voice latency.
    public static let maxPendingAudioFrames: Int = 12

    public typealias DisconnectCause = TransportDisconnectCause

    private struct State {
        var isCancelled = false
        var isAuthenticated = false
        var certPinVerified = false
        var pendingServerNonce: String?
        var pendingClientNonce: String?
        var group: NWConnectionGroup?
        var streams: [QUICStreamRole: NWConnection] = [:]
        var audioSendQueue = AudioFrameSendQueue(maxPending: QUICTransportClient.maxPendingAudioFrames)
    }

    private let host: String
    private let port: UInt16
    private let expectedCertSHA256: String
    private let pairingToken: String
    private let transportHint: String
    private let queue: DispatchQueue
    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    private let onAuthenticated: @Sendable (QUICTransportClient) -> Void
    private let onTextMessage: @Sendable (String) -> Void
    private let onBinaryFrame: @Sendable (Data, QUICStreamRole, UInt64) -> Void
    private let onDisconnected: @Sendable (QUICTransportClient, DisconnectCause) -> Void

    public init(
        host: String,
        port: UInt16,
        expectedCertSHA256: String,
        pairingToken: String,
        transportHint: String,
        queue: DispatchQueue = DispatchQueue(label: "com.sunwujie.justremote.ios.quic", qos: .userInteractive),
        onAuthenticated: @escaping @Sendable (QUICTransportClient) -> Void,
        onTextMessage: @escaping @Sendable (String) -> Void,
        onBinaryFrame: @escaping @Sendable (Data, QUICStreamRole, UInt64) -> Void,
        onDisconnected: @escaping @Sendable (QUICTransportClient, DisconnectCause) -> Void
    ) {
        self.host = host
        self.port = port
        self.expectedCertSHA256 = expectedCertSHA256.lowercased()
        self.pairingToken = pairingToken
        self.transportHint = transportHint
        self.queue = queue
        self.onAuthenticated = onAuthenticated
        self.onTextMessage = onTextMessage
        self.onBinaryFrame = onBinaryFrame
        self.onDisconnected = onDisconnected
    }

    public func start() {
        guard let nwPort = NWEndpoint.Port(rawValue: port),
              QUICWire.isValidCertSHA256Hex(expectedCertSHA256) else {
            failAndClose(.transport("invalid_quic_endpoint"))
            return
        }

        let quicOptions = NWProtocolQUIC.Options(alpn: [QUICWire.alpn])
        quicOptions.direction = .bidirectional
        quicOptions.isDatagram = false
        quicOptions.initialMaxStreamsBidirectional = 16
        quicOptions.initialMaxData = 16_000_000
        quicOptions.initialMaxStreamDataBidirectionalLocal = 4_000_000
        quicOptions.initialMaxStreamDataBidirectionalRemote = 4_000_000
        quicOptions.idleTimeout = 30_000

        let pinnedHex = expectedCertSHA256
        sec_protocol_options_set_verify_block(
            quicOptions.securityProtocolOptions,
            { [weak self] _, secTrust, completion in
                let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
                guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                      let leaf = chain.first else {
                    completion(false)
                    return
                }
                let der = SecCertificateCopyData(leaf) as Data
                let actualHex = QUICWire.hexEncode(SHA256.hash(data: der))
                let matched = QUICWire.constantTimeEqual(actualHex, pinnedHex)
                if matched {
                    self?.stateLock.withLock { $0.certPinVerified = true }
                }
                completion(matched)
            },
            queue
        )

        let params = NWParameters(quic: quicOptions)
        params.serviceClass = .interactiveVideo

        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: nwPort)
        let descriptor = NWMultiplexGroup(to: endpoint)
        let group = NWConnectionGroup(with: descriptor, using: params)

        stateLock.withLock { $0.group = group }

        group.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.openAllStreams(on: group)
            case .failed(let error):
                self.failAndClose(.transport("group_failed:\(error)"))
            case .cancelled:
                self.failAndClose(.transport("group_cancelled"))
            case .waiting:
                // Ignore transient `.waiting` before `.ready`; rely on `.failed` or the 1.5s connect timeout.
                break
            default:
                break
            }
        }

        // Apple Network.framework requires a receive handler on NWConnectionGroup before start() for the QUIC handshake to begin.
        group.setReceiveHandler(maximumMessageSize: 65536, rejectOversizedMessages: false) { _, _, _ in }
        group.start(queue: queue)
    }

    public func sendControlJSON(_ json: String, completion: (@Sendable () -> Void)? = nil) {
        let payload = Data(json.utf8)
        let framed = QUICWire.encodeFrame(kind: .jsonText, payload: payload)
        queue.async { [weak self] in
            guard let self else {
                completion?()
                return
            }
            let controlConn = self.stateLock.withLock { state -> NWConnection? in
                guard !state.isCancelled, state.isAuthenticated else { return nil }
                return state.streams[.control]
            }
            guard let controlConn else {
                completion?()
                return
            }
            controlConn.send(content: framed, completion: .contentProcessed { _ in
                completion?()
            })
        }
    }

    /// Sends an upstream binary audio packet (`frameType = 7`) on bidirectional QUIC stream `0x04`
    /// with a 12-packet (240 ms) drop-oldest queue so 100 ms `installTap` bursts never drop while
    /// slow links never build unbounded voice backlog or block Control/Video.
    public func sendAudioBinary(_ payload: Data) {
        let framed = QUICWire.encodeFrame(kind: .binaryFrame, payload: payload)
        let immediateTarget = stateLock.withLock { state -> (Data, NWConnection)? in
            guard !state.isCancelled, state.isAuthenticated, let audioConn = state.streams[.audio] else {
                return nil
            }
            guard let toSend = state.audioSendQueue.enqueue(framed) else {
                return nil
            }
            return (toSend, audioConn)
        }
        if let (packet, audioConn) = immediateTarget {
            flushAudioFrame(packet, on: audioConn)
        }
    }

    private func flushAudioFrame(_ framed: Data, on audioConn: NWConnection) {
        audioConn.send(content: framed, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            let next = self.stateLock.withLock { state -> (Data, NWConnection)? in
                guard !state.isCancelled, state.isAuthenticated,
                      let conn = state.streams[.audio] else {
                    state.audioSendQueue.reset()
                    return nil
                }
                guard let item = state.audioSendQueue.completeInFlight() else {
                    return nil
                }
                return (item, conn)
            }
            if let (nextFrame, nextConn) = next {
                self.flushAudioFrame(nextFrame, on: nextConn)
            }
        })
    }

    public func cancel() {
        _ = cancelAndClaimShutdown()
    }

    @discardableResult
    private func cancelAndClaimShutdown() -> Bool {
        let (claimed, group, streams) = stateLock.withLock { state -> (Bool, NWConnectionGroup?, [NWConnection]) in
            if state.isCancelled { return (false, nil, []) }
            state.isCancelled = true
            let g = state.group
            let s = Array(state.streams.values)
            state.group = nil
            state.streams.removeAll()
            state.audioSendQueue.reset()
            return (true, g, s)
        }
        for conn in streams {
            conn.stateUpdateHandler = nil
            conn.cancel()
        }
        group?.stateUpdateHandler = nil
        group?.cancel()
        return claimed
    }

    // MARK: - Stream Opening & Independent Read Loops

    private func openAllStreams(on group: NWConnectionGroup) {
        let shouldProceed = stateLock.withLock { state -> Bool in
            guard !state.isCancelled, state.streams.isEmpty else { return false }
            return true
        }
        guard shouldProceed else { return }

        guard stateLock.withLock({ $0.certPinVerified }) else {
            failAndClose(.transport("tls_pin_not_verified"))
            return
        }

        var opened: [QUICStreamRole: NWConnection] = [:]
        for role in QUICStreamRole.allCases {
            let sOpts = NWProtocolQUIC.Options(alpn: [QUICWire.alpn])
            sOpts.direction = .bidirectional
            guard let conn = NWConnection(from: group, using: sOpts) else {
                for existing in opened.values { existing.cancel() }
                failAndClose(.transport("stream_open_failed:\(role.rawValue)"))
                return
            }
            opened[role] = conn
        }

        let openedStreams = opened
        let stored = stateLock.withLock { state -> Bool in
            guard !state.isCancelled else { return false }
            state.streams = openedStreams
            return true
        }
        guard stored else {
            for conn in openedStreams.values { conn.cancel() }
            return
        }

        for role in QUICStreamRole.allCases {
            guard let conn = openedStreams[role] else { continue }
            conn.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    conn.send(content: Data([role.rawValue]), completion: .contentProcessed { [weak self] err in
                        if let err {
                            self?.failAndClose(.transport("role_send_failed:\(role.rawValue):\(err)"))
                        }
                    })
                    self.receiveNextFrameHeader(on: conn, role: role)
                case .failed(let error):
                    self.failAndClose(.transport("stream_failed:\(role.rawValue):\(error)"))
                case .cancelled:
                    self.failAndClose(.transport("stream_cancelled:\(role.rawValue)"))
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }

    private func receiveNextFrameHeader(on conn: NWConnection, role: QUICStreamRole) {
        receiveExact(count: QUICWire.headerBytes, on: conn, role: role) { [weak self] headerData in
            guard let self else { return }
            guard let (length, kind) = QUICWire.decodeHeader(headerData) else {
                self.failAndClose(.transport("invalid_frame_header:\(role.rawValue)"))
                return
            }
            if length == 0 {
                let recvTimeUs = DispatchTime.now().uptimeNanoseconds / 1_000
                self.dispatchFrame(kind: kind, payload: Data(), role: role, recvTimeUs: recvTimeUs)
                self.receiveNextFrameHeader(on: conn, role: role)
                return
            }
            self.receiveExact(count: length, on: conn, role: role) { [weak self] payload in
                guard let self else { return }
                let recvTimeUs = DispatchTime.now().uptimeNanoseconds / 1_000
                self.dispatchFrame(kind: kind, payload: payload, role: role, recvTimeUs: recvTimeUs)
                self.receiveNextFrameHeader(on: conn, role: role)
            }
        }
    }

    private func receiveExact(
        count: Int,
        on conn: NWConnection,
        role: QUICStreamRole,
        accumulated: Data = Data(),
        completion: @escaping @Sendable (Data) -> Void
    ) {
        let remaining = count - accumulated.count
        guard remaining > 0 else {
            completion(accumulated)
            return
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: remaining) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            guard !self.stateLock.withLock({ $0.isCancelled }) else { return }
            if let error {
                self.failAndClose(.transport("recv_error:\(role.rawValue):\(error)"))
                return
            }
            guard let chunk = data, !chunk.isEmpty else {
                if isComplete {
                    self.failAndClose(.transport("stream_eof:\(role.rawValue)"))
                } else {
                    self.receiveExact(count: count, on: conn, role: role, accumulated: accumulated, completion: completion)
                }
                return
            }
            if accumulated.isEmpty && chunk.count == count {
                completion(chunk)
                return
            }
            var next = accumulated
            if next.isEmpty {
                next.reserveCapacity(count)
            }
            next.append(chunk)
            if next.count == count {
                completion(next)
            } else if isComplete {
                self.failAndClose(.transport("stream_truncated:\(role.rawValue)"))
            } else {
                self.receiveExact(count: count, on: conn, role: role, accumulated: next, completion: completion)
            }
        }
    }

    private func dispatchFrame(kind: QUICFrameKind, payload: Data, role: QUICStreamRole, recvTimeUs: UInt64) {
        let isAuthed = stateLock.withLock { !$0.isCancelled && $0.isAuthenticated }
        if !isAuthed {
            guard role == .control, kind == .jsonText,
                  let text = String(data: payload, encoding: .utf8) else {
                return
            }
            handlePreAuthControlJSON(text)
            return
        }

        switch kind {
        case .textJSON:
            if let text = String(data: payload, encoding: .utf8) {
                if role == .control,
                   text.contains("\"quicClose\""),
                   let closeMsg = try? JSONDecoder().decode(QUICCloseMessage.self, from: payload),
                   closeMsg.type == "quicClose" {
                    failAndClose(.serverClosed(code: closeMsg.code, reason: closeMsg.reason))
                    return
                }
                onTextMessage(text)
            }
        case .binaryJR:
            onBinaryFrame(payload, role, recvTimeUs)
        }
    }

    // MARK: - Mutual HMAC Auth Bound to Pinned TLS 1.3 Leaf Certificate

    private func handlePreAuthControlJSON(_ text: String) {
        guard let data = text.data(using: .utf8) else {
            failAndClose(.transport("invalid_auth_utf8"))
            return
        }
        struct TypeOnly: Decodable { let type: String }
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(TypeOnly.self, from: data) else {
            failAndClose(.transport("invalid_auth_json"))
            return
        }

        switch envelope.type {
        case "quicChallenge":
            guard let challenge = try? decoder.decode(QUICChallengeMessage.self, from: data),
                  !challenge.nonce.isEmpty,
                  QUICWire.constantTimeEqual(challenge.certSHA256.lowercased(), expectedCertSHA256) else {
                failAndClose(.transport("invalid_quic_challenge"))
                return
            }
            let clientNonce = QUICWire.randomNonceHex(byteCount: 16)
            let proof = QUICWire.computeClientProof(
                pairingToken: pairingToken,
                serverNonce: challenge.nonce,
                clientNonce: clientNonce,
                certSHA256: expectedCertSHA256
            )
            let authMsg = QUICAuthMessage(
                clientNonce: clientNonce,
                proof: proof,
                transportHint: transportHint
            )
            guard let authJSON = ClientMessageEncoder.encodeJSON(authMsg) else {
                failAndClose(.transport("encode_quic_auth_failed"))
                return
            }
            let controlConn = stateLock.withLock { state -> NWConnection? in
                guard !state.isCancelled else { return nil }
                state.pendingServerNonce = challenge.nonce
                state.pendingClientNonce = clientNonce
                return state.streams[.control]
            }
            let framed = QUICWire.encodeFrame(kind: .jsonText, payload: Data(authJSON.utf8))
            controlConn?.send(content: framed, completion: .contentProcessed { [weak self] err in
                if let err {
                    self?.failAndClose(.transport("send_quic_auth_failed:\(err)"))
                }
            })

        case "quicAuthOk":
            guard let ok = try? decoder.decode(QUICAuthOkMessage.self, from: data) else {
                failAndClose(.transport("invalid_quic_auth_ok"))
                return
            }
            let nonces = stateLock.withLock { ($0.pendingServerNonce, $0.pendingClientNonce) }
            guard let serverNonce = nonces.0, let clientNonce = nonces.1 else {
                failAndClose(.transport("unexpected_quic_auth_ok"))
                return
            }
            let expectedServerProof = QUICWire.computeServerProof(
                pairingToken: pairingToken,
                clientNonce: clientNonce,
                serverNonce: serverNonce,
                certSHA256: expectedCertSHA256
            )
            guard QUICWire.constantTimeEqual(ok.serverProof.lowercased(), expectedServerProof) else {
                failAndClose(.transport("invalid_server_proof"))
                return
            }
            let becameAuthed = stateLock.withLock { state -> Bool in
                guard !state.isCancelled, !state.isAuthenticated else { return false }
                state.isAuthenticated = true
                state.pendingServerNonce = nil
                state.pendingClientNonce = nil
                return true
            }
            if becameAuthed {
                onAuthenticated(self)
            }

        case "quicAuthError":
            if let err = try? decoder.decode(QUICAuthErrorMessage.self, from: data) {
                let mappedCode: String = {
                    switch err.code {
                    case 4001: return "unauthorized"
                    case 4029: return "rate_limited"
                    default: return "quic_\(err.code)"
                    }
                }()
                failAndClose(.authRejected(code: mappedCode, message: err.reason))
            } else {
                failAndClose(.transport("quic_auth_error"))
            }

        case "error":
            if let err = try? decoder.decode(ServerErrorMessage.self, from: data) {
                failAndClose(.authRejected(code: err.code, message: err.message))
            } else {
                failAndClose(.transport("quic_auth_error"))
            }

        default:
            failAndClose(.transport("unexpected_preauth_msg:\(envelope.type)"))
        }
    }

    private func failAndClose(_ cause: DisconnectCause) {
        if cancelAndClaimShutdown() {
            onDisconnected(self, cause)
        }
    }
}
