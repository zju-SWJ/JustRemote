import Foundation
import Network
import os

// MARK: - Unified Encrypted Transport Abstraction (`QUICTransportClient` + `WebSocketTransportClient`)

public enum TransportDisconnectCause: Sendable, Equatable {
    case transport(String)
    case authRejected(code: String, message: String)
    case serverClosed(code: UInt16, reason: String)
    case fatalHandshake(String)
    case networkError(String)

    var logReason: String {
        switch self {
        case .transport(let r): return r
        case .authRejected(let c, _): return "auth_\(c)"
        case .serverClosed(let c, _): return "closed_\(c)"
        case .fatalHandshake(let r): return "handshake_\(r)"
        case .networkError(let r): return "nw_\(r)"
        }
    }
}

public protocol RemoteTransportClient: AnyObject, Sendable {
    var wireProtocol: String { get }
    func start()
    func sendControlJSON(_ json: String, completion: (@Sendable () -> Void)?)
    func sendAudioBinary(_ payload: Data)
    func cancel()
}

/// Bounded drop-oldest FIFO queue for upstream 20 ms mic audio packets (`maxPending = 12` -> 240 ms).
public struct AudioFrameSendQueue: Sendable {
    public let maxPending: Int
    public private(set) var inFlight = false
    public private(set) var pending: [Data] = []
    public private(set) var droppedCount = 0

    public init(maxPending: Int = QUICTransportClient.maxPendingAudioFrames) {
        self.maxPending = max(1, maxPending)
        self.pending.reserveCapacity(self.maxPending + 1)
    }

    public mutating func enqueue(_ packet: Data) -> Data? {
        if !inFlight { inFlight = true; return packet }
        pending.append(packet)
        if pending.count > maxPending {
            let overflow = pending.count - maxPending
            pending.removeFirst(overflow); droppedCount += overflow
        }
        return nil
    }

    public mutating func completeInFlight() -> Data? {
        guard !pending.isEmpty else { inFlight = false; return nil }
        return pending.removeFirst()
    }

    public mutating func reset() { inFlight = false; pending.removeAll(keepingCapacity: true) }
}

// MARK: - Protocol v1.3 Encrypted WebSocket Transport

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
        url: URL, pairingToken: String,
        queue: DispatchQueue = DispatchQueue(label: "com.sunwujie.justremote.ios.ws", qos: .userInteractive),
        onAuthenticated: @escaping @Sendable (WebSocketTransportClient) -> Void,
        onTextMessage: @escaping @Sendable (String) -> Void,
        onBinaryFrame: @escaping @Sendable (Data, QUICStreamRole, UInt64) -> Void,
        onNetworkActivity: @escaping @Sendable () -> Void,
        onDisconnected: @escaping @Sendable (WebSocketTransportClient, TransportDisconnectCause) -> Void
    ) {
        self.url = url; self.pairingToken = pairingToken; self.queue = queue
        self.onAuthenticated = onAuthenticated; self.onTextMessage = onTextMessage
        self.onBinaryFrame = onBinaryFrame; self.onNetworkActivity = onNetworkActivity; self.onDisconnected = onDisconnected
    }

    public static func makeParameters(isTLS: Bool) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true; tcp.disableAckStretching = true; tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10; tcp.keepaliveInterval = 5; tcp.keepaliveCount = 3; tcp.connectionTimeout = 8
        let params = NWParameters(tls: isTLS ? NWProtocolTLS.Options() : nil, tcp: tcp)
        params.serviceClass = .interactiveVideo; params.expiredDNSBehavior = .allow
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true; ws.maximumMessageSize = 16 * 1024 * 1024
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        return params
    }

    public static func makeURL(baseURL: String, transportHint: String) -> URL? {
        guard var comps = URLComponents(string: baseURL) else { return nil }
        let scheme = comps.scheme?.lowercased() ?? "http"
        comps.scheme = (scheme == "https" || scheme == "wss") ? "wss" : "ws"
        comps.path = "/ws"
        comps.queryItems = [URLQueryItem(name: "v", value: "1.3"), URLQueryItem(name: "transport", value: transportHint)]
        return comps.url
    }

    public static func closeCodeNumber(_ code: NWProtocolWebSocket.CloseCode?) -> UInt16 {
        switch code {
        case .protocolCode(let c): return c.rawValue
        case .privateCode(let c): return c
        case .applicationCode(let c): return c
        case .none: return 0
        @unknown default: return 0
        }
    }

    public static func describeNWError(_ error: NWError) -> String {
        switch error {
        case .posix(.ETIMEDOUT): return L10n.tr("连接超时", "Connection timed out")
        case .posix(.ECONNREFUSED), .posix(.EHOSTUNREACH), .posix(.EHOSTDOWN), .dns:
            return L10n.tr("无法访问 Mac", "Cannot reach Mac")
        case .posix(.ENETUNREACH), .posix(.ENETDOWN): return L10n.tr("无网络连接", "No network connection")
        default: return L10n.tr("连接已中断", "Connection interrupted")
        }
    }

    public func start() {
        let conn = NWConnection(to: .url(url), using: Self.makeParameters(isTLS: url.scheme?.lowercased() == "wss"))
        guard stateLock.withLock({ guard !$0.isCancelled else { return false }; $0.connection = conn; return true }) else {
            conn.cancel(); return
        }
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready: self.receiveNextMessage(on: conn)
            case .waiting(let err): if case .posix(.ECONNREFUSED) = err { self.terminateWS(.networkError(Self.describeNWError(err))) }
            case .failed(let err): self.terminateWS(.networkError(Self.describeNWError(err)))
            default: break
            }
        }
        conn.start(queue: queue)
    }

    public func sendControlJSON(_ json: String, completion: (@Sendable () -> Void)? = nil) {
        guard let (conn, e2ee) = stateLock.withLock({ !$0.isCancelled ? ($0.connection, $0.e2ee) as? (NWConnection, E2EESession) : nil }) else {
            completion?(); return
        }
        do { try sendSealed(opcode: .jsonText, plaintext: Data(json.utf8), e2ee: e2ee, on: conn, id: "jr-e2ee") { _ in completion?() } }
        catch { completion?() }
    }

    public func sendAudioBinary(_ payload: Data) {
        let target: (Data, NWConnection, E2EESession)? = stateLock.withLock { s in
            guard !s.isCancelled, let c = s.connection, let e = s.e2ee, let p = s.audioSendQueue.enqueue(payload) else { return nil }
            return (p, c, e)
        }
        if let (p, c, e) = target { flushWSAudio(p, e2ee: e, on: c) }
    }

    public func cancel() { _ = closeWS() }

    private func sendSealed(opcode: E2EEInnerOpcode, plaintext: Data, e2ee: E2EESession,
                            on conn: NWConnection, id: String, completion: @escaping @Sendable (NWError?) -> Void) throws {
        try e2ee.send(opcode: opcode, plaintext: plaintext) { env in
            let ctx = NWConnection.ContentContext(identifier: id, metadata: [NWProtocolWebSocket.Metadata(opcode: .binary)])
            conn.send(content: env, contentContext: ctx, isComplete: true, completion: .contentProcessed(completion))
        }
    }

    private func flushWSAudio(_ payload: Data, e2ee: E2EESession, on conn: NWConnection) {
        do {
            try sendSealed(opcode: .binaryFrame, plaintext: payload, e2ee: e2ee, on: conn, id: "jr-mic") { [weak self] error in
                guard let self else { return }
                if error != nil { self.stateLock.withLock { $0.audioSendQueue.reset() }; return }
                let next: (Data, NWConnection, E2EESession)? = self.stateLock.withLock { s in
                    guard !s.isCancelled, let c = s.connection, let e = s.e2ee else { s.audioSendQueue.reset(); return nil }
                    return s.audioSendQueue.completeInFlight().map { ($0, c, e) }
                }
                if let (p, c, e) = next { self.flushWSAudio(p, e2ee: e, on: c) }
            }
        } catch {
            stateLock.withLock { $0.audioSendQueue.reset() }
        }
    }

    private func receiveNextMessage(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            let wsMeta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            let opcode = wsMeta?.opcode
            if opcode == .close {
                self.terminateWS(.serverClosed(code: Self.closeCodeNumber(wsMeta?.closeCode), reason: data.flatMap { String(data: $0, encoding: .utf8) } ?? ""))
                return
            }
            if let error { self.terminateWS(.networkError(Self.describeNWError(error))); return }
            if opcode == .ping || opcode == .pong {
                self.onNetworkActivity()
                if !self.stateLock.withLock({ $0.isCancelled }) { self.receiveNextMessage(on: conn) }
                return
            }
            guard let payload = data else { self.terminateWS(.networkError(L10n.tr("连接已中断", "Connection interrupted"))); return }
            let snap = self.stateLock.withLock { ($0.isCancelled, $0.e2ee) }
            guard !snap.0 else { return }

            if let e2ee = snap.1 {
                if opcode == .binary {
                    let recvUs = DispatchTime.now().uptimeNanoseconds / 1_000
                    do {
                        let (innerOp, plain) = try e2ee.open(envelope: payload)
                        self.onNetworkActivity(); self.receiveNextMessage(on: conn)
                        switch innerOp {
                        case .textJSON: if let text = String(data: plain, encoding: .utf8) { self.onTextMessage(text) }
                        case .binaryJR: self.onBinaryFrame(plain, .video, recvUs)
                        }
                    } catch {
                        self.terminateWS(.networkError(L10n.tr("端到端加密校验失败，连接已重置", "Couldn’t verify the encrypted message. The connection was reset.")))
                    }
                } else if opcode == .text {
                    self.terminateWS(.networkError(L10n.tr("检测到未加密报文，已中断连接", "Disconnected after receiving an unencrypted message.")))
                } else {
                    self.receiveNextMessage(on: conn)
                }
                return
            }

            if opcode == .text, let text = String(data: payload, encoding: .utf8) {
                self.handleHandshakeText(text, on: conn)
            } else if opcode == .binary {
                self.terminateWS(.networkError(L10n.tr("握手阶段收到非法二进制数据", "Received invalid data while establishing the connection.")))
                return
            }
            if !self.stateLock.withLock({ $0.isCancelled }) { self.receiveNextMessage(on: conn) }
        }
    }

    private func handleHandshakeText(_ text: String, on conn: NWConnection) {
        guard let message = ServerMessage.decode(from: text) else { return }
        switch message {
        case .authChallenge(let challenge):
            do {
                let res = try E2EESession.beginClientHandshake(challenge: challenge, pairingToken: pairingToken)
                stateLock.withLock { $0.pendingE2EE = res.session }
                if let json = ClientMessageEncoder.encodeJSON(res.responseMessage) {
                    let ctx = NWConnection.ContentContext(identifier: "jr-handshake", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
                    conn.send(content: Data(json.utf8), contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
                }
            } catch {
                terminateWS(.fatalHandshake(L10n.tr("端到端加密握手初始化失败", "Couldn’t start an encrypted connection.")))
            }
        case .authOk(let ok):
            guard let pending = stateLock.withLock({ $0.pendingE2EE }) else {
                terminateWS(.fatalHandshake(L10n.tr("无效的加密握手状态", "Unexpected state during encrypted connection setup."))); return
            }
            do {
                try pending.verifyServerProof(ok.serverProof)
                let activated = stateLock.withLock { s -> Bool in
                    guard !s.isCancelled else { return false }; s.pendingE2EE = nil; s.e2ee = pending; return true
                }
                if activated { onNetworkActivity(); onAuthenticated(self) }
            } catch {
                terminateWS(.fatalHandshake(L10n.tr("服务端身份校验失败，请重新配对", "Couldn’t verify your Mac. Pair it again.")))
            }
        case .error(let err):
            if err.code == "unauthorized" || err.code == "rate_limited" { terminateWS(.authRejected(code: err.code, message: err.message)) }
            else { onTextMessage(text) }
        default:
            terminateWS(.fatalHandshake(L10n.tr("服务端未启用 v1.3 端到端加密协议", "Your Mac doesn’t support the v1.3 encrypted connection. Update JustRemote on your Mac.")))
        }
    }

    @discardableResult
    private func closeWS() -> Bool {
        let (claimed, conn) = stateLock.withLock { s -> (Bool, NWConnection?) in
            guard !s.isCancelled else { return (false, nil) }
            s.isCancelled = true; let c = s.connection; s.connection = nil; s.pendingE2EE = nil; s.e2ee = nil; s.audioSendQueue.reset()
            return (true, c)
        }
        conn?.stateUpdateHandler = nil; conn?.cancel()
        return claimed
    }

    private func terminateWS(_ cause: TransportDisconnectCause) {
        if closeWS() { onDisconnected(self, cause) }
    }
}
