import Foundation
import Network
import os

// MARK: - Unified Encrypted Transport Abstraction (`QUICTransportClient` + `WebSocketTransportClient`)

/// Shared disconnect / rejection cause emitted by both QUIC and WebSocket transports.
public enum TransportDisconnectCause: Sendable, Equatable {
    case transport(String)
    case authRejected(code: String, message: String)
    case serverClosed(code: UInt16, reason: String)
    case fatalHandshake(String)
    case networkError(String)

    var logReason: String {
        switch self {
        case .transport(let reason): return reason
        case .authRejected(let code, _): return "auth_\(code)"
        case .serverClosed(let code, _): return "closed_\(code)"
        case .fatalHandshake(let reason): return "handshake_\(reason)"
        case .networkError(let reason): return "nw_\(reason)"
        }
    }
}

/// Thin 5-member encrypted transport protocol shared by QUIC (`TLS 1.3`) and WebSocket (`v1.3 E2EE`).
public protocol RemoteTransportClient: AnyObject, Sendable {
    var wireProtocol: String { get }
    func start()
    func sendControlJSON(_ json: String, completion: (@Sendable () -> Void)?)
    func sendAudioBinary(_ payload: Data)
    func cancel()
}

// MARK: - Protocol v1.3 Encrypted WebSocket Transport (`NWConnection` + `Curve25519` + `AES-256-GCM`)

public final class WebSocketTransportClient: RemoteTransportClient, @unchecked Sendable {
    public var wireProtocol: String { "ws" }

    private struct State {
        var isCancelled = false
        var connection: NWConnection?
        var pendingE2EE: E2EESession?
        var e2ee: E2EESession?
        var audioSendQueue = AudioFrameSendQueue(maxPending: QUICTransportClient.maxPendingAudioFrames)
    }

    private let url: URL
    private let pairingToken: String
    private let queue: DispatchQueue
    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    private let onAuthenticated: @Sendable (WebSocketTransportClient) -> Void
    private let onTextMessage: @Sendable (String) -> Void
    private let onBinaryFrame: @Sendable (Data, QUICStreamRole, UInt64) -> Void
    private let onNetworkActivity: @Sendable () -> Void
    private let onDisconnected: @Sendable (WebSocketTransportClient, TransportDisconnectCause) -> Void

    public init(
        url: URL,
        pairingToken: String,
        queue: DispatchQueue = DispatchQueue(label: "com.sunwujie.justremote.ios.ws", qos: .userInteractive),
        onAuthenticated: @escaping @Sendable (WebSocketTransportClient) -> Void,
        onTextMessage: @escaping @Sendable (String) -> Void,
        onBinaryFrame: @escaping @Sendable (Data, QUICStreamRole, UInt64) -> Void,
        onNetworkActivity: @escaping @Sendable () -> Void,
        onDisconnected: @escaping @Sendable (WebSocketTransportClient, TransportDisconnectCause) -> Void
    ) {
        self.url = url
        self.pairingToken = pairingToken
        self.queue = queue
        self.onAuthenticated = onAuthenticated
        self.onTextMessage = onTextMessage
        self.onBinaryFrame = onBinaryFrame
        self.onNetworkActivity = onNetworkActivity
        self.onDisconnected = onDisconnected
    }

    /// Builds Apple-native `Network.framework` WebSocket parameters with `TCP_NODELAY` (no Nagle coalescing
    /// on 40B mouse/scroll/key events) and `.interactiveVideo` WMM `AC_VI` QoS priority.
    public static func makeParameters(isTLS: Bool) -> NWParameters {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.disableAckStretching = true
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 10
        tcpOptions.keepaliveInterval = 5
        tcpOptions.keepaliveCount = 3
        tcpOptions.connectionTimeout = 8

        let params = NWParameters(tls: isTLS ? NWProtocolTLS.Options() : nil, tcp: tcpOptions)
        params.serviceClass = .interactiveVideo
        params.expiredDNSBehavior = .allow

        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        wsOptions.maximumMessageSize = 16 * 1024 * 1024
        params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
        return params
    }

    /// Builds the v1.3 WebSocket URL (`ws(s)://<host>/ws?v=1.3&transport=...`) with zero plaintext token in URL.
    public static func makeURL(baseURL: String, transportHint: String) -> URL? {
        guard var components = URLComponents(string: baseURL) else { return nil }
        let scheme = components.scheme?.lowercased() ?? "http"
        components.scheme = (scheme == "https" || scheme == "wss") ? "wss" : "ws"
        components.path = "/ws"
        components.queryItems = [
            URLQueryItem(name: "v", value: "1.3"),
            URLQueryItem(name: "transport", value: transportHint)
        ]
        return components.url
    }

    public static func closeCodeNumber(_ code: NWProtocolWebSocket.CloseCode?) -> UInt16 {
        switch code {
        case .protocolCode(let proto): return proto.rawValue
        case .privateCode(let priv): return priv
        case .applicationCode(let app): return app
        case .none: return 0
        @unknown default: return 0
        }
    }

    public static func describeNWError(_ error: NWError) -> String {
        switch error {
        case .posix(let code):
            switch code {
            case .ETIMEDOUT:
                return L10n.tr("连接超时", "Connection timed out")
            case .ECONNREFUSED, .EHOSTUNREACH, .EHOSTDOWN:
                return L10n.tr("无法访问 Mac", "Cannot reach Mac")
            case .ENETUNREACH, .ENETDOWN:
                return L10n.tr("无网络连接", "No network connection")
            default:
                break
            }
        case .dns:
            return L10n.tr("无法访问 Mac", "Cannot reach Mac")
        default:
            break
        }
        return L10n.tr("连接已中断", "Connection interrupted")
    }

    public func start() {
        let isTLS = (url.scheme?.lowercased() == "wss")
        let connection = NWConnection(to: .url(url), using: Self.makeParameters(isTLS: isTLS))
        let stored = stateLock.withLock { state -> Bool in
            guard !state.isCancelled else { return false }
            state.connection = connection
            return true
        }
        guard stored else {
            connection.cancel()
            return
        }

        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.receiveNextMessage(on: connection)
            case .waiting(let error):
                // Fail fast only on explicit port refusal; let transient Local Network prompts / Tailscale wake settle.
                if case .posix(.ECONNREFUSED) = error {
                    self.failAndClose(.networkError(Self.describeNWError(error)))
                }
            case .failed(let error):
                self.failAndClose(.networkError(Self.describeNWError(error)))
            case .cancelled:
                break
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    public func sendControlJSON(_ json: String, completion: (@Sendable () -> Void)? = nil) {
        let target = stateLock.withLock { state -> (NWConnection, E2EESession)? in
            guard !state.isCancelled, let conn = state.connection, let e2ee = state.e2ee else { return nil }
            return (conn, e2ee)
        }
        guard let (conn, e2ee) = target else {
            completion?()
            return
        }
        do {
            try sendSealed(opcode: .jsonText, plaintext: Data(json.utf8), e2ee: e2ee, on: conn, id: "jr-e2ee") { _ in
                completion?()
            }
        } catch {
            completion?()
        }
    }

    public func sendAudioBinary(_ payload: Data) {
        let immediate = stateLock.withLock { state -> (Data, NWConnection, E2EESession)? in
            guard !state.isCancelled, let conn = state.connection, let e2ee = state.e2ee else { return nil }
            guard let packet = state.audioSendQueue.enqueue(payload) else { return nil }
            return (packet, conn, e2ee)
        }
        if let (packet, conn, e2ee) = immediate {
            flushAudioFrame(packet, e2ee: e2ee, on: conn)
        }
    }

    public func cancel() {
        _ = cancelAndClaimShutdown()
    }

    // MARK: - Private Encrypted Send & Receive Loops

    private func sendSealed(
        opcode: E2EEInnerOpcode,
        plaintext: Data,
        e2ee: E2EESession,
        on conn: NWConnection,
        id: String,
        completion: @escaping @Sendable (NWError?) -> Void
    ) throws {
        try e2ee.send(opcode: opcode, plaintext: plaintext) { envelope in
            let meta = NWProtocolWebSocket.Metadata(opcode: .binary)
            let ctx = NWConnection.ContentContext(identifier: id, metadata: [meta])
            conn.send(content: envelope, contentContext: ctx, isComplete: true, completion: .contentProcessed(completion))
        }
    }

    private func flushAudioFrame(_ payload: Data, e2ee: E2EESession, on conn: NWConnection) {
        do {
            try sendSealed(opcode: .binaryFrame, plaintext: payload, e2ee: e2ee, on: conn, id: "jr-mic") { [weak self] error in
                guard let self else { return }
                if error != nil {
                    self.stateLock.withLock { $0.audioSendQueue.reset() }
                    return
                }
                let next = self.stateLock.withLock { state -> (Data, NWConnection, E2EESession)? in
                    guard !state.isCancelled, let c = state.connection, let e = state.e2ee else {
                        state.audioSendQueue.reset()
                        return nil
                    }
                    guard let item = state.audioSendQueue.completeInFlight() else { return nil }
                    return (item, c, e)
                }
                if let (nextPayload, nextConn, nextE2EE) = next {
                    self.flushAudioFrame(nextPayload, e2ee: nextE2EE, on: nextConn)
                }
            }
        } catch {
            stateLock.withLock { $0.audioSendQueue.reset() }
        }
    }

    private func sendPlaintextHandshake<T: Encodable>(_ message: T, on conn: NWConnection) {
        guard let json = ClientMessageEncoder.encodeJSON(message) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "jr-handshake", metadata: [meta])
        conn.send(content: Data(json.utf8), contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
    }

    private func receiveNextMessage(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            let wsMeta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            let opcode = wsMeta?.opcode
            let closeCode = wsMeta?.closeCode

            if opcode == .close {
                let reason = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                self.failAndClose(.serverClosed(code: Self.closeCodeNumber(closeCode), reason: reason))
                return
            }

            if let error {
                self.failAndClose(.networkError(Self.describeNWError(error)))
                return
            }

            if opcode == .ping || opcode == .pong {
                self.onNetworkActivity()
                if !self.stateLock.withLock({ $0.isCancelled }) {
                    self.receiveNextMessage(on: conn)
                }
                return
            }

            guard let payload = data else {
                self.failAndClose(.networkError(L10n.tr("连接已中断", "Connection interrupted")))
                return
            }

            let snapshot = self.stateLock.withLock { state -> (cancelled: Bool, e2ee: E2EESession?) in
                (state.isCancelled, state.e2ee)
            }
            guard !snapshot.cancelled else { return }

            if let e2ee = snapshot.e2ee {
                if opcode == .binary {
                    let recvTimeUs = DispatchTime.now().uptimeNanoseconds / 1_000
                    do {
                        let (innerOpcode, plaintext) = try e2ee.open(envelope: payload)
                        self.onNetworkActivity()
                        self.receiveNextMessage(on: conn)
                        switch innerOpcode {
                        case .textJSON:
                            if let text = String(data: plaintext, encoding: .utf8) {
                                self.onTextMessage(text)
                            }
                        case .binaryJR:
                            self.onBinaryFrame(plaintext, .video, recvTimeUs)
                        }
                    } catch {
                        self.failAndClose(.networkError(L10n.tr("端到端加密校验失败，连接已重置", "Couldn’t verify the encrypted message. The connection was reset.")))
                    }
                } else if opcode == .text {
                    self.failAndClose(.networkError(L10n.tr("检测到未加密报文，已中断连接", "Disconnected after receiving an unencrypted message.")))
                } else {
                    self.receiveNextMessage(on: conn)
                }
                return
            }

            // Pre-auth handshake runs strictly serially on `wsQueue` before re-arming receive so `authOk`
            // installs `state.e2ee` strictly before the first post-auth encrypted frame is read.
            if opcode == .text, let text = String(data: payload, encoding: .utf8) {
                self.handleHandshakeText(text, on: conn)
            } else if opcode == .binary {
                self.failAndClose(.networkError(L10n.tr("握手阶段收到非法二进制数据", "Received invalid data while establishing the connection.")))
                return
            }
            if !self.stateLock.withLock({ $0.isCancelled }) {
                self.receiveNextMessage(on: conn)
            }
        }
    }

    private func handleHandshakeText(_ text: String, on conn: NWConnection) {
        guard let message = ServerMessage.decode(from: text) else { return }
        switch message {
        case .authChallenge(let challenge):
            do {
                let result = try E2EESession.beginClientHandshake(
                    challenge: challenge,
                    pairingToken: pairingToken
                )
                stateLock.withLock { $0.pendingE2EE = result.session }
                sendPlaintextHandshake(result.responseMessage, on: conn)
            } catch {
                failAndClose(.fatalHandshake(L10n.tr("端到端加密握手初始化失败", "Couldn’t start an encrypted connection.")))
            }

        case .authOk(let ok):
            guard let pending = stateLock.withLock({ $0.pendingE2EE }) else {
                failAndClose(.fatalHandshake(L10n.tr("无效的加密握手状态", "Unexpected state during encrypted connection setup.")))
                return
            }
            do {
                try pending.verifyServerProof(ok.serverProof)
                let activated = stateLock.withLock { state -> Bool in
                    guard !state.isCancelled else { return false }
                    state.pendingE2EE = nil
                    state.e2ee = pending
                    return true
                }
                if activated {
                    onNetworkActivity()
                    onAuthenticated(self)
                }
            } catch {
                failAndClose(.fatalHandshake(L10n.tr("服务端身份校验失败，请重新配对", "Couldn’t verify your Mac. Pair it again.")))
            }

        case .error(let err):
            if err.code == "unauthorized" || err.code == "rate_limited" {
                failAndClose(.authRejected(code: err.code, message: err.message))
            } else {
                onTextMessage(text)
            }

        default:
            failAndClose(.fatalHandshake(L10n.tr("服务端未启用 v1.3 端到端加密协议", "Your Mac doesn’t support the v1.3 encrypted connection. Update JustRemote on your Mac.")))
        }
    }

    @discardableResult
    private func cancelAndClaimShutdown() -> Bool {
        let (claimed, conn) = stateLock.withLock { state -> (Bool, NWConnection?) in
            if state.isCancelled { return (false, nil) }
            state.isCancelled = true
            let c = state.connection
            state.connection = nil
            state.pendingE2EE = nil
            state.e2ee = nil
            state.audioSendQueue.reset()
            return (true, c)
        }
        conn?.stateUpdateHandler = nil
        conn?.cancel()
        return claimed
    }

    private func failAndClose(_ cause: TransportDisconnectCause) {
        if cancelAndClaimShutdown() {
            onDisconnected(self, cause)
        }
    }
}
