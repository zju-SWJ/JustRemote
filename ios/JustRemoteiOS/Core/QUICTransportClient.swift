import CryptoKit
import Foundation
import Network
import Security
import os

// MARK: - Apple-Native 4-Stream QUIC Client (`NWProtocolQUIC` + `NWConnectionGroup` + TLS 1.3 Cert Pinning)

public final class QUICTransportClient: RemoteTransportClient, @unchecked Sendable {
    public var wireProtocol: String { "quic" }
    public static let maxPendingAudioFrames: Int = 12
    public typealias DisconnectCause = TransportDisconnectCause

    private struct State {
        var isCancelled = false, isAuthenticated = false, certPinVerified = false
        var pendingServerNonce: String?, pendingClientNonce: String?
        var group: NWConnectionGroup?
        var streams: [QUICStreamRole: NWConnection] = [:]
        var openedConnections: [NWConnection] = []
        var audioSendQueue = AudioFrameSendQueue(maxPending: QUICTransportClient.maxPendingAudioFrames)
    }

    private final class ReceiveBuffer: @unchecked Sendable {
        var data: Data
        init(capacity: Int) { var d = Data(); d.reserveCapacity(capacity); self.data = d }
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
        host: String, port: UInt16, expectedCertSHA256: String, pairingToken: String, transportHint: String,
        queue: DispatchQueue = DispatchQueue(label: "com.sunwujie.justremote.ios.quic", qos: .userInteractive),
        onAuthenticated: @escaping @Sendable (QUICTransportClient) -> Void,
        onTextMessage: @escaping @Sendable (String) -> Void,
        onBinaryFrame: @escaping @Sendable (Data, QUICStreamRole, UInt64) -> Void,
        onDisconnected: @escaping @Sendable (QUICTransportClient, DisconnectCause) -> Void
    ) {
        self.host = host; self.port = port; self.expectedCertSHA256 = expectedCertSHA256.lowercased()
        self.pairingToken = pairingToken; self.transportHint = transportHint; self.queue = queue
        self.onAuthenticated = onAuthenticated; self.onTextMessage = onTextMessage
        self.onBinaryFrame = onBinaryFrame; self.onDisconnected = onDisconnected
    }

    public func start() {
        guard let nwPort = NWEndpoint.Port(rawValue: port), QUICWire.isValidCertSHA256Hex(expectedCertSHA256) else {
            terminateQUIC(.transport("invalid_quic_endpoint")); return
        }
        let opts = NWProtocolQUIC.Options(alpn: [QUICWire.alpn])
        opts.direction = .bidirectional; opts.isDatagram = false
        opts.initialMaxStreamsBidirectional = 16; opts.initialMaxData = 16_000_000
        opts.initialMaxStreamDataBidirectionalLocal = 4_000_000; opts.initialMaxStreamDataBidirectionalRemote = 4_000_000
        opts.idleTimeout = 30_000

        let pinnedHex = expectedCertSHA256
        sec_protocol_options_set_verify_block(opts.securityProtocolOptions, { [weak self] _, secTrust, done in
            let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
            guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { done(false); return }
            let actual = QUICWire.hexEncode(SHA256.hash(data: SecCertificateCopyData(leaf) as Data))
            let ok = QUICWire.constantTimeEqual(actual, pinnedHex)
            if ok { self?.stateLock.withLock { $0.certPinVerified = true } }
            done(ok)
        }, queue)

        let params = NWParameters(quic: opts)
        params.serviceClass = .interactiveVideo
        let group = NWConnectionGroup(with: NWMultiplexGroup(to: .hostPort(host: NWEndpoint.Host(host), port: nwPort)), using: params)
        stateLock.withLock { $0.group = group }
        group.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready: self.openAllStreams(on: group)
            case .failed(let err): self.terminateQUIC(.transport("group_failed:\(err)"))
            case .cancelled: self.terminateQUIC(.transport("group_cancelled"))
            default: break
            }
        }
        group.setReceiveHandler(maximumMessageSize: 65536, rejectOversizedMessages: false) { _, _, _ in }
        group.start(queue: queue)
    }

    public func sendControlJSON(_ json: String, completion: (@Sendable () -> Void)? = nil) {
        let framed = QUICWire.encodeFrame(kind: .jsonText, payload: Data(json.utf8))
        queue.async { [weak self] in
            guard let conn = self?.stateLock.withLock({ !$0.isCancelled && $0.isAuthenticated ? $0.streams[.control] : nil }) else {
                completion?(); return
            }
            conn.send(content: framed, completion: .contentProcessed { _ in completion?() })
        }
    }

    public func sendAudioBinary(_ payload: Data) {
        let framed = QUICWire.encodeFrame(kind: .binaryFrame, payload: payload)
        let target: (Data, NWConnection)? = stateLock.withLock { s in
            guard !s.isCancelled, s.isAuthenticated, let c = s.streams[.audio], let p = s.audioSendQueue.enqueue(framed) else { return nil }
            return (p, c)
        }
        if let (p, c) = target { flushQUICAudio(p, on: c) }
    }

    private func flushQUICAudio(_ framed: Data, on conn: NWConnection) {
        conn.send(content: framed, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            let next: (Data, NWConnection)? = self.stateLock.withLock { s in
                guard !s.isCancelled, s.isAuthenticated, let c = s.streams[.audio] else { s.audioSendQueue.reset(); return nil }
                return s.audioSendQueue.completeInFlight().map { ($0, c) }
            }
            if let (p, c) = next { self.flushQUICAudio(p, on: c) }
        })
    }

    public func cancel() { _ = closeQUIC() }

    @discardableResult
    private func closeQUIC() -> Bool {
        let (claimed, group, streams) = stateLock.withLock { s -> (Bool, NWConnectionGroup?, [NWConnection]) in
            guard !s.isCancelled else { return (false, nil, []) }
            s.isCancelled = true
            let g = s.group, list = s.openedConnections
            s.group = nil; s.streams.removeAll(); s.openedConnections.removeAll(); s.audioSendQueue.reset()
            return (true, g, list)
        }
        streams.forEach { $0.stateUpdateHandler = nil; $0.cancel() }
        group?.stateUpdateHandler = nil; group?.cancel()
        return claimed
    }

    private func terminateQUIC(_ cause: DisconnectCause) { if closeQUIC() { onDisconnected(self, cause) } }

    private func openAllStreams(on group: NWConnectionGroup) {
        guard stateLock.withLock({ !$0.isCancelled && $0.openedConnections.isEmpty }) else { return }
        guard stateLock.withLock({ $0.certPinVerified }) else { terminateQUIC(.transport("tls_pin_not_verified")); return }

        var opened: [(QUICStreamRole, NWConnection)] = []
        for role in QUICStreamRole.allCases {
            let sOpts = NWProtocolQUIC.Options(alpn: [QUICWire.alpn]); sOpts.direction = .bidirectional
            guard let conn = NWConnection(from: group, using: sOpts) else {
                opened.forEach { $0.1.cancel() }
                terminateQUIC(.transport("stream_open_failed:\(role.rawValue)")); return
            }
            opened.append((role, conn))
        }
        let allConns = opened.map(\.1)
        guard stateLock.withLock({ guard !$0.isCancelled else { return false }; $0.openedConnections = allConns; return true }) else {
            allConns.forEach { $0.cancel() }; return
        }
        for (role, conn) in opened {
            conn.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    conn.send(content: Data([role.rawValue]), completion: .contentProcessed { [weak self] err in
                        if let err { self?.terminateQUIC(.transport("role_send_failed:\(role.rawValue):\(err)")) }
                    })
                    self.stateLock.withLock { if !$0.isCancelled { $0.streams[role] = conn } }
                    self.receiveNextFrameHeader(on: conn, role: role)
                case .failed(let err): self.terminateQUIC(.transport("stream_failed:\(role.rawValue):\(err)"))
                case .cancelled: self.terminateQUIC(.transport("stream_cancelled:\(role.rawValue)"))
                default: break
                }
            }
            conn.start(queue: queue)
        }
    }

    private func receiveNextFrameHeader(on conn: NWConnection, role: QUICStreamRole) {
        receiveExact(count: QUICWire.headerBytes, on: conn, role: role) { [weak self] headerData in
            guard let self else { return }
            guard let (length, kind) = QUICWire.decodeHeader(headerData) else {
                self.terminateQUIC(.transport("invalid_frame_header:\(role.rawValue)")); return
            }
            if length == 0 {
                self.dispatchFrame(kind: kind, payload: Data(), role: role, recvTimeUs: DispatchTime.now().uptimeNanoseconds / 1_000)
                self.receiveNextFrameHeader(on: conn, role: role); return
            }
            self.receiveExact(count: length, on: conn, role: role) { [weak self] payload in
                guard let self else { return }
                self.dispatchFrame(kind: kind, payload: payload, role: role, recvTimeUs: DispatchTime.now().uptimeNanoseconds / 1_000)
                self.receiveNextFrameHeader(on: conn, role: role)
            }
        }
    }

    private func receiveExact(count: Int, on conn: NWConnection, role: QUICStreamRole,
                              buffer: ReceiveBuffer? = nil, completion: @escaping @Sendable (Data) -> Void) {
        let currentCount = buffer?.data.count ?? 0
        let remaining = count - currentCount
        guard remaining > 0 else { completion(buffer?.data ?? Data()); return }
        let minChunk = min(remaining, QUICWire.receiveChunkBytes)
        conn.receive(minimumIncompleteLength: minChunk, maximumLength: remaining) { [weak self] data, _, isComplete, error in
            guard let self, !self.stateLock.withLock({ $0.isCancelled }) else { return }
            if let error { self.terminateQUIC(.transport("recv_error:\(role.rawValue):\(error)")); return }
            guard let chunk = data, !chunk.isEmpty else {
                if isComplete { self.terminateQUIC(.transport("stream_eof:\(role.rawValue)")) }
                else { self.receiveExact(count: count, on: conn, role: role, buffer: buffer, completion: completion) }
                return
            }
            if buffer == nil && chunk.count == count { completion(chunk); return }
            let box = buffer ?? ReceiveBuffer(capacity: count)
            box.data.append(chunk)
            if box.data.count == count { completion(box.data) }
            else if isComplete { self.terminateQUIC(.transport("stream_truncated:\(role.rawValue)")) }
            else { self.receiveExact(count: count, on: conn, role: role, buffer: box, completion: completion) }
        }
    }

    private func dispatchFrame(kind: QUICFrameKind, payload: Data, role: QUICStreamRole, recvTimeUs: UInt64) {
        guard stateLock.withLock({ !$0.isCancelled && $0.isAuthenticated }) else {
            if role == .control, kind == .jsonText, let text = String(data: payload, encoding: .utf8) { handlePreAuthControlJSON(text) }
            return
        }
        switch kind {
        case .textJSON:
            guard let text = String(data: payload, encoding: .utf8) else { return }
            if role == .control, text.contains("\"quicClose\""),
               let close = try? JSONDecoder().decode(QUICCloseMessage.self, from: payload), close.type == "quicClose" {
                terminateQUIC(.serverClosed(code: close.code, reason: close.reason)); return
            }
            onTextMessage(text)
        case .binaryJR:
            onBinaryFrame(payload, role, recvTimeUs)
        }
    }

    private func handlePreAuthControlJSON(_ text: String) {
        struct TypeOnly: Decodable { let type: String }
        let dec = JSONDecoder()
        guard let data = text.data(using: .utf8), let env = try? dec.decode(TypeOnly.self, from: data) else {
            terminateQUIC(.transport("invalid_auth_json")); return
        }
        switch env.type {
        case "quicChallenge":
            guard let c = try? dec.decode(QUICChallengeMessage.self, from: data), !c.nonce.isEmpty,
                  QUICWire.constantTimeEqual(c.certSHA256.lowercased(), expectedCertSHA256) else {
                terminateQUIC(.transport("invalid_quic_challenge")); return
            }
            let clientNonce = QUICWire.randomNonceHex(byteCount: 16)
            let proof = QUICWire.computeClientProof(pairingToken: pairingToken, serverNonce: c.nonce, clientNonce: clientNonce, certSHA256: expectedCertSHA256)
            guard let authJSON = ClientMessageEncoder.encodeJSON(QUICAuthMessage(clientNonce: clientNonce, proof: proof, transportHint: transportHint)) else {
                terminateQUIC(.transport("encode_quic_auth_failed")); return
            }
            let ctrl = stateLock.withLock { s -> NWConnection? in
                guard !s.isCancelled else { return nil }
                s.pendingServerNonce = c.nonce; s.pendingClientNonce = clientNonce
                return s.streams[.control]
            }
            ctrl?.send(content: QUICWire.encodeFrame(kind: .jsonText, payload: Data(authJSON.utf8)), completion: .contentProcessed { [weak self] err in
                if let err { self?.terminateQUIC(.transport("send_quic_auth_failed:\(err)")) }
            })
        case "quicAuthOk":
            guard let ok = try? dec.decode(QUICAuthOkMessage.self, from: data),
                  let (sNonce, cNonce) = stateLock.withLock({ ($0.pendingServerNonce, $0.pendingClientNonce) as? (String, String) }) else {
                terminateQUIC(.transport("invalid_quic_auth_ok")); return
            }
            let expected = QUICWire.computeServerProof(pairingToken: pairingToken, clientNonce: cNonce, serverNonce: sNonce, certSHA256: expectedCertSHA256)
            guard QUICWire.constantTimeEqual(ok.serverProof.lowercased(), expected) else {
                terminateQUIC(.transport("invalid_server_proof")); return
            }
            let authed = stateLock.withLock { s -> Bool in
                guard !s.isCancelled, !s.isAuthenticated else { return false }
                s.isAuthenticated = true; s.pendingServerNonce = nil; s.pendingClientNonce = nil; return true
            }
            if authed { onAuthenticated(self) }
        case "quicAuthError":
            if let err = try? dec.decode(QUICAuthErrorMessage.self, from: data) {
                let code = err.code == 4001 ? "unauthorized" : (err.code == 4029 ? "rate_limited" : "quic_\(err.code)")
                terminateQUIC(.authRejected(code: code, message: err.reason))
            } else { terminateQUIC(.transport("quic_auth_error")) }
        case "error":
            if let err = try? dec.decode(ServerErrorMessage.self, from: data) { terminateQUIC(.authRejected(code: err.code, message: err.message)) }
            else { terminateQUIC(.transport("quic_auth_error")) }
        default:
            terminateQUIC(.transport("unexpected_preauth_msg:\(env.type)"))
        }
    }
}
