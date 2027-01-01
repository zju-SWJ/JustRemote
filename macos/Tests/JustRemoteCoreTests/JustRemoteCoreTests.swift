import Carbon.HIToolbox
import Compression
import CoreGraphics
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import Network
import Security
import VideoToolbox
import XCTest
import os
@testable import JustRemoteCore

final class JustRemoteCoreTests: XCTestCase {

    /// Shared E2EE v1.3 loopback WebSocket test client (`GET /ws?v=1.3`) matching `URLSessionWebSocketTask`'s API.
    private final class LoopbackE2EEWebSocket: @unchecked Sendable {
        private let ws: URLSessionWebSocketTask
        private let e2ee: E2EESession

        private init(ws: URLSessionWebSocketTask, e2ee: E2EESession) {
            self.ws = ws
            self.e2ee = e2ee
        }

        static func connect(
            session: URLSession,
            port: UInt16,
            token: String,
            transport: String? = nil
        ) async throws -> LoopbackE2EEWebSocket {
            var query = "v=1.3"
            if let transport { query += "&transport=\(transport)" }
            let ws = session.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/ws?\(query)")!)
            ws.maximumMessageSize = 16 * 1024 * 1024
            ws.resume()
            guard case let .string(challengeStr) = try await ws.receive() else {
                throw NSError(domain: "LoopbackE2EEWebSocket", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected authChallenge"])
            }
            let challenge = try JSONDecoder().decode(AuthChallengeMessage.self, from: Data(challengeStr.utf8))
            let clientHS = try E2EESession.beginClientHandshake(challenge: challenge, pairingToken: token)
            let respStr = String(decoding: try JSONEncoder().encode(clientHS.responseMessage), as: UTF8.self)
            try await ws.send(.string(respStr))
            guard case let .string(okStr) = try await ws.receive() else {
                throw NSError(domain: "LoopbackE2EEWebSocket", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected authOk"])
            }
            let authOk = try JSONDecoder().decode(AuthOkMessage.self, from: Data(okStr.utf8))
            try clientHS.verifyServerOk(authOk)
            return LoopbackE2EEWebSocket(ws: ws, e2ee: clientHS.session)
        }

        func send(_ message: URLSessionWebSocketTask.Message) async throws {
            let env: Data
            switch message {
            case .string(let text):
                env = try e2ee.seal(opcode: .textJSON, plaintext: Data(text.utf8))
            case .data(let data):
                env = try e2ee.seal(opcode: .binaryJR, plaintext: data)
            @unknown default:
                return
            }
            try await ws.send(.data(env))
        }

        func receive() async throws -> URLSessionWebSocketTask.Message {
            let raw = try await ws.receive()
            guard case let .data(envData) = raw else {
                throw NSError(domain: "LoopbackE2EEWebSocket", code: 3, userInfo: [NSLocalizedDescriptionKey: "Expected encrypted binary envelope"])
            }
            let (op, plain) = try e2ee.open(envelope: envData)
            switch op {
            case .textJSON:
                return .string(String(decoding: plain, as: UTF8.self))
            case .binaryJR:
                return .data(plain)
            }
        }

        func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
            ws.cancel(with: closeCode, reason: reason)
        }
    }

    // MARK: - 1. AuthStore Tests

    func testAuthStorePersistenceValidationAndPairingURLs() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("JustRemoteAuthTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let authFile = tempDir.appendingPathComponent("auth.json")
        let store1 = AuthStore(storageURL: authFile)
        let token1 = store1.currentToken
        XCTAssertGreaterThanOrEqual(token1.count, 24)
        XCTAssertTrue(store1.validate(token: token1))
        XCTAssertFalse(store1.validate(token: "wrong-token"))
        XCTAssertFalse(store1.validate(token: nil))
        XCTAssertFalse(store1.validate(token: ""))

        // Reload from disk preserves token
        let store2 = AuthStore(storageURL: authFile)
        XCTAssertEqual(store2.currentToken, token1)

        // Override token does not clobber persisted token
        store2.setOverrideToken("cli-override-123")
        XCTAssertTrue(store2.validate(token: "cli-override-123"))
        XCTAssertFalse(store2.validate(token: token1))
        store2.setOverrideToken(nil)
        XCTAssertTrue(store2.validate(token: token1))

        // Regenerate creates a fresh distinct token
        let token2 = store2.regenerate()
        XCTAssertNotEqual(token1, token2)
        XCTAssertTrue(store2.validate(token: token2))

        // Native `justremote://pair` deep-link QR URLs
        let autoURL = try XCTUnwrap(store2.pairingURL(
            mode: .auto,
            port: 9876,
            lanIP: "192.168.1.42",
            tailscaleAddress: "100.88.12.34",
            bonjourOrigin: "http://Wujie-MacBook.local:9876",
            hostName: "Wujie-MacBook"
        ))
        XCTAssertEqual(autoURL.scheme, "justremote")
        XCTAssertEqual(autoURL.host, "pair")
        let autoItems = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: autoURL, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )
        XCTAssertEqual(autoItems["token"], token2)
        XCTAssertEqual(autoItems["lan"], "http://192.168.1.42:9876")
        XCTAssertEqual(autoItems["ts"], "http://100.88.12.34:9876")
        XCTAssertEqual(autoItems["bonjour"], "http://Wujie-MacBook.local:9876")
        XCTAssertEqual(autoItems["host"], "Wujie-MacBook")

        // When LAN is unavailable, `.auto` still emits `justremote://pair` with Tailscale param
        let tsOnlyAutoURL = try XCTUnwrap(store2.pairingURL(
            mode: .auto,
            port: 9876,
            lanIP: nil,
            tailscaleAddress: "100.88.12.34",
            hostName: "Wujie-MacBook"
        ))
        XCTAssertEqual(tsOnlyAutoURL.scheme, "justremote")
        XCTAssertEqual(tsOnlyAutoURL.host, "pair")
        let tsOnlyItems = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: tsOnlyAutoURL, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )
        XCTAssertNil(tsOnlyItems["lan"])
        XCTAssertEqual(tsOnlyItems["ts"], "http://100.88.12.34:9876")

        let lanURL = try XCTUnwrap(store2.pairingURL(
            mode: .lanOnly,
            port: 9876,
            lanIP: "192.168.1.42",
            tailscaleAddress: "100.88.12.34",
            hostName: "Wujie-MacBook"
        ))
        XCTAssertEqual(lanURL.scheme, "justremote")
        XCTAssertEqual(lanURL.host, "pair")
        let lanItems = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: lanURL, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )
        XCTAssertNil(lanItems["ts"])
        XCTAssertEqual(lanItems["lan"], "http://192.168.1.42:9876")
    }

    // MARK: - 2. NetworkDiscovery Tests

    func testNetworkDiscoveryAddressSelectionAndClassification() {
        let mockInterfaces = [
            NetworkInterfaceInfo(name: "lo0", address: "127.0.0.1", isRunning: true),
            NetworkInterfaceInfo(name: "en5", address: "169.254.12.3", isRunning: true),
            NetworkInterfaceInfo(name: "utun4", address: "100.91.22.10", isRunning: true),
            NetworkInterfaceInfo(name: "en1", address: "10.0.0.5", isRunning: true),
            NetworkInterfaceInfo(name: "en0", address: "192.168.31.18", isRunning: true)
        ]

        let selected = NetworkDiscovery.selectAddresses(from: mockInterfaces)
        XCTAssertEqual(selected.lanIP, "192.168.31.18")
        XCTAssertEqual(selected.allLANIPs, ["192.168.31.18", "10.0.0.5"])
        XCTAssertEqual(selected.tailscaleIP, "100.91.22.10")

        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("100.64.0.1"), .tailscale)
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("100.127.255.254"), .tailscale)
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("192.168.1.100"), .lan)
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("10.12.0.5"), .lan)
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("127.0.0.1"), .loopback)
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("::ffff:127.0.0.1"), .loopback)
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("::1"), .loopback)
    }

    func testTailscaleStatusJSONParsingDirectAndDERP() {
        let directJSON = """
        {
          "BackendState": "Running",
          "Self": {
            "DNSName": "wujie-mbp.tail1234.ts.net.",
            "TailscaleIPs": ["100.88.12.34", "fd7a:115c:a1e0::1"],
            "Relay": "hkg"
          },
          "Peer": {
            "peer1": {
              "TailscaleIPs": ["100.88.12.99"],
              "CurAddr": "203.0.113.5:41641",
              "Relay": "hkg",
              "Active": true
            }
          }
        }
        """
        let directStatus = NetworkDiscovery.parseTailscaleStatusJSON(Data(directJSON.utf8))
        XCTAssertTrue(directStatus.running)
        XCTAssertEqual(directStatus.selfIPv4, "100.88.12.34")
        XCTAssertEqual(directStatus.magicDNSName, "wujie-mbp.tail1234.ts.net")
        XCTAssertEqual(directStatus.relayState, .direct)
        XCTAssertEqual(directStatus.peerRelays["100.88.12.99"]?.isDirect, true)

        let derpJSON = """
        {
          "BackendState": "Running",
          "Self": {
            "DNSName": "wujie-mbp.tail1234.ts.net.",
            "TailscaleIPs": ["100.88.12.34"],
            "Relay": "tok"
          },
          "Peer": {
            "peer1": {
              "TailscaleIPs": ["100.88.12.99"],
              "CurAddr": "",
              "Relay": "tok",
              "Active": true
            }
          }
        }
        """
        let derpStatus = NetworkDiscovery.parseTailscaleStatusJSON(Data(derpJSON.utf8))
        XCTAssertEqual(derpStatus.relayState, .derp)
        XCTAssertEqual(derpStatus.homeDERP, "tok")
        XCTAssertEqual(derpStatus.summaryLabel, "DERP (tok)")

        // Stopped Tailscale daemon MUST NOT leak stale Self.TailscaleIPs or MagicDNS!
        let stoppedJSON = """
        {
          "BackendState": "Stopped",
          "Self": {
            "DNSName": "wujie-mbp.tail1234.ts.net.",
            "TailscaleIPs": ["100.64.0.10"],
            "Relay": "hkg"
          }
        }
        """
        let stoppedStatus = NetworkDiscovery.parseTailscaleStatusJSON(Data(stoppedJSON.utf8))
        XCTAssertTrue(stoppedStatus.installed)
        XCTAssertFalse(stoppedStatus.running)
        XCTAssertNil(stoppedStatus.selfIPv4)
        XCTAssertNil(stoppedStatus.magicDNSName)
        XCTAssertNil(stoppedStatus.summaryLabel)
        let stoppedSnap = NetworkSnapshot(
            hostName: "Wujie-MBP",
            port: 9876,
            lanIP: "192.168.1.100",
            tailscaleIP: nil,
            tailscaleStatus: stoppedStatus
        )
        XCTAssertNil(stoppedSnap.tailscaleURLString)
    }

    // MARK: - 3. WebSocket RFC 6455 Codec Tests

    func testWebSocketAcceptKeyAndLargeBinaryFraming() throws {
        // RFC 6455 Section 1.3 canonical test vector
        XCTAssertEqual(
            WebSocketCodec.computeAcceptKey(for: "dGhlIHNhbXBsZSBub25jZQ=="),
            "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
        )

        // Masked client text frame
        let textPayload = Data(#"{"type":"ping","ts":12345}"#.utf8)
        let maskedFrame = WebSocketCodec.encode(
            opcode: .text,
            payload: textPayload,
            fin: true,
            maskKey: [0x37, 0xFA, 0x21, 0x3D]
        )

        // Large unmasked binary frame (>64KB -> 64-bit extended length)
        var largePayload = Data(count: 90_000)
        for i in 0..<largePayload.count {
            largePayload[i] = UInt8(i & 0xFF)
        }
        let largeFrame = WebSocketCodec.encode(opcode: .binary, payload: largePayload, fin: true)

        // Stream them chunk-by-chunk into a decode buffer to verify TCP fragmentation handling
        var wire = Data()
        wire.append(maskedFrame)
        wire.append(largeFrame)

        var recvBuffer = Data()
        var decoded: [WebSocketCodec.Frame] = []
        let chunkSizes = [1, 2, 7, 13, 1024, 4096, 65536]
        var cursor = 0
        var chunkIdx = 0
        while cursor < wire.count {
            let step = min(chunkSizes[chunkIdx % chunkSizes.count], wire.count - cursor)
            recvBuffer.append(wire[cursor..<(cursor + step)])
            cursor += step
            chunkIdx += 1
            decoded.append(contentsOf: try WebSocketCodec.decode(from: &recvBuffer))
        }

        XCTAssertTrue(recvBuffer.isEmpty)
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0].opcode, .text)
        XCTAssertEqual(decoded[0].payload, textPayload)
        XCTAssertEqual(decoded[1].opcode, .binary)
        XCTAssertEqual(decoded[1].payload, largePayload)
    }

    // MARK: - 4. FrameCodec & Viewport Retina PNG Crisp-Up Tests

    func testBinaryHeaderPackUnpackAndRetinaCrispCrop() async throws {
        let header = BinaryFrameHeader(
            frameType: .viewportCrisp,
            encoding: .png,
            flags: [.retinaNativeCrop, .forcedCrisp],
            frameId: 42,
            displayW: 3024,
            displayH: 1964,
            tileX: 300,
            tileY: 200,
            tileW: 1200,
            tileH: 800,
            timestampMs: 1_734_655_200_123
        )
        let samplePayload = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let packed = FrameCodec.pack(header: header, payload: samplePayload)
        XCTAssertEqual(packed.count, 32 + samplePayload.count)
        XCTAssertEqual(packed[0], 0x4A) // 'J'
        XCTAssertEqual(packed[1], 0x52) // 'R'
        XCTAssertEqual(packed[2], 1)    // v1
        XCTAssertEqual(packed[3], 2)    // viewportCrisp
        XCTAssertEqual(packed[4], 2)    // png

        let unpacked = try FrameCodec.unpack(packed)
        XCTAssertEqual(unpacked.header, header)
        XCTAssertEqual(unpacked.payload, samplePayload)

        // Generate a real high-DPI synthetic frame and test crisp Retina PNG + micro-dirty PNG + JPEG fallback
        let provider = MockCaptureProvider()
        _ = try await provider.start(target: nil)
        let frame = try XCTUnwrap(provider.latestFrame())
        await provider.stop()
        let encoder = ImageIOFrameEncoder()

        // Viewport Crisp PNG (Retina crop)
        let vp = ViewportRect(x: 0.1, y: 0.15, w: 0.4, h: 0.35)
        let crispData = try XCTUnwrap(encoder.encodeViewportCrisp(
            frame: frame,
            frameId: 2,
            viewport: vp,
            maxLongEdge: 1800,
            pngByteBudget: 900_000,
            jpegFallbackQuality: 0.92,
            forced: true
        ))
        let crispDecoded = try FrameCodec.unpack(crispData)
        XCTAssertEqual(crispDecoded.header.frameType, .viewportCrisp)
        XCTAssertEqual(crispDecoded.header.encoding, .png)
        XCTAssertTrue(crispDecoded.header.flags.contains(.retinaNativeCrop))
        XCTAssertTrue(crispDecoded.header.flags.contains(.forcedCrisp))
        XCTAssertEqual(crispDecoded.payload.prefix(8), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) // PNG magic

        // Tight PNG byte budget triggers automatic high-Q JPEG fallback
        let fallbackData = try XCTUnwrap(encoder.encodeViewportCrisp(
            frame: frame,
            frameId: 3,
            viewport: vp,
            maxLongEdge: 1800,
            pngByteBudget: 100, // impossibly small -> forces JPEG fallback
            jpegFallbackQuality: 0.92,
            forced: false
        ))
        let fallbackDecoded = try FrameCodec.unpack(fallbackData)
        XCTAssertEqual(fallbackDecoded.header.encoding, .jpeg)
        XCTAssertEqual(fallbackDecoded.payload.prefix(2), Data([0xFF, 0xD8]))
    }

    // MARK: - 5. InputInjector & Protocol Control Parsing Tests

    func testMultiDisplayCoordinateMappingAndDryRunInput() async {
        // Secondary display positioned to the left of main display (negative X origin)
        let leftDisplayBounds = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let injector = InputInjector(targetBounds: leftDisplayBounds, isDryRun: true)

        injector.click(button: .left, nx: 0.5, ny: 0.25, clickCount: 2)
        injector.keyCombo(code: "KeyC", modifiers: [.command])
        // Mixed CN+EN+newline prompt injection (verifies atomic UTF-8 with zero truncation at English words!)
        let mixedPrompt = "帮我检查一下 Codex 里的 Swift bug\n顺便跑一次 test"
        injector.injectPrompt(text: mixedPrompt, submit: true)

        await injector.writeClipboard("clipboard-sync-测试")
        XCTAssertEqual(injector.mockClipboard, "clipboard-sync-测试")

        let actions = injector.recordedActions
        XCTAssertEqual(actions.count, 3)
        if case let .promptInject(recordedText, submitted) = actions[2] {
            XCTAssertEqual(recordedText, mixedPrompt)
            XCTAssertTrue(submitted)
        } else {
            XCTFail("Expected mixed CN+EN promptInject action")
        }
        if case let .click(btn, x, y, count, clickState) = actions[0] {
            XCTAssertEqual(btn, .left)
            XCTAssertEqual(count, 2)
            XCTAssertEqual(clickState, 2)
            XCTAssertLessThan(x, 0) // inside negative-X secondary display!
            XCTAssertEqual(x, -1920 + 0.5 * 1919, accuracy: 1.0)
            XCTAssertEqual(y, 0.25 * 1079, accuracy: 1.0)
        } else {
            XCTFail("Expected click action")
        }

        // Negative-Y display above main display + mixed 1x/2x bestMatchingDisplay selection
        let aboveDisplay = DisplayInfo(
            id: 2, name: "外接显示器", width: 1920, height: 1080,
            logicalWidth: 1920, logicalHeight: 1080, scale: 1.0,
            isMain: false, originX: -200, originY: -1080
        )
        let mainDisplay = DisplayInfo(
            id: 1, name: "内建显示器", width: 3024, height: 1964,
            logicalWidth: 1512, logicalHeight: 982, scale: 2.0,
            isMain: true, originX: 0, originY: 0
        )
        let topPoint = InputInjector.mapNormalizedToGlobal(nx: 0.0, ny: 0.0, bounds: aboveDisplay.logicalBounds)
        XCTAssertEqual(topPoint.x, -200, accuracy: 0.01)
        XCTAssertEqual(topPoint.y, -1080, accuracy: 0.01)
        let bottomRight = InputInjector.mapNormalizedToGlobal(nx: 1.0, ny: 1.0, bounds: aboveDisplay.logicalBounds)
        XCTAssertEqual(bottomRight.x, 1719, accuracy: 0.01)
        XCTAssertEqual(bottomRight.y, -1, accuracy: 0.01)

        // Window straddling displays picks the display with larger overlap area
        let straddlingWin = CGRect(x: 100, y: -800, width: 800, height: 900) // 800px height on aboveDisplay vs 100px on mainDisplay
        XCTAssertEqual(
            ScreenCaptureKitProvider.bestMatchingDisplay(for: straddlingWin, displays: [mainDisplay, aboveDisplay])?.id,
            2
        )

        // Control message parsing (canonical + lenient selectTarget)
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"selectTarget","target":{"type":"window","id":1001}}"#),
            .selectTarget(ActiveTarget(type: .window, id: 1001))
        )
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"selectTarget","targetType":"display","id":2}"#),
            .selectTarget(ActiveTarget(type: .display, id: 2))
        )
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"action","name":"setKeepAwake","params":{"enabled":false}}"#),
            .action(name: "setKeepAwake", params: ["enabled": "false"])
        )
    }

    // MARK: - 6. Live Loopback Server + Mock Capture End-to-End Integration Test

    @MainActor
    func testLiveLoopbackServerAuthAndMockWebSocketRoundTrip() async throws {
        let token = "testtoken123"
        let engine = RemoteEngine(
            port: 0, // OS chooses ephemeral free port
            mockMode: true,
            tokenOverride: token
        )
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let port = engine.port
        XCTAssertGreaterThan(port, 0)
        let baseURL = "http://127.0.0.1:\(port)"

        let sessionConfig = URLSessionConfiguration.ephemeral
        let urlSession = URLSession(configuration: sessionConfig)
        defer { urlSession.invalidateAndCancel() }

        // 1) Pure native root endpoint returns minimal JSON (`nativeOnly: true`)
        let (indexData, indexResp) = try await urlSession.data(from: URL(string: "\(baseURL)/")!)
        XCTAssertEqual((indexResp as? HTTPURLResponse)?.statusCode, 200)
        let rootJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: indexData) as? [String: Any])
        XCTAssertEqual(rootJSON["nativeOnly"] as? Bool, true)
        XCTAssertEqual(rootJSON["e2ee"] as? String, "1.3")

        // 2) /api/ping returns 200 + CORS * + protocolVersion 1 + e2ee 1.3
        let (pingData, pingResp) = try await urlSession.data(from: URL(string: "\(baseURL)/api/ping")!)
        let pingHTTP = try XCTUnwrap(pingResp as? HTTPURLResponse)
        XCTAssertEqual(pingHTTP.statusCode, 200)
        XCTAssertEqual(pingHTTP.value(forHTTPHeaderField: "Access-Control-Allow-Origin"), "*")
        let pingJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: pingData) as? [String: Any])
        XCTAssertEqual(pingJSON["ok"] as? Bool, true)
        XCTAssertEqual(pingJSON["version"] as? String, "1.0.0")
        XCTAssertEqual(pingJSON["e2ee"] as? String, "1.3")
        XCTAssertEqual(pingJSON["protocolVersion"] as? Int, 1)

        // 3) Legacy plaintext /api/info is permanently disabled with 403 e2ee_required
        let (_, unauthInfoResp) = try await urlSession.data(from: URL(string: "\(baseURL)/api/info")!)
        XCTAssertEqual((unauthInfoResp as? HTTPURLResponse)?.statusCode, 403)

        var bearerReq = URLRequest(url: URL(string: "\(baseURL)/api/info")!)
        bearerReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (_, authInfoResp) = try await urlSession.data(for: bearerReq)
        XCTAssertEqual((authInfoResp as? HTTPURLResponse)?.statusCode, 403)

        // 3b) CORS OPTIONS preflight returns 204 + Access-Control-Allow-Origin: *
        var optReq = URLRequest(url: URL(string: "\(baseURL)/api/ping")!)
        optReq.httpMethod = "OPTIONS"
        let (_, optResp) = try await urlSession.data(for: optReq)
        let optHTTP = try XCTUnwrap(optResp as? HTTPURLResponse)
        XCTAssertEqual(optHTTP.statusCode, 204)
        XCTAssertEqual(optHTTP.value(forHTTPHeaderField: "Access-Control-Allow-Origin"), "*")

        // 3c) Unknown routes cleanly return 404 JSON in pure native mode
        let (_, notFoundResp) = try await urlSession.data(from: URL(string: "\(baseURL)/nonexistent")!)
        XCTAssertEqual((notFoundResp as? HTTPURLResponse)?.statusCode, 404)

        // 4) Legacy plaintext /ws?token= is permanently rejected with 403 before WebSocket upgrade
        let (_, badWSResp) = try await urlSession.data(from: URL(string: "\(baseURL)/ws?token=wrong")!)
        XCTAssertEqual((badWSResp as? HTTPURLResponse)?.statusCode, 403)

        // 5) Authenticated v1.3 E2EE WebSocket round-trip
        let ws = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: port, token: token, transport: "lan")
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        var sawHello = false
        var sawDynamicJPEG = false
        var sawCrispPNG = false
        var sawTargetsUpdateToDisplay2 = false
        var sawPromptAck = false
        var sawLiveTypingPromptAck = false
        var sawClipboardSync = false
        var sawActionResult = false
        var sawPong = false

        // Trigger viewport crisp, target switch, prompt inject, clipboard sync, action, ping
        let deadline = Date().addingTimeInterval(6.0)
        var sentCommands = false

        while Date() < deadline {
            let msg = try await ws.receive()
            switch msg {
            case .string(let text):
                guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                      let type = obj["type"] as? String else {
                    continue
                }
                switch type {
                case "hello":
                    sawHello = true
                    XCTAssertEqual(obj["protocolVersion"] as? Int, 1)
                    XCTAssertEqual((obj["displays"] as? [[String: Any]])?.count, 2)
                    XCTAssertEqual((obj["windows"] as? [[String: Any]])?.count, 3)
                    XCTAssertNotNil(obj["capabilities"])
                    XCTAssertNotNil(obj["macNaturalScroll"] as? Bool)
                    XCTAssertNotNil(obj["macThreeFingerDrag"] as? Bool)

                    if !sentCommands {
                        sentCommands = true
                        try await ws.send(.string(#"{"type":"ping","ts":123456}"#))
                        try await ws.send(.string(#"{"type":"viewport","x":0.05,"y":0.05,"w":0.6,"h":0.6}"#))
                        try await ws.send(.string(#"{"type":"requestCrisp"}"#))
                        try await ws.send(.string(#"{"type":"promptInject","text":"live typing","submit":false}"#))
                        try await ws.send(.string(#"{"type":"promptInject","text":"测试中文指令注入","submit":true}"#))
                        try await ws.send(.string(#"{"type":"clipboardSet","text":"来自iPhone的文本","paste":false}"#))
                        try await ws.send(.string(#"{"type":"action","name":"wakeDisplay","params":{}}"#))
                        try await ws.send(.string(#"{"type":"selectTarget","target":{"type":"display","id":2}}"#))
                    }

                case "pong":
                    if (obj["ts"] as? Int64) == 123456 {
                        sawPong = true
                    }

                case "promptAck":
                    if (obj["ok"] as? Bool) == true && (obj["submitted"] as? Bool) == true {
                        sawPromptAck = true
                    } else if (obj["submitted"] as? Bool) == false {
                        sawLiveTypingPromptAck = true
                    }

                case "clipboardAck":
                    if (obj["ok"] as? Bool) == true {
                        sawClipboardSync = true
                    }

                case "actionResult":
                    if (obj["name"] as? String) == "wakeDisplay" && (obj["ok"] as? Bool) == true {
                        XCTAssertEqual(obj["message"] as? String, "", "Routine ok actionResult must carry empty message")
                        sawActionResult = true
                    }

                case "targetsUpdate":
                    if let active = obj["activeTarget"] as? [String: Any],
                       (active["type"] as? String) == "display",
                       (active["id"] as? Int) == 2 {
                        sawTargetsUpdateToDisplay2 = true
                    }

                default:
                    break
                }

            case .data(let data):
                let decoded = try FrameCodec.unpack(data)
                try await ws.send(.string(#"{"type":"ack","frameId":\#(decoded.header.frameId),"frameType":\#(decoded.header.frameType.rawValue)}"#))
                if decoded.header.frameType == .hardwareH264 && (decoded.header.encoding == .h264 || decoded.header.encoding == .hevc) {
                    sawDynamicJPEG = true
                } else if decoded.header.frameType == .viewportCrisp && decoded.header.encoding == .png {
                    XCTAssertEqual(decoded.payload.prefix(8), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
                    sawCrispPNG = true
                }

            @unknown default:
                break
            }

            if sawHello && sawDynamicJPEG && sawCrispPNG && sawTargetsUpdateToDisplay2 && sawPromptAck && sawClipboardSync && sawActionResult && sawPong {
                break
            }
        }

        XCTAssertTrue(sawHello, "Expected hello message")
        XCTAssertTrue(sawDynamicJPEG, "Expected dynamic JPEG base frame")
        XCTAssertTrue(sawCrispPNG, "Expected viewport crisp PNG tile")
        XCTAssertTrue(sawTargetsUpdateToDisplay2, "Expected targetsUpdate after selectTarget")
        XCTAssertTrue(sawPromptAck, "Expected promptAck for submit=true")
        XCTAssertFalse(sawLiveTypingPromptAck, "Live typing promptInject(submit:false) must be 100% silent")
        XCTAssertTrue(sawClipboardSync, "Expected clipboardSync round-trip")
        XCTAssertTrue(sawActionResult, "Expected actionResult for wakeDisplay")
        XCTAssertTrue(sawPong, "Expected pong response")
    }

    // MARK: - 7. Rapid Multi-Click clickState & Disconnect Stuck-Input Release Tests

    func testRapidClicksEscalateClickStateAndDisconnectReleasesHeldInputs() throws {
        let injector = InputInjector(targetBounds: CGRect(x: 0, y: 0, width: 1440, height: 900), isDryRun: true)

        // Rapid single taps at the same point escalate clickState 1 -> 2 -> 3
        injector.click(button: .left, nx: 0.5, ny: 0.5, clickCount: 1)
        injector.click(button: .left, nx: 0.5, ny: 0.5, clickCount: 1)
        injector.click(button: .left, nx: 0.5, ny: 0.5, clickCount: 1)
        // Moving far away resets clickState back to 1
        injector.click(button: .left, nx: 0.1, ny: 0.1, clickCount: 1)

        let clickStates: [Int] = injector.recordedActions.compactMap { action in
            if case let .click(_, _, _, _, state) = action { return state }
            return nil
        }
        XCTAssertEqual(clickStates, [1, 2, 3, 1])

        // Simulate client disconnecting mid-drag and while holding a Cmd+A keyDown
        injector.clearRecordedActions()
        injector.mouseDown(button: .left, nx: 0.4, ny: 0.4)
        injector.moveMouse(nx: 0.6, ny: 0.6)
        injector.keyDown(code: "KeyA", modifiers: [.command])
        injector.releaseAllInputs()

        let actions = injector.recordedActions
        XCTAssertTrue(actions.contains { action in
            if case .mouseMove(_, _, true) = action { return true }
            return false
        }, "Expected dragging mouseMove")
        XCTAssertTrue(actions.contains { action in
            if case .mouseUp(.left, _, _, _) = action { return true }
            return false
        }, "Expected mouseUp release on disconnect")
        XCTAssertTrue(actions.contains { action in
            if case .keyUp(0x00, []) = action { return true } // kVK_ANSI_A = 0x00
            return false
        }, "Expected KeyA release on disconnect")
        XCTAssertTrue(actions.contains { action in
            if case .keyUp(0x37, []) = action { return true } // kVK_Command = 0x37
            return false
        }, "Expected Command modifier release on disconnect")

        // Arrow & Function keys MUST include `.maskSecondaryFn` so macOS WindowServer/Dock accepts symbolic hotkeys (`⌃←`, `⌃→`, `⌃↑`, `F11`)
        let ctrlLeftFlags = InputInjector.effectiveCGEventFlags(
            forKeyCode: try XCTUnwrap(KeyCodeMapper.virtualKeyCode(for: "ArrowLeft")),
            modifiers: [.control]
        )
        XCTAssertTrue(ctrlLeftFlags.contains(.maskControl))
        XCTAssertTrue(ctrlLeftFlags.contains(.maskSecondaryFn))

        let f11Flags = InputInjector.effectiveCGEventFlags(
            forKeyCode: try XCTUnwrap(KeyCodeMapper.virtualKeyCode(for: "F11")),
            modifiers: []
        )
        XCTAssertTrue(f11Flags.contains(.maskSecondaryFn))

        let cmdCFlags = InputInjector.effectiveCGEventFlags(
            forKeyCode: try XCTUnwrap(KeyCodeMapper.virtualKeyCode(for: "KeyC")),
            modifiers: [.command]
        )
        XCTAssertTrue(cmdCFlags.contains(.maskCommand))
        XCTAssertFalse(cmdCFlags.contains(.maskSecondaryFn))
    }

    // MARK: - 8. RFC 6455 Fragmentation, Interleaved Control Frames & Coalesced Buffer Tests

    func testWebSocketFragmentationInterleavedPingAndProtocolViolations() throws {
        // Coalesce 4 frames in one TCP read: text(FIN=0) + interleaved ping(FIN=1) + cont(FIN=0) + cont(FIN=1)
        var wire = Data()
        wire.append(WebSocketCodec.encode(opcode: .text, payload: Data("{\"type\":".utf8), fin: false, maskKey: [1, 2, 3, 4]))
        wire.append(WebSocketCodec.encode(opcode: .ping, payload: Data("hb".utf8), fin: true, maskKey: [5, 6, 7, 8]))
        wire.append(WebSocketCodec.encode(opcode: .continuation, payload: Data("\"ping\",".utf8), fin: false, maskKey: [9, 10, 11, 12]))
        wire.append(WebSocketCodec.encode(opcode: .continuation, payload: Data("\"ts\":99}".utf8), fin: true, maskKey: [13, 14, 15, 16]))

        let frames = try WebSocketCodec.decode(from: &wire)
        XCTAssertTrue(wire.isEmpty)
        XCTAssertEqual(frames.count, 4)

        var assembler = WebSocketFrameAssembler(maxMessageBytes: 1024)
        XCTAssertNil(try assembler.ingest(frames[0]))
        XCTAssertEqual(try assembler.ingest(frames[1]), .ping(Data("hb".utf8)))
        XCTAssertNil(try assembler.ingest(frames[2]))
        XCTAssertEqual(try assembler.ingest(frames[3]), .text(#"{"type":"ping","ts":99}"#))

        // Unexpected continuation frame must throw protocolViolation
        XCTAssertThrowsError(try assembler.ingest(WebSocketCodec.Frame(fin: true, opcode: .continuation, payload: Data("x".utf8))))

        // Fragmented control frame must throw protocolViolation per RFC 6455 §5.5
        var badControl = WebSocketCodec.encode(opcode: .ping, payload: Data("hi".utf8), fin: false)
        XCTAssertThrowsError(try WebSocketCodec.decode(from: &badControl))

        // Bounded fragmented buffer rejects oversized message
        var bounded = WebSocketFrameAssembler(maxMessageBytes: 16)
        XCTAssertNil(try bounded.ingest(WebSocketCodec.Frame(fin: false, opcode: .binary, payload: Data(repeating: 1, count: 10))))
        XCTAssertThrowsError(try bounded.ingest(WebSocketCodec.Frame(fin: true, opcode: .continuation, payload: Data(repeating: 2, count: 10))))
    }

    // MARK: - 9. Dead-Client Heartbeat Reaper, Host Disconnect & Stream Interruption Auto-Fallback

    @MainActor
    func testDeadClientReaperAndStreamInterruptionAutoFallback() async throws {
        let mockProvider = MockCaptureProvider()
        let injector = InputInjector(isDryRun: true)
        let engine = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: "reaper-tok",
            captureSource: mockProvider,
            inputHandler: injector,
            pingIntervalSeconds: 0.15,
            idleTimeoutSeconds: 0.70
        )
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let port = engine.port
        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }

        // 1) Test live disconnectClient(id:) + stream interruption auto-fallback to primary display
        let ws = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: port, token: "reaper-tok")

        // Wait until client appears in engine.connectedClients
        let connectDeadline = Date().addingTimeInterval(2.0)
        while engine.connectedClients.isEmpty && Date() < connectDeadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(engine.connectedClients.count, 1)
        let clientID = try XCTUnwrap(engine.connectedClients.first?.id)

        // Switch to single window 1001, then simulate window closing -> must auto-fallback to display 1!
        await engine.selectTarget(ActiveTarget(type: .window, id: 1001))
        XCTAssertEqual(engine.activeTarget, ActiveTarget(type: .window, id: 1001))

        mockProvider.simulateStreamInterruption()
        let fallbackDeadline = Date().addingTimeInterval(2.0)
        while engine.activeTarget != ActiveTarget(type: .display, id: 1) && Date() < fallbackDeadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(engine.activeTarget, ActiveTarget(type: .display, id: 1))

        // Host 1-click disconnectClient(id:)
        XCTAssertTrue(engine.disconnectClient(id: clientID))
        let discDeadline = Date().addingTimeInterval(2.0)
        while !engine.connectedClients.isEmpty && Date() < discDeadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(engine.connectedClients.isEmpty)
        ws.cancel(with: .normalClosure, reason: nil)

        // 2) Test dead-connection reaper on a raw silent TCP WebSocket peer that never answers pings
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)

        let connRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(connRes, 0)

        let req =
            "GET /ws?v=1.3 HTTP/1.1\r\n" +
            "Host: 127.0.0.1:\(port)\r\n" +
            "Upgrade: websocket\r\n" +
            "Connection: Upgrade\r\n" +
            "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" +
            "Sec-WebSocket-Version: 13\r\n\r\n"
        _ = req.withCString { send(fd, $0, strlen($0), 0) }

        // Complete v1.3 handshake on the raw TCP socket, then go completely silent (never answer pings)
        var rawBuf = Data()
        var challenge: AuthChallengeMessage?
        var tmp = [UInt8](repeating: 0, count: 4096)
        let handshakeDeadline = Date().addingTimeInterval(2.0)
        while challenge == nil && Date() < handshakeDeadline {
            let n = recv(fd, &tmp, tmp.count, 0)
            if n <= 0 { break }
            rawBuf.append(contentsOf: tmp.prefix(n))
            if let sep = rawBuf.range(of: Data("\r\n\r\n".utf8)) {
                var wsBuf = Data(rawBuf[sep.upperBound...])
                if let frames = try? WebSocketCodec.decode(from: &wsBuf),
                   let first = frames.first(where: { $0.opcode == .text }),
                   let decoded = try? JSONDecoder().decode(AuthChallengeMessage.self, from: first.payload) {
                    challenge = decoded
                }
            }
        }
        let ch = try XCTUnwrap(challenge, "Expected authChallenge over raw TCP socket")
        let rawHS = try E2EESession.beginClientHandshake(challenge: ch, pairingToken: "reaper-tok")
        let respBytes = [UInt8](try JSONEncoder().encode(rawHS.responseMessage))
        let mask: [UInt8] = [0x11, 0x22, 0x33, 0x44]
        var maskedFrame = Data([0x81])
        if respBytes.count < 126 {
            maskedFrame.append(0x80 | UInt8(respBytes.count))
        } else {
            maskedFrame.append(0x80 | 126)
            maskedFrame.append(UInt8((respBytes.count >> 8) & 0xFF))
            maskedFrame.append(UInt8(respBytes.count & 0xFF))
        }
        maskedFrame.append(contentsOf: mask)
        for (i, b) in respBytes.enumerated() {
            maskedFrame.append(b ^ mask[i & 3])
        }
        _ = maskedFrame.withUnsafeBytes { ptr in
            send(fd, ptr.baseAddress, ptr.count, 0)
        }

        // Wait for raw silent client to register
        let ghostConnectDeadline = Date().addingTimeInterval(2.0)
        while engine.connectedClients.isEmpty && Date() < ghostConnectDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(engine.connectedClients.count, 1)
        XCTAssertTrue(engine.isSleepPreventionActive)

        // Never respond to server pings -> reaper MUST drop the ghost session & release sleep prevention!
        let reapDeadline = Date().addingTimeInterval(2.5)
        while !engine.connectedClients.isEmpty && Date() < reapDeadline {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertTrue(engine.connectedClients.isEmpty, "Dead-connection reaper should evict silent half-open peer")
        XCTAssertFalse(engine.isSleepPreventionActive, "Sleep prevention must release once ghost client is reaped")
    }

    // MARK: - 10. Retina PNG Crisp-Tile Latency Benchmark & FrameContentHasher Test

    func testRetinaCrispPNGLatencyBenchmarkAndContentHasher() async throws {
        let provider = MockCaptureProvider()
        _ = try await provider.start(target: ActiveTarget(type: .display, id: 1))
        let frame = try XCTUnwrap(provider.latestFrame())
        await provider.stop()

        // Content hasher determinism
        let image = try XCTUnwrap(frame.image)
        let h1 = FrameContentHasher.hash(cgImage: image)
        let h2 = FrameContentHasher.hash(cgImage: image)
        XCTAssertNotEqual(h1, 0)
        XCTAssertEqual(h1, h2)

        // Exact 1200x900 Retina crop from 2400x1500 display (w=0.5, h=0.6)
        let vp = ViewportRect(x: 0.1, y: 0.1, w: 0.5, h: 0.6)
        let encoder = ImageIOFrameEncoder()

        var fastTimesMs: [Double] = []
        var lastBytes = 0
        for i in 1...5 {
            let t0 = CFAbsoluteTimeGetCurrent()
            let packet = try XCTUnwrap(encoder.encodeViewportCrisp(
                frame: frame,
                frameId: UInt32(i),
                viewport: vp,
                maxLongEdge: 1800,
                pngByteBudget: 900_000,
                jpegFallbackQuality: 0.92,
                forced: true
            ))
            let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            fastTimesMs.append(elapsedMs)
            lastBytes = packet.count

            let decoded = try FrameCodec.unpack(packet)
            XCTAssertEqual(decoded.header.encoding, .png)
            XCTAssertEqual(decoded.header.tileW, 1200)
            XCTAssertEqual(decoded.header.tileH, 900)
            XCTAssertEqual(decoded.payload.prefix(8), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        }

        let avgMs = fastTimesMs.reduce(0, +) / Double(fastTimesMs.count)
        let minMs = fastTimesMs.min() ?? avgMs
        print(String(format: "[Benchmark] 1200x900 Retina PNG crisp tile (SUB filter): avg=%.1fms min=%.1fms size=%d bytes", avgMs, minMs, lastBytes))
        XCTAssertLessThan(avgMs, 150.0, "1200x900 Retina PNG crisp tile encoding should stay fast")
    }

    // MARK: - 11. Zero-Copy Apple Silicon VideoToolbox H.264 Encode & Benchmark

    func testHardwareVideoToolboxH264EncodeAndBenchmark() async throws {
        let provider = MockCaptureProvider()
        _ = try await provider.start(target: ActiveTarget(type: .display, id: 1))
        let frame = try XCTUnwrap(provider.latestFrame())
        let pixelBuffer = try XCTUnwrap(frame.pixelBuffer)
        await provider.stop()

        let vtEncoder = HardwareVideoEncoder()
        defer { vtEncoder.reset() }

        // Frame 1: Forced IDR Keyframe with inline SPS + PPS
        let idr = try XCTUnwrap(vtEncoder.encode(
            pixelBuffer: pixelBuffer,
            maxLongEdge: 1920,
            bitrateBps: 6_000_000,
            forceKeyframe: true
        ))
        XCTAssertTrue(idr.isKeyframe, "First H.264 unit must be an IDR keyframe")
        XCTAssertEqual(idr.codec, .h264)
        XCTAssertEqual(idr.annexBData.prefix(4), Data([0x00, 0x00, 0x00, 0x01]))

        // Parse Annex-B NAL types and verify SPS (7), PPS (8), and IDR (5) are all present!
        let idrNALTypes = Self.extractAnnexBNALTypes(from: idr.annexBData, isHEVC: false)
        XCTAssertTrue(idrNALTypes.contains(7), "IDR keyframe must contain inline SPS (NAL 7), got \(idrNALTypes)")
        XCTAssertTrue(idrNALTypes.contains(8), "IDR keyframe must contain inline PPS (NAL 8), got \(idrNALTypes)")
        XCTAssertTrue(idrNALTypes.contains(5), "IDR keyframe must contain IDR slice (NAL 5), got \(idrNALTypes)")

        // Pack & unpack frameType = 3 (hardwareH264)
        let packed = ImageIOFrameEncoder.packVideoFrame(
            unit: idr,
            frameId: 1,
            displayW: frame.nativeWidth,
            displayH: frame.nativeHeight,
            timestampMs: frame.timestampMs
        )
        let unpacked = try FrameCodec.unpack(packed)
        XCTAssertEqual(unpacked.header.frameType, .hardwareH264)
        XCTAssertEqual(unpacked.header.encoding, .h264)
        XCTAssertTrue(unpacked.header.flags.contains(.h264Keyframe))
        XCTAssertEqual(unpacked.payload, idr.annexBData)

        // Frames 2..10: Steady-state delta P-frames benchmark
        var deltaTimesMs: [Double] = []
        var lastDeltaBytes = 0
        for _ in 0..<8 {
            let delta = try XCTUnwrap(vtEncoder.encode(
                pixelBuffer: pixelBuffer,
                maxLongEdge: 1920,
                bitrateBps: 6_000_000,
                forceKeyframe: false
            ))
            XCTAssertFalse(delta.isKeyframe, "Steady-state frame should be delta P-frame")
            XCTAssertEqual(delta.annexBData.prefix(4), Data([0x00, 0x00, 0x00, 0x01]))
            deltaTimesMs.append(delta.encodeMs)
            lastDeltaBytes = delta.annexBData.count
        }

        let avgMs = deltaTimesMs.reduce(0, +) / Double(deltaTimesMs.count)
        let minMs = deltaTimesMs.min() ?? avgMs
        print(String(
            format: "[Benchmark] VideoToolbox H.264 (%@ hw=%@ %dx%d): idr=%.1fms (%d B), delta avg=%.2fms min=%.2fms (%d B)",
            idr.codec.statsCodecName,
            idr.isHardwareAccelerated ? "true" : "false",
            idr.width,
            idr.height,
            idr.encodeMs,
            idr.annexBData.count,
            avgMs,
            minMs,
            lastDeltaBytes
        ))
        XCTAssertLessThan(avgMs, 25.0, "Hardware VideoToolbox H.264 encode should be ultra-fast")
    }

    // MARK: - 12. Micro-Dirty Lossless Patch Framing, CGScrollPhase & Native Pairing URL Tests

    func testDirtyRectPatchCGScrollPhaseAndTailscaleServeHTTPS() async throws {
        let provider = MockCaptureProvider()
        _ = try await provider.start(target: ActiveTarget(type: .display, id: 1))
        let frame = try XCTUnwrap(provider.latestFrame())
        await provider.stop()

        // Micro-dirty lossless PNG union & 15% threshold
        let smallUnion = try XCTUnwrap(ImageIOFrameEncoder.unionMicroDirtyRect(
            [CGRect(x: 100, y: 100, width: 120, height: 80), CGRect(x: 180, y: 140, width: 100, height: 60)],
            displayW: 2400,
            displayH: 1500,
            maxAreaRatio: 0.15,
            padding: 0
        ))
        XCTAssertEqual(smallUnion, CGRect(x: 100, y: 100, width: 180, height: 100))

        // Huge dirty rect (>15% area) returns nil so server streams full Hardware HEVC instead
        XCTAssertNil(ImageIOFrameEncoder.unionMicroDirtyRect(
            [CGRect(x: 0, y: 0, width: 2200, height: 1400)],
            displayW: 2400,
            displayH: 1500
        ))

        let encoder = ImageIOFrameEncoder()
        let patchPacket = try XCTUnwrap(encoder.encodeLosslessDirtyRectPatch(frame: frame, frameId: 9, dirtyRect: smallUnion))
        let patchDecoded = try FrameCodec.unpack(patchPacket)
        XCTAssertEqual(patchDecoded.header.frameType, .dirtyRectPatch)
        XCTAssertEqual(patchDecoded.header.encoding, .png)
        XCTAssertEqual(patchDecoded.header.tileX, 100)
        XCTAssertEqual(patchDecoded.header.tileY, 100)
        XCTAssertEqual(patchDecoded.header.tileW, 180)
        XCTAssertEqual(patchDecoded.header.tileH, 100)

        // Apple CGScrollPhase & CGMomentumScrollPhase mapping + dry-run recording
        XCTAssertEqual(RemoteScrollPhase.began.cgRawValue, 1)
        XCTAssertEqual(RemoteScrollPhase.changed.cgRawValue, 2)
        XCTAssertEqual(RemoteScrollPhase.ended.cgRawValue, 4)
        XCTAssertEqual(RemoteScrollPhase.mayBegin.cgRawValue, 128)
        XCTAssertEqual(RemoteMomentumScrollPhase.begin.cgRawValue, 1)
        XCTAssertEqual(RemoteMomentumScrollPhase.continue.cgRawValue, 2)
        XCTAssertEqual(RemoteMomentumScrollPhase.end.cgRawValue, 3)

        let injector = InputInjector(isDryRun: true)
        injector.scroll(dx: 0, dy: -42, nx: 0.5, ny: 0.5, phase: .changed, momentumPhase: .continue)
        if case let .scroll(_, dy, _, _, phase, momentum) = injector.recordedActions.first {
            XCTAssertEqual(dy, -42)
            XCTAssertEqual(phase, .changed)
            XCTAssertEqual(momentum, .continue)
        } else {
            XCTFail("Expected scroll action with Apple phases")
        }

        // Parse C2S clientHello & scroll phases
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"clientHello","capabilities":{"webcodecs":true,"decoupledCursor":true,"dirtyRects":true}}"#),
            .clientHello(ClientHelloCapabilities(webcodecs: true, h264Profiles: [], decoupledCursor: true, dirtyRects: true))
        )
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"scroll","x":0.5,"y":0.5,"dx":0,"dy":-18,"phase":"began","momentumPhase":"none"}"#),
            .scroll(x: 0.5, y: 0.5, dx: 0, dy: -18, phase: .began, momentumPhase: .none)
        )

        // Native `justremote://pair` preserves LAN + Tailscale + Bonjour query params cleanly
        let auth = AuthStore.ephemeral(token: "tok-native")
        let lanFirstPairing = try XCTUnwrap(auth.pairingURL(
            mode: .auto,
            port: 9876,
            lanIP: "192.168.1.42",
            tailscaleAddress: "100.88.12.34",
            bonjourOrigin: "http://Wujie-MBP.local:9876",
            hostName: "Wujie-MBP"
        ))
        XCTAssertEqual(lanFirstPairing.scheme, "justremote")
        XCTAssertEqual(lanFirstPairing.host, "pair")
        let lanFirstItems = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: lanFirstPairing, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )
        XCTAssertEqual(lanFirstItems["lan"], "http://192.168.1.42:9876")
        XCTAssertEqual(lanFirstItems["ts"], "http://100.88.12.34:9876")
        XCTAssertEqual(lanFirstItems["bonjour"], "http://Wujie-MBP.local:9876")

        // When LAN is nil, `justremote://pair` carries Tailscale cleanly
        let tsFallbackPairing = try XCTUnwrap(auth.pairingURL(
            mode: .auto,
            port: 9876,
            lanIP: nil,
            tailscaleAddress: "100.88.12.34",
            hostName: "Wujie-MBP"
        ))
        XCTAssertEqual(tsFallbackPairing.scheme, "justremote")
        XCTAssertEqual(tsFallbackPairing.host, "pair")
        let tsItems = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: tsFallbackPairing, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .map { ($0.name, $0.value ?? "") }
        )
        XCTAssertNil(tsItems["lan"])
        XCTAssertEqual(tsItems["ts"], "http://100.88.12.34:9876")
    }

    // MARK: - 13. Live Loopback Negotiation: WebCodecs H.264 + Decoupled Cursor + Dirty-Rect Fallback

    @MainActor
    func testLiveClientHelloH264DecoupledCursorAndDirtyRectNegotiation() async throws {
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: "apple-v1-tok")
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let port = engine.port
        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }

        // Client A: WebCodecs H.264 + Decoupled 120Hz Cursor + Apple Host Actions
        let wsA = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: port, token: "apple-v1-tok")

        var sawH264IDR = false
        var sawH264Delta = false
        var sawCrispPNG = false
        var sawCursorIBeam = false
        var ackedActions = Set<String>()
        let expectedActions: Set<String> = ["missionControl", "appExpose", "showDesktop", "launchpad", "zoomIn", "zoomOut", "requestKeyframe"]
        var sentHelloA = false

        let deadlineA = Date().addingTimeInterval(6.0)
        while Date() < deadlineA {
            let msg = try await wsA.receive()
            switch msg {
            case .string(let text):
                guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                      let type = obj["type"] as? String else { continue }
                if type == "hello" && !sentHelloA {
                    sentHelloA = true
                    try await wsA.send(.string(#"{"type":"clientHello","protocolVersion":1,"capabilities":{"webcodecs":true,"h264Profiles":["avc1.640032","avc1.640028"],"decoupledCursor":true,"dirtyRects":true}}"#))
                    try await wsA.send(.string(#"{"type":"mouseMove","x":0.45,"y":0.50}"#))
                    for actionName in expectedActions {
                        try await wsA.send(.string(#"{"type":"action","name":"\#(actionName)","params":{}}"#))
                    }
                } else if type == "cursor" {
                    if (obj["shape"] as? String) == "ibeam" {
                        sawCursorIBeam = true
                    }
                } else if type == "actionResult" {
                    if let name = obj["name"] as? String, (obj["ok"] as? Bool) == true {
                        ackedActions.insert(name)
                    }
                }
            case .data(let data):
                let decoded = try FrameCodec.unpack(data)
                try await wsA.send(.string(#"{"type":"ack","frameId":\#(decoded.header.frameId),"frameType":\#(decoded.header.frameType.rawValue)}"#))
                if decoded.header.frameType == .hardwareH264 {
                    XCTAssertEqual(decoded.header.encoding, .h264)
                    if decoded.header.flags.contains(.h264Keyframe) {
                        sawH264IDR = true
                    } else {
                        sawH264Delta = true
                    }
                } else if decoded.header.frameType == .viewportCrisp && decoded.header.encoding == .png {
                    sawCrispPNG = true
                }
            @unknown default:
                break
            }
            if sawH264IDR && sawH264Delta && sawCrispPNG && sawCursorIBeam && ackedActions == expectedActions {
                break
            }
        }
        wsA.cancel(with: .normalClosure, reason: nil)

        XCTAssertTrue(sawH264IDR, "Expected VideoToolbox H.264 IDR keyframe (frameType=3)")
        XCTAssertTrue(sawH264Delta, "Expected VideoToolbox H.264 delta P-frame (frameType=3)")
        XCTAssertTrue(sawCrispPNG, "Expected Retina PNG crisp overlay alongside H.264")
        XCTAssertTrue(sawCursorIBeam, "Expected decoupled cursor ibeam update over mock code area")
        XCTAssertEqual(ackedActions, expectedActions, "Expected all Apple trackpad gesture actions to succeed")
    }

    // MARK: - 14. Concurrent MockCaptureProvider Start / SelectTarget / Cursor / Stop Stress Test

    func testMockCaptureProviderConcurrentReconnectStress() async throws {
        let provider = MockCaptureProvider()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<12 {
                group.addTask {
                    let target: ActiveTarget = (i % 3 == 0)
                        ? ActiveTarget(type: .display, id: 1)
                        : (i % 3 == 1 ? ActiveTarget(type: .display, id: 2) : ActiveTarget(type: .window, id: 1001))
                    _ = try await provider.start(target: target)
                    provider.updateMockCursor(nx: Double(i) / 12.0, ny: 0.45)
                    await provider.setShowsCursor(i % 2 == 0)
                    provider.recordMockPrompt("并发压力测试 #\(i)")
                    _ = try await provider.selectTarget(target)
                    if i % 4 == 3 {
                        await provider.stop()
                    }
                }
            }
            try await group.waitForAll()
        }
        await provider.stop()
        XCTAssertNil(provider.latestFrame(), "Stopping capture MUST clear cached latestFrame so reconnects never flash stale frames")
    }

    // MARK: - 15. Zero-Cert CryptoKit E2EE Handshake, AES-256-GCM Tamper/Replay & Rate Limiter Tests

    func testE2EEHandshakeAESGCMTamperReplayAndRateLimiting() throws {
        let token = "campus-wifi-secret-token-2026"
        let serverHandshake = E2EESession.ServerHandshake()

        // Wrong token fails mutual proof verification
        let badClient = try E2EESession.beginClientHandshake(challenge: serverHandshake.challengeMessage, pairingToken: "wrong-token")
        XCTAssertThrowsError(try serverHandshake.complete(response: badClient.responseMessage, pairingToken: token))

        // Valid token derives matching directional AES-256-GCM keys + mutual serverProof
        let clientInit = try E2EESession.beginClientHandshake(challenge: serverHandshake.challengeMessage, pairingToken: token)
        let (serverSession, authOk) = try serverHandshake.complete(response: clientInit.responseMessage, pairingToken: token)
        XCTAssertEqual(authOk.cipher, "aes-256-gcm")
        try clientInit.verifyServerOk(authOk)
        let clientSession = clientInit.session

        // C2S & S2C encrypted round-trips
        let c2sMsg = Data(#"{"type":"promptInject","text":"帮我检查 Codex 的 Swift 并发"}"#.utf8)
        let c2sEnv = try clientSession.seal(opcode: .textJSON, plaintext: c2sMsg)
        XCTAssertGreaterThanOrEqual(c2sEnv.count, 25 + c2sMsg.count)
        let openedC2S = try serverSession.open(envelope: c2sEnv)
        XCTAssertEqual(openedC2S.opcode, .textJSON)
        XCTAssertEqual(openedC2S.plaintext, c2sMsg)

        // Replay of the exact same envelope MUST be rejected
        XCTAssertThrowsError(try serverSession.open(envelope: c2sEnv)) { err in
            XCTAssertEqual(err as? E2EEError, .replayDetected(received: 1, last: 1))
        }

        // S2C binary frame + 1-bit ciphertext / AAD / tag tamper MUST be rejected without advancing replay watermark
        let s2cPayload = Data(repeating: 0xAB, count: 4096)
        let s2cEnv = try serverSession.seal(opcode: .binaryJR, plaintext: s2cPayload)

        var tamperedCipher = s2cEnv
        tamperedCipher[12] ^= 0x01
        XCTAssertThrowsError(try clientSession.open(envelope: tamperedCipher)) { err in
            XCTAssertEqual(err as? E2EEError, .decryptionFailed)
        }

        var tamperedAAD = s2cEnv
        tamperedAAD[0] = E2EEInnerOpcode.textJSON.rawValue
        XCTAssertThrowsError(try clientSession.open(envelope: tamperedAAD)) { err in
            XCTAssertEqual(err as? E2EEError, .decryptionFailed)
        }

        var tamperedTag = s2cEnv
        tamperedTag[tamperedTag.count - 1] ^= 0x80
        XCTAssertThrowsError(try clientSession.open(envelope: tamperedTag)) { err in
            XCTAssertEqual(err as? E2EEError, .decryptionFailed)
        }

        // Authentic packet STILL opens cleanly after forged tamper attempts (watermark did not advance!)
        let openedS2C = try clientSession.open(envelope: s2cEnv)
        XCTAssertEqual(openedS2C.opcode, .binaryJR)
        XCTAssertEqual(openedS2C.plaintext, s2cPayload)

        // Per-IP sliding-window rate limiter (10 failures / 60s)
        let limiter = AuthRateLimiter(maxFailures: 10, windowSeconds: 60)
        let t0 = Date()
        for i in 1...9 {
            XCTAssertFalse(limiter.recordFailure(ip: "192.168.31.99", now: t0), "Attempt \(i) should not block yet")
            XCTAssertFalse(limiter.isBlocked(ip: "192.168.31.99", now: t0))
        }
        XCTAssertTrue(limiter.recordFailure(ip: "192.168.31.99", now: t0))
        XCTAssertTrue(limiter.isBlocked(ip: "192.168.31.99", now: t0))
        XCTAssertFalse(limiter.isBlocked(ip: "192.168.31.99", now: t0.addingTimeInterval(61)))
    }

    // MARK: - 16. Zero-Copy Apple Silicon Hardware HEVC (encoding = 5) Encode & Benchmark

    func testHardwareVideoToolboxHEVCEncodeAndBenchmark() async throws {
        let provider = MockCaptureProvider()
        _ = try await provider.start(target: ActiveTarget(type: .display, id: 1))
        let frame = try XCTUnwrap(provider.latestFrame())
        let pixelBuffer = try XCTUnwrap(frame.pixelBuffer)
        await provider.stop()

        let vtEncoder = HardwareVideoEncoder()
        defer { vtEncoder.reset() }

        let idr = try XCTUnwrap(vtEncoder.encode(
            pixelBuffer: pixelBuffer,
            preferredCodec: .hevc,
            maxLongEdge: 2400,
            bitrateBps: 10_000_000,
            forceKeyframe: true
        ))
        XCTAssertEqual(idr.codec, .hevc, "Apple Silicon should encode hardware HEVC cleanly")
        XCTAssertTrue(idr.isKeyframe)
        XCTAssertEqual(idr.annexBData.prefix(4), Data([0x00, 0x00, 0x00, 0x01]))

        // HEVC 2-byte NAL header: nalType = (nalu[0] >> 1) & 0x3F -> verify VPS(32), SPS(33), PPS(34), and IDR/CRA(19/20/21)
        let hevcNALTypes = Self.extractAnnexBNALTypes(from: idr.annexBData, isHEVC: true)
        XCTAssertTrue(hevcNALTypes.contains(32), "HEVC IDR must include inline VPS (32), got \(hevcNALTypes)")
        XCTAssertTrue(hevcNALTypes.contains(33), "HEVC IDR must include inline SPS (33), got \(hevcNALTypes)")
        XCTAssertTrue(hevcNALTypes.contains(34), "HEVC IDR must include inline PPS (34), got \(hevcNALTypes)")
        XCTAssertTrue(hevcNALTypes.contains(where: { $0 == 19 || $0 == 20 || $0 == 21 }), "HEVC IDR must include IDR/CRA slice, got \(hevcNALTypes)")

        let packed = ImageIOFrameEncoder.packVideoFrame(
            unit: idr,
            frameId: 1,
            displayW: frame.nativeWidth,
            displayH: frame.nativeHeight,
            timestampMs: frame.timestampMs
        )
        let unpacked = try FrameCodec.unpack(packed)
        XCTAssertEqual(unpacked.header.frameType, .hardwareH264)
        XCTAssertEqual(unpacked.header.encoding, .hevc)
        XCTAssertTrue(unpacked.header.flags.contains(.h264Keyframe))

        var deltaTimesMs: [Double] = []
        var lastDeltaBytes = 0
        for _ in 0..<8 {
            let delta = try XCTUnwrap(vtEncoder.encode(
                pixelBuffer: pixelBuffer,
                preferredCodec: .hevc,
                maxLongEdge: 2400,
                bitrateBps: 10_000_000,
                forceKeyframe: false
            ))
            XCTAssertEqual(delta.codec, .hevc)
            XCTAssertFalse(delta.isKeyframe)
            deltaTimesMs.append(delta.encodeMs)
            lastDeltaBytes = delta.annexBData.count
        }

        let avgMs = deltaTimesMs.reduce(0, +) / Double(deltaTimesMs.count)
        let minMs = deltaTimesMs.min() ?? avgMs
        print(String(
            format: "[Benchmark] VideoToolbox HEVC (%@ hw=%@ %dx%d): idr=%.1fms (%d B), delta avg=%.2fms min=%.2fms (%d B)",
            idr.codec.statsCodecName,
            idr.isHardwareAccelerated ? "true" : "false",
            idr.width,
            idr.height,
            idr.encodeMs,
            idr.annexBData.count,
            avgMs,
            minMs,
            lastDeltaBytes
        ))
        XCTAssertLessThan(avgMs, 25.0, "Hardware HEVC delta encode should stay fast")
    }

    @MainActor
    func testOnlyAuthenticatedClientCanTakeOverAndHostCanDisconnectIt() async throws {
        let token = "mock-takeover"
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: token)
        try await engine.start()
        defer { Task { @MainActor in await engine.stop() } }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 5
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let url = try XCTUnwrap(URL(string: "ws://127.0.0.1:\(engine.port)/ws?v=1.3"))

        func connect(_ pairingToken: String) async throws -> URLSessionWebSocketTask {
            let ws = session.webSocketTask(with: url)
            ws.maximumMessageSize = 16 * 1024 * 1024
            ws.resume()
            guard case let .string(text) = try await ws.receive() else { throw URLError(.badServerResponse) }
            let challenge = try JSONDecoder().decode(AuthChallengeMessage.self, from: Data(text.utf8))
            let client = try E2EESession.beginClientHandshake(challenge: challenge, pairingToken: pairingToken)
            try await ws.send(.string(String(decoding: try JSONEncoder().encode(client.responseMessage), as: UTF8.self)))
            guard pairingToken == token else { return ws }
            guard case let .string(ok) = try await ws.receive() else { throw URLError(.badServerResponse) }
            try client.verifyServerOk(JSONDecoder().decode(AuthOkMessage.self, from: Data(ok.utf8)))
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline, case let .data(packet) = try await ws.receive() {
                let (opcode, data) = try client.session.open(envelope: packet)
                if opcode == .textJSON, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   json["type"] as? String == "hello" { return ws }
            }
            throw URLError(.badServerResponse)
        }

        func expectClose(_ ws: URLSessionWebSocketTask, code: Int, reason: String) async {
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline, (try? await ws.receive()) != nil {}
            XCTAssertEqual(ws.closeCode.rawValue, code)
            XCTAssertEqual(ws.closeReason, Data(reason.utf8))
        }

        let first = try await connect(token)
        let firstID = try XCTUnwrap(engine.connectedClients.first?.id)
        let rejected = try await connect("wrong-token")
        await expectClose(rejected, code: 4001, reason: "Unauthorized")
        XCTAssertEqual(engine.connectedClients.map(\.id), [firstID])

        let second = try await connect(token)
        await expectClose(first, code: 1008, reason: "Replaced by another device")
        XCTAssertEqual(engine.connectedClients.count, 1)
        let secondID = try XCTUnwrap(engine.connectedClients.first?.id)
        XCTAssertNotEqual(secondID, firstID)
        XCTAssertFalse(engine.disconnectClient(id: firstID))
        XCTAssertTrue(engine.disconnectClient(id: secondID))
        await expectClose(second, code: 1008, reason: "Disconnected by host")
    }

    @MainActor
    func testWebSocketCloseCodesForAuthTimeoutWrongTokenAndReplay() async throws {
        let token = "test-close-codes"
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: token, authTimeoutSeconds: 0.5)
        try await engine.start()
        defer { Task { @MainActor in await engine.stop() } }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 5
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let url = try XCTUnwrap(URL(string: "ws://127.0.0.1:\(engine.port)/ws?v=1.3"))

        for expectedCode in [4008, 4001, 1002] {
            let ws = session.webSocketTask(with: url)
            ws.maximumMessageSize = 16 * 1024 * 1024
            ws.resume()
            defer { ws.cancel() }
            guard case let .string(text) = try await ws.receive() else { return XCTFail("Missing challenge") }
            if expectedCode != 4008 {
                let challenge = try JSONDecoder().decode(AuthChallengeMessage.self, from: Data(text.utf8))
                let client = try E2EESession.beginClientHandshake(
                    challenge: challenge, pairingToken: expectedCode == 4001 ? "wrong" : token
                )
                try await ws.send(.string(String(decoding: try JSONEncoder().encode(client.responseMessage), as: UTF8.self)))
                if expectedCode == 1002 {
                    guard case let .string(ok) = try await ws.receive() else { return XCTFail("Missing authOk") }
                    try client.verifyServerOk(JSONDecoder().decode(AuthOkMessage.self, from: Data(ok.utf8)))
                    let ping = try client.session.seal(opcode: .textJSON, plaintext: Data(#"{"type":"ping","ts":1}"#.utf8))
                    try await ws.send(.data(ping))
                    try await ws.send(.data(ping))
                }
            }
            // Drain any queued hello/pong frames before the close.
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                do { _ = try await ws.receive() }
                catch { break }
            }
            XCTAssertEqual(ws.closeCode.rawValue, expectedCode)
        }
    }

    // MARK: - 17. Live Loopback v1.3 Zero-Cert E2EE + Hardware HEVC + Decoupled Ping RTT + Rate Limit

    @MainActor
    func testLiveLoopbackE2EEv13HEVCStreamingAndDecoupledPingRTT() async throws {
        let token = "e2ee-v13-live-token"
        let injector = InputInjector(isDryRun: true)
        let engine = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: token,
            inputHandler: injector,
            rateLimiter: AuthRateLimiter(maxFailures: 3, windowSeconds: 60)
        )
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let port = engine.port
        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }

        // Connect with ZERO plaintext token in URL (`GET /ws?v=1.3`)
        let ws = urlSession.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/ws?v=1.3&transport=lan")!)
        ws.maximumMessageSize = 16 * 1024 * 1024
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        // Step 1: Receive plaintext authChallenge
        guard case let .string(challengeStr) = try await ws.receive() else {
            return XCTFail("Expected plaintext authChallenge")
        }
        let challenge = try JSONDecoder().decode(AuthChallengeMessage.self, from: Data(challengeStr.utf8))
        XCTAssertEqual(challenge.type, "authChallenge")
        XCTAssertEqual(challenge.e2eeVersion, "1.3")

        // Step 2: Send plaintext authResponse
        let clientHS = try E2EESession.beginClientHandshake(challenge: challenge, pairingToken: token)
        let respStr = String(decoding: try JSONEncoder().encode(clientHS.responseMessage), as: UTF8.self)
        try await ws.send(.string(respStr))

        // Step 3: Receive plaintext authOk and verify mutual serverProof
        guard case let .string(okStr) = try await ws.receive() else {
            return XCTFail("Expected plaintext authOk")
        }
        let authOk = try JSONDecoder().decode(AuthOkMessage.self, from: Data(okStr.utf8))
        XCTAssertEqual(authOk.type, "authOk")
        XCTAssertEqual(authOk.cipher, "aes-256-gcm")
        try clientHS.verifyServerOk(authOk)
        let e2ee = clientHS.session

        // Helper to send encrypted JSON
        func sendEncryptedJSON(_ json: String) async throws {
            let env = try e2ee.seal(opcode: .textJSON, plaintext: Data(json.utf8))
            try await ws.send(.data(env))
        }

        var sawEncryptedHello = false
        var sawHEVCIDR = false
        var sawCrispPNG = false
        var sawPong = false
        var measuredPingRTTMs: Double = 999
        var pingSentAt: CFAbsoluteTime = 0
        let mixedPrompt = "帮我检查一下 Codex 里的 Swift bug\n顺便跑一次 test"

        let deadline = Date().addingTimeInterval(6.0)
        while Date() < deadline {
            let msg = try await ws.receive()
            guard case let .data(envData) = msg else {
                XCTFail("Post-auth v1.3 traffic must ALWAYS be encrypted binary envelopes")
                break
            }
            let (op, plain) = try e2ee.open(envelope: envData)
            switch op {
            case .textJSON:
                guard let obj = try? JSONSerialization.jsonObject(with: plain) as? [String: Any],
                      let type = obj["type"] as? String else { continue }
                if type == "hello" && !sawEncryptedHello {
                    sawEncryptedHello = true
                    XCTAssertEqual(engine.connectedClients.first?.isEncrypted, true)
                    try await sendEncryptedJSON(#"{"type":"clientHello","protocolVersion":1,"capabilities":{"webcodecs":true,"hevc":true,"decoupledCursor":true,"dirtyRects":true}}"#)
                    try await sendEncryptedJSON(#"{"type":"requestCrisp"}"#)
                    pingSentAt = CFAbsoluteTimeGetCurrent()
                    try await sendEncryptedJSON(#"{"type":"ping","ts":999001}"#)
                    let promptJSON = try JSONSerialization.data(withJSONObject: ["type": "promptInject", "text": mixedPrompt, "submit": true])
                    try await sendEncryptedJSON(String(decoding: promptJSON, as: UTF8.self))
                } else if type == "pong" && (obj["ts"] as? Int64) == 999001 {
                    measuredPingRTTMs = (CFAbsoluteTimeGetCurrent() - pingSentAt) * 1000.0
                    sawPong = true
                }
            case .binaryJR:
                let decoded = try FrameCodec.unpack(plain)
                try await sendEncryptedJSON(#"{"type":"ack","frameId":\#(decoded.header.frameId),"frameType":\#(decoded.header.frameType.rawValue)}"#)
                if decoded.header.frameType == .hardwareH264 && decoded.header.encoding == .hevc && decoded.header.flags.contains(.h264Keyframe) {
                    sawHEVCIDR = true
                } else if decoded.header.frameType == .viewportCrisp && decoded.header.encoding == .png {
                    sawCrispPNG = true
                }
            }
            if sawEncryptedHello && sawHEVCIDR && sawCrispPNG && sawPong {
                break
            }
        }

        XCTAssertTrue(sawEncryptedHello, "Expected encrypted hello over AES-256-GCM")
        XCTAssertTrue(sawHEVCIDR, "Expected encrypted Hardware HEVC IDR frame (encoding=5)")
        XCTAssertTrue(sawCrispPNG, "Expected encrypted Retina PNG crisp tile on dedicated crispQueue")
        XCTAssertTrue(sawPong, "Expected encrypted pong")
        XCTAssertLessThan(measuredPingRTTMs, 100.0, "Decoupled crispQueue should keep loopback ping RTT low (got \(measuredPingRTTMs)ms)")
        XCTAssertTrue(injector.recordedActions.contains(.promptInject(text: mixedPrompt, submit: true)), "Mixed CN+EN+newline prompt must arrive intact without truncation")

        // A single subscription keeps the app picker current. Activation must leave capture alone.
        let target = engine.activeTarget
        func nextApps() async throws -> [SwitchableApp] {
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline, case let .data(packet) = try await ws.receive() {
                let (op, data) = try e2ee.open(envelope: packet)
                guard op == .textJSON, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      json["type"] as? String == "appsUpdate" else { continue }
                return try JSONDecoder().decode(AppsUpdateMessage.self, from: data).apps
            }
            throw URLError(.timedOut)
        }
        try await sendEncryptedJSON(#"{"type":"action","name":"watchApps"}"#)
        let initial = try await nextApps()
        XCTAssertEqual(initial.map(\.id), [1002, 1003])
        try await sendEncryptedJSON(#"{"type":"action","name":"activateApp","params":{"id":"1003"}}"#)
        let next = try await nextApps()
        XCTAssertEqual(next.map(\.id), [1001, 1002])
        XCTAssertNil(next.last?.icon, "Do not resend a cached icon")
        XCTAssertEqual(engine.activeTarget, target)

        // Verify per-IP v1.3 E2EE auth rate limiting returns 4029 on 3rd bad proof and HTTP 429 on 4th attempt
        for attempt in 1...3 {
            let badWS = urlSession.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/ws?v=1.3")!)
            badWS.resume()
            if case let .string(chText) = try await badWS.receive(),
               let ch = try? JSONDecoder().decode(AuthChallengeMessage.self, from: Data(chText.utf8)),
               let badHS = try? E2EESession.beginClientHandshake(challenge: ch, pairingToken: "wrong-token"),
               let badResp = try? JSONEncoder().encode(badHS.responseMessage) {
                try await badWS.send(.string(String(decoding: badResp, as: UTF8.self)))
                _ = try? await badWS.receive()
            }
            let expectedCode = (attempt == 3) ? 4029 : 4001
            XCTAssertEqual(badWS.closeCode.rawValue, expectedCode, "Attempt \(attempt) should close with \(expectedCode)")
            badWS.cancel()
        }
        let (_, r4) = try await urlSession.data(from: URL(string: "http://127.0.0.1:\(port)/ws?v=1.3")!)
        XCTAssertEqual((r4 as? HTTPURLResponse)?.statusCode, 429)
    }

    // MARK: - 18. Adaptive Virtual Display Clamping, Lifecycle & Live HEVC -> H.264 Fallback Renegotiation

    @MainActor
    func testAdaptiveVirtualDisplayLifecycleAndHEVCToH264FallbackRenegotiation() async throws {
        // Logical dimension clamping preserves aspect ratio & even 2-pixel alignment
        let duoLandscape = VirtualDisplayManager.clampLogicalSize(width: 1335, height: 939)
        XCTAssertEqual(duoLandscape.width % 2, 0)
        XCTAssertEqual(duoLandscape.height % 2, 0)
        XCTAssertEqual(duoLandscape.width, 1334)
        XCTAssertEqual(duoLandscape.height, 938)

        let tinyClamped = VirtualDisplayManager.clampLogicalSize(width: 320, height: 480)
        XCTAssertEqual(tinyClamped.width, 380)
        XCTAssertEqual(tinyClamped.height, 570)

        let hugeClamped = VirtualDisplayManager.clampLogicalSize(width: 3840, height: 2160)
        XCTAssertEqual(hugeClamped.width, 1920)
        XCTAssertEqual(hugeClamped.height, 1080)

        // Verify all Apple form-factor aspect ratios stay exact & even-aligned inside [380, 1920]:
        // iPhone Duo half-fold top half (~2.15:1)
        let duoHalfFold = VirtualDisplayManager.clampLogicalSize(width: 1336, height: 620)
        XCTAssertEqual(duoHalfFold.height, 620)
        XCTAssertEqual(duoHalfFold.width % 2, 0)
        XCTAssertEqual(Double(duoHalfFold.width) / Double(duoHalfFold.height), 1336.0 / 620.0, accuracy: 0.01)

        // iPhone 18 Pro slab landscape (19.5:9) & portrait (9:19.5) fit 1:1 native logical points inside [380, 1920]
        let slabLandscape = VirtualDisplayManager.clampLogicalSize(width: 874, height: 402)
        XCTAssertEqual(slabLandscape.height, 402)
        XCTAssertEqual(Double(slabLandscape.width) / Double(slabLandscape.height), 874.0 / 402.0, accuracy: 0.01)

        let slabPortrait = VirtualDisplayManager.clampLogicalSize(width: 402, height: 874)
        XCTAssertEqual(slabPortrait.width, 402)
        XCTAssertEqual(Double(slabPortrait.width) / Double(slabPortrait.height), 402.0 / 874.0, accuracy: 0.01)

        // Verify CGVirtualDisplay SPI class exists in CoreGraphics on this macOS host
        XCTAssertNotNil(NSClassFromString("CGVirtualDisplay"))

        // Live loopback test: enable virtual display, rotate/resize, renegotiate HEVC -> H.264, then disconnect auto-cleanup
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: "vd-fallback-tok")
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: engine.port, token: "vd-fallback-tok")

        var sentEnableVD = false
        var sentFallbackH264 = false
        var sawHEVC = false
        var sawH264FallbackIDR = false
        var sawVirtualDisplayTarget = false

        let deadline = Date().addingTimeInterval(6.0)
        while Date() < deadline {
            let msg = try await ws.receive()
            switch msg {
            case .string(let text):
                guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                      let type = obj["type"] as? String else { continue }
                if type == "hello" && !sentEnableVD {
                    sentEnableVD = true
                    try await ws.send(.string(#"{"type":"clientHello","capabilities":{"webcodecs":true,"hevc":true,"decoupledCursor":true}}"#))
                    try await ws.send(.string(#"{"type":"action","name":"setVirtualDisplay","params":{"enabled":true,"width":1335,"height":939}}"#))
                } else if type == "targetsUpdate" {
                    if let active = obj["activeTarget"] as? [String: Any],
                       (active["id"] as? Int) == Int(MockCaptureProvider.mockVirtualDisplayID) {
                        sawVirtualDisplayTarget = true
                    }
                }
            case .data(let data):
                let decoded = try FrameCodec.unpack(data)
                try await ws.send(.string(#"{"type":"ack","frameId":\#(decoded.header.frameId),"frameType":\#(decoded.header.frameType.rawValue)}"#))
                if decoded.header.frameType == .hardwareH264 && decoded.header.encoding == .hevc {
                    sawHEVC = true
                    if !sentFallbackH264 {
                        sentFallbackH264 = true
                        // Simulate iOS device falling back from HEVC -> H.264 on live session!
                        try await ws.send(.string(#"{"type":"clientHello","capabilities":{"webcodecs":true,"hevc":false,"decoupledCursor":true}}"#))
                    }
                } else if decoded.header.frameType == .hardwareH264 && decoded.header.encoding == .h264 && decoded.header.flags.contains(.h264Keyframe) {
                    sawH264FallbackIDR = true
                }
            @unknown default:
                break
            }
            if sawVirtualDisplayTarget && sawHEVC && sawH264FallbackIDR {
                break
            }
        }

        XCTAssertTrue(sawVirtualDisplayTarget, "Expected activeTarget to switch to adaptive virtual display")
        XCTAssertTrue(engine.isVirtualDisplayActive)
        XCTAssertTrue(sawHEVC, "Expected initial Hardware HEVC stream")
        XCTAssertTrue(sawH264FallbackIDR, "Expected immediate Hardware H.264 IDR keyframe after dynamic HEVC -> H.264 fallback")

        // Disconnecting last client MUST automatically destroy virtual display!
        ws.cancel(with: .normalClosure, reason: nil)
        let cleanupDeadline = Date().addingTimeInterval(2.5)
        while engine.isVirtualDisplayActive && Date() < cleanupDeadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertFalse(engine.isVirtualDisplayActive, "Virtual display must auto-destroy on last-client disconnect")
    }

    // MARK: - 19. Protocol v1.4 AudioToolbox AAC-LC ADTS Encoder & Binary Frame Packing

    func testAudioEncoderADTS48kHzStereoAndFramePacking() throws {
        let encoder = AudioEncoder()
        let frameCount = 4096 // 4 AAC frames (4 * 1024)
        var pcm = [Float](repeating: 0, count: frameCount * 2)
        for i in 0..<frameCount {
            let t = Double(i) / 48_000.0
            pcm[i * 2] = Float(0.35 * sin(2.0 * Double.pi * 440.0 * t))
            pcm[i * 2 + 1] = Float(0.35 * sin(2.0 * Double.pi * 880.0 * t))
        }

        let packets = encoder.encodeInterleavedFloat32(pcm)
        XCTAssertGreaterThanOrEqual(packets.count, 2, "Expected >= 2 ADTS AAC-LC packets from 4096 stereo PCM frames")

        for (idx, adts) in packets.enumerated() {
            XCTAssertGreaterThan(adts.count, 7)
            let b = [UInt8](adts)
            // ADTS syncword 0xFFF + MPEG-4 + no CRC => 0xFF 0xF1
            XCTAssertEqual(b[0], 0xFF)
            XCTAssertEqual(b[1], 0xF1)
            // Profile AAC-LC (01) + 48kHz index (0011) => top 6 bits = 010011 = 0x4C
            XCTAssertEqual(b[2] & 0xFC, 0x4C)
            // 13-bit ADTS frame length across bytes 3..5 must equal packet.count
            let declaredLen = ((Int(b[3] & 0x03)) << 11) | (Int(b[4]) << 3) | (Int(b[5] >> 5))
            XCTAssertEqual(declaredLen, adts.count, "ADTS header length must match encoded packet size")

            // Pack & unpack into 32-byte JR wire frame (`frameType = 5`, `encoding = 6`)
            let jr = AudioEncoder.packAudioFrame(adtsData: adts, frameId: UInt32(idx + 1))
            let unpacked = try FrameCodec.unpack(jr)
            XCTAssertEqual(unpacked.header.frameType, .audioFrame)
            XCTAssertEqual(unpacked.header.encoding, .aacADTS)
            XCTAssertEqual(unpacked.header.displayW, 48_000)
            XCTAssertEqual(unpacked.header.displayH, 2)
            XCTAssertEqual(unpacked.header.tileW, 0)
            XCTAssertEqual(unpacked.header.tileH, 0)
            XCTAssertEqual(unpacked.payload, adts)
        }

        // Dry-run MacAudioMuter never touches real Mac speaker hardware
        let muter = MacAudioMuter(isDryRun: true)
        XCTAssertFalse(muter.isMutedByEngine)
        XCTAssertEqual(muter.muteIfNeeded(), .dryRun)
        XCTAssertEqual(muter.muteIfNeeded(), .alreadyMuted)
        XCTAssertTrue(muter.isMutedByEngine)
        muter.restoreIfNeeded()
        XCTAssertFalse(muter.isMutedByEngine)
    }

    private final class FakeAudioOutputBackend: MacAudioOutputBackend, @unchecked Sendable {
        struct Device {
            var id: AudioDeviceID
            var uid: String
            var transport: String
            var isBuiltIn: Bool
            var isHidden: Bool = false
            var hasOutputChannels: Bool = true
            var muteValues: [AudioObjectPropertyElement: UInt32] = [:]
            var muteSettable: Set<AudioObjectPropertyElement> = []
            var volumeValues: [AudioObjectPropertyElement: Float32] = [:]
            var volumeSettable: Set<AudioObjectPropertyElement> = []
        }

        private let lock = NSLock()
        var devices: [Device]
        var defaultOutID: AudioDeviceID?
        var defaultSysOutID: AudioDeviceID?
        var operations: [String] = []
        var observer: (@Sendable () -> Void)?
        var observerCancelCount = 0

        init(devices: [Device], defaultOutID: AudioDeviceID?, defaultSysOutID: AudioDeviceID?) {
            self.devices = devices
            self.defaultOutID = defaultOutID
            self.defaultSysOutID = defaultSysOutID
        }

        func startObservingDefaultOutputChanges(_ handler: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
            lock.withLock { observer = handler }
            return { [weak self] in
                self?.lock.withLock {
                    self?.observer = nil
                    self?.observerCancelCount += 1
                }
            }
        }

        func simulateExternalSwitch(defaultOut: AudioDeviceID, defaultSysOut: AudioDeviceID? = nil) {
            let handler: (@Sendable () -> Void)? = lock.withLock {
                defaultOutID = defaultOut
                if let defaultSysOut { defaultSysOutID = defaultSysOut }
                return observer
            }
            handler?()
        }

        func defaultOutputDeviceID() -> AudioDeviceID? { lock.withLock { defaultOutID } }
        func defaultSystemOutputDeviceID() -> AudioDeviceID? { lock.withLock { defaultSysOutID } }

        func setDefaultOutputDevice(id: AudioDeviceID) -> Bool {
            lock.withLock {
                guard devices.contains(where: { $0.id == id }) else { return false }
                defaultOutID = id
                operations.append("setDefaultOut(\(id))")
                return true
            }
        }

        func setDefaultSystemOutputDevice(id: AudioDeviceID) -> Bool {
            lock.withLock {
                guard devices.contains(where: { $0.id == id }) else { return false }
                defaultSysOutID = id
                operations.append("setDefaultSysOut(\(id))")
                return true
            }
        }

        func outputDevices() -> [AudioOutputDeviceDescriptor] {
            lock.withLock {
                devices.map {
                    AudioOutputDeviceDescriptor(
                        id: $0.id, uid: $0.uid, transport: $0.transport,
                        isBuiltIn: $0.isBuiltIn, isHidden: $0.isHidden, hasOutputChannels: $0.hasOutputChannels
                    )
                }
            }
        }

        func deviceUID(for id: AudioDeviceID) -> String? { lock.withLock { devices.first { $0.id == id }?.uid } }
        func deviceID(forUID uid: String) -> AudioDeviceID? { lock.withLock { devices.first { $0.uid == uid }?.id } }
        func transportLabel(for id: AudioDeviceID) -> String { lock.withLock { devices.first { $0.id == id }?.transport ?? "unknown" } }

        func isMuteSettable(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
            lock.withLock { devices.first { $0.id == deviceID }?.muteSettable.contains(element) ?? false }
        }
        func getMute(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> UInt32? {
            lock.withLock { devices.first { $0.id == deviceID }?.muteValues[element] }
        }
        func setMute(deviceID: AudioDeviceID, element: AudioObjectPropertyElement, value: UInt32) -> Bool {
            lock.withLock {
                guard let i = devices.firstIndex(where: { $0.id == deviceID }), devices[i].muteSettable.contains(element) else { return false }
                devices[i].muteValues[element] = value
                operations.append("setMute(\(deviceID),\(element),\(value))")
                return true
            }
        }

        func isVolumeSettable(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
            lock.withLock { devices.first { $0.id == deviceID }?.volumeSettable.contains(element) ?? false }
        }
        func getVolume(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Float32? {
            lock.withLock { devices.first { $0.id == deviceID }?.volumeValues[element] }
        }
        func setVolume(deviceID: AudioDeviceID, element: AudioObjectPropertyElement, value: Float32) -> Bool {
            lock.withLock {
                guard let i = devices.firstIndex(where: { $0.id == deviceID }), devices[i].volumeSettable.contains(element) else { return false }
                devices[i].volumeValues[element] = value
                operations.append("setVolume(\(deviceID),\(element),\(value))")
                return true
            }
        }
    }

    func testMacAudioMuterRedirectsUnmuteableExternalMonitorAndRestoresInZeroLeakOrder() {
        let monitor = FakeAudioOutputBackend.Device(
            id: 88, uid: "DELL-S2725QC-UID", transport: "displayPort", isBuiltIn: false
        )
        let micSink = FakeAudioOutputBackend.Device(
            id: 86, uid: CoreAudioVirtualMicBackend.sinkDeviceUID, transport: "virtual", isBuiltIn: false,
            isHidden: false, hasOutputChannels: true, muteValues: [0: 0], muteSettable: [0]
        )
        let usbDac = FakeAudioOutputBackend.Device(
            id: 92, uid: "USB-DAC-UID", transport: "usb", isBuiltIn: false,
            muteValues: [0: 0], muteSettable: [0]
        )
        let builtIn = FakeAudioOutputBackend.Device(
            id: 71, uid: "BuiltInSpeakerDevice", transport: "builtIn", isBuiltIn: true,
            muteValues: [0: 0], muteSettable: [0]
        )
        let backend = FakeAudioOutputBackend(
            devices: [monitor, micSink, usbDac, builtIn], defaultOutID: 88, defaultSysOutID: 88
        )
        let muter = MacAudioMuter(isDryRun: false, backend: backend)

        // Mute must pre-mute built-in speaker BEFORE switching default & system outputs away from DisplayPort monitor
        XCTAssertEqual(muter.muteIfNeeded(), .redirected(fromTransport: "displayPort", toTransport: "builtIn"))
        XCTAssertTrue(muter.isMutedByEngine)
        XCTAssertEqual(backend.defaultOutID, 71)
        XCTAssertEqual(backend.defaultSysOutID, 71)
        XCTAssertEqual(backend.getMute(deviceID: 71, element: 0), 1)
        XCTAssertEqual(backend.operations, ["setMute(71,0,1)", "setDefaultOut(71)", "setDefaultSysOut(71)"])

        // Second call while still redirected is a no-op
        XCTAssertEqual(muter.muteIfNeeded(), .alreadyMuted)

        // Simulate DisplayPort AudioDeviceID changing after display wake (UID stays stable)
        backend.devices[0].id = 188
        backend.operations.removeAll()

        // Restore must switch default outputs back to monitor FIRST, then unmute built-in speaker (zero leak)
        muter.restoreIfNeeded()
        XCTAssertFalse(muter.isMutedByEngine)
        XCTAssertEqual(backend.defaultOutID, 188)
        XCTAssertEqual(backend.defaultSysOutID, 188)
        XCTAssertEqual(backend.getMute(deviceID: 71, element: 0), 0)
        XCTAssertEqual(backend.operations, ["setDefaultOut(188)", "setDefaultSysOut(188)", "setMute(71,0,0)"])
    }

    func testMacAudioMuterPerChannelControlsMuteBothChannelsAndHandleDrift() {
        // Device with per-channel [1, 2] mute controls (verifies no || short-circuit skipping channel 2)
        let stereoDAC = FakeAudioOutputBackend.Device(
            id: 50, uid: "STEREO-DAC", transport: "usb", isBuiltIn: false,
            muteValues: [1: 0, 2: 0], muteSettable: [1, 2]
        )
        let monitor = FakeAudioOutputBackend.Device(
            id: 88, uid: "HDMI-MON", transport: "hdmi", isBuiltIn: false
        )
        let builtIn = FakeAudioOutputBackend.Device(
            id: 71, uid: "BuiltInSpeakerDevice", transport: "builtIn", isBuiltIn: true,
            volumeValues: [1: 0.4, 2: 0.6], volumeSettable: [1, 2]
        )
        let backend = FakeAudioOutputBackend(
            devices: [stereoDAC, monitor, builtIn], defaultOutID: 50, defaultSysOutID: 71
        )
        let muter = MacAudioMuter(isDryRun: false, backend: backend)

        XCTAssertEqual(muter.muteIfNeeded(), .direct(transport: "usb"))
        XCTAssertEqual(backend.getMute(deviceID: 50, element: 1), 1)
        XCTAssertEqual(backend.getMute(deviceID: 50, element: 2), 1)

        // Simulate OS switching default output to unmuteable HDMI monitor mid-session
        backend.defaultOutID = 88
        XCTAssertEqual(muter.muteIfNeeded(), .redirected(fromTransport: "hdmi", toTransport: "builtIn"))
        // Old stereo DAC must have been restored cleanly, and built-in volume zeroed on BOTH channels
        XCTAssertEqual(backend.getMute(deviceID: 50, element: 1), 0)
        XCTAssertEqual(backend.getMute(deviceID: 50, element: 2), 0)
        XCTAssertEqual(backend.defaultOutID, 71)
        XCTAssertEqual(backend.getVolume(deviceID: 71, element: 1), 0.0)
        XCTAssertEqual(backend.getVolume(deviceID: 71, element: 2), 0.0)

        // Restore must NOT overwrite defaultSysOutID (which was already 71, not 88)
        muter.restoreIfNeeded()
        XCTAssertEqual(backend.defaultOutID, 88)
        XCTAssertEqual(backend.defaultSysOutID, 71)
        XCTAssertEqual(backend.getVolume(deviceID: 71, element: 1), 0.4)
        XCTAssertEqual(backend.getVolume(deviceID: 71, element: 2), 0.6)

        // No muteable fallback available -> fails gracefully without muting
        let soloMonitorBackend = FakeAudioOutputBackend(devices: [monitor], defaultOutID: 88, defaultSysOutID: 88)
        let soloMuter = MacAudioMuter(isDryRun: false, backend: soloMonitorBackend)
        XCTAssertEqual(soloMuter.muteIfNeeded(), .unavailable(transport: "hdmi"))
        XCTAssertFalse(soloMuter.isMutedByEngine)
    }

    func testMacAudioMuterObserverReRedirectsMidSessionMonitorSwitchAndMigratesToAirPods() {
        let monitor = FakeAudioOutputBackend.Device(
            id: 88, uid: "DELL-S2725QC-UID", transport: "displayPort", isBuiltIn: false
        )
        let builtIn = FakeAudioOutputBackend.Device(
            id: 71, uid: "BuiltInSpeakerDevice", transport: "builtIn", isBuiltIn: true,
            muteValues: [0: 0], muteSettable: [0]
        )
        let airPods = FakeAudioOutputBackend.Device(
            id: 95, uid: "AIRPODS-UID", transport: "bluetooth", isBuiltIn: false,
            muteValues: [0: 0], muteSettable: [0]
        )
        let backend = FakeAudioOutputBackend(
            devices: [monitor, builtIn, airPods], defaultOutID: 88, defaultSysOutID: 88
        )
        let muter = MacAudioMuter(isDryRun: false, backend: backend)

        // Initial mute redirects DELL monitor -> muted built-in speaker and installs observer
        XCTAssertEqual(muter.muteIfNeeded(), .redirected(fromTransport: "displayPort", toTransport: "builtIn"))
        XCTAssertNotNil(backend.observer)
        backend.operations.removeAll()

        // Mid-session user/OS switches default output to DELL monitor in Control Center ->
        // observer immediately snaps back to already-muted built-in speaker WITHOUT unmuting it
        backend.simulateExternalSwitch(defaultOut: 88, defaultSysOut: 88)
        XCTAssertEqual(backend.defaultOutID, 71)
        XCTAssertEqual(backend.defaultSysOutID, 71)
        XCTAssertEqual(backend.getMute(deviceID: 71, element: 0), 1)
        XCTAssertEqual(backend.operations, ["setDefaultOut(71)", "setDefaultSysOut(71)"])

        // Mid-session user plugs in AirPods (hardware-muteable) -> migrates mute to AirPods and restores built-in speaker
        backend.operations.removeAll()
        backend.simulateExternalSwitch(defaultOut: 95)
        XCTAssertEqual(backend.defaultOutID, 95)
        XCTAssertEqual(backend.getMute(deviceID: 95, element: 0), 1)
        XCTAssertEqual(backend.getMute(deviceID: 71, element: 0), 0)

        // Restore unregisters observer first, then unmutes AirPods without switching away
        muter.restoreIfNeeded()
        XCTAssertNil(backend.observer)
        XCTAssertEqual(backend.observerCancelCount, 1)
        XCTAssertEqual(backend.defaultOutID, 95)
        XCTAssertEqual(backend.getMute(deviceID: 95, element: 0), 0)
    }

    // MARK: - 20. Protocol v1.4 Privacy Curtain Input Filter (`JRMT` Tag & Fail-Safe Emergency Unlock)

    func testPrivacyInputFilterMagicTagAndEmergencyUnlock() {
        var filter = PrivacyInputFilter()
        let t0 = Date()

        // Remote JustRemote event stamped with 0x4A524D54 ("JRMT") MUST pass through
        XCTAssertEqual(
            filter.evaluate(
                eventType: .leftMouseDown,
                userData: PrivacyInputFilter.remoteEventMagicTag,
                keyCode: nil,
                flags: [],
                now: t0
            ),
            .passThrough
        )
        XCTAssertEqual(
            filter.evaluate(
                eventType: .keyDown,
                userData: PrivacyInputFilter.remoteEventMagicTag,
                keyCode: 53,
                flags: [.maskControl, .maskAlternate, .maskCommand],
                now: t0
            ),
            .passThrough
        )

        // Local software-synthesized CGEvents (e.g. Typeless Cmd+V, Skydive automation: sourceUnixPID > 0) MUST pass through
        XCTAssertEqual(
            filter.evaluate(eventType: .keyDown, userData: 0, keyCode: UInt16(kVK_ANSI_V), flags: [.maskCommand], sourceUnixPID: 4321, now: t0),
            .passThrough
        )

        // Untagged local physical mouse/keyboard input (sourceUnixPID == 0) MUST be suppressed
        XCTAssertEqual(
            filter.evaluate(eventType: .leftMouseDown, userData: 0, keyCode: nil, flags: [], sourceUnixPID: 0, now: t0),
            .suppress
        )
        XCTAssertEqual(
            filter.evaluate(eventType: .keyDown, userData: 0, keyCode: 0, flags: [], sourceUnixPID: 0, now: t0),
            .suppress
        )

        // Local physical ⌃⌥⌘Esc MUST trigger immediate emergency unlock
        XCTAssertEqual(
            filter.evaluate(
                eventType: .keyDown,
                userData: 0,
                keyCode: 53,
                flags: [.maskControl, .maskAlternate, .maskCommand],
                now: t0
            ),
            .emergencyUnlock
        )

        // Slow 5x Esc spread > 2.0s apart must NOT unlock
        var slowFilter = PrivacyInputFilter()
        for i in 0..<5 {
            let decision = slowFilter.evaluate(
                eventType: .keyDown,
                userData: 0,
                keyCode: 53,
                flags: [],
                now: t0.addingTimeInterval(Double(i) * 0.65)
            )
            XCTAssertEqual(decision, .suppress, "Slow Esc #\(i + 1) outside 2s window must not unlock")
        }

        // Rapid 5x Esc within 2.0s MUST trigger emergency unlock on the 5th press
        var rapidFilter = PrivacyInputFilter()
        for i in 0..<4 {
            let decision = rapidFilter.evaluate(
                eventType: .keyDown,
                userData: 0,
                keyCode: 53,
                flags: [],
                now: t0.addingTimeInterval(Double(i) * 0.25)
            )
            XCTAssertEqual(decision, .suppress, "Esc #\(i + 1) should not unlock yet")
        }
        XCTAssertEqual(
            rapidFilter.evaluate(
                eventType: .keyDown,
                userData: 0,
                keyCode: 53,
                flags: [],
                now: t0.addingTimeInterval(1.0)
            ),
            .emergencyUnlock
        )
    }

    // MARK: - 21. Protocol v1.4 Live setAudio + setPrivacyMode Fail-Safe Cleanup & Zero Stale Frame on Reconnect

    @MainActor
    func testLiveAudioPrivacyActionsAutoCleanupAndZeroStaleFrameOnReconnect() async throws {
        let mockProvider = MockCaptureProvider()
        let injector = InputInjector(isDryRun: true)
        let engine = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: "v14-live-tok",
            captureSource: mockProvider,
            inputHandler: injector
        )
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }

        // Session 1: verify default OFF, toggle setAudio + setPrivacyMode ON, then disconnect
        let ws1 = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: engine.port, token: "v14-live-tok")

        var sentV14Actions = false
        var sawAudioOnAck = false
        var sawPrivacyOnAck = false

        let deadline1 = Date().addingTimeInterval(5.0)
        while Date() < deadline1 {
            let msg = try await ws1.receive()
            if case .string(let text) = msg,
               let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
               let type = obj["type"] as? String {
                if type == "hello" && !sentV14Actions {
                    sentV14Actions = true
                    XCTAssertEqual(obj["audioEnabled"] as? Bool, false)
                    XCTAssertEqual(obj["privacyModeEnabled"] as? Bool, false)
                    let caps = obj["capabilities"] as? [String: Any]
                    let features = caps?["features"] as? [String] ?? []
                    let codecs = caps?["codecs"] as? [String] ?? []
                    XCTAssertTrue(features.contains("systemAudio"))
                    XCTAssertTrue(features.contains("privacyMode"))
                    XCTAssertTrue(codecs.contains("aac-adts"))

                    try await ws1.send(.string(#"{"type":"action","name":"setAudio","params":{"enabled":true,"muteMac":true}}"#))
                    try await ws1.send(.string(#"{"type":"action","name":"setPrivacyMode","params":{"enabled":true}}"#))
                } else if type == "actionResult" {
                    let name = obj["name"] as? String
                    let ok = obj["ok"] as? Bool
                    if name == "setAudio" && ok == true && (obj["audioEnabled"] as? Bool) == true {
                        sawAudioOnAck = true
                    } else if name == "setPrivacyMode" && ok == true && (obj["privacyModeEnabled"] as? Bool) == true {
                        sawPrivacyOnAck = true
                    }
                }
            }
            if sawAudioOnAck && sawPrivacyOnAck {
                break
            }
        }

        XCTAssertTrue(sawAudioOnAck, "Expected setAudio actionResult with audioEnabled=true")
        XCTAssertTrue(sawPrivacyOnAck, "Expected setPrivacyMode actionResult with privacyModeEnabled=true")
        XCTAssertTrue(engine.isAudioEnabled)
        XCTAssertTrue(engine.isPrivacyModeEnabled)

        // Disconnect last client -> TRIPLE FAIL-SAFE MUST disable both Audio & Privacy Mode AND clear latestFrame!
        ws1.cancel(with: .normalClosure, reason: nil)
        let cleanupDeadline = Date().addingTimeInterval(3.0)
        while (!engine.connectedClients.isEmpty || engine.isAudioEnabled || engine.isPrivacyModeEnabled || mockProvider.latestFrame() != nil) && Date() < cleanupDeadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(engine.connectedClients.isEmpty)
        XCTAssertFalse(engine.isAudioEnabled, "Audio forwarding must auto-disable on disconnect")
        XCTAssertFalse(engine.isPrivacyModeEnabled, "Privacy Mode curtain must auto-teardown on disconnect")
        XCTAssertNil(mockProvider.latestFrame(), "Cached frame must be cleared after captureSource.stop()")

        // Session 2: reconnect and verify clean fresh hello + live frame
        let ws2 = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: engine.port, token: "v14-live-tok")
        defer { ws2.cancel(with: .normalClosure, reason: nil) }

        var sawFreshHello = false
        var sawFreshFrame = false
        let deadline2 = Date().addingTimeInterval(4.0)
        while Date() < deadline2 {
            let msg = try await ws2.receive()
            switch msg {
            case .string(let text):
                if let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                   (obj["type"] as? String) == "hello" {
                    XCTAssertEqual(obj["audioEnabled"] as? Bool, false)
                    XCTAssertEqual(obj["privacyModeEnabled"] as? Bool, false)
                    sawFreshHello = true
                }
            case .data(let data):
                let decoded = try FrameCodec.unpack(data)
                if decoded.header.frameType == .hardwareH264 || decoded.header.frameType == .viewportCrisp {
                    sawFreshFrame = true
                }
            @unknown default:
                break
            }
            if sawFreshHello && sawFreshFrame {
                break
            }
        }
        XCTAssertTrue(sawFreshHello, "Expected fresh hello on reconnect")
        XCTAssertTrue(sawFreshFrame, "Expected fresh live frame on reconnect")
    }

    // MARK: - 22. CoreDockShowDesktop IPC & Zero-Blur Micro-Dirty Lossless PNG (<=15%) vs Full HEVC (>15%)

    @MainActor
    func testCoreDockNotificationAndMicroDirtyLosslessPNGVsHEVCSelection() async throws {
        // 1) Verify direct in-process CoreDockSendNotification IPC resolves and succeeds on macOS
        // using a harmless no-op notification string (never disrupts screen).
        XCTAssertTrue(
            RemoteEngine.sendCoreDockNotification("com.justremote.noop"),
            "Expected direct CoreDockSendNotification Mach IPC to succeed on macOS"
        )

        // 2) Verify unionMicroDirtyRect threshold (<=15% accepted with 2px padding; >15% returns nil)
        let smallRects = [CGRect(x: 200, y: 300, width: 180, height: 60)]
        let micro = try XCTUnwrap(ImageIOFrameEncoder.unionMicroDirtyRect(
            smallRects,
            displayW: 2400,
            displayH: 1500,
            maxAreaRatio: 0.15,
            padding: 2.0
        ))
        XCTAssertEqual(micro, CGRect(x: 198, y: 298, width: 184, height: 64))

        // Large rect (> 15% of 2400x1500 = 540,000 px) must return nil -> triggers Hardware HEVC!
        let largeRects = [CGRect(x: 0, y: 0, width: 1200, height: 600)] // 20%
        XCTAssertNil(ImageIOFrameEncoder.unionMicroDirtyRect(
            largeRects,
            displayW: 2400,
            displayH: 1500,
            maxAreaRatio: 0.15,
            padding: 2.0
        ))

        // 3) Verify direct CVPixelBuffer fast crop -> lossless PNG patch (`frameType = 4, encoding = 2`)
        let provider = MockCaptureProvider()
        _ = try await provider.start(target: ActiveTarget(type: .display, id: 1))
        let sampleFrame = try XCTUnwrap(provider.latestFrame())
        await provider.stop()

        let encoder = ImageIOFrameEncoder()
        let t0 = CFAbsoluteTimeGetCurrent()
        let patchPacket = try XCTUnwrap(encoder.encodeLosslessDirtyRectPatch(
            frame: sampleFrame,
            frameId: 77,
            dirtyRect: micro,
            maxBytes: 220_000
        ))
        let patchMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let decodedPatch = try FrameCodec.unpack(patchPacket)
        XCTAssertEqual(decodedPatch.header.frameType, .dirtyRectPatch)
        XCTAssertEqual(decodedPatch.header.encoding, .png)
        XCTAssertEqual(decodedPatch.payload.prefix(8), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        XCTAssertEqual(decodedPatch.header.tileX, 198)
        XCTAssertEqual(decodedPatch.header.tileY, 298)
        XCTAssertEqual(decodedPatch.header.tileW, 184)
        XCTAssertEqual(decodedPatch.header.tileH, 64)
        print(String(format: "[Benchmark] Micro-dirty lossless PNG patch (184x64): %.2fms (%d B)", patchMs, decodedPatch.payload.count))
        XCTAssertLessThan(patchMs, 40.0)

        // 4) Live loopback verification:
        //    After initial HEVC IDR + Crisp PNG settle, small hover (<=15% dirty) MUST emit lossless PNG
        //    dirtyRectPatch WITHOUT dropping to lossy HEVC; full-screen change (>15%) MUST resume HEVC!
        let mock = MockCaptureProvider()
        let engine = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: "zero-blur-tok",
            captureSource: mock,
            inputHandler: InputInjector(isDryRun: true)
        )
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: engine.port, token: "zero-blur-tok")
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        var sentHello = false
        var sawInitialHEVC = false
        var sawInitialCrisp = false
        var sentMicroHover = false
        var sawMicroLosslessPNGPatch = false
        var sawLossyHEVCDuringMicroHover = false
        var sentFullScreenChange = false
        var sawPostMotionHEVC = false

        let deadline = Date().addingTimeInterval(6.0)
        while Date() < deadline {
            let msg = try await ws.receive()
            switch msg {
            case .string(let text):
                if let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                   (obj["type"] as? String) == "hello",
                   !sentHello {
                    sentHello = true
                    try await ws.send(.string(#"{"type":"clientHello","capabilities":{"webcodecs":true,"hevc":true,"decoupledCursor":true,"dirtyRects":true}}"#))
                }
            case .data(let data):
                let decoded = try FrameCodec.unpack(data)
                try await ws.send(.string(#"{"type":"ack","frameId":\#(decoded.header.frameId),"frameType":\#(decoded.header.frameType.rawValue)}"#))

                if decoded.header.frameType == .hardwareH264 && decoded.header.encoding == .hevc {
                    if !sawInitialHEVC {
                        sawInitialHEVC = true
                    } else if sentFullScreenChange {
                        sawPostMotionHEVC = true
                    } else if sentMicroHover && !sawMicroLosslessPNGPatch {
                        sawLossyHEVCDuringMicroHover = true
                    }
                } else if decoded.header.frameType == .viewportCrisp && decoded.header.encoding == .png {
                    sawInitialCrisp = true
                    if sawInitialHEVC && !sentMicroHover {
                        sentMicroHover = true
                        // Trigger micro-dirty update (status strip <= 5% area)
                        try await ws.send(.string(#"{"type":"mouseMove","x":0.42,"y":0.44}"#))
                    }
                } else if decoded.header.frameType == .dirtyRectPatch && decoded.header.encoding == .png {
                    XCTAssertEqual(decoded.payload.prefix(8), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
                    if sentMicroHover && !sawMicroLosslessPNGPatch {
                        sawMicroLosslessPNGPatch = true
                        sentFullScreenChange = true
                        // Let the ack above clear server in-flight backpressure before triggering the single full-dirty frame.
                        try await Task.sleep(nanoseconds: 25_000_000)
                        try await ws.send(.string(#"{"type":"promptInject","text":"触发全屏刷新验证HEVC切换","submit":false}"#))
                    }
                }
            @unknown default:
                break
            }

            if sawInitialHEVC && sawInitialCrisp && sawMicroLosslessPNGPatch && sawPostMotionHEVC {
                break
            }
        }

        XCTAssertTrue(sawInitialHEVC, "Expected initial Hardware HEVC IDR")
        XCTAssertTrue(sawInitialCrisp, "Expected initial full Retina PNG crisp screen")
        XCTAssertTrue(sawMicroLosslessPNGPatch, "Expected micro-dirty hover (<=15%) to emit lossless PNG patch (frameType=4, encoding=2)")
        XCTAssertFalse(sawLossyHEVCDuringMicroHover, "Micro-dirty hover must NEVER drop back to lossy HEVC video!")
        XCTAssertTrue(sawPostMotionHEVC, "Full-screen change (>15% dirty) must seamlessly resume Hardware HEVC")
    }

    // MARK: - 23. Zero-Race Typing: Single-ASCII Direct Keycode Fast Path & Serialized Clipboard Paste Burst

    @MainActor
    func testTypingASCIIFastPathAndSerializedClipboardPasteBurst() async throws {
        // 1) KeyCodeMapper.asciiKeyChord covers all printable US ANSI chars & rejects Chinese/emoji/control chars
        let aChord = try XCTUnwrap(KeyCodeMapper.asciiKeyChord(for: "a"))
        XCTAssertEqual(aChord.modifiers, [])
        let capAChord = try XCTUnwrap(KeyCodeMapper.asciiKeyChord(for: "A"))
        XCTAssertEqual(capAChord.keyCode, aChord.keyCode)
        XCTAssertEqual(capAChord.modifiers, [.shift])
        let bangChord = try XCTUnwrap(KeyCodeMapper.asciiKeyChord(for: "!"))
        XCTAssertEqual(bangChord.modifiers, [.shift])
        XCTAssertNotNil(KeyCodeMapper.asciiKeyChord(for: " "))
        XCTAssertNil(KeyCodeMapper.asciiKeyChord(for: "中"))
        XCTAssertNil(KeyCodeMapper.asciiKeyChord(for: "🚀"))
        XCTAssertNil(KeyCodeMapper.asciiKeyChord(for: "\n"))

        // 2) InputInjector fast path routes single printable ASCII (submit=false) directly to native CGEvent keyCombo (zero clipboard!)
        let injector = InputInjector(isDryRun: true)
        injector.injectPrompt(text: "a", submit: false)
        injector.injectPrompt(text: "A", submit: false)
        injector.injectPrompt(text: "!", submit: false)
        // submit=true or Chinese/multi-char routes through serialized clipboard paste
        injector.injectPrompt(text: "a", submit: true)
        injector.injectPrompt(text: "你好", submit: false)

        let actions = injector.recordedActions
        XCTAssertEqual(actions.count, 5)
        XCTAssertEqual(actions[0], .keyCombo(keyCode: aChord.keyCode, modifiers: []))
        XCTAssertEqual(actions[1], .keyCombo(keyCode: capAChord.keyCode, modifiers: [.shift]))
        XCTAssertEqual(actions[2], .keyCombo(keyCode: bangChord.keyCode, modifiers: [.shift]))
        XCTAssertEqual(actions[3], .promptInject(text: "a", submit: true))
        XCTAssertEqual(actions[4], .promptInject(text: "你好", submit: false))
    }

    // MARK: - 24. Real-Time `privacyState` Remote & Mac Local-Override Alert Broadcast

    @MainActor
    func testPrivacyStateRemoteAndLocalOverrideBroadcast() async throws {
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: "priv-sync-tok")
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: engine.port, token: "priv-sync-tok")
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        var sentEnablePrivacy = false
        var sawRemotePrivacyOn = false
        var triggeredLocalOverride = false
        var sawLocalOverrideOff = false

        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            let msg = try await ws.receive()
            if case .string(let text) = msg,
               let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
               let type = obj["type"] as? String {
                if type == "hello" && !sentEnablePrivacy {
                    sentEnablePrivacy = true
                    try await ws.send(.string(#"{"type":"action","name":"setPrivacyMode","params":{"enabled":true}}"#))
                } else if type == "privacyState" {
                    let enabled = obj["enabled"] as? Bool
                    let reason = obj["reason"] as? String
                    if enabled == true && reason == "remote" {
                        sawRemotePrivacyOn = true
                        if !triggeredLocalOverride {
                            triggeredLocalOverride = true
                            // Simulate someone pressing ⌃⌥⌘Esc or 5× Esc locally on Mac!
                            engine.triggerLocalPrivacyEmergencyUnlock()
                        }
                    } else if enabled == false && reason == "localOverride" {
                        sawLocalOverrideOff = true
                    }
                }
            }
            if sawRemotePrivacyOn && sawLocalOverrideOff {
                break
            }
        }

        XCTAssertTrue(sawRemotePrivacyOn, "Expected S2C privacyState {enabled:true, reason:\"remote\"}")
        XCTAssertTrue(sawLocalOverrideOff, "Expected S2C privacyState {enabled:false, reason:\"localOverride\"} on Mac local unlock")
        XCTAssertFalse(engine.isPrivacyModeEnabled)

        // Also verify host MenuBar 1-click `setPrivacyModeEnabled(false)` broadcasts localOverride
        await engine.setPrivacyModeEnabled(true, reason: "remote")
        XCTAssertTrue(engine.isPrivacyModeEnabled)
        await engine.setPrivacyModeEnabled(false)
        XCTAssertFalse(engine.isPrivacyModeEnabled)

        var sawMenuBarLocalOverride = false
        let deadline2 = Date().addingTimeInterval(3.0)
        while Date() < deadline2 {
            let msg = try await ws.receive()
            if case .string(let text) = msg,
               let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
               (obj["type"] as? String) == "privacyState",
               (obj["enabled"] as? Bool) == false,
               (obj["reason"] as? String) == "localOverride" {
                sawMenuBarLocalOverride = true
                break
            }
        }
        XCTAssertTrue(sawMenuBarLocalOverride, "Host MenuBar disable must broadcast privacyState {enabled:false, reason:\"localOverride\"}")

        // Verify localized OLED Privacy Curtain resolution (ZH + EN)
        XCTAssertTrue(PrivacyCurtainController.resolvedIsChinese(storedLanguage: "zh-Hans", preferredLanguages: ["en-US"]))
        XCTAssertFalse(PrivacyCurtainController.resolvedIsChinese(storedLanguage: "en", preferredLanguages: ["zh-Hans-CN"]))
        XCTAssertTrue(PrivacyCurtainController.resolvedIsChinese(storedLanguage: "system", preferredLanguages: ["zh-Hans-CN"]))
        XCTAssertFalse(PrivacyCurtainController.resolvedIsChinese(storedLanguage: "system", preferredLanguages: ["en-US"]))
    }

    // MARK: - 25. Direct `clipboardSet(paste: true)` & No Unsolicited Mac -> iPhone Sync

    @MainActor
    func testUniversalClipboardAutoSyncConcealedFilterAntiEchoAndDirectPaste() async throws {
        // 1) Control message parsing for `clipboardSet` (`paste: true` and default `paste: false`)
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"clipboardSet","text":"hello","paste":true}"#),
            .clipboardSet(text: "hello", paste: true)
        )
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"clipboardSet","text":"plain"}"#),
            .clipboardSet(text: "plain", paste: false)
        )

        // 3) Live loopback WebSocket test: explicit `clipboardSet(paste: true)` without unsolicited Mac -> iPhone clipboardSync push
        let injector = InputInjector(isDryRun: true)
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: "uclip-tok", inputHandler: injector)
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: engine.port, token: "uclip-tok")
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        var sentPaste = false
        var sawClipboardAck = false
        var sawUnsolicitedClipboardSync = false

        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            let msg = try await ws.receive()
            if case .string(let text) = msg,
               let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
               let type = obj["type"] as? String {
                if type == "hello" && !sentPaste {
                    sentPaste = true
                    try await ws.send(.string(#"{"type":"clipboardSet","text":"从iPhone直接粘贴到Mac","paste":true}"#))
                } else if type == "clipboardAck" && (obj["ok"] as? Bool) == true {
                    sawClipboardAck = true
                } else if type == "clipboardSync" {
                    sawUnsolicitedClipboardSync = true
                }
            }
            if sawClipboardAck {
                break
            }
        }

        XCTAssertTrue(sawClipboardAck, "Expected clipboardAck for clipboardSet(paste: true)")
        XCTAssertFalse(sawUnsolicitedClipboardSync, "Host must never push unsolicited clipboardSync text to iPhone")
        XCTAssertEqual(injector.mockClipboard, "从iPhone直接粘贴到Mac")
        let vKey = try XCTUnwrap(KeyCodeMapper.virtualKeyCode(for: "KeyV"))
        XCTAssertTrue(
            injector.recordedActions.contains(.keyCombo(keyCode: vKey, modifiers: [.command])),
            "Expected immediate Cmd+V paste for clipboardSet(paste: true)"
        )
    }

    // MARK: - 27. Picture-in-Picture (PiP) Live Video Stream Mode & Crisp Restore

    @MainActor
    func testPiPModeForcesIDRRoutesMicroDirtyToVideoAndRestoresCrispOnExit() async throws {
        let mock = MockCaptureProvider()
        let engine = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: "pip-mode-tok",
            captureSource: mock,
            inputHandler: InputInjector(isDryRun: true)
        )
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: engine.port, token: "pip-mode-tok")
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        var sentHello = false
        var sawInitialHEVC = false
        var sawInitialCrisp = false
        var sentPiPEnable = false
        var sawPiPEnableAck = false
        var sawPiPImmediateIDR = false
        var sentPiPMicroDirty = false
        var sawPiPMicroVideo = false
        var sawForbiddenCrispOrPatchDuringPiP = false
        var sentPiPDisable = false
        var sawPiPDisableAck = false
        var sawPostPiPCrisp = false
        var sentPostPiPMicroDirty = false
        var sawPostPiPMicroPNGPatch = false

        let deadline = Date().addingTimeInterval(6.0)
        while Date() < deadline {
            let msg = try await ws.receive()
            switch msg {
            case .string(let text):
                guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                      let type = obj["type"] as? String else { continue }
                if type == "hello" && !sentHello {
                    sentHello = true
                    if let caps = obj["capabilities"] as? [String: Any],
                       let features = caps["features"] as? [String] {
                        XCTAssertTrue(features.contains("pipMode"), "Expected pipMode capability in hello")
                    }
                    try await ws.send(.string(#"{"type":"clientHello","capabilities":{"webcodecs":true,"hevc":true,"decoupledCursor":true,"dirtyRects":true}}"#))
                } else if type == "actionResult", (obj["name"] as? String) == "setPiPMode" {
                    XCTAssertEqual(obj["ok"] as? Bool, true)
                    XCTAssertEqual(obj["message"] as? String, "", "setPiPMode routine ack must be silent")
                    if sentPiPEnable && !sentPiPDisable {
                        sawPiPEnableAck = true
                        XCTAssertTrue(engine.isPiPModeActive)
                    } else if sentPiPDisable {
                        sawPiPDisableAck = true
                        XCTAssertFalse(engine.isPiPModeActive)
                    }
                }

            case .data(let data):
                let decoded = try FrameCodec.unpack(data)
                try await ws.send(.string(#"{"type":"ack","frameId":\#(decoded.header.frameId),"frameType":\#(decoded.header.frameType.rawValue)}"#))

                if !sentPiPEnable {
                    if decoded.header.frameType == .hardwareH264 && decoded.header.encoding == .hevc {
                        sawInitialHEVC = true
                    } else if decoded.header.frameType == .viewportCrisp && decoded.header.encoding == .png {
                        sawInitialCrisp = true
                        if sawInitialHEVC {
                            sentPiPEnable = true
                            try await Task.sleep(nanoseconds: 25_000_000)
                            try await ws.send(.string(#"{"type":"action","name":"setPiPMode","params":{"enabled":"true"}}"#))
                        }
                    }
                } else if !sentPiPDisable {
                    if sawPiPEnableAck && (decoded.header.frameType == .viewportCrisp || decoded.header.frameType == .dirtyRectPatch) {
                        sawForbiddenCrispOrPatchDuringPiP = true
                    } else if sawPiPEnableAck && decoded.header.frameType == .hardwareH264 && decoded.header.encoding == .hevc {
                        if !sawPiPImmediateIDR && decoded.header.flags.contains(.h264Keyframe) {
                            sawPiPImmediateIDR = true
                            sentPiPMicroDirty = true
                            try await Task.sleep(nanoseconds: 25_000_000)
                            // Micro-dirty cursor move (<= 5% area) MUST stream as live video in PiP!
                            try await ws.send(.string(#"{"type":"mouseMove","x":0.42,"y":0.44}"#))
                        } else if sentPiPMicroDirty && !sawPiPMicroVideo {
                            sawPiPMicroVideo = true
                            sentPiPDisable = true
                            try await Task.sleep(nanoseconds: 25_000_000)
                            try await ws.send(.string(#"{"type":"action","name":"setPiPMode","params":{"enabled":"false"}}"#))
                        }
                    }
                } else {
                    if decoded.header.frameType == .viewportCrisp && decoded.header.encoding == .png && !sawPostPiPCrisp {
                        sawPostPiPCrisp = true
                        sentPostPiPMicroDirty = true
                        try await Task.sleep(nanoseconds: 25_000_000)
                        try await ws.send(.string(#"{"type":"mouseMove","x":0.48,"y":0.50}"#))
                    } else if decoded.header.frameType == .dirtyRectPatch && decoded.header.encoding == .png && sentPostPiPMicroDirty {
                        sawPostPiPMicroPNGPatch = true
                    }
                }

            @unknown default:
                break
            }

            if sawPiPEnableAck && sawPiPImmediateIDR && sawPiPMicroVideo && sawPiPDisableAck && sawPostPiPCrisp && sawPostPiPMicroPNGPatch {
                break
            }
        }

        XCTAssertTrue(sawInitialHEVC, "Expected initial HEVC frame")
        XCTAssertTrue(sawInitialCrisp, "Expected initial crisp Retina PNG before PiP")
        XCTAssertTrue(sawPiPEnableAck, "Expected setPiPMode(true) ack")
        XCTAssertTrue(sawPiPImmediateIDR, "setPiPMode(true) must immediately push a fresh Hardware HEVC IDR keyframe")
        XCTAssertTrue(sawPiPMicroVideo, "Micro-dirty screen updates during PiP must stream live via Hardware Video")
        XCTAssertFalse(sawForbiddenCrispOrPatchDuringPiP, "PiP mode must bypass crisp tiles and micro-dirty PNG patches")
        XCTAssertTrue(sawPiPDisableAck, "Expected setPiPMode(false) ack")
        XCTAssertTrue(sawPostPiPCrisp, "setPiPMode(false) must immediately restore a fresh Retina crisp PNG tile")
        XCTAssertTrue(sawPostPiPMicroPNGPatch, "Exiting PiP must resume lossless micro-dirty PNG patching")

        // Verify disconnect cleanly resets `engine.isPiPModeActive` to false
        try await ws.send(.string(#"{"type":"action","name":"setPiPMode","params":{"enabled":"true"}}"#))
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertTrue(engine.isPiPModeActive)
        ws.cancel(with: .normalClosure, reason: nil)
        for _ in 0..<25 where engine.isPiPModeActive {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertFalse(engine.isPiPModeActive, "Client disconnect must reset isPiPModeActive to false")
    }

    // MARK: - 28. Security & Reliability Audit Regressions (RSV Bits, Pre-Auth Frame Cap, Rate-Limiter Pruning)

    func testSecurityHardeningRSVBitsPreAuthCapAndRateLimiterPruning() throws {
        // 1) RFC 6455 non-zero RSV1 bit MUST be rejected
        var rsvFrame = Data([0xC1, 0x02, 0x68, 0x69])
        XCTAssertThrowsError(try WebSocketCodec.decode(from: &rsvFrame)) { error in
            guard case WebSocketCodecError.protocolViolation = error else {
                return XCTFail("Expected protocolViolation for non-zero RSV bits, got \(error)")
            }
        }

        // 2) RFC 6455 64-bit length with MSB=1 MUST be rejected
        var badLen64 = Data([0x82, 0x7F, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10])
        XCTAssertThrowsError(try WebSocketCodec.decode(from: &badLen64)) { error in
            guard case WebSocketCodecError.protocolViolation = error else {
                return XCTFail("Expected protocolViolation for 64-bit MSB=1 length, got \(error)")
            }
        }

        // 3) Pre-auth 64KB frame limit rejects oversized frame headers before buffering full payload
        var hugePreAuth = WebSocketCodec.encode(opcode: .text, payload: Data(repeating: 0x41, count: 70_000))
        XCTAssertThrowsError(try WebSocketCodec.decode(from: &hugePreAuth, maxPayloadBytes: 65_536)) { error in
            guard case WebSocketCodecError.payloadTooLarge(70_000) = error else {
                return XCTFail("Expected payloadTooLarge(70_000), got \(error)")
            }
        }

        // 4) AuthRateLimiter prunes expired sweep IPs cleanly while still blocking active abusers
        let limiter = AuthRateLimiter(maxFailures: 3, windowSeconds: 10.0)
        let t0 = Date(timeIntervalSince1970: 1_000)
        for i in 0..<300 {
            limiter.recordFailure(ip: "10.0.\(i / 256).\(i % 256)", now: t0)
        }
        let t1 = t0.addingTimeInterval(20.0)
        XCTAssertFalse(limiter.recordFailure(ip: "192.168.1.99", now: t1))
        XCTAssertFalse(limiter.recordFailure(ip: "192.168.1.99", now: t1.addingTimeInterval(1)))
        XCTAssertTrue(limiter.recordFailure(ip: "192.168.1.99", now: t1.addingTimeInterval(2)))
        XCTAssertTrue(limiter.isBlocked(ip: "192.168.1.99", now: t1.addingTimeInterval(3)))
        XCTAssertFalse(limiter.isBlocked(ip: "10.0.0.1", now: t1.addingTimeInterval(3)))
    }

    // MARK: - 29. Masterpiece Video Profiles (LAN / Tailscale Direct / DERP), Live Bitrate Reconfig & Zero-Copy WS Header

    func testMasterpieceVideoProfilesLiveBitrateUpdateAndZeroCopyHeader() async throws {
        // 1) Transport-agnostic cold-start defaults (LAN & Tailscale Direct start at 24 Mbps; DERP at 6 Mbps)
        let lanAuto = AdaptiveLinkController(isTailscale: false, tailscaleRelay: "unavailable").encodingProfile(quality: .auto)
        XCTAssertEqual(lanAuto.videoMaxLongEdge, 3840)
        XCTAssertEqual(lanAuto.bitrateBps, 24_000_000)

        let tsDirect = AdaptiveLinkController(isTailscale: true, tailscaleRelay: "direct")
        let tsDirectAuto = tsDirect.encodingProfile(quality: .auto)
        XCTAssertEqual(tsDirectAuto.videoMaxLongEdge, 2880)
        XCTAssertEqual(tsDirectAuto.bitrateBps, 24_000_000)
        XCTAssertEqual(tsDirectAuto.crispMaxLongEdge, 3840)
        XCTAssertEqual(tsDirectAuto.crispPNGBudget, 4_500_000)

        let tsDirectCrisp = tsDirect.encodingProfile(quality: .crisp)
        XCTAssertEqual(tsDirectCrisp.videoMaxLongEdge, 2880)
        XCTAssertEqual(tsDirectCrisp.bitrateBps, 27_600_000)

        let tsDerpAuto = AdaptiveLinkController(isTailscale: true, tailscaleRelay: "derp").encodingProfile(quality: .auto)
        XCTAssertEqual(tsDerpAuto.videoMaxLongEdge, 1440)
        XCTAssertEqual(tsDerpAuto.bitrateBps, 6_000_000)

        // 2) Live bitrate/quality update on HardwareVideoEncoder MUST NOT tear down VTCompressionSession
        let mock = MockCaptureProvider()
        _ = try await mock.start(target: ActiveTarget(type: .display, id: 1))
        let frame = try XCTUnwrap(mock.latestFrame())
        let pb = try XCTUnwrap(frame.pixelBuffer)
        await mock.stop()
        let encoder = HardwareVideoEncoder()
        defer { encoder.reset() }

        let u1 = try XCTUnwrap(encoder.encode(pixelBuffer: pb, preferredCodec: .hevc, maxLongEdge: 1440, bitrateBps: 16_000_000, quality: 0.85, forceKeyframe: true))
        XCTAssertTrue(u1.isKeyframe)
        XCTAssertEqual(encoder.sessionCreationCount, 1)

        let u2 = try XCTUnwrap(encoder.encode(pixelBuffer: pb, preferredCodec: .hevc, maxLongEdge: 1440, bitrateBps: 8_000_000, quality: 0.78, forceKeyframe: false))
        XCTAssertEqual(encoder.sessionCreationCount, 1, "Bitrate/quality change must apply live via VTSessionSetProperty without session teardown!")
        XCTAssertFalse(u2.isKeyframe, "Live bitrate update must not force an unnecessary IDR spike")

        encoder.requestKeyframe()
        let recovery = try XCTUnwrap(encoder.encode(pixelBuffer: pb, preferredCodec: .hevc, maxLongEdge: 1440, bitrateBps: 8_000_000, quality: 0.78))
        XCTAssertTrue(recovery.isKeyframe)
        XCTAssertEqual(encoder.sessionCreationCount, 1)

        // Changing geometry (`maxLongEdge`) DOES cleanly recreate the session
        let resized = try XCTUnwrap(encoder.encode(pixelBuffer: pb, preferredCodec: .hevc, maxLongEdge: 1024, bitrateBps: 8_000_000, quality: 0.78))
        XCTAssertTrue(resized.isKeyframe)
        XCTAssertEqual(encoder.sessionCreationCount, 2)

        // 3) Zero-copy WebSocketCodec.encodeHeader + payload matches WebSocketCodec.encode byte-for-byte
        for size in [0, 42, 125, 126, 4096, 70_000] {
            let payload = Data(repeating: 0x5A, count: size)
            let combined = WebSocketCodec.encodeHeader(opcode: .binary, payloadLength: payload.count) + payload
            let single = WebSocketCodec.encode(opcode: .binary, payload: payload)
            XCTAssertEqual(combined, single, "Zero-copy header+payload mismatch for size \(size)")
        }
    }

    // MARK: - 30. Portrait vs Landscape 100% Symmetric 2× Retina Sharpness Pipeline

    func testPortraitVsLandscapeSymmetric2xRetinaPipeline() async throws {
        // 1) VirtualDisplayManager.clampLogicalSize must be strictly symmetric for Portrait vs Landscape
        let landscapeDuo = VirtualDisplayManager.clampLogicalSize(width: 1336, height: 940)
        let portraitDuo = VirtualDisplayManager.clampLogicalSize(width: 940, height: 1336)
        XCTAssertEqual(landscapeDuo.width, 1336)
        XCTAssertEqual(landscapeDuo.height, 940)
        XCTAssertEqual(portraitDuo.width, 940)
        XCTAssertEqual(portraitDuo.height, 1336)

        let landscape1440 = VirtualDisplayManager.clampLogicalSize(width: 1440, height: 1014)
        let portrait1440 = VirtualDisplayManager.clampLogicalSize(width: 1014, height: 1440)
        XCTAssertEqual(landscape1440.width, portrait1440.height)
        XCTAssertEqual(landscape1440.height, portrait1440.width)

        // 2) LAN video & crisp profiles allow full 3840px long-edge (1:1 native 2× Retina in BOTH orientations!)
        let lanProfile = AdaptiveLinkController(hint: .lan).encodingProfile(quality: .auto)
        XCTAssertEqual(lanProfile.videoMaxLongEdge, 3840)
        XCTAssertEqual(lanProfile.crispMaxLongEdge, 3840)
        XCTAssertEqual(lanProfile.crispPNGBudget, 4_500_000)

        // 3) Mock 2× Retina Portrait (940×1336 -> 1880×2672px) vs Landscape (1336×940 -> 2672×1880px):
        //    Verify HardwareVideoEncoder AND ImageIOFrameEncoder emit EXACT symmetric 2× Retina pixel counts!
        let mock = MockCaptureProvider()
        let frameEncoder = ImageIOFrameEncoder()
        let vtEncoder = HardwareVideoEncoder()
        defer { vtEncoder.reset() }

        let vdLand = try XCTUnwrap(mock.setMockVirtualDisplay(enabled: true, logicalWidth: 1336, logicalHeight: 940))
        _ = try await mock.start(target: ActiveTarget(type: .display, id: vdLand.id))
        let landFrame = try XCTUnwrap(mock.latestFrame())
        let landPB = try XCTUnwrap(landFrame.pixelBuffer)
        let landVideo = try XCTUnwrap(vtEncoder.encode(
            pixelBuffer: landPB,
            preferredCodec: .hevc,
            maxLongEdge: lanProfile.videoMaxLongEdge,
            bitrateBps: lanProfile.bitrateBps,
            quality: lanProfile.videoQuality,
            forceKeyframe: true
        ))
        let landCrispData = try XCTUnwrap(frameEncoder.encodeViewportCrisp(
            frame: landFrame,
            frameId: 1,
            viewport: .full,
            maxLongEdge: lanProfile.crispMaxLongEdge,
            pngByteBudget: lanProfile.crispPNGBudget,
            forced: true
        ))
        let landCrisp = try FrameCodec.unpack(landCrispData)

        let vdPort = try XCTUnwrap(mock.setMockVirtualDisplay(enabled: true, logicalWidth: 940, logicalHeight: 1336))
        _ = try await mock.selectTarget(ActiveTarget(type: .display, id: vdPort.id))
        let portFrame = try XCTUnwrap(mock.latestFrame())
        let portPB = try XCTUnwrap(portFrame.pixelBuffer)
        let portVideo = try XCTUnwrap(vtEncoder.encode(
            pixelBuffer: portPB,
            preferredCodec: .hevc,
            maxLongEdge: lanProfile.videoMaxLongEdge,
            bitrateBps: lanProfile.bitrateBps,
            quality: lanProfile.videoQuality,
            forceKeyframe: true
        ))
        let portCrispData = try XCTUnwrap(frameEncoder.encodeViewportCrisp(
            frame: portFrame,
            frameId: 2,
            viewport: .full,
            maxLongEdge: lanProfile.crispMaxLongEdge,
            pngByteBudget: lanProfile.crispPNGBudget,
            forced: true
        ))
        let portCrisp = try FrameCodec.unpack(portCrispData)
        await mock.stop()

        // Landscape 2672×1880 vs Portrait 1880×2672 — exact 1:1 2× Retina symmetry, zero downscale!
        XCTAssertEqual(landFrame.nativeWidth, 2672)
        XCTAssertEqual(landFrame.nativeHeight, 1880)
        XCTAssertEqual(portFrame.nativeWidth, 1880)
        XCTAssertEqual(portFrame.nativeHeight, 2672)

        XCTAssertEqual(landVideo.width, 2672)
        XCTAssertEqual(landVideo.height, 1880)
        XCTAssertEqual(portVideo.width, 1880)
        XCTAssertEqual(portVideo.height, 2672)
        XCTAssertEqual(landVideo.width * landVideo.height, portVideo.width * portVideo.height)

        XCTAssertEqual(landCrisp.header.encoding, .png)
        XCTAssertEqual(portCrisp.header.encoding, .png)
        XCTAssertTrue(landCrisp.header.flags.contains(.retinaNativeCrop), "Landscape crisp tile must be 1:1 native Retina")
        XCTAssertTrue(portCrisp.header.flags.contains(.retinaNativeCrop), "Portrait crisp tile must be 1:1 native Retina")
        XCTAssertEqual(Int(landCrisp.header.tileW), 2672)
        XCTAssertEqual(Int(landCrisp.header.tileH), 1880)
        XCTAssertEqual(Int(portCrisp.header.tileW), 1880)
        XCTAssertEqual(Int(portCrisp.header.tileH), 2672)
    }

    // MARK: - 31. Privacy Curtain Zero-Leak Compositor Exclusion (`sharingType = .none` + Auto-Exclude Filter)

    @MainActor
    func testPrivacyCurtainWindowSharingTypeNoneAndAutoExclusion() {
        let win = PrivacyCurtainController.makeCurtainWindow(
            frame: NSRect(x: 0, y: 0, width: 640, height: 480),
            isChinese: true
        )
        defer { win.close() }

        XCTAssertEqual(win.sharingType, .none, "Privacy Curtain NSWindow MUST set sharingType = .none from creation")
        XCTAssertEqual(win.level, .screenSaver)
        XCTAssertEqual(win.title, PrivacyCurtainController.curtainWindowTitle)
        XCTAssertTrue(win.ignoresMouseEvents)

        let myPID: pid_t = 4242
        let screenSaverLayer = Int(CGWindowLevelForKey(.screenSaverWindow))
        XCTAssertTrue(
            ScreenCaptureKitProvider.isOwnPrivacyCurtainWindow(
                ownerPID: myPID,
                windowLayer: screenSaverLayer,
                title: nil,
                currentPID: myPID
            ),
            "Own-PID .screenSaver window must always be excluded from SCContentFilter"
        )
        XCTAssertTrue(
            ScreenCaptureKitProvider.isOwnPrivacyCurtainWindow(
                ownerPID: myPID,
                windowLayer: 0,
                title: PrivacyCurtainController.curtainWindowTitle,
                currentPID: myPID
            ),
            "Own-PID window with curtain title must always be excluded from SCContentFilter"
        )
        XCTAssertFalse(
            ScreenCaptureKitProvider.isOwnPrivacyCurtainWindow(
                ownerPID: myPID,
                windowLayer: 0,
                title: "Normal Window",
                currentPID: myPID
            )
        )
        XCTAssertFalse(
            ScreenCaptureKitProvider.isOwnPrivacyCurtainWindow(
                ownerPID: 9999,
                windowLayer: screenSaverLayer,
                title: PrivacyCurtainController.curtainWindowTitle,
                currentPID: myPID
            ),
            "Other processes must not match own-PID curtain exclusion"
        )
    }

    // MARK: - 32. Real-Time AIMD Adaptive Bitrate & Clarity Controller (Fast DERP Ramp-Up, Congested LAN Backoff, Hysteresis)

    func testVideoRateRespondsToDemandAndDelivery() {
        var link = AdaptiveLinkController(hint: .tailscaleDirect)
        for rate in [0, 500_000, 0, 0] {
            link.update(droppedFrames: 0, queueSaturated: false, rttMs: 15, elapsedSeconds: 3, deliveredVideoBps: rate)
        }
        XCTAssertEqual(link.bitrateBps, 24_000_000, "Idle or light content is not a bandwidth probe")
        link.update(droppedFrames: 0, queueSaturated: false, rttMs: 250, elapsedSeconds: 2, deliveredVideoBps: 20_000_000)
        XCTAssertEqual(link.bitrateBps, 18_000_000)
        link.update(droppedFrames: 0, queueSaturated: false, rttMs: 250, elapsedSeconds: 2)
        XCTAssertEqual(link.bitrateBps, 18_000_000, "Stale RTT must not cause repeated reductions")
        link.update(droppedFrames: 0, queueSaturated: false, rttMs: 20, elapsedSeconds: 2,
                    deliveredVideoBps: 14_000_000, deliveryLimited: true)
        XCTAssertEqual(link.bitrateBps, 14_000_000)
        link.update(droppedFrames: 0, queueSaturated: false, rttMs: 20, elapsedSeconds: 2, deliveredVideoBps: 14_000_000)
        XCTAssertGreaterThan(link.bitrateBps, 14_000_000)

        // A fast, high-latency path can fill the ACK window while meeting its target.
        for _ in 0..<10 {
            link.update(droppedFrames: 0, queueSaturated: false, rttMs: 200, elapsedSeconds: 2,
                        deliveredVideoBps: link.bitrateBps, deliveryLimited: true)
        }
        XCTAssertGreaterThan(link.bitrateBps, 24_000_000)
    }

    func testGrowingDelayPausesProbesUntilDeliveryStabilizes() {
        var link = AdaptiveLinkController(hint: .tailscaleDirect)
        func sample(_ rtt: Double) {
            link.update(droppedFrames: 0, queueSaturated: false, rttMs: rtt, elapsedSeconds: 1.8,
                        deliveredVideoBps: 18_000_000, deliveryLimited: true)
        }
        link.update(droppedFrames: 0, queueSaturated: false, rttMs: 10, elapsedSeconds: 1.8,
                    deliveredVideoBps: 18_000_000)
        for rtt in [300.0, 350, 400, 450, 500] {
            sample(rtt)
            XCTAssertEqual(link.bitrateBps, 18_000_000)
        }
        sample(500)
        sample(500)
        XCTAssertGreaterThan(link.bitrateBps, 18_000_000)
    }

    func testFullVideoQueueSkipsBeforeEncodingAndBacksOffOnceWithoutACKs() throws {
        let (conn, session, tracker) = Self.makeDummyTracker()
        defer { conn.cancel() }
        let initial = tracker.currentBitrateBps
        // An unstarted connection holds the first write and parks the next video packet.
        XCTAssertTrue(session.sendBinary(Data([1]), priority: .video))
        XCTAssertFalse(session.hasPendingVideo)
        XCTAssertTrue(session.sendBinary(Data([2]), priority: .video))
        let now = Date()
        for interval in 1...4 {
            XCTAssertNil(tracker.reserveDynamicFrameWithSkipped(dirtyRects: []))
            let stats = tracker.sampleStats(now: now.addingTimeInterval(Double(interval)))
            XCTAssertEqual(stats.droppedFrames, 0)
            XCTAssertEqual(tracker.currentBitrateBps, initial * 3 / 4)
        }
        XCTAssertEqual(tracker.inFlightDynamicCount, 0)
        XCTAssertTrue(tracker.takeVideoFrameOptions().paced)
    }

    func testSmoothLowerResolutionCanRecoverButCannotProbePastPriorBudget() {
        var link = AdaptiveLinkController(hint: .tailscaleDirect)
        for _ in 0..<8 { link.update(droppedFrames: 1, queueSaturated: false, rttMs: 50, elapsedSeconds: 2) }
        XCTAssertEqual(link.resolutionTier, .compact)
        for _ in 0..<9 {
            link.update(droppedFrames: 0, queueSaturated: false, rttMs: 50, elapsedSeconds: 2,
                        deliveredVideoBps: 1_500_000, smoothDelivery: true)
        }
        XCTAssertEqual(link.bitrateBps, 24_000_000)
        XCTAssertEqual(link.resolutionTier, .ultra)
    }

    func testRateRecoveryAfterSustainedCongestion() {
        for highRTT in [false, true] {
            let rtt = highRTT ? 200.0 : 25.0
            var link = AdaptiveLinkController(hint: .lan)
            let initial = link.bitrateBps
            for _ in 0..<8 {
                link.update(droppedFrames: 1, queueSaturated: true, rttMs: rtt, elapsedSeconds: 1.8)
            }
            let reduced = link.bitrateBps
            XCTAssertLessThan(reduced, initial / 9)
            link.update(droppedFrames: 0, queueSaturated: false, rttMs: rtt, elapsedSeconds: 1.8)
            XCTAssertEqual(link.bitrateBps, reduced, "Idle video should not trigger recovery")
            for _ in 0..<7 {
                link.update(droppedFrames: 0, queueSaturated: false, rttMs: rtt, elapsedSeconds: 1.8,
                            deliveredVideoBps: link.bitrateBps, deliveryLimited: highRTT)
            }
            XCTAssertEqual(link.bitrateBps, initial)
            link.update(droppedFrames: 0, queueSaturated: false, rttMs: rtt, elapsedSeconds: 2,
                        deliveredVideoBps: initial)
            XCTAssertGreaterThan(link.bitrateBps, initial, "The previous target is not a ceiling")
        }
    }

    func testAdaptiveLinkControllerFastDERPRampUpCongestedLANBackoffAndHysteresis() async throws {
        // A fast relay can exceed the previous route-specific ceilings.
        var derp = AdaptiveLinkController(isTailscale: true, tailscaleRelay: "derp")
        XCTAssertEqual(derp.bitrateBps, 6_000_000)
        XCTAssertEqual(derp.resolutionTier, .compact)

        for _ in 0..<14 {
            derp.update(droppedFrames: 0, queueSaturated: false, rttMs: 25.0, elapsedSeconds: 2.0, deliveredVideoBps: derp.bitrateBps)
        }
        XCTAssertGreaterThan(derp.bitrateBps, 24_000_000)
        XCTAssertLessThanOrEqual(derp.bitrateBps, AdaptiveLinkController.maxBitrateBps)
        XCTAssertEqual(derp.resolutionTier, .native, "Fast 25ms DERP link must unlock full 3840px native Retina clarity!")
        let fastDERPProfile = derp.encodingProfile(quality: .auto)
        XCTAssertEqual(fastDERPProfile.videoMaxLongEdge, 3840)
        XCTAssertEqual(fastDERPProfile.crispMaxLongEdge, 3840)
        XCTAssertGreaterThanOrEqual(fastDERPProfile.crispPNGBudget, 4_500_000)
        XCTAssertEqual(fastDERPProfile.crispJPEGQuality, 0.96, accuracy: 0.001)

        // 2) Congested LAN backs off multiplicatively (0.75×) without tearing down VTCompressionSession
        var lan = AdaptiveLinkController(isTailscale: false, tailscaleRelay: "unavailable")
        XCTAssertEqual(lan.bitrateBps, 24_000_000)
        XCTAssertEqual(lan.resolutionTier, .native)

        let mock = MockCaptureProvider()
        _ = try await mock.start(target: ActiveTarget(type: .display, id: 1))
        let frame = try XCTUnwrap(mock.latestFrame())
        let pb = try XCTUnwrap(frame.pixelBuffer)
        await mock.stop()

        let encoder = HardwareVideoEncoder()
        defer { encoder.reset() }
        let p0 = lan.encodingProfile(quality: .auto)
        XCTAssertEqual(p0.videoMaxLongEdge, 3840)
        XCTAssertEqual(p0.videoQuality, 0.87, accuracy: 0.005)
        XCTAssertEqual(p0.crispPNGBudget, 4_500_000)
        XCTAssertEqual(p0.microPatchMaxBytes, 500_000)
        _ = try XCTUnwrap(encoder.encode(pixelBuffer: pb, preferredCodec: .hevc, maxLongEdge: p0.videoMaxLongEdge, bitrateBps: p0.bitrateBps, quality: p0.videoQuality, forceKeyframe: true))
        XCTAssertEqual(encoder.sessionCreationCount, 1)

        // Single congestion tick (dropped frames) -> bitrate drops 24M -> 18M, resolution tier stays stable (hysteresis!)
        lan.update(droppedFrames: 2, queueSaturated: true, rttMs: 18.0, elapsedSeconds: 1.8)
        XCTAssertEqual(lan.bitrateBps, 18_000_000)
        XCTAssertEqual(lan.resolutionTier, .native)

        // Live bitrate update on HardwareVideoEncoder MUST reuse session (zero teardown!)
        let p1 = lan.encodingProfile(quality: .auto)
        let u1 = try XCTUnwrap(encoder.encode(pixelBuffer: pb, preferredCodec: .hevc, maxLongEdge: p1.videoMaxLongEdge, bitrateBps: p1.bitrateBps, quality: p1.videoQuality, forceKeyframe: false))
        XCTAssertEqual(encoder.sessionCreationCount, 1, "Congestion bitrate backoff must NOT tear down VTCompressionSession")
        XCTAssertFalse(u1.isKeyframe)

        // 3) Hysteresis prevents resolution-tier thrashing on brief 1-2s congestion blips
        lan.update(droppedFrames: 1, queueSaturated: false, rttMs: 18.0, elapsedSeconds: 1.8) // 18M -> 13.5M (wants .ultra, 3.6s < 4.0s)
        XCTAssertEqual(lan.bitrateBps, 13_500_000)
        XCTAssertEqual(lan.resolutionTier, .native, "Brief blip below 20 Mbps must NOT thrash resolution tier yet!")

        // Link recovers quickly -> stays .native cleanly
        lan.update(droppedFrames: 0, queueSaturated: false, rttMs: 12.0, elapsedSeconds: 2.0, deliveredVideoBps: lan.bitrateBps)
        XCTAssertGreaterThanOrEqual(lan.bitrateBps, 20_000_000)
        XCTAssertEqual(lan.resolutionTier, .native)

        // Sustained severe congestion (>= 4.0s below 5 Mbps) DOES step resolution down cleanly to protect 60fps
        for _ in 0..<10 {
            lan.update(droppedFrames: 3, queueSaturated: true, rttMs: 220.0, elapsedSeconds: 1.5)
        }
        XCTAssertLessThan(lan.bitrateBps, 2_000_000)
        XCTAssertEqual(lan.resolutionTier, .compact, "Sustained >= 4s congestion must step down to compact 1440px/1600px tier")
        let compactProfile = lan.encodingProfile(quality: .auto)
        XCTAssertEqual(compactProfile.videoMaxLongEdge, 1440)
        XCTAssertEqual(compactProfile.crispMaxLongEdge, 1600)
        XCTAssertTrue((120_000...250_000).contains(compactProfile.crispPNGBudget))
        XCTAssertEqual(compactProfile.crispJPEGQuality, 0.86, accuracy: 0.001)
    }

    func testRateDrivenQualityScalingBitrateCeilingAndOLEDVideoCap() {
        // 1) Continuous rate-derived profile (zero transport/tier cliffs) + 60 Mbps ceiling.
        var lan = AdaptiveLinkController(hint: .lan)
        XCTAssertEqual(lan.bitrateBps, 24_000_000)
        XCTAssertEqual(lan.resolutionTier, .native)

        let p24 = lan.encodingProfile(quality: .auto)
        let p24Crisp = lan.encodingProfile(quality: .crisp)
        XCTAssertEqual(p24.videoQuality, 0.87, accuracy: 0.005)
        XCTAssertGreaterThan(p24Crisp.videoQuality, p24.videoQuality)
        XCTAssertLessThanOrEqual(p24Crisp.videoQuality, 0.97)
        XCTAssertEqual(p24.crispPNGBudget, 4_500_000)
        XCTAssertEqual(p24.microPatchMaxBytes, 500_000)
        XCTAssertEqual(p24.crispMaxLongEdge, 3840)

        // 65% utilization triggers +20% probe (no deadlock below 80%).
        lan.update(droppedFrames: 0, queueSaturated: false, rttMs: 8.0, elapsedSeconds: 2.0, deliveredVideoBps: 15_600_000)
        XCTAssertEqual(lan.bitrateBps, 28_800_000)

        // Repeated healthy probes cap cleanly at 60 Mbps ceiling.
        for _ in 0..<12 {
            lan.update(droppedFrames: 0, queueSaturated: false, rttMs: 8.0, elapsedSeconds: 2.0, deliveredVideoBps: lan.bitrateBps)
        }
        XCTAssertEqual(lan.bitrateBps, AdaptiveLinkController.maxBitrateBps)
        let pMax = lan.encodingProfile(quality: .auto)
        XCTAssertEqual(pMax.videoQuality, 0.96, accuracy: 0.001)
        XCTAssertEqual(pMax.crispPNGBudget, 8_000_000)
        XCTAssertEqual(pMax.microPatchMaxBytes, 600_000)

        // 1b) Crisp-tile ACK throughput discovery on static reading screens (no video traffic required!).
        let (conn, _, derpTracker) = Self.makeDummyTracker(remoteIP: "100.64.0.1", transportHint: "tailscale", tailscaleRelay: "derp")
        defer { conn.cancel() }
        XCTAssertEqual(derpTracker.currentBitrateBps, 6_000_000)
        let t0 = Date()
        // 1.0 MB crisp tile ACKed in 120ms (~66.7 Mbps real throughput) -> ramps 6M -> 33M immediately!
        derpTracker.registerCrispInFlight(frameId: 101, bytes: 1_000_000, now: t0)
        _ = derpTracker.handleAck(frameId: 101, now: t0.addingTimeInterval(0.12))
        XCTAssertGreaterThan(derpTracker.currentBitrateBps, 25_000_000, "Fast crisp-tile ACK must lift cold-start DERP bitrate immediately")
        XCTAssertGreaterThanOrEqual(derpTracker.currentEncodingProfile().crispPNGBudget, 4_500_000)

        // Small RTT-dominated tile (100 KB in 55ms) must NOT falsely back off a fast link.
        let beforeSmall = derpTracker.currentBitrateBps
        derpTracker.registerCrispInFlight(frameId: 102, bytes: 100_000, now: t0)
        _ = derpTracker.handleAck(frameId: 102, now: t0.addingTimeInterval(0.055))
        XCTAssertEqual(derpTracker.currentBitrateBps, beforeSmall)

        // Genuinely bandwidth-limited slow crisp tile (500 KB taking 1.4s = 2.86 Mbps) backs off cleanly.
        derpTracker.registerCrispInFlight(frameId: 103, bytes: 500_000, now: t0)
        _ = derpTracker.handleAck(frameId: 103, now: t0.addingTimeInterval(1.4))
        XCTAssertLessThan(derpTracker.currentBitrateBps, beforeSmall)

        // 1c) Continuous RTT-driven crisp settle delay & transport-agnostic file chunk pacing (zero transport cliffs).
        XCTAssertEqual(RemoteEngine.resolvedCrispSettleDelayMs(isFirstFrame: true, rttMs: 80, quality: .auto), 60)
        XCTAssertEqual(RemoteEngine.resolvedCrispSettleDelayMs(isFirstFrame: false, rttMs: 5, quality: .auto), 66)
        XCTAssertEqual(RemoteEngine.resolvedCrispSettleDelayMs(isFirstFrame: false, rttMs: 39, quality: .auto), 107)
        XCTAssertEqual(RemoteEngine.resolvedCrispSettleDelayMs(isFirstFrame: false, rttMs: 80, quality: .auto), 156)
        XCTAssertEqual(RemoteEngine.resolvedCrispSettleDelayMs(isFirstFrame: false, rttMs: 39, quality: .crisp), 87)
        XCTAssertEqual(RemoteEngine.fileFetchChunkPacingNs(rttMs: 10, queueSaturated: false), 2_000_000)
        XCTAssertEqual(RemoteEngine.fileFetchChunkPacingNs(rttMs: 100, queueSaturated: false), 12_000_000)
        XCTAssertEqual(RemoteEngine.fileFetchChunkPacingNs(rttMs: 10, queueSaturated: true), 15_000_000)

        // 2) Client-OLED-aware video cap: 1:1 pass-through within 1.35× OLED, smart cap above 1.35×, full tier when zoomed.
        let nativeProfile = AdaptiveLinkController(hint: .lan).encodingProfile(quality: .auto)
        let duoUnzoomed = ViewportRect(x: 0, y: 0, w: 1, h: 1, cssW: 740, cssH: 540, dpr: 3.0, zoom: 1.0) // 2220px OLED
        XCTAssertFalse(duoUnzoomed.isZoomed)
        XCTAssertEqual(
            RemoteEngine.resolvedVideoMaxLongEdge(sourceLongEdge: 2560, viewport: duoUnzoomed, profile: nativeProfile),
            3840,
            "2560px source on 2220px OLED (1.15× <= 1.35×) must pass through 1:1 with zero double-resampling"
        )
        XCTAssertEqual(
            RemoteEngine.resolvedVideoMaxLongEdge(sourceLongEdge: 3656, viewport: duoUnzoomed, profile: nativeProfile),
            2880,
            "3656px unzoomed source on 2220px OLED (>1.35×) should cap 60fps video at 2880px"
        )
        let duoZoomed = ViewportRect(x: 0.2, y: 0.2, w: 0.5, h: 0.5, cssW: 740, cssH: 540, dpr: 3.0, zoom: 2.0)
        XCTAssertEqual(
            RemoteEngine.resolvedVideoMaxLongEdge(sourceLongEdge: 3656, viewport: duoZoomed, profile: nativeProfile),
            3840,
            "Zoomed viewport must keep full tier resolution"
        )
        XCTAssertEqual(
            RemoteEngine.resolvedVideoMaxLongEdge(sourceLongEdge: 3656, viewport: .full, profile: nativeProfile),
            3840,
            "Legacy viewport without cssW/cssH/dpr must keep tierMax"
        )
        let derpProfile = AdaptiveLinkController(hint: .tailscaleDERP).encodingProfile(quality: .auto)
        XCTAssertEqual(
            RemoteEngine.resolvedVideoMaxLongEdge(sourceLongEdge: 3656, viewport: duoUnzoomed, profile: derpProfile),
            1440,
            "Low-rate DERP tier must always respect tierMax"
        )
    }

    // MARK: - 33. Default E2EE-Only Plaintext Rejection & Strict Tailscale IPv6 / Public IPv4 Classification

    @MainActor
    func testDefaultE2EEOnlyRejectsPlaintextEndpointsAndStrictIPClassification() async throws {
        // 1) Strict IP classification: Tailscale IPv6 ULA & non-RFC1918 public IPv4
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("fd7a:115c:a1e0::1234"), .tailscale)
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("FD7A:115C:A1E0:ab12::1"), .tailscale)
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("100.88.12.34"), .tailscale)
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("192.168.1.42"), .lan)
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("10.0.0.5"), .lan)
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("8.8.8.8"), .unknown, "Public IPv4 must NOT be classified as .lan")
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("1.1.1.1"), .unknown)
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("127.0.0.1"), .loopback)
        XCTAssertEqual(NetworkDiscovery.classifyClientAddress("::1"), .loopback)

        // 2) RemoteEngine unconditionally rejects legacy plaintext /api/info & /ws?token= with 403 e2ee_required
        let token = "strict-e2ee-default-tok"
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: token)
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let (_, infoResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(engine.port)/api/info?token=\(token)")!)
        XCTAssertEqual((infoResp as? HTTPURLResponse)?.statusCode, 403, "Default host must forbid plaintext /api/info?token=")

        let (_, wsPlainResp) = try await session.data(from: URL(string: "http://127.0.0.1:\(engine.port)/ws?token=\(token)")!)
        XCTAssertEqual((wsPlainResp as? HTTPURLResponse)?.statusCode, 403, "Default host must forbid plaintext /ws?token=")

        // While /ws?v=1.3 E2EE handshake succeeds cleanly!
        let ws = session.webSocketTask(with: URL(string: "ws://127.0.0.1:\(engine.port)/ws?v=1.3")!)
        ws.maximumMessageSize = 16 * 1024 * 1024
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }
        guard case let .string(challengeStr) = try await ws.receive() else {
            return XCTFail("Expected authChallenge on default E2EE /ws?v=1.3")
        }
        let challenge = try JSONDecoder().decode(AuthChallengeMessage.self, from: Data(challengeStr.utf8))
        XCTAssertEqual(challenge.type, "authChallenge")
    }

    // MARK: - 34. Stage-2 Apple Magic Unit Tests (typePassword, Image Clipboard Anti-Echo, FileDrop Sanitization/Dedupe, WoL MAC)

    func testStage2TypePasswordImageClipboardFileDropAndWOLMAC() async throws {
        // 1) typePassword never mutates clipboard and never stores raw password text
        let injector = InputInjector(isDryRun: true)
        let originalClip = injector.mockClipboard
        injector.typePassword("S3cr3t!Pass9", submit: true)
        XCTAssertEqual(injector.mockClipboard, originalClip, "typePassword must NEVER touch clipboard")
        XCTAssertEqual(injector.recordedActions, [.typePassword(length: 12, submit: true)])
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"typePassword","password":"abc","submit":true}"#),
            .typePassword(password: "abc", submit: true)
        )

        // 2) FileDropReceiver sanitization, chunking, auto-dedupe, 50 MB limit, and disconnect cleanup
        XCTAssertEqual(FileDropReceiver.sanitizeFileName("../../../etc/passwd"), "passwd")
        XCTAssertEqual(FileDropReceiver.sanitizeFileName(".env"), "env")
        XCTAssertEqual(FileDropReceiver.sanitizeFileName("C:\\Users\\test\\photo.png"), "photo.png")
        XCTAssertEqual(FileDropReceiver.sanitizeFileName("..."), "SharedFile")

        let tempDownloads = FileManager.default.temporaryDirectory
            .appendingPathComponent("JustRemote-FileDropTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDownloads) }
        let receiver = FileDropReceiver(destinationDirectory: tempDownloads, isDryRun: true)
        let sid = UUID()

        XCTAssertThrowsError(try receiver.start(sessionID: sid, id: "big", fileName: "huge.bin", totalBytes: FileDropReceiver.maxFileBytes + 1))

        let part1 = Data("Hello ".utf8)
        let part2 = Data("JustRemote!".utf8)
        try receiver.start(sessionID: sid, id: "t1", fileName: "../report.txt", totalBytes: part1.count + part2.count)
        try receiver.appendChunk(sessionID: sid, id: "t1", index: 0, dataBase64: part1.base64EncodedString())
        try receiver.appendChunk(sessionID: sid, id: "t1", index: 1, dataBase64: part2.base64EncodedString())
        let saved1 = try receiver.finish(sessionID: sid, id: "t1", revealInFinder: false)
        XCTAssertEqual(saved1.savedName, "report.txt")
        XCTAssertEqual(try Data(contentsOf: saved1.url), Data("Hello JustRemote!".utf8))

        // Second file with same name auto-dedupes to "report (1).txt"
        try receiver.start(sessionID: sid, id: "t2", fileName: "report.txt", totalBytes: part1.count)
        try receiver.appendChunk(sessionID: sid, id: "t2", index: 0, dataBase64: part1.base64EncodedString())
        let saved2 = try receiver.finish(sessionID: sid, id: "t2", revealInFinder: false)
        XCTAssertEqual(saved2.savedName, "report (1).txt")

        // Incomplete transfer cleaned up on disconnect
        try receiver.start(sessionID: sid, id: "abandoned", fileName: "partial.bin", totalBytes: 100)
        receiver.cancelTransfers(for: sid)
        XCTAssertThrowsError(try receiver.finish(sessionID: sid, id: "abandoned", revealInFinder: false))

        // 4) AuthStore pairingURL includes optional `mac=` + HelloPayload encodes `macAddress` & `tailscaleIP`
        let auth = AuthStore.ephemeral(token: "wol-tok")
        let pairURL = try XCTUnwrap(auth.pairingURL(
            mode: .auto,
            port: 9876,
            lanIP: "192.168.1.42",
            tailscaleAddress: "100.88.12.34",
            bonjourOrigin: "http://MyMac.local:9876",
            macAddress: "aa:bb:cc:dd:ee:ff",
            hostName: "MyMac"
        ))
        let items = URLComponents(url: pairURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first(where: { $0.name == "mac" })?.value, "aa:bb:cc:dd:ee:ff")

        if let en0Mac = NetworkDiscovery.resolveInterfaceMACAddress(interfaceName: "en0") {
            XCTAssertEqual(en0Mac.split(separator: ":").count, 6, "Expected 6 colon-separated hex octets, got \(en0Mac)")
        }
    }

    // MARK: - 35. Live E2EE v1.3 Round-Trip for typePassword, Bidirectional Image Clipboard (frameType=6) & FileDrop

    @MainActor
    func testLiveE2EEStage2PasswordImageClipboardAndFileDropRoundTrip() async throws {
        let token = "stage2-magic-e2ee-tok"
        let tempDownloads = FileManager.default.temporaryDirectory
            .appendingPathComponent("JustRemote-E2EEDrop-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDownloads) }

        let injector = InputInjector(isDryRun: true)
        let engine = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: token,
            inputHandler: injector,
            fileDropDestination: tempDownloads
        )
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let ws = session.webSocketTask(with: URL(string: "ws://127.0.0.1:\(engine.port)/ws?v=1.3&transport=lan")!)
        ws.maximumMessageSize = 16 * 1024 * 1024
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        guard case let .string(chStr) = try await ws.receive() else { return XCTFail("Expected authChallenge") }
        let challenge = try JSONDecoder().decode(AuthChallengeMessage.self, from: Data(chStr.utf8))
        let clientHS = try E2EESession.beginClientHandshake(challenge: challenge, pairingToken: token)
        try await ws.send(.string(String(decoding: try JSONEncoder().encode(clientHS.responseMessage), as: UTF8.self)))
        guard case let .string(okStr) = try await ws.receive() else { return XCTFail("Expected authOk") }
        try clientHS.verifyServerOk(try JSONDecoder().decode(AuthOkMessage.self, from: Data(okStr.utf8)))
        let e2ee = clientHS.session

        func sendEnc(_ dict: [String: Any]) async throws {
            let data = try JSONSerialization.data(withJSONObject: dict)
            try await ws.send(.data(try e2ee.seal(opcode: .textJSON, plaintext: data)))
        }

        let iphonePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x10, 0x20, 0x30, 0x40])
        let filePart1 = Data("Stage2 ".utf8)
        let filePart2 = Data("AirDrop!".utf8)

        var sentCommands = false
        var sawImageAck = false
        var sawUnsolicitedClipboardImageFrame = false
        var sawFileDropSuccess = false

        let deadline = Date().addingTimeInterval(6.0)
        while Date() < deadline {
            let msg = try await ws.receive()
            guard case let .data(env) = msg else { continue }
            let (op, plain) = try e2ee.open(envelope: env)

            switch op {
            case .textJSON:
                guard let obj = try? JSONSerialization.jsonObject(with: plain) as? [String: Any],
                      let type = obj["type"] as? String else { continue }
                if type == "hello" && !sentCommands {
                    sentCommands = true
                    if let caps = obj["capabilities"] as? [String: Any],
                       let features = caps["features"] as? [String] {
                        XCTAssertTrue(features.contains("typePassword"))
                        XCTAssertTrue(features.contains("clipboardImage"))
                        XCTAssertTrue(features.contains("fileDrop"))
                        XCTAssertTrue(features.contains("wolMacAddress"))
                    }
                    try await sendEnc(["type": "typePassword", "password": "MyPass123!", "submit": true])
                    try await sendEnc(["type": "clipboardImageSet", "dataBase64": iphonePNG.base64EncodedString(), "paste": true])
                    try await sendEnc(["type": "fileDropStart", "id": "fd-1", "fileName": "demo.txt", "totalBytes": filePart1.count + filePart2.count])
                    try await sendEnc(["type": "fileDropChunk", "id": "fd-1", "index": 0, "dataBase64": filePart1.base64EncodedString()])
                    try await sendEnc(["type": "fileDropChunk", "id": "fd-1", "index": 1, "dataBase64": filePart2.base64EncodedString()])
                    try await sendEnc(["type": "fileDropFinish", "id": "fd-1", "revealInFinder": false])
                } else if type == "clipboardAck" && (obj["ok"] as? Bool) == true && (obj["length"] as? Int) == iphonePNG.count {
                    sawImageAck = true
                } else if type == "fileDropResult" && (obj["id"] as? String) == "fd-1" {
                    XCTAssertEqual(obj["ok"] as? Bool, true)
                    XCTAssertEqual(obj["savedName"] as? String, "demo.txt")
                    sawFileDropSuccess = true
                }
            case .binaryJR:
                let decoded = try FrameCodec.unpack(plain)
                if decoded.header.frameType == .clipboardImage {
                    sawUnsolicitedClipboardImageFrame = true
                }
            }

            if sawImageAck && sawFileDropSuccess {
                break
            }
        }

        XCTAssertTrue(sawImageAck, "Expected clipboardAck for clipboardImageSet")
        XCTAssertFalse(sawUnsolicitedClipboardImageFrame, "Host must not push unsolicited frameType=6 clipboardImage frames")
        XCTAssertTrue(sawFileDropSuccess, "Expected fileDropResult(ok: true, savedName: demo.txt)")
        XCTAssertEqual(injector.readMockClipboardImage(), iphonePNG)
        XCTAssertTrue(injector.recordedActions.contains(.typePassword(length: 10, submit: true)))
        let savedFileURL = tempDownloads.appendingPathComponent("demo.txt")
        XCTAssertEqual(try Data(contentsOf: savedFileURL), Data("Stage2 AirDrop!".utf8))
    }

    // MARK: - 36. Mock Mode Privacy Hostname, Bonjour Suppression & Responsive Light-Mode Desktop

    @MainActor
    func testMockModePrivacyHostNameBonjourSuppressionAndLightDesktopRendering() async throws {
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: "mock-privacy-token")
        XCTAssertEqual(engine.network.hostName, "MacBook Pro")
        XCTAssertNil(engine.network.bonjourHostName)
        XCTAssertNil(engine.network.bonjourURLString)

        try await engine.start()
        defer { Task { await engine.stop() } }
        await engine.refreshNetwork()
        XCTAssertEqual(engine.network.hostName, "MacBook Pro", "refreshNetwork must preserve generic MacBook Pro hostName in --mock mode")
        XCTAssertNil(engine.network.bonjourHostName, "refreshNetwork must suppress personal Bonjour hostname in --mock mode")

        // Verify responsive Light-Mode rendering across Portrait iPhone, Wide Duo Half-Fold, and Landscape iPad
        let provider = MockCaptureProvider()
        let geometries: [(Int, Int)] = [
            (440, 956),   // Portrait iPhone
            (1017, 490),  // Wide Duo Half-Fold
            (1376, 1032)  // 4:3 iPad Pro 13"
        ]
        for (lw, lh) in geometries {
            let vd = provider.setMockVirtualDisplay(enabled: true, logicalWidth: lw, logicalHeight: lh)
            XCTAssertNotNil(vd)
            _ = try await provider.start(target: ActiveTarget(type: .display, id: MockCaptureProvider.mockVirtualDisplayID))
            let frame = try XCTUnwrap(provider.latestFrame())
            XCTAssertEqual(frame.nativeWidth, vd!.width)
            XCTAssertEqual(frame.nativeHeight, vd!.height)
            // Verify bright light-mode top-left pixel (luminance > 0.75) instead of dark terminal
            if let img = frame.image,
               let data = img.dataProvider?.data as Data?,
               data.count >= 4 {
                let b = Double(data[0]) / 255.0
                let g = Double(data[1]) / 255.0
                let r = Double(data[2]) / 255.0
                let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                XCTAssertGreaterThan(luma, 0.75, "Mock desktop should render bright Light-Mode macOS surface")
            }
            await provider.stop()
        }
    }

    // MARK: - 37. Streaming Voice ASR Atomic `deleteCount + text` FIFO Serialization

    @MainActor
    func testStreamingVoiceASRAtomicDeleteCountAndTextFIFOOrdering() async throws {
        // 1) Protocol parsing: optional deleteCount, delete-only empty text, and 0...512 clamping
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"promptInject","text":"你是怎么区分这个的？","submit":false,"deleteCount":8}"#),
            .promptInject(text: "你是怎么区分这个的？", submit: false, deleteCount: 8)
        )
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"promptInject","text":"","submit":false,"deleteCount":3}"#),
            .promptInject(text: "", submit: false, deleteCount: 3)
        )
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"promptInject","text":"hi","deleteCount":9999}"#),
            .promptInject(text: "hi", submit: false, deleteCount: 512)
        )
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"promptInject","text":"hi","deleteCount":-4}"#),
            .promptInject(text: "hi", submit: false, deleteCount: 0)
        )

        // 2) Dry-run InputInjector records atomic promptDiff for deleteCount > 0 (including delete-only)
        let dryInjector = InputInjector(isDryRun: true)
        dryInjector.injectPrompt(text: "", submit: false, deleteCount: 4)
        dryInjector.injectPrompt(text: "替换文本", submit: false, deleteCount: 2)
        XCTAssertEqual(dryInjector.recordedActions, [
            .promptDiff(deleteCount: 4, text: "", submit: false),
            .promptDiff(deleteCount: 2, text: "替换文本", submit: false)
        ])
    }

    // MARK: - 38. Pinch-Zoom 1:1 Native Retina Viewport Crisp Over 5G / Tailscale DERP + Sticky Settle

    @MainActor
    func testZoomedViewportRetina1to1CrispCropOverDERPLinkAndStickyMotionSettle() async throws {
        // 1) Verify a genuinely constrained (< 3 Mbps) link caps full-screen crisp at 1600px / 500 KB,
        //    while zoomed sub-viewports unlock 1:1 native Retina (up to 3840px) & 1.6 MB lossless PNG headroom!
        var constrainedDERP = AdaptiveLinkController(hint: .tailscaleDERP)
        for _ in 0..<4 {
            constrainedDERP.update(droppedFrames: 1, queueSaturated: true, rttMs: 140.0, elapsedSeconds: 1.5)
        }
        XCTAssertLessThan(constrainedDERP.bitrateBps, 3_000_000)
        let derpProfile = constrainedDERP.encodingProfile(quality: .auto)
        XCTAssertEqual(derpProfile.videoMaxLongEdge, 1440)
        XCTAssertTrue((1600...2000).contains(derpProfile.crispMaxLongEdge))
        XCTAssertEqual(derpProfile.crispMaxLongEdge % 16, 0)

        let fullLimits = RemoteEngine.resolvedCrispLimits(viewport: .full, profile: derpProfile)
        XCTAssertEqual(fullLimits.maxLongEdge, derpProfile.crispMaxLongEdge)
        XCTAssertTrue((120_000...250_000).contains(fullLimits.pngBudget))

        let zoom25x = ViewportRect(x: 0.25, y: 0.25, w: 0.4, h: 0.4)
        XCTAssertTrue(zoom25x.isZoomed)
        let zoomLimits = RemoteEngine.resolvedCrispLimits(viewport: zoom25x, profile: derpProfile)
        XCTAssertGreaterThanOrEqual(zoomLimits.maxLongEdge, 3840)
        XCTAssertEqual(zoomLimits.pngBudget, derpProfile.crispPNGBudget, "Slow-link zoom must respect profile.crispPNGBudget instead of forcing 1.6 MB")
        let lanZoomLimits = RemoteEngine.resolvedCrispLimits(
            viewport: zoom25x,
            profile: AdaptiveLinkController(hint: .lan).encodingProfile(quality: .auto)
        )
        XCTAssertEqual(lanZoomLimits.pngBudget, 4_500_000, "LAN zoom keeps full lossless budget")

        // 2) Encode zoomed crops directly from a native 2x Retina 2672×1880 CVPixelBuffer under DERP limits
        let provider = MockCaptureProvider()
        let vd = try XCTUnwrap(provider.setMockVirtualDisplay(enabled: true, logicalWidth: 1336, logicalHeight: 940))
        XCTAssertEqual(vd.width, 2672)
        XCTAssertEqual(vd.height, 1880)
        _ = try await provider.start(target: ActiveTarget(type: .display, id: MockCaptureProvider.mockVirtualDisplayID))
        defer { Task { await provider.stop() } }
        let frame = try XCTUnwrap(provider.latestFrame())

        let encoder = ImageIOFrameEncoder()
        let packet25x = try XCTUnwrap(encoder.encodeViewportCrisp(
            frame: frame,
            frameId: 42,
            viewport: zoom25x,
            maxLongEdge: zoomLimits.maxLongEdge,
            pngByteBudget: zoomLimits.pngBudget,
            forced: true
        ))
        let decoded25x = try FrameCodec.unpack(packet25x)
        XCTAssertEqual(decoded25x.header.frameType, .viewportCrisp)
        XCTAssertEqual(decoded25x.header.encoding, .png)
        XCTAssertTrue(decoded25x.header.flags.contains(.retinaNativeCrop))
        XCTAssertEqual(decoded25x.header.displayW, 2672)
        XCTAssertEqual(decoded25x.header.displayH, 1880)
        XCTAssertEqual(decoded25x.header.tileX, 668)
        XCTAssertEqual(decoded25x.header.tileY, 470)
        XCTAssertTrue((1068...1069).contains(Int(decoded25x.header.tileW)))
        XCTAssertEqual(decoded25x.header.tileH, 752)

        // Verify actual decoded PNG dimensions match 1:1 native Retina crop pixels (NEVER downscaled to 1440px-derived pixels!)
        let src25x = try XCTUnwrap(CGImageSourceCreateWithData(decoded25x.payload as CFData, nil))
        let img25x = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src25x, 0, nil))
        XCTAssertEqual(img25x.width, Int(decoded25x.header.tileW))
        XCTAssertEqual(img25x.height, Int(decoded25x.header.tileH))

        // Also verify a 1.4x zoom (0.70 × 2672 = 1870px, larger than DERP's 1600px full-screen cap!) stays 1:1 native Retina!
        let zoom14x = ViewportRect(x: 0.15, y: 0.15, w: 0.70, h: 0.70)
        let limits14x = RemoteEngine.resolvedCrispLimits(viewport: zoom14x, profile: derpProfile)
        let packet14x = try XCTUnwrap(encoder.encodeViewportCrisp(
            frame: frame,
            frameId: 43,
            viewport: zoom14x,
            maxLongEdge: limits14x.maxLongEdge,
            pngByteBudget: limits14x.pngBudget,
            forced: true
        ))
        let decoded14x = try FrameCodec.unpack(packet14x)
        XCTAssertTrue(decoded14x.header.flags.contains(.retinaNativeCrop))
        let src14x = try XCTUnwrap(CGImageSourceCreateWithData(decoded14x.payload as CFData, nil))
        let img14x = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src14x, 0, nil))
        XCTAssertGreaterThan(img14x.width, 1800, "Zoomed crop must NOT be shrunk to DERP's 1600px full-screen limit")
        XCTAssertEqual(img14x.width, Int(decoded14x.header.tileW))
        XCTAssertEqual(img14x.height, Int(decoded14x.header.tileH))

        // 3) Live RemoteEngine loopback: requestCrisp(viewport:) persists zoomed viewport across subsequent motion settles!
        let mockSource = MockCaptureProvider()
        let engine = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: "zoom-crisp-tok",
            captureSource: mockSource
        )
        try await engine.start()
        defer { Task { @MainActor in await engine.stop() } }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: engine.port, token: "zoom-crisp-tok", transport: "tailscale")
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        var sentSetup = false
        var sentZoomCrisp = false
        var sawFirstZoomCrisp = false
        var triggeredMotionAfterZoom = false
        var sawPostMotionZoomCrisp = false
        var sawUnwantedFullScreenCrispAfterZoom = false

        let deadline = Date().addingTimeInterval(6.0)
        while Date() < deadline {
            let msg = try await ws.receive()
            switch msg {
            case .string(let text):
                guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                      let type = obj["type"] as? String else { continue }
                if type == "hello" && !sentSetup {
                    sentSetup = true
                    try await ws.send(.string(#"{"type":"clientHello","capabilities":{"webcodecs":true,"hevc":true,"decoupledCursor":true,"dirtyRects":true}}"#))
                    try await ws.send(.string(#"{"type":"action","name":"setVirtualDisplay","params":{"enabled":true,"width":1336,"height":940}}"#))
                } else if type == "targetsUpdate" && !sentZoomCrisp {
                    if let active = obj["activeTarget"] as? [String: Any],
                       (active["id"] as? Int) == Int(MockCaptureProvider.mockVirtualDisplayID) {
                        sentZoomCrisp = true
                        try await ws.send(.string(#"{"type":"requestCrisp","viewport":{"x":0.25,"y":0.25,"w":0.4,"h":0.4}}"#))
                    }
                }
            case .data(let data):
                let decoded = try FrameCodec.unpack(data)
                try await ws.send(.string(#"{"type":"ack","frameId":\#(decoded.header.frameId),"frameType":\#(decoded.header.frameType.rawValue)}"#))
                if decoded.header.frameType == .viewportCrisp && decoded.header.displayW == 2672 && decoded.header.displayH == 1880 {
                    let isExpectedZoomCrop = decoded.header.tileX == 668
                        && decoded.header.tileY == 470
                        && (1068...1069).contains(Int(decoded.header.tileW))
                        && decoded.header.tileH == 752
                        && decoded.header.flags.contains(.retinaNativeCrop)
                    if !sawFirstZoomCrisp && isExpectedZoomCrop {
                        sawFirstZoomCrisp = true
                        triggeredMotionAfterZoom = true
                        // Trigger a full-frame update while zoomed; subsequent settle MUST keep refreshing the zoomed crop!
                        mockSource.recordMockPrompt("验证放大后滚动/输入自动刷新高清局部瓦片")
                    } else if triggeredMotionAfterZoom {
                        if isExpectedZoomCrop {
                            sawPostMotionZoomCrisp = true
                            break
                        } else if decoded.header.tileW == decoded.header.displayW {
                            sawUnwantedFullScreenCrispAfterZoom = true
                        }
                    }
                }
            @unknown default:
                break
            }
            if sawPostMotionZoomCrisp { break }
        }

        XCTAssertTrue(sawFirstZoomCrisp, "Expected immediate 1:1 native Retina zoomed viewportCrisp tile (1068×752)")
        XCTAssertTrue(sawPostMotionZoomCrisp, "Expected post-motion settle to keep refreshing the zoomed viewportCrisp tile")
        XCTAssertFalse(sawUnwantedFullScreenCrispAfterZoom, "Post-motion settle must NOT overwrite zoomed viewport with full-screen tile")
    }

    // MARK: - 39. High-RTT 5G Dynamic In-Flight Window, Congestion Separation & Micro-Dirty Overwrite Recovery

    func testHighRTTDynamicInFlightWindowCongestionSeparationAndCrispOverwriteRecovery() async throws {
        // 1) Continuous BDP maxInFlightDynamic(forRTTMs:): min(8, max(4, ceil(60 * rtt / 1000) + 2))
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: nil), 4)
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: 5.0), 4)
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: 15.0), 4)
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: 25.0), 4)
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: 39.0), 5)
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: 80.0), 7)
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: 120.0), 8)
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: 200.0), 8)

        // 1b) RTT-anchored in-flight dynamic frame expiry (`min(6.0, max(1.5, rttSec * 3.0))`)
        XCTAssertEqual(RemoteEngine.inFlightDynamicExpirySeconds(forRTTMs: nil), 1.5, accuracy: 0.001)
        XCTAssertEqual(RemoteEngine.inFlightDynamicExpirySeconds(forRTTMs: -10.0), 1.5, accuracy: 0.001)
        XCTAssertEqual(RemoteEngine.inFlightDynamicExpirySeconds(forRTTMs: .nan), 1.5, accuracy: 0.001)
        XCTAssertEqual(RemoteEngine.inFlightDynamicExpirySeconds(forRTTMs: 10.0), 1.5, accuracy: 0.001)
        XCTAssertEqual(RemoteEngine.inFlightDynamicExpirySeconds(forRTTMs: 600.0), 1.8, accuracy: 0.001)
        XCTAssertEqual(RemoteEngine.inFlightDynamicExpirySeconds(forRTTMs: 1000.0), 3.0, accuracy: 0.001)
        XCTAssertEqual(RemoteEngine.inFlightDynamicExpirySeconds(forRTTMs: 3000.0), 6.0, accuracy: 0.001)

        let (expConn, _, expTracker) = Self.makeDummyTracker(remoteIP: "100.64.5.5", transportHint: "tailscale", tailscaleRelay: "derp")
        defer { expConn.cancel() }
        expTracker.recordPingRTT(ms: 600.0)
        let expT0 = Date()
        XCTAssertNotNil(expTracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: expT0))
        // At +1.6s (< 1.8s expiry for 600ms RTT), frame #1 must stay in-flight (not falsely evicted as stalled)
        XCTAssertNotNil(expTracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: expT0.addingTimeInterval(1.6)))
        XCTAssertEqual(expTracker.inFlightDynamicCount, 2)
        // At +1.9s (> 1.8s expiry), frame #1 expires cleanly while frame #2 remains
        XCTAssertNotNil(expTracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: expT0.addingTimeInterval(1.9)))
        XCTAssertEqual(expTracker.inFlightDynamicCount, 2)

        // 2) Live ClientStreamTracker at 39ms RTT (4-frame BDP window): separates window-full skips from AIMD drops
        let (dummyConn, session, tracker) = Self.makeDummyTracker(
            remoteIP: "100.64.10.20",
            transportHint: "tailscale",
            tailscaleRelay: "derp"
        )
        defer { dummyConn.cancel() }
        let initialBitrate = tracker.currentBitrateBps
        tracker.recordPingRTT(ms: 39.0)

        let f1 = tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId
        let f2 = tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId
        let f3 = tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId
        let f4 = tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId
        let f5 = tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId
        let f6 = tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId // window-full pacing skip (NOT congestion!)
        XCTAssertNotNil(f1)
        XCTAssertNotNil(f2)
        XCTAssertNotNil(f3)
        XCTAssertNotNil(f4)
        XCTAssertNotNil(f5)
        XCTAssertNil(f6, "6th concurrent frame at 39ms RTT should wait on the 5-frame window")
        XCTAssertEqual(tracker.inFlightDynamicCount, 5)
        XCTAssertEqual(tracker.windowFullSkipCount, 1)
        XCTAssertFalse(tracker.takeVideoFrameOptions().paced, "ACK pacing should preserve the actual frame interval")

        let now = Date()
        _ = tracker.recordDynamicSent(frameId: f2!, bytes: 0, accepted: false, codec: "hevc", encodeMs: nil)
        let statsAfterWindowSkip = tracker.sampleStats(now: now.addingTimeInterval(1))
        XCTAssertEqual(statsAfterWindowSkip.droppedFrames, 0, "Window-full pacing skip must NOT count as a congestion drop")
        XCTAssertGreaterThanOrEqual(tracker.currentBitrateBps, initialBitrate, "Window-full pacing skip must NOT trigger AIMD 0.75x backoff")

        // Verify a genuine outbound send rejection DOES count as a drop and backs off bitrate
        _ = tracker.recordDynamicSent(frameId: f1!, bytes: 1200, accepted: false, codec: "hevc", encodeMs: nil)
        XCTAssertEqual(tracker.currentBitrateBps, initialBitrate * 3 / 4)
        let statsAfterGenuineDrop = tracker.sampleStats(now: now.addingTimeInterval(2))
        XCTAssertEqual(statsAfterGenuineDrop.droppedFrames, 1, "Genuine send rejection must be counted")
        XCTAssertEqual(tracker.currentBitrateBps, initialBitrate * 3 / 4, "Do not back off twice for one rejection")

        // 3) Weak-network micro-dirty patch overwrite detection, inFlightDynamic eviction & full crisp recovery lifecycle
        // Clear prior inFlightDynamic entries cleanly via acks first
        tracker.markDynamicDispatchTime(frameId: f3!, videoBytes: 400_000)
        tracker.handleAck(frameId: f3!)
        tracker.handleAck(frameId: f3!) // Duplicate ACK.
        tracker.handleAck(frameId: f4!) // No video bytes.
        tracker.handleAck(frameId: f5!) // Clear 5th window slot.
        let backedOffBitrate = initialBitrate * 3 / 4
        _ = tracker.sampleStats(now: now.addingTimeInterval(4))
        XCTAssertEqual(tracker.currentBitrateBps, backedOffBitrate)
        let video = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId)
        tracker.markDynamicDispatchTime(frameId: video, videoBytes: 750_000)
        tracker.handleAck(frameId: video)
        _ = tracker.sampleStats(now: now.addingTimeInterval(6))
        XCTAssertGreaterThan(tracker.currentBitrateBps, backedOffBitrate)
        XCTAssertEqual(tracker.inFlightDynamicCount, 0)

        // On an unstarted NWConnection, first .crisp occupies `isSending`, second occupies `pendingCrisp`,
        // and third overwrites `pendingCrisp` (`overwrotePendingCrisp == true`).
        // Re-assert weak-network RTT (39ms -> 4-frame BDP window) since the local ACK assertions above ran in <1ms.
        tracker.recordPingRTT(ms: 39.0)
        let rect = CGRect(x: 20, y: 30, width: 40, height: 50)
        let p1 = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId)
        let out1 = session.sendBinaryWithOutcome(Data([1, 2, 3]), priority: .crisp)
        XCTAssertTrue(out1.accepted)
        XCTAssertFalse(out1.queuedInPendingCrisp)
        XCTAssertFalse(out1.overwrotePendingCrisp)
        XCTAssertNil(tracker.recordMicroDirtyPatchSent(
            frameId: p1,
            bytes: 2048,
            accepted: out1.accepted,
            dirtyRect: rect,
            queuedInPendingCrisp: out1.queuedInPendingCrisp,
            overwrotePendingCrisp: out1.overwrotePendingCrisp,
            encodeMs: 0.3
        ))
        XCTAssertEqual(tracker.inFlightDynamicCount, 1)

        let p2 = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId)
        let out2 = session.sendBinaryWithOutcome(Data([4, 5, 6]), priority: .crisp)
        XCTAssertTrue(out2.accepted)
        XCTAssertTrue(out2.queuedInPendingCrisp)
        XCTAssertFalse(out2.overwrotePendingCrisp)
        XCTAssertNil(tracker.recordMicroDirtyPatchSent(
            frameId: p2,
            bytes: 2048,
            accepted: out2.accepted,
            dirtyRect: rect,
            queuedInPendingCrisp: out2.queuedInPendingCrisp,
            overwrotePendingCrisp: out2.overwrotePendingCrisp,
            encodeMs: 0.3
        ))
        XCTAssertEqual(tracker.inFlightDynamicCount, 2)

        // Third micro-dirty patch overwrites unsent p2 in pendingCrisp: p2 MUST be evicted immediately
        // from inFlightDynamic (staying at 2 instead of leaking to 3 and stalling for 1.5s!).
        let p3 = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId)
        let out3 = session.sendBinaryWithOutcome(Data([7, 8, 9]), priority: .crisp)
        XCTAssertTrue(out3.accepted)
        XCTAssertTrue(out3.queuedInPendingCrisp)
        XCTAssertTrue(out3.overwrotePendingCrisp, "Overwriting unsent pendingCrisp slot must be reported")
        XCTAssertEqual(session.overwrittenCrispFrames, 1)

        let recoveryToken1 = tracker.recordMicroDirtyPatchSent(
            frameId: p3,
            bytes: 4096,
            accepted: true,
            dirtyRect: rect,
            queuedInPendingCrisp: out3.queuedInPendingCrisp,
            overwrotePendingCrisp: out3.overwrotePendingCrisp,
            encodeMs: 0.4
        )
        XCTAssertNotNil(recoveryToken1, "Overwritten micro-dirty patch must return a full crisp recovery token")
        XCTAssertEqual(tracker.inFlightDynamicCount, 2, "Overwritten unsent micro-dirty frameId (p2) must be evicted immediately from inFlightDynamic!")

        // A successful patch must leave the original recovery deadline intact.
        let recoveryToken2 = tracker.recordMicroDirtyPatchSent(
            frameId: 101,
            bytes: 3200,
            accepted: true,
            dirtyRect: rect,
            queuedInPendingCrisp: false,
            overwrotePendingCrisp: false,
            encodeMs: 0.3
        )
        XCTAssertNil(recoveryToken2)
        let token = try XCTUnwrap(recoveryToken1)
        XCTAssertTrue(tracker.shouldEmitCrisp(forToken: token))

        // Full current-viewport crisp tile overwriting unsent p3 ALSO evicts p3 from inFlightDynamic and clears recovery!
        tracker.recordCrispSent(bytes: 95_000, crispMs: 9.2, token: token, overwrotePendingCrisp: true)
        XCTAssertFalse(tracker.shouldEmitCrisp(forToken: token))
        XCTAssertEqual(tracker.inFlightDynamicCount, 1, "Full crisp overwriting unsent p3 must evict p3, leaving only live in-flight p1")
        tracker.handleAck(frameId: p1)
        XCTAssertEqual(tracker.inFlightDynamicCount, 0)
    }

    func testViewportAndSkippedChangesSurviveCleanPatches() throws {
        let (connection, _, tracker) = Self.makeDummyTracker()
        defer { connection.cancel() }
        let viewport = tracker.setViewport(ViewportRect(x: 0.5, y: 0.25, w: 0.5, h: 0.5))
        let first = CGRect(x: 800, y: 400, width: 30, height: 30)
        let patch = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId)
        XCTAssertNil(tracker.recordMicroDirtyPatchSent(frameId: patch, bytes: 100, accepted: true, dirtyRect: first, encodeMs: nil))
        XCTAssertTrue(tracker.shouldEmitCrisp(forToken: viewport))
        let second = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId)
        let third = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId)
        let fourth = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId)
        for _ in 0..<2 { XCTAssertNil(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])) }
        let skipped = tracker.bumpCrispToken()
        tracker.handleAck(frameId: patch)
        tracker.handleAck(frameId: second)
        tracker.handleAck(frameId: third)
        tracker.handleAck(frameId: fourth)
        let initial = tracker.currentBitrateBps
        _ = tracker.sampleStats(now: Date().addingTimeInterval(1))
        XCTAssertEqual(tracker.currentBitrateBps, initial, "Patch pacing is not a video stall")
        _ = tracker.beginCrispSnapshot()
        var changes = CGRect.null
        for n in 0..<24 {
            let rect = CGRect(x: 1000 + n * 20, y: 700, width: 10, height: 10)
            let id = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])?.frameId)
            XCTAssertNil(tracker.recordMicroDirtyPatchSent(frameId: id, bytes: 100, accepted: true, dirtyRect: rect, encodeMs: nil))
            tracker.handleAck(frameId: id)
            changes = changes.union(rect)
        }
        XCTAssertFalse(tracker.shouldEmitCrisp(forToken: viewport))
        XCTAssertTrue(tracker.shouldEmitCrisp(forToken: skipped))
        XCTAssertEqual(tracker.recordCrispSent(bytes: 1000, crispMs: nil, token: skipped), changes)
        XCTAssertFalse(tracker.shouldEmitCrisp(forToken: skipped))

        let fresh = tracker.bumpCrispToken()
        _ = tracker.beginCrispSnapshot()
        XCTAssertNil(tracker.recordCrispSent(bytes: 1000, crispMs: nil, token: fresh))
    }

    // MARK: - 40. Mac Lock-Screen Detection, HelloPayload.screenLocked & ScreenLockStateMessage JSON Roundtrip

    func testScreenLockStateMessageAndHelloPayloadScreenLockedRoundTrip() throws {
        // 1) ScreenLockStateMessage JSON roundtrip (locked = true & false)
        for locked in [true, false] {
            let msg = ScreenLockStateMessage(locked: locked)
            let data = try JSONEncoder().encode(msg)
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(json["type"] as? String, "screenLockState")
            XCTAssertEqual(json["locked"] as? Bool, locked)

            let decoded = try JSONDecoder().decode(ScreenLockStateMessage.self, from: data)
            XCTAssertEqual(decoded, msg)
        }

        // 2) HelloPayload.screenLocked JSON roundtrip (true, false, and backward-compatible omitted nil)
        let helloLocked = HelloPayload(
            hostName: "MacBook Pro",
            lanUrl: "http://192.168.1.10:9876",
            tsUrl: nil,
            tailscaleRelay: "unavailable",
            tailscaleRelayRegion: "",
            transport: "lan",
            mockMode: false,
            displays: [],
            windows: [],
            activeTarget: ActiveTarget(type: .display, id: 1),
            qualityMode: .auto,
            permissions: PermissionsSnapshot(screenRecording: true, accessibility: true),
            screenLocked: true
        )
        let helloData = try JSONEncoder().encode(helloLocked)
        let helloDecoded = try JSONDecoder().decode(HelloPayload.self, from: helloData)
        XCTAssertEqual(helloDecoded.screenLocked, true)

        let helloOmitted = HelloPayload(
            hostName: "MacBook Pro",
            lanUrl: nil,
            tsUrl: nil,
            tailscaleRelay: "unavailable",
            tailscaleRelayRegion: "",
            transport: "lan",
            mockMode: true,
            displays: [],
            windows: [],
            activeTarget: ActiveTarget(type: .display, id: 1),
            qualityMode: .auto,
            permissions: PermissionsSnapshot(screenRecording: true, accessibility: true)
        )
        let omittedData = try JSONEncoder().encode(helloOmitted)
        let omittedDecoded = try JSONDecoder().decode(HelloPayload.self, from: omittedData)
        XCTAssertNil(omittedDecoded.screenLocked)

        // 3) Public CGSessionCopyCurrentDictionary() helper executes cleanly without crashing
        _ = RemoteEngine.isScreenLocked()
    }

    @MainActor
    func testMacToPhoneClipboardFileOfferAndWhitelistedChunkFetch() async throws {
        // 1) Prepare a 600 KB temp file to exercise multi-chunk (512 KB + 88 KB) streaming
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jr-file-offer-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("demo-report.bin")
        let payload = Data((0..<(600 * 1024)).map { UInt8($0 & 0xFF) })
        try payload.write(to: fileURL)

        let engine = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: "file-fetch-tok",
            captureSource: MockCaptureProvider()
        )
        try await engine.start()
        defer { Task { @MainActor in await engine.stop() } }

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let ws = try await LoopbackE2EEWebSocket.connect(session: session, port: engine.port, token: "file-fetch-tok")

        // Wait for initial hello
        _ = try await ws.receive()

        // 2) Offer the file -> verify broadcast `clipboardFileOffer`
        let offer = try XCTUnwrap(engine.offerClipboardFileForTesting(url: fileURL))
        XCTAssertEqual(offer.fileName, "demo-report.bin")
        XCTAssertEqual(offer.totalBytes, payload.count)

        // 3) Request an unwhitelisted ID -> must fail cleanly
        try await ws.send(.string(#"{"type":"fileFetchRequest","id":"not-offered-id"}"#))
        var rejectedOK: Bool?
        for _ in 0..<25 {
            let msg = try await ws.receive()
            if case .string(let text) = msg,
               let data = text.data(using: .utf8),
               let res = try? JSONDecoder().decode(FileFetchResultMessage.self, from: data),
               res.type == "fileFetchResult",
               res.id == "not-offered-id" {
                rejectedOK = res.ok
                break
            }
        }
        XCTAssertEqual(rejectedOK, false)

        // 4) Request the real offered ID -> verify multi-chunk byte-for-byte reassembly + SHA-256 integrity
        try await ws.send(.string(#"{"type":"fileFetchRequest","id":"\#(offer.id)"}"#))
        var assembled = Data()
        var chunkCount = 0
        var fetchOK = false
        var fetchSHA256: String?
        for _ in 0..<40 {
            let msg = try await ws.receive()
            if case .string(let text) = msg, let data = text.data(using: .utf8) {
                if let chunk = try? JSONDecoder().decode(FileFetchChunkMessage.self, from: data),
                   chunk.type == "fileFetchChunk",
                   chunk.id == offer.id,
                   let chunkBytes = Data(base64Encoded: chunk.dataBase64) {
                    XCTAssertEqual(chunk.index, chunkCount)
                    XCTAssertEqual(chunk.totalChunks, 2)
                    assembled.append(chunkBytes)
                    chunkCount += 1
                } else if let res = try? JSONDecoder().decode(FileFetchResultMessage.self, from: data),
                          res.type == "fileFetchResult",
                          res.id == offer.id {
                    fetchOK = res.ok
                    fetchSHA256 = res.sha256
                    break
                }
            }
        }

        let expectedHash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        XCTAssertTrue(fetchOK)
        XCTAssertEqual(chunkCount, 2)
        XCTAssertEqual(assembled, payload)
        XCTAssertEqual(fetchSHA256, expectedHash)

        // 5) Regression: if offered 600 KB file is truncated to 6 bytes before fetch, Mac MUST report ok == false (never ok == true!)
        try Data("123456".utf8).write(to: fileURL)
        try await ws.send(.string(#"{"type":"fileFetchRequest","id":"\#(offer.id)"}"#))
        var truncatedResultOK: Bool?
        for _ in 0..<25 {
            let msg = try await ws.receive()
            if case .string(let text) = msg,
               let data = text.data(using: .utf8),
               let res = try? JSONDecoder().decode(FileFetchResultMessage.self, from: data),
               res.type == "fileFetchResult",
               res.id == offer.id {
                truncatedResultOK = res.ok
                break
            }
        }
        XCTAssertEqual(truncatedResultOK, false, "Truncated 6-byte read for 600 KB offer must fail, never report ok: true")

        // 6) Regression: FileDropReceiver (iPhone -> Mac) rejects truncated byte count & wrong SHA-256
        let dropDir = tempDir.appendingPathComponent("drops", isDirectory: true)
        let receiver = FileDropReceiver(destinationDirectory: dropDir, isDryRun: true)
        let sid = UUID()
        try receiver.start(sessionID: sid, id: "trunc-1", fileName: "short.bin", totalBytes: 100)
        try receiver.appendChunk(sessionID: sid, id: "trunc-1", index: 0, dataBase64: Data("123456".utf8).base64EncodedString())
        XCTAssertThrowsError(try receiver.finish(sessionID: sid, id: "trunc-1", revealInFinder: false)) { err in
            XCTAssertEqual(err as? FileDropReceiver.FileDropError, .integrityMismatch)
        }

        try receiver.start(sessionID: sid, id: "badhash-1", fileName: "hash.bin", totalBytes: 6)
        try receiver.appendChunk(sessionID: sid, id: "badhash-1", index: 0, dataBase64: Data("123456".utf8).base64EncodedString())
        XCTAssertThrowsError(try receiver.finish(sessionID: sid, id: "badhash-1", revealInFinder: false, expectedSHA256: "deadbeef")) { err in
            XCTAssertEqual(err as? FileDropReceiver.FileDropError, .integrityMismatch)
        }

        ws.cancel(with: .goingAway, reason: nil)
    }

    @MainActor
    func testVirtualDisplayPhysicalResolverZoomDirtyClippingAndPasteCoalescing() async throws {
        // 1) VirtualDisplayManager.resolvePhysicalDisplayID strictly ignores virtual displays
        let vdID: CGDirectDisplayID = 999
        let physBuiltin: CGDirectDisplayID = 10
        let physExt: CGDirectDisplayID = 20

        let resolvedWhenPreferredIsVirtual = VirtualDisplayManager.resolvePhysicalDisplayID(
            preferred: vdID,
            onlineDisplays: [vdID, physExt, physBuiltin],
            mainDisplayID: vdID,
            isVirtual: { $0 == vdID },
            isBuiltin: { $0 == physBuiltin }
        )
        XCTAssertEqual(resolvedWhenPreferredIsVirtual, physBuiltin, "Must never pick virtual display even when it is main/preferred")

        let resolvedPreferredPhysical = VirtualDisplayManager.resolvePhysicalDisplayID(
            preferred: physExt,
            onlineDisplays: [vdID, physExt, physBuiltin],
            mainDisplayID: physBuiltin,
            isVirtual: { $0 == vdID },
            isBuiltin: { $0 == physBuiltin }
        )
        XCTAssertEqual(resolvedPreferredPhysical, physExt)

        let resolvedNoneWhenOnlyVirtual = VirtualDisplayManager.resolvePhysicalDisplayID(
            preferred: vdID,
            onlineDisplays: [vdID],
            mainDisplayID: vdID,
            isVirtual: { $0 == vdID },
            isBuiltin: { _ in false }
        )
        XCTAssertNil(resolvedNoneWhenOnlyVirtual)

        // 2) Zoomed viewport dirty-rect clipping prevents off-viewport updates from blowing away zoomed crisp tiles
        let zoomedVP = ViewportRect(x: 0.25, y: 0.25, w: 0.5, h: 0.5, cssW: 393, cssH: 852, dpr: 3, zoom: 2.0)
        XCTAssertNil(ImageIOFrameEncoder.clipDirtyRectsToViewport(
            [CGRect(x: 10, y: 10, width: 40, height: 20)],
            viewport: .full,
            displayW: 2000,
            displayH: 1000
        ))

        // Menu bar clock + Dock update strictly outside zoomed [500..1500, 250..750] -> empty array (skip video!)
        let offViewportOnly = try XCTUnwrap(ImageIOFrameEncoder.clipDirtyRectsToViewport(
            [CGRect(x: 1850, y: 4, width: 120, height: 32), CGRect(x: 800, y: 940, width: 80, height: 50)],
            viewport: zoomedVP,
            displayW: 2000,
            displayH: 1000
        ))
        XCTAssertTrue(offViewportOnly.isEmpty)

        // Distant off-viewport clock + in-viewport blinking caret: unclipped union > 15% (returns nil),
        // while viewport-clipped dirty rects keep only the tiny caret (< 1%)!
        let mixedDirty = [
            CGRect(x: 1850, y: 4, width: 120, height: 32),
            CGRect(x: 600, y: 500, width: 8, height: 36)
        ]
        XCTAssertNil(ImageIOFrameEncoder.unionMicroDirtyRect(mixedDirty, displayW: 2000, displayH: 1000, maxAreaRatio: 0.15))
        let clippedMixed = try XCTUnwrap(ImageIOFrameEncoder.clipDirtyRectsToViewport(
            mixedDirty,
            viewport: zoomedVP,
            displayW: 2000,
            displayH: 1000
        ))
        XCTAssertEqual(clippedMixed.count, 1)
        let microCaret = try XCTUnwrap(ImageIOFrameEncoder.unionMicroDirtyRect(
            clippedMixed,
            displayW: 2000,
            displayH: 1000,
            maxAreaRatio: 0.15
        ))
        XCTAssertLessThan(microCaret.width, 20)
    }

    // MARK: - 39. Single-Window Focus Mode (Frame Fitting, Snapshot-Once Invariant & Guaranteed Restoration)

    @MainActor
    func testWindowFocusManagerFrameComputationSnapshotInvariantAndEndToEndLifecycle() async throws {
        // 1) Pure frame computation: fits requested aspect inside visible bounds, centered, min 360x360
        let visible = CGRect(x: 0, y: 28, width: 1440, height: 872)
        let portraitFit = WindowFocusManager.computeTargetFrame(
            requestedWidth: 544,
            requestedHeight: 1180,
            visibleDisplayBounds: visible
        )
        XCTAssertLessThanOrEqual(portraitFit.height, visible.height)
        XCTAssertGreaterThanOrEqual(portraitFit.width, 360)
        XCTAssertGreaterThanOrEqual(portraitFit.minY, visible.minY)
        XCTAssertLessThanOrEqual(portraitFit.maxY, visible.maxY)
        XCTAssertEqual(portraitFit.midX, visible.midX, accuracy: 1.0)

        // Expanded virtual display (e.g. after WeChat widened 544x1180 -> 720x1564): computeTargetFrame MUST scale UP
        // to fill visible bounds (720x1536 -> 708x1536) at the exact phone aspect ratio instead of capping at 544x1180!
        let expandedVisible = CGRect(x: 0, y: 28, width: 720, height: 1536)
        let scaledUpFit = WindowFocusManager.computeTargetFrame(
            requestedWidth: 544,
            requestedHeight: 1180,
            visibleDisplayBounds: expandedVisible
        )
        XCTAssertEqual(scaledUpFit.width, 708)
        XCTAssertEqual(scaledUpFit.height, 1536)
        XCTAssertEqual(scaledUpFit.width / scaledUpFit.height, 544.0 / 1180.0, accuracy: 0.002)

        // Switching apps after virtual-display expansion: evaluatePostSettleAdjustment detects both
        // vertical under-stretch (refit) and wider minWidth (virtual-display expansion with 28pt Menu Bar allowance).
        let underStretched = CGRect(x: 10, y: 28, width: 700, height: 1180)
        let refitAction = WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: underStretched,
            targetFrame: scaledUpFit,
            requestedWidth: 544,
            requestedHeight: 1180,
            visibleDisplayBounds: expandedVisible,
            currentVirtualDisplaySize: (720, 1564)
        )
        XCTAssertEqual(refitAction, .refitWindow(width: 700, height: 1518))

        let widerApp = CGRect(x: 0, y: 28, width: 840, height: 1536)
        let expandAction = WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: widerApp,
            targetFrame: scaledUpFit,
            requestedWidth: 544,
            requestedHeight: 1180,
            visibleDisplayBounds: expandedVisible,
            currentVirtualDisplaySize: (720, 1564)
        )
        if case .resizeVirtualDisplay(let w, let h) = expandAction {
            XCTAssertGreaterThanOrEqual(w, 840)
            XCTAssertGreaterThan(h, 1800)
            // After subtracting 28pt Menu Bar, the expanded visible display matches phone aspect ratio.
            XCTAssertEqual(Double(w) / Double(h - 28), 544.0 / 1180.0, accuracy: 0.01)
        } else {
            XCTFail("Expected .resizeVirtualDisplay, got \(expandAction)")
        }

        // Exact aspect-matched settled window needs no extra resize or expansion.
        let exactMatch = WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: scaledUpFit,
            targetFrame: scaledUpFit,
            requestedWidth: 544,
            requestedHeight: 1180,
            visibleDisplayBounds: expandedVisible,
            currentVirtualDisplaySize: (720, 1564)
        )
        XCTAssertEqual(exactMatch, .none)

        // Exact iPhone Duo screenshot regression: 1406×2000 (aspect 0.7030), 682×970 virtual display with 30pt Menu Bar
        // leaves 682×940 (aspect 0.7255, +3.2% wider -> 62px top/bottom black bars). MUST expand virtual display to 682×1000!
        let duoVisibleWithMenuBar = CGRect(x: 0, y: 30, width: 682, height: 940)
        let duoTarget = WindowFocusManager.computeTargetFrame(
            requestedWidth: 1406,
            requestedHeight: 2000,
            visibleDisplayBounds: duoVisibleWithMenuBar
        )
        let duoFullWidthApp = CGRect(x: 0, y: 30, width: 682, height: 940)
        let duoExpand = WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: duoFullWidthApp,
            targetFrame: duoTarget,
            requestedWidth: 1406,
            requestedHeight: 2000,
            visibleDisplayBounds: duoVisibleWithMenuBar,
            currentVirtualDisplaySize: (682, 970)
        )
        XCTAssertEqual(duoExpand, .resizeVirtualDisplay(width: 682, height: 1000))

        // Small vertical under-stretch (e.g. 12pt bottom gap on Electron/Chromium) triggers direct vertical refit.
        let smallGapApp = CGRect(x: 10, y: 30, width: 661, height: 924)
        let smallGapRefit = WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: smallGapApp,
            targetFrame: duoTarget,
            requestedWidth: 1406,
            requestedHeight: 2000,
            visibleDisplayBounds: duoVisibleWithMenuBar,
            currentVirtualDisplaySize: (682, 970)
        )
        XCTAssertEqual(smallGapRefit, .refitWindow(width: 661, height: 940))

        // Exact DUO unfolded portrait Electron regression (2026-12-23 real log):
        // Request 802x1142 on 802x1172 VD (vis 802x1142), mirrored over a 1920x1080 physical display.
        // Electron atomically rejects height=1142 (> 1080) and stays untouched at 1080x923.
        // MUST adapt down to the physical display's live height ceiling (736x1080 VD) instead of expanding to 1080x1568!
        let duoPortraitVis = CGRect(x: 0, y: 30, width: 802, height: 1142)
        let duoPortraitTarget = WindowFocusManager.computeTargetFrame(
            requestedWidth: 802,
            requestedHeight: 1142,
            visibleDisplayBounds: duoPortraitVis
        )
        let rejectedElectron = CGRect(x: 0, y: 30, width: 1080, height: 923)
        let heightCapAdjust = WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: rejectedElectron,
            targetFrame: duoPortraitTarget,
            requestedWidth: 802,
            requestedHeight: 1142,
            visibleDisplayBounds: duoPortraitVis,
            currentVirtualDisplaySize: (802, 1172),
            physicalDisplayLogicalHeight: 1080
        )
        XCTAssertEqual(heightCapAdjust, .resizeVirtualDisplay(width: 736, height: 1080))

        // Height-only clamp (width accepted at 802, height capped at 923) over a 1080pt physical display
        // MUST also route to .resizeVirtualDisplay(736, 1080) instead of retrying a doomed 1142pt vertical refit.
        let heightOnlyClamp = CGRect(x: 0, y: 30, width: 802, height: 923)
        let heightOnlyCapAdjust = WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: heightOnlyClamp,
            targetFrame: duoPortraitTarget,
            requestedWidth: 802,
            requestedHeight: 1142,
            visibleDisplayBounds: duoPortraitVis,
            currentVirtualDisplaySize: (802, 1172),
            physicalDisplayLogicalHeight: 1080
        )
        XCTAssertEqual(heightOnlyCapAdjust, .resizeVirtualDisplay(width: 736, height: 1080))

        // Narrow portrait over a shorter laptop screen with Dock (1440x900, verticalInset=100, iPhone Air 402x874):
        // clamping minWidth=380 MUST NOT scale virtualDisplayHeight above physicalDisplayLogicalHeight (900).
        let narrowLaptopVis = CGRect(x: 0, y: 30, width: 540, height: 1174)
        let narrowLaptopTarget = WindowFocusManager.computeTargetFrame(
            requestedWidth: 402,
            requestedHeight: 874,
            visibleDisplayBounds: narrowLaptopVis
        )
        let narrowCapAdjust = WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: CGRect(x: 0, y: 30, width: 700, height: 800),
            targetFrame: narrowLaptopTarget,
            requestedWidth: 402,
            requestedHeight: 874,
            visibleDisplayBounds: narrowLaptopVis,
            currentVirtualDisplaySize: (540, 1274),
            physicalDisplayLogicalHeight: 900
        )
        XCTAssertEqual(narrowCapAdjust, .resizeVirtualDisplay(width: 380, height: 900))

        // Second-tier fallback: if the app STILL rejects height after VD matches physical height (custom app maxHeight=923),
        // when width fits VD (736x923), follow-up with allowVerticalRefit=false refits within its accepted height (648x923);
        // when width STILL overflows VD (1080x923 > 736), follow-up widens ONLY VD width (1080x1080) so nothing is clipped.
        let cappedVis = CGRect(x: 0, y: 30, width: 736, height: 1050)
        let cappedTarget = WindowFocusManager.computeTargetFrame(
            requestedWidth: 802,
            requestedHeight: 1142,
            visibleDisplayBounds: cappedVis
        )
        let horizontalWidenFallback = WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: rejectedElectron,
            targetFrame: cappedTarget,
            requestedWidth: 802,
            requestedHeight: 1142,
            visibleDisplayBounds: cappedVis,
            currentVirtualDisplaySize: (736, 1080),
            physicalDisplayLogicalHeight: 1080,
            allowVerticalRefit: false
        )
        XCTAssertEqual(horizontalWidenFallback, .resizeVirtualDisplay(width: 1080, height: 1080))

        let matchedWidthCustomHeightFallback = WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: CGRect(x: 0, y: 30, width: 736, height: 923),
            targetFrame: cappedTarget,
            requestedWidth: 802,
            requestedHeight: 1142,
            visibleDisplayBounds: cappedVis,
            currentVirtualDisplaySize: (736, 1080),
            physicalDisplayLogicalHeight: 1080,
            allowVerticalRefit: false
        )
        XCTAssertEqual(matchedWidthCustomHeightFallback, .refitWindow(width: 648, height: 923, maxHeight: 923))

        // On a tall 1440pt physical monitor (no physical ceiling below 1142), an app with its own maxHeight=923
        // directly falls back to .refitWindow(maxHeight: 923) without shrinking the VD to physical height.
        let tallPhysicalFallback = WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: rejectedElectron,
            targetFrame: duoPortraitTarget,
            requestedWidth: 802,
            requestedHeight: 1142,
            visibleDisplayBounds: duoPortraitVis,
            currentVirtualDisplaySize: (802, 1172),
            physicalDisplayLogicalHeight: 1440
        )
        XCTAssertEqual(tallPhysicalFallback, .refitWindow(width: 648, height: 923, maxHeight: 923))

        // Exact 2026-12-25 real log geometry: vertical 4K monitor (physH=1920), 678x986 VD (vis=678x956),
        // req=678x986, Antigravity clamped horizontally at actual=1080x956 -> MUST expand VD to 1080x1600.
        let dec25Vis = CGRect(x: 0, y: 30, width: 678, height: 956)
        let dec25Target = WindowFocusManager.computeTargetFrame(
            requestedWidth: 678,
            requestedHeight: 986,
            visibleDisplayBounds: dec25Vis
        )
        let dec25Expand = WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: CGRect(x: 10, y: 30, width: 1080, height: 956),
            targetFrame: dec25Target,
            requestedWidth: 678,
            requestedHeight: 986,
            visibleDisplayBounds: dec25Vis,
            currentVirtualDisplaySize: (678, 986),
            physicalDisplayLogicalHeight: 1920
        )
        XCTAssertEqual(dec25Expand, .resizeVirtualDisplay(width: 1080, height: 1600))

        // Horizontal-only widening with side Dock after a height-capped fit.
        let sideDockWiden = WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: CGRect(x: 60, y: 30, width: 1080, height: 1050),
            targetFrame: cappedTarget,
            requestedWidth: 802,
            requestedHeight: 1142,
            visibleDisplayBounds: CGRect(x: 60, y: 30, width: 676, height: 1050),
            currentVirtualDisplaySize: (736, 1080),
            physicalDisplayLogicalHeight: 1080,
            allowVerticalRefit: false
        )
        XCTAssertEqual(sideDockWiden, .resizeVirtualDisplay(width: 1140, height: 1080))

        // Post-resize origin clamping pulls overhanging minWidth windows flush inside visibleDisplayBounds.
        XCTAssertEqual(
            WindowFocusManager.clampedOriginInsideDisplay(
                actualFrame: CGRect(x: 10, y: 30, width: 1080, height: 1570),
                visibleDisplayBounds: CGRect(x: 0, y: 30, width: 1080, height: 1570)
            ),
            CGPoint(x: 0, y: 30)
        )
        XCTAssertEqual(
            WindowFocusManager.clampedOriginInsideDisplay(
                actualFrame: CGRect(x: 132, y: 30, width: 1080, height: 956),
                visibleDisplayBounds: CGRect(x: 0, y: 30, width: 678, height: 956)
            ),
            CGPoint(x: 0, y: 30)
        )
        XCTAssertNil(
            WindowFocusManager.clampedOriginInsideDisplay(
                actualFrame: CGRect(x: 10, y: 30, width: 657, height: 956),
                visibleDisplayBounds: CGRect(x: 0, y: 30, width: 678, height: 956)
            )
        )

        // Wide-minWidth Pass 1 regression (Dell 4K physH=1440 + outer portrait 546x1180 + app minWidth=800):
        // After Pass 0 expands VD to 800x1754 and macOS caps window height to 800x1414, Pass 1 MUST NOT shrink
        // VD width below 800 (which would permanently clip 146pt on the right) — it must keep width=800 at physH=1440.
        let tall4KVis = CGRect(x: 0, y: 26, width: 800, height: 1728)
        let tall4KTarget = WindowFocusManager.computeTargetFrame(requestedWidth: 546, requestedHeight: 1180, visibleDisplayBounds: tall4KVis)
        let tall4KPass1 = WindowFocusManager.evaluatePostSettleAdjustment(
            settledFrame: CGRect(x: 0, y: 26, width: 800, height: 1414),
            targetFrame: tall4KTarget,
            requestedWidth: 546,
            requestedHeight: 1180,
            visibleDisplayBounds: tall4KVis,
            currentVirtualDisplaySize: (800, 1754),
            physicalDisplayLogicalHeight: 1440,
            allowVerticalRefit: false
        )
        XCTAssertEqual(tall4KPass1, .resizeVirtualDisplay(width: 800, height: 1440))

        // Dual-physical mirror regression (MacBook built-in id=1 mirroring external Dell 4K id=2):
        // Native physical size MUST still be captured when mirrored to another physical display,
        // and skipped only when already mirrored to a JustRemote virtual display (id=999).
        let isVirtual: (CGDirectDisplayID) -> Bool = { $0 == 999 }
        XCTAssertTrue(VirtualDisplayManager.shouldCaptureNativePhysicalSize(mirrorsDisplayID: 0, primaryDisplayID: 2, isVirtual: isVirtual))
        XCTAssertTrue(VirtualDisplayManager.shouldCaptureNativePhysicalSize(mirrorsDisplayID: 2, primaryDisplayID: 2, isVirtual: isVirtual))
        XCTAssertFalse(VirtualDisplayManager.shouldCaptureNativePhysicalSize(mirrorsDisplayID: 999, primaryDisplayID: 999, isVirtual: isVirtual))
        XCTAssertFalse(VirtualDisplayManager.shouldCaptureNativePhysicalSize(mirrorsDisplayID: 0, primaryDisplayID: 999, isVirtual: isVirtual))

        // Minimum 360x360 floor still holds on tiny visible bounds.
        let tinyVisible = CGRect(x: 0, y: 0, width: 300, height: 300)
        let tinyFit = WindowFocusManager.computeTargetFrame(
            requestedWidth: 120,
            requestedHeight: 200,
            visibleDisplayBounds: tinyVisible
        )
        XCTAssertEqual(tinyFit.width, 360)
        XCTAssertEqual(tinyFit.height, 360)

        // 2) Dry-run snapshot-once & switching invariants
        let manager = WindowFocusManager(isDryRun: true)
        let winA = WindowInfo(
            id: 5001,
            title: "Document.md",
            appName: "Notes",
            bundleId: "com.apple.Notes",
            displayId: 1,
            width: 1100,
            height: 760,
            originX: 80,
            originY: 90,
            ownerPID: 4242
        )
        let winB = WindowInfo(
            id: 5002,
            title: "Inbox",
            appName: "Mail",
            bundleId: "com.apple.mail",
            displayId: 1,
            width: 980,
            height: 700,
            originX: 120,
            originY: 110,
            ownerPID: 4343
        )

        XCTAssertTrue(manager.focusAndFit(window: winA, requestedWidth: 544, requestedHeight: 1180, visibleDisplayBounds: visible).applied)
        XCTAssertTrue(manager.hasSavedFrames)
        XCTAssertEqual(manager.savedFrame(for: winA.id)?.originalFrame, CGRect(x: 80, y: 90, width: 1100, height: 760))

        // Re-fitting the same window after rotation MUST preserve its original pre-focus bounds
        let rotatedWinA = WindowInfo(
            id: winA.id,
            title: winA.title,
            appName: winA.appName,
            bundleId: winA.bundleId,
            displayId: winA.displayId,
            width: 402,
            height: 872,
            originX: 519,
            originY: 28,
            ownerPID: winA.ownerPID
        )
        XCTAssertTrue(manager.focusAndFit(window: rotatedWinA, requestedWidth: 1180, requestedHeight: 544, visibleDisplayBounds: visible).applied)
        XCTAssertEqual(manager.savedFrame(for: winA.id)?.originalFrame, CGRect(x: 80, y: 90, width: 1100, height: 760))

        // Switching to window B restores window A first and snapshots window B
        XCTAssertTrue(manager.focusAndFit(window: winB, requestedWidth: 544, requestedHeight: 1180, visibleDisplayBounds: visible).applied)
        XCTAssertNil(manager.savedFrame(for: winA.id))
        XCTAssertEqual(manager.savedFrame(for: winB.id)?.originalFrame, CGRect(x: 120, y: 110, width: 980, height: 700))

        manager.restoreAll()
        XCTAssertFalse(manager.hasSavedFrames)

        // 2b) Clipboard-free Unicode chunking preserves CJK, Emoji surrogate pairs, tabs & newlines under 16 UTF-16 units
        let sampleText = "你好轻远控😄👍\t第二栏\n第二行测试文本超过十六个字符边界检查"
        let tokens = InputInjector.splitIntoUnicodeTokens(sampleText, maxUTF16Units: 16)
        XCTAssertTrue(tokens.contains(.tabKey))
        XCTAssertTrue(tokens.contains(.returnKey))
        var reconstructed = ""
        for token in tokens {
            switch token {
            case .unicode(let units):
                XCTAssertLessThanOrEqual(units.count, 16)
                reconstructed += String(utf16CodeUnits: units, count: units.count)
            case .returnKey:
                reconstructed += "\n"
            case .tabKey:
                reconstructed += "\t"
            }
        }
        XCTAssertEqual(reconstructed, sampleText)

        // 2c) VirtualDisplayManager supports smooth Display Scale down to 380pt logical dimension
        XCTAssertEqual(VirtualDisplayManager.minLogicalDimension, 380)
        let compact380 = VirtualDisplayManager.clampLogicalSize(width: 394, height: 854)
        XCTAssertEqual(compact380.width, 394)
        XCTAssertEqual(compact380.height, 854)

        // 3) Live loopback RemoteEngine test: focusWindow -> setVirtualDisplay preserves focus -> exitFocusWindow -> disconnect restores
        let mock = MockCaptureProvider()
        let engine = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: "win-focus-tok",
            captureSource: mock,
            inputHandler: InputInjector(isDryRun: true)
        )
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: engine.port, token: "win-focus-tok")
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        var mockWindowID: UInt32?
        var sawWindowFocusCap = false
        var sawFocusAck = false
        var sawVirtualDisplayResizeAck = false
        var sawExitAck = false
        var sawInvalidFocusReject = false
        var step = 0

        let deadline = Date().addingTimeInterval(6.0)
        while Date() < deadline {
            let msg = try await ws.receive()
            guard case .string(let text) = msg,
                  let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let type = obj["type"] as? String else {
                continue
            }

            if type == "hello" && step == 0 {
                if let caps = obj["capabilities"] as? [String: Any],
                   let features = caps["features"] as? [String] {
                    sawWindowFocusCap = features.contains("windowFocusMode")
                }
                if let wins = obj["windows"] as? [[String: Any]],
                   let firstID = wins.first?["id"] as? UInt32 ?? (wins.first?["id"] as? Int).map(UInt32.init) {
                    mockWindowID = firstID
                }
                step = 1
                try await ws.send(.string(#"{"type":"action","name":"setWindowFocusMode","params":{"enabled":"true","width":"544","height":"1180"}}"#))
            } else if type == "actionResult" {
                let name = obj["name"] as? String
                let ok = obj["ok"] as? Bool ?? false
                if name == "setWindowFocusMode" && step == 1 {
                    sawFocusAck = ok
                    XCTAssertTrue(engine.isWindowFocusModeEnabled)
                    XCTAssertEqual(engine.activeTarget, ActiveTarget(type: .window, id: mockWindowID ?? 0))
                    XCTAssertTrue(engine.hasSavedFocusWindowFrames)
                    step = 2
                    // Resizing virtual display (e.g. device rotation) MUST preserve single-window focus!
                    try await ws.send(.string(#"{"type":"action","name":"setVirtualDisplay","params":{"enabled":"true","width":"1180","height":"544"}}"#))
                } else if name == "setVirtualDisplay" && step == 2 {
                    sawVirtualDisplayResizeAck = ok
                    XCTAssertTrue(engine.isWindowFocusModeEnabled)
                    XCTAssertEqual(engine.activeTarget, ActiveTarget(type: .window, id: mockWindowID ?? 0))
                    XCTAssertTrue(engine.hasSavedFocusWindowFrames)
                    step = 3
                    try await ws.send(.string(#"{"type":"action","name":"setWindowFocusMode","params":{"enabled":"false"}}"#))
                } else if name == "setWindowFocusMode" && step == 3 {
                    sawExitAck = ok
                    XCTAssertFalse(engine.isWindowFocusModeEnabled)
                    XCTAssertEqual(engine.activeTarget.type, .display)
                    XCTAssertEqual(engine.activeTarget.id, MockCaptureProvider.mockVirtualDisplayID)
                    XCTAssertFalse(engine.hasSavedFocusWindowFrames)
                    step = 4
                    // Invalid window ID must return ok: false without corrupting focus state
                    try await ws.send(.string(#"{"type":"action","name":"focusWindow","params":{"id":"999999","width":"544","height":"1180"}}"#))
                } else if name == "focusWindow" && step == 4 {
                    sawInvalidFocusReject = !ok
                    XCTAssertFalse(engine.hasSavedFocusWindowFrames)
                    // Re-enter focus mode once more, then disconnect to verify disconnect cleanup
                    step = 5
                    try await ws.send(.string(#"{"type":"action","name":"setWindowFocusMode","params":{"enabled":"true","width":"544","height":"1180"}}"#))
                } else if name == "setWindowFocusMode" && step == 5 {
                    XCTAssertTrue(ok)
                    XCTAssertTrue(engine.isWindowFocusModeEnabled)
                    XCTAssertTrue(engine.hasSavedFocusWindowFrames)
                    break
                }
            }
        }

        XCTAssertTrue(sawWindowFocusCap, "hello.capabilities.features must advertise windowFocus & windowFocusMode")
        XCTAssertTrue(sawFocusAck)
        XCTAssertTrue(sawVirtualDisplayResizeAck)
        XCTAssertTrue(sawExitAck)
        XCTAssertTrue(sawInvalidFocusReject)

        // Disconnect must restore saved window bounds, disable focus mode, AND reset activeTarget back to display
        ws.cancel(with: .normalClosure, reason: nil)
        for _ in 0..<40 where engine.hasSavedFocusWindowFrames || engine.activeTarget.type == .window || engine.isWindowFocusModeEnabled {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertFalse(engine.isWindowFocusModeEnabled)
        XCTAssertFalse(engine.hasSavedFocusWindowFrames, "Disconnect must restore all saved focus window frames")
        XCTAssertEqual(engine.activeTarget.type, .display, "Disconnect must reset activeTarget to display")
    }

    @MainActor
    func testConcurrentVirtualDisplayAndWindowFocusModePreservesFocusAndFrames() async throws {
        // Reproduces the 2026-12-25 race deterministically by parking `selectTarget` inside an
        // in-flight action until the overlapping action arrives on the host, verifying all three
        // interleavings: VD(on)+Focus(on), Focus(on)+VD(on), and VD(off)+Focus(on).
        final class GatedMockCaptureSource: CaptureSource, @unchecked Sendable {
            let inner: MockCaptureProvider
            private let gateLock = OSAllocatedUnfairLock<(
                armNextSelectTarget: Bool,
                parkedWaiter: CheckedContinuation<Void, Never>?,
                releaseContinuation: CheckedContinuation<Void, Never>?
            )>(initialState: (false, nil, nil))

            init(_ inner: MockCaptureProvider) { self.inner = inner }
            var isMock: Bool { true }
            var onFrame: (@Sendable (CapturedFrame) -> Void)? {
                get { inner.onFrame }
                set { inner.onFrame = newValue }
            }
            var onAudio: (@Sendable (CMSampleBuffer) -> Void)? {
                get { inner.onAudio }
                set { inner.onAudio = newValue }
            }
            var onStreamInterrupted: (@Sendable (ActiveTarget, Error?) -> Void)? {
                get { inner.onStreamInterrupted }
                set { inner.onStreamInterrupted = newValue }
            }
            var onDiagnosticEvent: (@Sendable (String, String) -> Void)? {
                get { inner.onDiagnosticEvent }
                set { inner.onDiagnosticEvent = newValue }
            }
            func latestFrame() -> CapturedFrame? { inner.latestFrame() }
            func refreshTargets() async throws -> TargetCatalog { try await inner.refreshTargets() }
            func start(target: ActiveTarget?) async throws -> TargetCatalog { try await inner.start(target: target) }
            func stop() async { await inner.stop() }
            func setShowsCursor(_ shows: Bool) async { await inner.setShowsCursor(shows) }
            func setAudioEnabled(_ enabled: Bool) async { await inner.setAudioEnabled(enabled) }
            func setExcludedWindowIDs(_ ids: Set<CGWindowID>) async { await inner.setExcludedWindowIDs(ids) }
            func syncLiveBounds(for target: ActiveTarget) -> CGRect? { inner.syncLiveBounds(for: target) }
            func focusWindowIfNeeded(for target: ActiveTarget) async { await inner.focusWindowIfNeeded(for: target) }
            func noteUserInput() { inner.noteUserInput() }

            func armNextSelectTargetPark() {
                gateLock.withLock { $0.armNextSelectTarget = true }
            }

            func waitUntilSelectTargetParked() async {
                await withCheckedContinuation { cont in
                    let alreadyParked = gateLock.withLock { state -> Bool in
                        if state.releaseContinuation != nil { return true }
                        state.parkedWaiter = cont
                        return false
                    }
                    if alreadyParked { cont.resume() }
                }
            }

            func releaseParkedSelectTarget() {
                let cont = gateLock.withLock { state -> CheckedContinuation<Void, Never>? in
                    let c = state.releaseContinuation
                    state.releaseContinuation = nil
                    return c
                }
                cont?.resume()
            }

            func selectTarget(_ target: ActiveTarget) async throws -> TargetCatalog {
                let shouldPark = gateLock.withLock { state -> Bool in
                    guard state.armNextSelectTarget else { return false }
                    state.armNextSelectTarget = false
                    return true
                }
                if shouldPark {
                    await withCheckedContinuation { cont in
                        let waiter = gateLock.withLock { state -> CheckedContinuation<Void, Never>? in
                            state.releaseContinuation = cont
                            let w = state.parkedWaiter
                            state.parkedWaiter = nil
                            return w
                        }
                        waiter?.resume()
                    }
                }
                return try await inner.selectTarget(target)
            }
        }

        let mock = MockCaptureProvider()
        let gated = GatedMockCaptureSource(mock)
        let engine = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: "race-vd-focus-tok",
            captureSource: gated,
            inputHandler: InputInjector(isDryRun: true)
        )
        try await engine.start()
        defer {
            gated.releaseParkedSelectTarget()
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: engine.port, token: "race-vd-focus-tok")
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        func receiveJSON(_ match: ([String: Any]) -> Bool) async throws -> [String: Any] {
            let deadline = Date().addingTimeInterval(5.0)
            while Date() < deadline {
                let msg = try await ws.receive()
                if case .string(let text) = msg,
                   let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                   match(obj) {
                    return obj
                }
            }
            XCTFail("Timed out waiting for matching JSON message")
            return [:]
        }

        _ = try await receiveJSON { ($0["type"] as? String) == "hello" }

        // Direction 1: `setVirtualDisplay(enabled: true)` parked mid-`selectTarget` while `setWindowFocusMode(enabled: true)` arrives.
        // Note: `handleSetVirtualDisplay` casts `captureSource as? MockCaptureProvider` in mock mode, so exercise
        // deterministic queueing with `setVirtualDisplay(enabled: false)` (which calls `selectTarget` via `CaptureSource`)
        // AND rapid back-to-back `setVirtualDisplay(enabled: true)` + `setWindowFocusMode(enabled: true)`.
        gated.armNextSelectTargetPark()
        try await ws.send(.string(#"{"type":"action","name":"setVirtualDisplay","params":{"enabled":"false"}}"#))
        await gated.waitUntilSelectTargetParked()
        // Send `setWindowFocusMode(enabled: true)` while `setVirtualDisplay(enabled: false)` is actively suspended inside teardown!
        try await ws.send(.string(#"{"type":"action","name":"setWindowFocusMode","params":{"enabled":"true","width":"678","height":"986"}}"#))
        try await Task.sleep(nanoseconds: 40_000_000)
        gated.releaseParkedSelectTarget()

        var sawVDOff = false
        var sawFocusAfterVDOff = false
        while !(sawVDOff && sawFocusAfterVDOff) {
            let ack = try await receiveJSON { ($0["type"] as? String) == "actionResult" }
            let name = ack["name"] as? String
            let ok = ack["ok"] as? Bool ?? false
            if name == "setVirtualDisplay" {
                XCTAssertTrue(ok)
                sawVDOff = true
            } else if name == "setWindowFocusMode" {
                XCTAssertTrue(ok)
                sawFocusAfterVDOff = true
            }
        }
        XCTAssertTrue(engine.isWindowFocusModeEnabled, "Waiting setWindowFocusMode must not be dropped by preceding setVirtualDisplay(enabled: false)")
        XCTAssertEqual(engine.activeTarget.type, .window)
        XCTAssertTrue(engine.hasSavedFocusWindowFrames)

        // Direction 2: `setWindowFocusMode(enabled: true)` parked mid-`selectTarget` while a follow-up `setWindowFocusMode(enabled: false)` arrives.
        try await ws.send(.string(#"{"type":"action","name":"setWindowFocusMode","params":{"enabled":"false"}}"#))
        _ = try await receiveJSON { ($0["type"] as? String) == "actionResult" && ($0["name"] as? String) == "setWindowFocusMode" }

        gated.armNextSelectTargetPark()
        try await ws.send(.string(#"{"type":"action","name":"setWindowFocusMode","params":{"enabled":"true","width":"678","height":"986"}}"#))
        await gated.waitUntilSelectTargetParked()
        try await ws.send(.string(#"{"type":"action","name":"setWindowFocusMode","params":{"enabled":"false"}}"#))
        try await Task.sleep(nanoseconds: 40_000_000)
        gated.releaseParkedSelectTarget()

        let exitAck = try await receiveJSON { ($0["type"] as? String) == "actionResult" && ($0["name"] as? String) == "setWindowFocusMode" }
        XCTAssertEqual(exitAck["ok"] as? Bool, true)
        XCTAssertFalse(engine.isWindowFocusModeEnabled)
        XCTAssertEqual(engine.activeTarget.type, .display)
        XCTAssertFalse(engine.hasSavedFocusWindowFrames)

        // Direction 3: Back-to-back `setVirtualDisplay(enabled: true)` + `setWindowFocusMode(enabled: true)` on a plain MockCaptureProvider.
        let engine2 = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: "race-vd-focus-tok-2",
            captureSource: MockCaptureProvider(),
            inputHandler: InputInjector(isDryRun: true)
        )
        try await engine2.start()
        defer {
            Task { @MainActor in await engine2.stop() }
        }
        let ws2 = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: engine2.port, token: "race-vd-focus-tok-2")
        defer { ws2.cancel(with: .normalClosure, reason: nil) }
        func receiveJSON2(_ match: ([String: Any]) -> Bool) async throws -> [String: Any] {
            let deadline = Date().addingTimeInterval(5.0)
            while Date() < deadline {
                let msg = try await ws2.receive()
                if case .string(let text) = msg,
                   let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                   match(obj) {
                    return obj
                }
            }
            XCTFail("Timed out waiting for matching JSON message on ws2")
            return [:]
        }
        _ = try await receiveJSON2 { ($0["type"] as? String) == "hello" }

        try await ws2.send(.string(#"{"type":"action","name":"setVirtualDisplay","params":{"enabled":"true","width":"678","height":"986"}}"#))
        try await ws2.send(.string(#"{"type":"action","name":"setWindowFocusMode","params":{"enabled":"true","width":"678","height":"986"}}"#))
        var sawVD2 = false
        var sawFocus2 = false
        while !(sawVD2 && sawFocus2) {
            let ack = try await receiveJSON2 { ($0["type"] as? String) == "actionResult" }
            let name = ack["name"] as? String
            let ok = ack["ok"] as? Bool ?? false
            if name == "setVirtualDisplay" {
                XCTAssertTrue(ok)
                sawVD2 = true
            } else if name == "setWindowFocusMode" {
                XCTAssertTrue(ok)
                sawFocus2 = true
            }
        }
        XCTAssertTrue(engine2.isWindowFocusModeEnabled)
        XCTAssertEqual(engine2.activeTarget.type, .window)
        XCTAssertTrue(engine2.hasSavedFocusWindowFrames)

        // Follow-up `setVirtualDisplay(enabled: true)` right after `setWindowFocusMode(enabled: true)` keeps focus intact.
        try await ws2.send(.string(#"{"type":"action","name":"setVirtualDisplay","params":{"enabled":"true","width":"986","height":"678"}}"#))
        let vdResizeAck = try await receiveJSON2 { ($0["type"] as? String) == "actionResult" && ($0["name"] as? String) == "setVirtualDisplay" }
        XCTAssertEqual(vdResizeAck["ok"] as? Bool, true)
        XCTAssertTrue(engine2.isWindowFocusModeEnabled)
        XCTAssertEqual(engine2.activeTarget.type, .window)
        XCTAssertTrue(engine2.hasSavedFocusWindowFrames)
    }

    @MainActor
    func testWindowFocusModeOverlayPassThroughAndReturn() async throws {
        let mock = MockCaptureProvider()
        let engine = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: "win-overlay-tok",
            captureSource: mock,
            inputHandler: InputInjector(isDryRun: true)
        )
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: engine.port, token: "win-overlay-tok")
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        func receiveJSON(matching predicate: ([String: Any]) -> Bool) async throws -> [String: Any] {
            let deadline = Date().addingTimeInterval(5.0)
            while Date() < deadline {
                let msg = try await ws.receive()
                if case .string(let text) = msg,
                   let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                   predicate(obj) {
                    return obj
                }
            }
            XCTFail("Timed out waiting for matching WebSocket message")
            return [:]
        }

        // 1) Wait for hello and enter Single-Window Focus Mode
        let hello = try await receiveJSON { ($0["type"] as? String) == "hello" }
        let wins = try XCTUnwrap(hello["windows"] as? [[String: Any]])
        let mockWindowID = try XCTUnwrap(
            (wins.first?["id"] as? UInt32) ?? (wins.first?["id"] as? Int).map(UInt32.init)
        )

        try await ws.send(.string(#"{"type":"action","name":"setWindowFocusMode","params":{"enabled":"true","width":"544","height":"1180"}}"#))
        let focusAck = try await receiveJSON { ($0["type"] as? String) == "actionResult" && ($0["name"] as? String) == "setWindowFocusMode" }
        XCTAssertEqual(focusAck["ok"] as? Bool, true)
        XCTAssertTrue(engine.isWindowFocusModeEnabled)
        XCTAssertFalse(engine.isShowingFocusOverlay)
        XCTAssertEqual(engine.activeTarget, ActiveTarget(type: .window, id: mockWindowID))
        XCTAssertTrue(engine.hasSavedFocusWindowFrames)

        // 2) Trigger Launchpad -> temporary full-display pass-through while preserving focus mode & saved frames
        try await ws.send(.string(#"{"type":"action","name":"launchpad","params":{}}"#))
        let launchpadOpenAck = try await receiveJSON { ($0["type"] as? String) == "actionResult" && ($0["name"] as? String) == "launchpad" }
        XCTAssertEqual(launchpadOpenAck["ok"] as? Bool, true)
        XCTAssertTrue(engine.isWindowFocusModeEnabled)
        XCTAssertTrue(engine.isShowingFocusOverlay)
        XCTAssertEqual(engine.activeTarget.type, .display)
        XCTAssertTrue(engine.hasSavedFocusWindowFrames, "Overlay pass-through must NOT restore saved window frames")

        // 2b) Rotating / resizing virtual display while overlay is open MUST preserve focus mode, overlay state, and saved frames!
        try await ws.send(.string(#"{"type":"action","name":"setVirtualDisplay","params":{"enabled":"true","width":"1180","height":"544"}}"#))
        let overlayResizeAck = try await receiveJSON { ($0["type"] as? String) == "actionResult" && ($0["name"] as? String) == "setVirtualDisplay" }
        XCTAssertEqual(overlayResizeAck["ok"] as? Bool, true)
        XCTAssertTrue(engine.isWindowFocusModeEnabled, "Virtual display resize during overlay must NOT exit Window Focus Mode")
        XCTAssertTrue(engine.isShowingFocusOverlay, "Virtual display resize during overlay must preserve overlay pass-through")
        XCTAssertEqual(engine.activeTarget, ActiveTarget(type: .display, id: MockCaptureProvider.mockVirtualDisplayID))
        XCTAssertTrue(engine.hasSavedFocusWindowFrames, "Virtual display resize during overlay must NOT restore saved window frames")

        // 3) Trigger Launchpad again -> toggles overlay closed & snaps back to pre-overlay focused window
        try await ws.send(.string(#"{"type":"action","name":"launchpad","params":{}}"#))
        let launchpadCloseAck = try await receiveJSON { ($0["type"] as? String) == "actionResult" && ($0["name"] as? String) == "launchpad" }
        XCTAssertEqual(launchpadCloseAck["ok"] as? Bool, true)
        XCTAssertTrue(engine.isWindowFocusModeEnabled)
        XCTAssertFalse(engine.isShowingFocusOverlay)
        XCTAssertEqual(engine.activeTarget, ActiveTarget(type: .window, id: mockWindowID))
        XCTAssertTrue(engine.hasSavedFocusWindowFrames)

        // 3b) Show Desktop -> temporary full-display pass-through & toggle back to focused window
        try await ws.send(.string(#"{"type":"action","name":"showDesktop","params":{}}"#))
        let showDesktopOpen = try await receiveJSON { ($0["type"] as? String) == "actionResult" && ($0["name"] as? String) == "showDesktop" }
        XCTAssertEqual(showDesktopOpen["ok"] as? Bool, true)
        XCTAssertTrue(engine.isShowingFocusOverlay)
        XCTAssertEqual(engine.activeTarget.type, .display)

        try await ws.send(.string(#"{"type":"action","name":"showDesktop","params":{}}"#))
        let showDesktopClose = try await receiveJSON { ($0["type"] as? String) == "actionResult" && ($0["name"] as? String) == "showDesktop" }
        XCTAssertEqual(showDesktopClose["ok"] as? Bool, true)
        XCTAssertFalse(engine.isShowingFocusOverlay)
        XCTAssertEqual(engine.activeTarget, ActiveTarget(type: .window, id: mockWindowID))

        // 4) Mission Control + Escape -> enters overlay then snaps back after ~220ms
        try await ws.send(.string(#"{"type":"action","name":"missionControl","params":{}}"#))
        let mcAck = try await receiveJSON { ($0["type"] as? String) == "actionResult" && ($0["name"] as? String) == "missionControl" }
        XCTAssertEqual(mcAck["ok"] as? Bool, true)
        XCTAssertTrue(engine.isShowingFocusOverlay)
        XCTAssertEqual(engine.activeTarget.type, .display)

        try await ws.send(.string(#"{"type":"keyCombo","key":"Escape","code":"Escape","modifiers":[]}"#))
        for _ in 0..<40 where engine.isShowingFocusOverlay || engine.activeTarget != ActiveTarget(type: .window, id: mockWindowID) {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertTrue(engine.isWindowFocusModeEnabled)
        XCTAssertFalse(engine.isShowingFocusOverlay)
        XCTAssertEqual(engine.activeTarget, ActiveTarget(type: .window, id: mockWindowID))

        // 5) Cmd+Space Spotlight + Return -> enters overlay then snaps back after ~350ms
        try await ws.send(.string(#"{"type":"keyCombo","key":" ","code":"Space","modifiers":["command"]}"#))
        for _ in 0..<40 where !engine.isShowingFocusOverlay || engine.activeTarget.type != .display {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(engine.isWindowFocusModeEnabled)
        XCTAssertTrue(engine.isShowingFocusOverlay)
        XCTAssertEqual(engine.activeTarget.type, .display)
        XCTAssertTrue(engine.hasSavedFocusWindowFrames)

        try await ws.send(.string(#"{"type":"keyCombo","key":"Enter","code":"Enter","modifiers":[]}"#))
        for _ in 0..<45 where engine.isShowingFocusOverlay || engine.activeTarget != ActiveTarget(type: .window, id: mockWindowID) {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertTrue(engine.isWindowFocusModeEnabled)
        XCTAssertFalse(engine.isShowingFocusOverlay)
        XCTAssertEqual(engine.activeTarget, ActiveTarget(type: .window, id: mockWindowID))

        // 5b) Cmd+Space Spotlight + click -> enters overlay then snaps back after ~550ms
        try await ws.send(.string(#"{"type":"keyCombo","key":" ","code":"Space","modifiers":["command"]}"#))
        for _ in 0..<40 where !engine.isShowingFocusOverlay || engine.activeTarget.type != .display {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(engine.isShowingFocusOverlay)

        try await ws.send(.string(#"{"type":"click","x":0.5,"y":0.5,"button":"left","clickCount":1}"#))
        for _ in 0..<50 where engine.isShowingFocusOverlay || engine.activeTarget != ActiveTarget(type: .window, id: mockWindowID) {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertTrue(engine.isWindowFocusModeEnabled)
        XCTAssertFalse(engine.isShowingFocusOverlay)
        XCTAssertEqual(engine.activeTarget, ActiveTarget(type: .window, id: mockWindowID))

        // 6) App Expose while overlay active -> disconnect cleans up overlay, focus mode & saved frames
        try await ws.send(.string(#"{"type":"action","name":"appExpose","params":{}}"#))
        let exposeAck = try await receiveJSON { ($0["type"] as? String) == "actionResult" && ($0["name"] as? String) == "appExpose" }
        XCTAssertEqual(exposeAck["ok"] as? Bool, true)
        XCTAssertTrue(engine.isShowingFocusOverlay)

        ws.cancel(with: .normalClosure, reason: nil)
        for _ in 0..<40 where engine.isShowingFocusOverlay || engine.isWindowFocusModeEnabled || engine.hasSavedFocusWindowFrames {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertFalse(engine.isShowingFocusOverlay)
        XCTAssertFalse(engine.isWindowFocusModeEnabled)
        XCTAssertFalse(engine.hasSavedFocusWindowFrames)
    }

    @MainActor
    func testConcurrentPrivacyModeAndAudioEnableDoNotCancelPrivacyBroadcast() async throws {
        let engine = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: "audio-priv-tok",
            captureSource: MockCaptureProvider(),
            inputHandler: InputInjector(isDryRun: true)
        )
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: engine.port, token: "audio-priv-tok")
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        // Wait for hello
        let helloDeadline = Date().addingTimeInterval(4.0)
        while Date() < helloDeadline {
            if case .string(let text) = try await ws.receive(),
               let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
               (obj["type"] as? String) == "hello" {
                break
            }
        }

        // Send setPrivacyMode(true) and setAudio(true) back-to-back as iOS does on connect.
        try await ws.send(.string(#"{"type":"action","name":"setPrivacyMode","params":{"enabled":"true"}}"#))
        try await ws.send(.string(#"{"type":"action","name":"setAudio","params":{"enabled":"true","muteMac":"true"}}"#))

        var sawPrivacyStateTrue = false
        var sawPrivacyResult = false
        var sawAudioResult = false
        let deadline = Date().addingTimeInterval(4.0)
        while Date() < deadline && !(sawPrivacyStateTrue && sawPrivacyResult && sawAudioResult) {
            if case .string(let text) = try await ws.receive(),
               let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
               let type = obj["type"] as? String {
                if type == "privacyState", (obj["enabled"] as? Bool) == true {
                    sawPrivacyStateTrue = true
                } else if type == "actionResult" {
                    let name = obj["name"] as? String
                    if name == "setPrivacyMode", (obj["ok"] as? Bool) == true {
                        sawPrivacyResult = true
                    } else if name == "setAudio", (obj["ok"] as? Bool) == true {
                        sawAudioResult = true
                    }
                }
            }
        }

        XCTAssertTrue(sawPrivacyStateTrue, "Concurrent setAudio must NOT cancel setPrivacyMode's privacyState broadcast")
        XCTAssertTrue(sawPrivacyResult)
        XCTAssertTrue(sawAudioResult)
        XCTAssertTrue(engine.isPrivacyModeEnabled)
        XCTAssertTrue(engine.isAudioEnabled)
    }

    func testSkippedTrailingFrameFlushesImmediatelyOnAck() throws {
        let (connection, _, tracker) = Self.makeDummyTracker()
        defer { connection.cancel() }

        // Fill the 4-frame LAN window.
        let f1 = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [CGRect(x: 10, y: 10, width: 40, height: 20)]))
        XCTAssertEqual(f1.priorSkipped, .none)
        let f2 = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [CGRect(x: 50, y: 10, width: 40, height: 20)]))
        XCTAssertEqual(f2.priorSkipped, .none)
        let f3 = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [CGRect(x: 90, y: 10, width: 40, height: 20)]))
        XCTAssertEqual(f3.priorSkipped, .none)
        let f4 = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [CGRect(x: 130, y: 10, width: 40, height: 20)]))
        XCTAssertEqual(f4.priorSkipped, .none)

        // Two trailing frames arrive while window is full (e.g. final text chunk + Return sent bubble).
        let r3 = CGRect(x: 100, y: 200, width: 120, height: 40)
        let r4 = CGRect(x: 120, y: 80, width: 200, height: 60)
        XCTAssertNil(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [r3]))
        XCTAssertNil(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [r4]))

        // First ACK immediately returns the coalesced union of skipped dirty rects so the screen never stalls 140ms.
        let flushed = tracker.handleAck(frameId: f1.frameId)
        XCTAssertEqual(flushed, .rects(r3.union(r4)))

        // Subsequent ACKs see nothing left pending.
        XCTAssertNil(tracker.handleAck(frameId: f2.frameId))
        XCTAssertNil(tracker.handleAck(frameId: f3.frameId))
        XCTAssertNil(tracker.handleAck(frameId: f4.frameId))
    }

    // MARK: - 42. Zero-Dep QOI+LZFSE Lossless Codec, Hardware HEVC 4:4:4 vs 4:2:0 Benchmark, OWD & Burst CC

    private static func makeSyntheticBGRAPixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ]
        var pb: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb) == kCVReturnSuccess,
              let pb else { return nil }
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        for y in 0..<height {
            let row = base.advanced(by: y * bpr)
            for x in 0..<width {
                let off = x * 4
                let (r, g, b): (UInt8, UInt8, UInt8) =
                    y < 12 ? (242, 242, 246)
                    : x < 32 ? ((x + y) % 5 == 0 ? (80, 180, 255) : (30, 32, 38))
                    : y > height - 20 ? (UInt8((x * 255) / max(1, width)), UInt8((y * 255) / max(1, height)), 180)
                    : ((x % 7 == 0 && y % 5 == 0) ? (215, 38, 56) : (250, 251, 253))
                row[off] = b; row[off + 1] = g; row[off + 2] = r; row[off + 3] = 255
            }
        }
        return pb
    }

    private static func decodeQOILZFSE(_ compressed: Data) -> (width: Int, height: Int, rgba: Data)? {
        guard compressed.count > 4 else { return nil }
        let rawLen = Int(UInt32(compressed[0]) << 24 | UInt32(compressed[1]) << 16 | UInt32(compressed[2]) << 8 | UInt32(compressed[3]))
        guard rawLen >= 22, rawLen <= 64 * 1024 * 1024 else { return nil }
        var qoi = Data(count: rawLen)
        let got = qoi.withUnsafeMutableBytes { dst in
            compressed.withUnsafeBytes { src in
                compression_decode_buffer(
                    dst.baseAddress!.assumingMemoryBound(to: UInt8.self), rawLen,
                    src.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: 4), compressed.count - 4,
                    nil, COMPRESSION_LZFSE
                )
            }
        }
        guard got == rawLen, qoi[0] == 0x71, qoi[1] == 0x6F, qoi[2] == 0x69, qoi[3] == 0x66 else { return nil }
        let w = Int(UInt32(qoi[4]) << 24 | UInt32(qoi[5]) << 16 | UInt32(qoi[6]) << 8 | UInt32(qoi[7]))
        let h = Int(UInt32(qoi[8]) << 24 | UInt32(qoi[9]) << 16 | UInt32(qoi[10]) << 8 | UInt32(qoi[11]))
        guard w > 0, h > 0 else { return nil }
        var rgba = Data(count: w * h * 4)
        var index = [UInt8](repeating: 0, count: 64 * 4)
        var (r, g, b, a): (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 255)
        var p = 14, run = 0
        let end = rawLen - 8
        qoi.withUnsafeBytes { rawSrc in
            rgba.withUnsafeMutableBytes { rawDst in
                let src = rawSrc.baseAddress!.assumingMemoryBound(to: UInt8.self)
                let dst = rawDst.baseAddress!.assumingMemoryBound(to: UInt8.self)
                for out in stride(from: 0, to: w * h * 4, by: 4) {
                    if run > 0 {
                        run -= 1
                    } else if p < end {
                        let b1 = src[p]; p += 1
                        if b1 == 0xFE, p + 2 < end {
                            r = src[p]; g = src[p + 1]; b = src[p + 2]; p += 3
                        } else if b1 == 0xFF, p + 3 < end {
                            r = src[p]; g = src[p + 1]; b = src[p + 2]; a = src[p + 3]; p += 4
                        } else if (b1 & 0xC0) == 0x00 {
                            let idx = Int(b1 & 0x3F) * 4
                            r = index[idx]; g = index[idx + 1]; b = index[idx + 2]; a = index[idx + 3]
                        } else if (b1 & 0xC0) == 0x40 {
                            r = r &+ ((b1 >> 4) & 0x03) &- 2
                            g = g &+ ((b1 >> 2) & 0x03) &- 2
                            b = b &+ (b1 & 0x03) &- 2
                        } else if (b1 & 0xC0) == 0x80, p < end {
                            let b2 = src[p]; p += 1
                            let vg = Int(b1 & 0x3F) - 32
                            r = r &+ UInt8(truncatingIfNeeded: vg - 8 + Int((b2 >> 4) & 0x0F))
                            g = g &+ UInt8(truncatingIfNeeded: vg)
                            b = b &+ UInt8(truncatingIfNeeded: vg - 8 + Int(b2 & 0x0F))
                        } else {
                            run = Int(b1 & 0x3F)
                        }
                        let idx = ((Int(r) * 3 + Int(g) * 5 + Int(b) * 7 + Int(a) * 11) & 63) * 4
                        index[idx] = r; index[idx + 1] = g; index[idx + 2] = b; index[idx + 3] = a
                    }
                    dst[out] = r; dst[out + 1] = g; dst[out + 2] = b; dst[out + 3] = a
                }
            }
        }
        return (w, h, rgba)
    }

    func testQOILZFSERoundtripAndCrispTile() throws {
        let w = 128, h = 64
        let pb = try XCTUnwrap(Self.makeSyntheticBGRAPixelBuffer(width: w, height: h))

        // 1) Bit-exact QOI+LZFSE encode & decode roundtrip directly from 32BGRA CVPixelBuffer
        let qoiPayload = try XCTUnwrap(QOICodec.encodePixelBufferBGRA32ToQOILZFSE(pb, cropX: 0, cropY: 0, cropW: w, cropH: h))
        let decoded = try XCTUnwrap(Self.decodeQOILZFSE(qoiPayload))
        XCTAssertEqual(decoded.width, w)
        XCTAssertEqual(decoded.height, h)
        XCTAssertEqual(decoded.rgba.count, w * h * 4)

        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let srcBase = try XCTUnwrap(CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self))
        let srcBPR = CVPixelBufferGetBytesPerRow(pb)
        decoded.rgba.withUnsafeBytes { raw in
            let dst = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
            for y in 0..<h {
                for x in 0..<w {
                    let s = y * srcBPR + x * 4, d = (y * w + x) * 4
                    XCTAssertEqual(dst[d], srcBase[s + 2])
                    XCTAssertEqual(dst[d + 1], srcBase[s + 1])
                    XCTAssertEqual(dst[d + 2], srcBase[s])
                    XCTAssertEqual(dst[d + 3], 255)
                }
            }
        }

        // 2) Viewport crisp tile (PNG vs QOI+LZFSE) + micro-dirty patch wire headers
        let frame = CapturedFrame(
            image: nil, pixelBuffer: pb, nativeWidth: w, nativeHeight: h,
            target: ActiveTarget(type: .display, id: 1),
            logicalBounds: CGRect(x: 0, y: 0, width: w / 2, height: h / 2), timestampMs: 1234
        )
        let encoder = ImageIOFrameEncoder()
        let pngPacket = try XCTUnwrap(encoder.encodeViewportCrisp(
            frame: frame, frameId: 1, viewport: .full, maxLongEdge: 3840, pngByteBudget: 8_000_000,
            jpegFallbackQuality: 0.95, forced: true, preferQOILZFSE: false
        ))
        XCTAssertEqual(try FrameCodec.unpack(pngPacket).header.encoding, .png)

        let qoiPacket = try XCTUnwrap(encoder.encodeViewportCrisp(
            frame: frame, frameId: 2, viewport: .full, maxLongEdge: 3840, pngByteBudget: 8_000_000,
            jpegFallbackQuality: 0.95, forced: true, preferQOILZFSE: true
        ))
        let unpackedQoi = try FrameCodec.unpack(qoiPacket)
        XCTAssertEqual(unpackedQoi.header.frameType, .viewportCrisp)
        XCTAssertEqual(unpackedQoi.header.encoding, .qoiLzfse)
        XCTAssertTrue(unpackedQoi.header.flags.contains(.retinaNativeCrop))

        let patchPacket = try XCTUnwrap(encoder.encodeLosslessDirtyRectPatch(
            frame: frame, frameId: 3, dirtyRect: CGRect(x: 32, y: 16, width: 32, height: 16),
            maxBytes: 300_000, preferQOILZFSE: true
        ))
        let unpackedPatch = try FrameCodec.unpack(patchPacket)
        XCTAssertEqual(unpackedPatch.header.frameType, .dirtyRectPatch)
        XCTAssertEqual(unpackedPatch.header.encoding, .qoiLzfse)
    }

    func testHardwareHEVC444Encode() throws {
        guard HardwareVideoEncoder.supportsHardwareHEVC444 else {
            throw XCTSkip("Host does not expose hardware HEVC Main 4:4:4")
        }
        let pb = try XCTUnwrap(Self.makeSyntheticBGRAPixelBuffer(width: 256, height: 128))
        let encoder = HardwareVideoEncoder()
        defer { encoder.reset() }

        let idr = try XCTUnwrap(encoder.encode(pixelBuffer: pb, preferredCodec: .hevc444, maxLongEdge: 256, bitrateBps: 12_000_000, quality: 0.90, forceKeyframe: true))
        XCTAssertEqual(idr.codec, .hevc444)
        XCTAssertEqual(idr.codec.statsCodecName, "videotoolbox-hevc-444")
        XCTAssertTrue(idr.isHardwareAccelerated)
        XCTAssertTrue(idr.isKeyframe)
        let nals = Self.extractAnnexBNALTypes(from: idr.annexBData, isHEVC: true)
        XCTAssertTrue(nals.contains(32) && nals.contains(33) && nals.contains(34), "HEVC 4:4:4 IDR must contain VPS/SPS/PPS, got \(nals)")

        let delta = try XCTUnwrap(encoder.encode(pixelBuffer: pb, preferredCodec: .hevc444, maxLongEdge: 256, bitrateBps: 12_000_000, quality: 0.90, forceKeyframe: false))
        XCTAssertEqual(delta.codec, .hevc444)
        XCTAssertFalse(delta.isKeyframe)
        XCTAssertFalse(delta.annexBData.isEmpty)
    }

    func testOWDQueueDelayBackoffBurstDeliveryRampUpScrollAccumulatorAndCapabilities() throws {
        // 1) ClientHelloCapabilities & AckMessage.recvTimeUs backwards-compatible wire parsing
        let modernHello = ClientControlMessage.parse(jsonText: #"{"type":"clientHello","capabilities":{"webcodecs":true,"hevc":true,"hevc444":true,"hevc42210":true,"crispQoiLzfse":true,"decoupledCursor":true,"dirtyRects":true}}"#)
        if case .clientHello(let caps) = modernHello {
            XCTAssertTrue(caps.hevc444)
            XCTAssertTrue(caps.hevc42210)
            XCTAssertTrue(caps.crispQoiLzfse)
            if HardwareVideoEncoder.supportsHardwareHEVC444 {
                XCTAssertEqual(RemoteEngine.preferredVideoCodec(for: caps), .hevc444)
            }
        } else {
            XCTFail("Expected clientHello")
        }
        let legacyHello = ClientControlMessage.parse(jsonText: #"{"type":"clientHello","capabilities":{"webcodecs":true,"hevc":true}}"#)
        if case .clientHello(let caps) = legacyHello {
            XCTAssertFalse(caps.hevc444)
            XCTAssertFalse(caps.hevc42210)
            XCTAssertFalse(caps.crispQoiLzfse)
            XCTAssertEqual(RemoteEngine.preferredVideoCodec(for: caps), .hevc)
        } else {
            XCTFail("Expected legacy clientHello")
        }

        let ackWithOWD = ClientControlMessage.parse(jsonText: #"{"type":"ack","frameId":7,"frameType":3,"recvTimeUs":987654321}"#)
        if case .ack(let fid, _, _, _, let recvUs) = ackWithOWD {
            XCTAssertEqual(fid, 7)
            XCTAssertEqual(recvUs, 987_654_321)
        } else {
            XCTFail("Expected ack with recvTimeUs")
        }

        // 2) Post-encode dispatch timestamping excludes Mac encode duration from RTT/OWD,
        //    and OWD backoff requires cross-RTT sustained queuing (no single-flight burst sawtooth!).
        let (conn, _, tracker) = Self.makeDummyTracker(remoteIP: "192.168.1.50")
        defer { conn.cancel() }
        let startBps = tracker.currentBitrateBps
        let t0 = Date()

        // 2a) Simulate 22ms Mac encode time between reserve and post-encode dispatch:
        //     RTT & OWD must measure ONLY the 6ms wire transit, NOT 28ms!
        let f1 = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: t0, sentTimeUs: 1_000_000))
        tracker.markDynamicDispatchTime(frameId: f1.frameId, videoBytes: 120_000, now: t0.addingTimeInterval(0.022), sentTimeUs: 1_022_000)
        _ = tracker.handleAck(frameId: f1.frameId, recvTimeUs: 51_028_000, now: t0.addingTimeInterval(0.028))
        XCTAssertEqual(tracker.currentRTTMs ?? 999, 6.0, accuracy: 0.5, "Post-encode dispatch timestamp must exclude 22ms Mac encode time from RTT")

        // 2b) Single-frame 28ms OWD jitter must NOT slash bitrate!
        let f2 = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: t0.addingTimeInterval(0.10), sentTimeUs: 1_100_000))
        tracker.markDynamicDispatchTime(frameId: f2.frameId, videoBytes: 120_000, now: t0.addingTimeInterval(0.10), sentTimeUs: 1_100_000)
        _ = tracker.handleAck(frameId: f2.frameId, recvTimeUs: 51_134_000, now: t0.addingTimeInterval(0.134)) // +28ms OWD (1 frame only)
        _ = tracker.sampleStats(now: t0.addingTimeInterval(1.0))
        XCTAssertEqual(tracker.currentBitrateBps, startBps, "Single isolated 28ms OWD jitter frame must NOT trigger backoff")

        // 2c) Single-flight 65ms Wi-Fi/AWDL burst (3 in-flight frames all sent before first elevated ACK,
        //     then draining on next flight) plus an isolated 131ms spike must NOT trigger false owdBackoff!
        let fClean = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: t0.addingTimeInterval(1.10), sentTimeUs: 2_100_000))
        tracker.markDynamicDispatchTime(frameId: fClean.frameId, videoBytes: 120_000, now: t0.addingTimeInterval(1.10), sentTimeUs: 2_100_000)
        _ = tracker.handleAck(frameId: fClean.frameId, recvTimeUs: 52_106_000, now: t0.addingTimeInterval(1.106)) // 0ms queue
        for idx in 0..<3 {
            let sentOffset = 1.20 + Double(idx) * 0.016
            let sentUs = UInt64(2_200_000 + idx * 16_000)
            let ackOffset = 1.270 + Double(idx) * 0.004 // all 3 sent < 1.270 (same flight!)
            let recvUs = UInt64(52_270_000 + idx * 4_000)
            let fb = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: t0.addingTimeInterval(sentOffset), sentTimeUs: sentUs))
            tracker.markDynamicDispatchTime(frameId: fb.frameId, videoBytes: 120_000, now: t0.addingTimeInterval(sentOffset), sentTimeUs: sentUs)
            _ = tracker.handleAck(frameId: fb.frameId, recvTimeUs: recvUs, now: t0.addingTimeInterval(ackOffset))
        }
        // Next flight after the AWDL pause drains cleanly and clears the streak.
        let fPostBurst = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: t0.addingTimeInterval(1.28), sentTimeUs: 2_280_000))
        tracker.markDynamicDispatchTime(frameId: fPostBurst.frameId, videoBytes: 120_000, now: t0.addingTimeInterval(1.28), sentTimeUs: 2_280_000)
        _ = tracker.handleAck(frameId: fPostBurst.frameId, recvTimeUs: 52_286_000, now: t0.addingTimeInterval(1.286))
        // Even a single un-drained 131ms (128 TU) AWDL spike right before sampleStats must NOT trigger backoff.
        let fSpike131 = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: t0.addingTimeInterval(1.50), sentTimeUs: 2_500_000))
        tracker.markDynamicDispatchTime(frameId: fSpike131.frameId, videoBytes: 120_000, now: t0.addingTimeInterval(1.50), sentTimeUs: 2_500_000)
        _ = tracker.handleAck(frameId: fSpike131.frameId, recvTimeUs: 52_637_000, now: t0.addingTimeInterval(1.637))
        _ = tracker.sampleStats(now: t0.addingTimeInterval(2.0))
        XCTAssertGreaterThanOrEqual(tracker.currentBitrateBps, startBps, "Single-flight 65ms AWDL burst and isolated 131ms spike must NOT trigger false owdBackoff")

        // 2d) Idle gap after fSpike131 (463ms) must NOT stitch onto fFlight1 alone; only when fFlight2
        //     (sent promptly AFTER fFlight1's ACK, next RTT flight with no drain) is still queued does
        //     sustained backoff fire, and a single stale elevated frame afterward must NOT double-cut!
        let bpsBeforeSustained = tracker.currentBitrateBps
        let fFlight1 = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: t0.addingTimeInterval(2.10), sentTimeUs: 3_100_000))
        tracker.markDynamicDispatchTime(frameId: fFlight1.frameId, videoBytes: 120_000, now: t0.addingTimeInterval(2.10), sentTimeUs: 3_100_000)
        _ = tracker.handleAck(frameId: fFlight1.frameId, recvTimeUs: 53_185_000, now: t0.addingTimeInterval(2.185)) // first elevated ACK at 2.185 (463ms after fSpike131!)
        _ = tracker.sampleStats(now: t0.addingTimeInterval(2.55))
        XCTAssertEqual(tracker.currentBitrateBps, bpsBeforeSustained, "Elevated frame after an idle gap must start a fresh flight instead of pairing with a stale spike")
        let fFlight2 = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: t0.addingTimeInterval(2.20), sentTimeUs: 3_200_000))
        tracker.markDynamicDispatchTime(frameId: fFlight2.frameId, videoBytes: 120_000, now: t0.addingTimeInterval(2.20), sentTimeUs: 3_200_000)
        _ = tracker.handleAck(frameId: fFlight2.frameId, recvTimeUs: 53_285_000, now: t0.addingTimeInterval(2.65)) // sent 2.20 >= 2.185 (gap 15ms), still queued!
        _ = tracker.sampleStats(now: t0.addingTimeInterval(3.15))
        XCTAssertEqual(tracker.currentBitrateBps, bpsBeforeSustained * 3 / 4, "Cross-RTT standing queue must trigger smooth early backoff")
        let bpsAfterSustained = tracker.currentBitrateBps
        let fStale = try XCTUnwrap(tracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: t0.addingTimeInterval(3.20), sentTimeUs: 4_200_000))
        tracker.markDynamicDispatchTime(frameId: fStale.frameId, videoBytes: 120_000, now: t0.addingTimeInterval(3.20), sentTimeUs: 4_200_000)
        _ = tracker.handleAck(frameId: fStale.frameId, recvTimeUs: 54_285_000, now: t0.addingTimeInterval(3.285))
        _ = tracker.sampleStats(now: t0.addingTimeInterval(4.0))
        XCTAssertEqual(tracker.currentBitrateBps, bpsAfterSustained, "Single stale elevated frame after backoff must NOT immediately double-cut next interval")

        // 2e) Healthy 9ms LAN with +60ms cross-device clock offset jump MUST re-anchor immediately (ZERO false owdBackoff!)
        let (lanConn, _, lanTracker) = Self.makeDummyTracker(remoteIP: "192.168.1.88")
        defer { lanConn.cancel() }
        let lanStartBps = lanTracker.currentBitrateBps
        let lf0 = try XCTUnwrap(lanTracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: t0, sentTimeUs: 1_000_000))
        lanTracker.markDynamicDispatchTime(frameId: lf0.frameId, videoBytes: 120_000, now: t0, sentTimeUs: 1_000_000)
        _ = lanTracker.handleAck(frameId: lf0.frameId, recvTimeUs: 51_009_000, now: t0.addingTimeInterval(0.009))
        for step in 1...5 {
            let ts = t0.addingTimeInterval(Double(step))
            let sentUs = UInt64(1_000_000 + step * 1_000_000)
            let lf = try XCTUnwrap(lanTracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: ts, sentTimeUs: sentUs))
            lanTracker.markDynamicDispatchTime(frameId: lf.frameId, videoBytes: 120_000, now: ts, sentTimeUs: sentUs)
            // +60ms phantom clock jump while actual single-clock RTT stays 9ms
            _ = lanTracker.handleAck(frameId: lf.frameId, recvTimeUs: sentUs + 50_069_000, now: ts.addingTimeInterval(0.009))
            _ = lanTracker.sampleStats(now: ts.addingTimeInterval(0.5))
        }
        XCTAssertGreaterThanOrEqual(lanTracker.currentBitrateBps, lanStartBps, "9ms LAN with +60ms clock offset jump must NEVER trigger owdBackoff")

        // 2f) 10s sliding min-OWD baseline window absorbs gradual clock drift on an 80ms WAN link
        let (wanConn, _, wanTracker) = Self.makeDummyTracker(remoteIP: "100.64.1.9", transportHint: "tailscale", tailscaleRelay: "direct")
        defer { wanConn.cancel() }
        let wf0 = try XCTUnwrap(wanTracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: t0, sentTimeUs: 1_000_000))
        wanTracker.markDynamicDispatchTime(frameId: wf0.frameId, videoBytes: 120_000, now: t0, sentTimeUs: 1_000_000)
        _ = wanTracker.handleAck(frameId: wf0.frameId, recvTimeUs: 51_040_000, now: t0.addingTimeInterval(0.080))
        // Drift +20ms during second half of window (t=6s), then cross 10s boundary (t=11s) -> baseline rotates cleanly
        let wf1 = try XCTUnwrap(wanTracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: t0.addingTimeInterval(6.0), sentTimeUs: 7_000_000))
        wanTracker.markDynamicDispatchTime(frameId: wf1.frameId, videoBytes: 120_000, now: t0.addingTimeInterval(6.0), sentTimeUs: 7_000_000)
        _ = wanTracker.handleAck(frameId: wf1.frameId, recvTimeUs: 57_060_000, now: t0.addingTimeInterval(6.080))
        _ = wanTracker.sampleStats(now: t0.addingTimeInterval(7.0))
        let bpsBeforeSlide = wanTracker.currentBitrateBps
        let wf2 = try XCTUnwrap(wanTracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: t0.addingTimeInterval(11.0), sentTimeUs: 12_000_000))
        wanTracker.markDynamicDispatchTime(frameId: wf2.frameId, videoBytes: 120_000, now: t0.addingTimeInterval(11.0), sentTimeUs: 12_000_000)
        _ = wanTracker.handleAck(frameId: wf2.frameId, recvTimeUs: 62_080_000, now: t0.addingTimeInterval(11.080)) // +40ms vs old t0, +20ms vs promoted t6
        _ = wanTracker.sampleStats(now: t0.addingTimeInterval(12.0))
        XCTAssertGreaterThanOrEqual(wanTracker.currentBitrateBps, bpsBeforeSlide, "10s sliding min-OWD window must absorb gradual clock drift without false owdBackoff")

        // 2g) High-RTT DERP (450ms): RTT-adaptive OWD thresholds ignore normal 35ms jitter, sustained congestion
        //     never drops below pixel-area adaptive legible floor (0.80 bps/px), DataRateLimits scales IDR burst
        //     headroom monotonically with pixel area (0.30 B/px), slow crisp budget tightens to <= 250 KB, and
        //     consecutive encode failures escalate HEVC 4:4:4 -> HEVC 4:2:0 -> H.264 once per rung (recovering >= 4 Mbps).
        let lanThresh = AdaptiveLinkController.owdThresholdMs(forBaselineRTTMs: 10.0)
        XCTAssertEqual(lanThresh, 25.0, accuracy: 0.1)
        let derpThresh = AdaptiveLinkController.owdThresholdMs(forBaselineRTTMs: 450.0)
        XCTAssertEqual(derpThresh, 67.5, accuracy: 0.1)

        // Pixel-area adaptive floor (0.80 bps/px) & IDR burst headroom (0.30 B/px) scale monotonically across resolutions
        let smallMin = HardwareVideoEncoder.minLegibleBitrateBps(width: 800, height: 600)
        let midMin = HardwareVideoEncoder.minLegibleBitrateBps(width: 1440, height: 1012)
        let largeMin = HardwareVideoEncoder.minLegibleBitrateBps(width: 1920, height: 1350)
        XCTAssertEqual(smallMin, 400_000, "Small 800x600 window must clamp to 400 kbps floor without wasting bandwidth")
        XCTAssertEqual(midMin, 1_165_824, "1440x1012 desktop should keep ~1.17 Mbps legibility floor")
        XCTAssertEqual(largeMin, 2_073_600, "1920x1350 desktop should scale to ~2.07 Mbps legibility floor")
        XCTAssertLessThan(smallMin, midMin)
        XCTAssertLessThan(midMin, largeMin)
        XCTAssertEqual(HardwareVideoEncoder.minLegibleBitrateBps(width: 3840, height: 2400), 2_500_000)

        let smallLimit = HardwareVideoEncoder.dataRateLimitBytesPerSecond(forBitrateBps: smallMin, width: 800, height: 600)
        let midLimit = HardwareVideoEncoder.dataRateLimitBytesPerSecond(forBitrateBps: midMin, width: 1440, height: 1012)
        let largeLimit = HardwareVideoEncoder.dataRateLimitBytesPerSecond(forBitrateBps: largeMin, width: 1920, height: 1350)
        XCTAssertEqual(smallLimit, 144_000, "0.30 B/px IDR headroom at 800x600")
        XCTAssertEqual(midLimit, 437_184, "0.30 B/px IDR headroom at 1440x1012")
        XCTAssertEqual(largeLimit, 777_600, "0.30 B/px IDR headroom at 1920x1350")
        XCTAssertLessThan(smallLimit, midLimit)
        XCTAssertLessThan(midLimit, largeLimit)
        XCTAssertEqual(HardwareVideoEncoder.dataRateLimitBytesPerSecond(forBitrateBps: 4_000_000, width: 1440, height: 1012), 1_250_000)

        XCTAssertEqual(AdaptiveLinkController.minBitrateBps(for: .compact), 1_036_800)
        XCTAssertLessThan(AdaptiveLinkController.minBitrateBps(for: .compact), AdaptiveLinkController.minBitrateBps(for: .high))
        XCTAssertLessThan(AdaptiveLinkController.minBitrateBps(for: .high), AdaptiveLinkController.minBitrateBps(for: .ultra))

        var slowDerp = AdaptiveLinkController(hint: .tailscaleDERP)
        slowDerp.update(droppedFrames: 0, queueSaturated: false, rttMs: 450.0, elapsedSeconds: 1.0, deliveredVideoBps: 4_000_000, queueDelayMs: 38.0, owdConsecutiveElevated: true)
        XCTAssertEqual(slowDerp.bitrateBps, 6_000_000, "Normal 38ms jitter on 450ms DERP must NOT trigger false owdBackoff")
        for _ in 0..<40 {
            slowDerp.update(droppedFrames: 2, queueSaturated: true, rttMs: 480.0, elapsedSeconds: 1.0, deliveredVideoBps: 100_000, queueDelayMs: 180.0, owdConsecutiveElevated: true)
        }
        XCTAssertEqual(slowDerp.bitrateBps, AdaptiveLinkController.minBitrateBps(for: .compact), "Sustained congestion must NEVER drop bitrate below compact tier's pixel-area floor")
        XCTAssertEqual(slowDerp.encodingProfile(quality: .auto).crispPNGBudget, 120_000)

        let caps444 = ClientHelloCapabilities(webcodecs: true, hevc: true, hevc444: true, hevc42210: true, crispQoiLzfse: true, h264Profiles: [], decoupledCursor: true, dirtyRects: true)
        XCTAssertEqual(RemoteEngine.resolvedVideoCodec(for: caps444, bitrateBps: 1_800_000, forceStandardHEVCFallback: false), .hevc)
        XCTAssertEqual(RemoteEngine.resolvedVideoCodec(for: caps444, bitrateBps: 12_000_000, forceStandardHEVCFallback: true), .hevc)
        XCTAssertEqual(RemoteEngine.resolvedVideoCodec(for: caps444, bitrateBps: 12_000_000, forceStandardHEVCFallback: true, forceH264Fallback: true), .h264)
        let (fbConn, _, fbTracker) = Self.makeDummyTracker(remoteIP: "100.64.2.2", transportHint: "tailscale", tailscaleRelay: "derp")
        defer { fbConn.cancel() }
        // 3 failures in HEVC 4:4:4 -> escalate to HEVC 4:2:0 once
        XCTAssertNil(fbTracker.recordEncodeFailure(currentCodec: .hevc444))
        XCTAssertNil(fbTracker.recordEncodeFailure(currentCodec: .hevc444))
        XCTAssertEqual(fbTracker.recordEncodeFailure(currentCodec: .hevc444), .hevc, "3rd consecutive HEVC 4:4:4 failure must trigger HEVC 4:2:0 fallback + encoder reset")
        XCTAssertTrue(fbTracker.isStandardHEVCFallbackActive)
        XCTAssertFalse(fbTracker.isH264FallbackActive)
        // 3 further failures in HEVC 4:2:0 -> escalate to H.264 once
        XCTAssertNil(fbTracker.recordEncodeFailure(currentCodec: .hevc))
        XCTAssertNil(fbTracker.recordEncodeFailure(currentCodec: .hevc))
        XCTAssertEqual(fbTracker.recordEncodeFailure(currentCodec: .hevc), .h264, "3rd consecutive HEVC 4:2:0 failure must fall back to H.264 once")
        XCTAssertTrue(fbTracker.isH264FallbackActive)
        // Further failures once already at H.264 must NOT trigger infinite reset loops
        XCTAssertNil(fbTracker.recordEncodeFailure(currentCodec: .h264))
        XCTAssertNil(fbTracker.recordEncodeFailure(currentCodec: .h264))
        XCTAssertNil(fbTracker.recordEncodeFailure(currentCodec: .h264), "Must not trigger infinite encoder reset loop once already in H.264 fallback")
        fbTracker.recordEncodeSuccess(bitrateBps: 2_000_000)
        XCTAssertTrue(fbTracker.isStandardHEVCFallbackActive, "Fallback stays active while bitrate < 4 Mbps")
        XCTAssertTrue(fbTracker.isH264FallbackActive, "H.264 fallback stays active while bitrate < 4 Mbps")
        fbTracker.recordEncodeSuccess(bitrateBps: 4_500_000)
        XCTAssertFalse(fbTracker.isStandardHEVCFallbackActive, "Fallback clears cleanly once bitrate recovers >= 4 Mbps")
        XCTAssertFalse(fbTracker.isH264FallbackActive, "H.264 fallback clears cleanly once bitrate recovers >= 4 Mbps")

        // 3) Active 200ms burst delivery probes upward cleanly without idle-gap dilution
        let (derpConn, _, derpTracker) = Self.makeDummyTracker(remoteIP: "100.64.0.9", transportHint: "tailscale", tailscaleRelay: "derp")
        defer { derpConn.cancel() }
        let derpT0 = Date()
        let derpStart = derpTracker.currentBitrateBps
        let b1 = try XCTUnwrap(derpTracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: derpT0, sentTimeUs: 2_000_000))
        derpTracker.markDynamicDispatchTime(frameId: b1.frameId, videoBytes: 250_000, now: derpT0, sentTimeUs: 2_000_000)
        _ = derpTracker.handleAck(frameId: b1.frameId, recvTimeUs: 52_000_000, now: derpT0.addingTimeInterval(0.08))
        let b2 = try XCTUnwrap(derpTracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: derpT0.addingTimeInterval(0.10), sentTimeUs: 2_100_000))
        derpTracker.markDynamicDispatchTime(frameId: b2.frameId, videoBytes: 250_000, now: derpT0.addingTimeInterval(0.10), sentTimeUs: 2_100_000)
        _ = derpTracker.handleAck(frameId: b2.frameId, recvTimeUs: 52_100_000, now: derpT0.addingTimeInterval(0.20))
        _ = derpTracker.sampleStats(now: derpT0.addingTimeInterval(2.1))
        XCTAssertGreaterThan(derpTracker.currentBitrateBps, derpStart, "200ms burst delivery rate must probe upward cleanly without idle-gap dilution")

        // 4) Fractional scroll remainder accumulator carries sub-pixel deltas smoothly
        var rem = 0.0
        XCTAssertEqual(InputInjector.accumulateScrollStep(delta: 0.4, remainder: &rem), 0)
        XCTAssertEqual(InputInjector.accumulateScrollStep(delta: 0.4, remainder: &rem), 0)
        XCTAssertEqual(InputInjector.accumulateScrollStep(delta: 0.4, remainder: &rem), 1)
        XCTAssertEqual(rem, 0.2, accuracy: 0.0001)
    }

    // MARK: - 43. Privacy-Safe Host DiagnosticLog Ring Buffer, getDiagnostics Action & Fast Overwrite Recovery

    @MainActor
    func testDiagnosticLogRingBufferCapGetDiagnosticsActionAndZeroSecretLeakage() async throws {
        // 1) Ring buffer enforces maxEntries cap (evicts oldest, keeps newest in chronological order)
        let ring = DiagnosticLog(maxEntries: 4)
        for i in 1...7 {
            ring.record("net", "event-\(i)")
        }
        let entries = ring.formattedEntries()
        XCTAssertEqual(entries.count, 4)
        XCTAssertTrue(entries[0].contains("[net] event-4"))
        XCTAssertTrue(entries[3].contains("[net] event-7"))
        XCTAssertFalse(entries.joined(separator: "\n").contains("event-1"))

        // 2) Faster LAN micro-dirty overwrite recovery uses resolvedCrispSettleDelayMs (< 100ms on LAN vs old 140ms)
        XCTAssertLessThan(RemoteEngine.resolvedCrispSettleDelayMs(isFirstFrame: false, rttMs: 5.0, quality: .auto), 100)
        XCTAssertEqual(RemoteEngine.resolvedCrispSettleDelayMs(isFirstFrame: false, rttMs: 5.0, quality: .crisp), 55)

        // 3) Live loopback WebSocket test: "getDiagnostics" returns sanitized telemetry with ZERO secret/PII leakage
        let secretToken = "diag-secret-token-998877"
        let secretPassword = "TopSecretPassword!42"
        let secretUserText = "PrivateDictatedMessage99"
        let secretClipboard = "PrivateClipboardBody77"

        let injector = InputInjector(isDryRun: true)
        let engine = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: secretToken,
            inputHandler: injector
        )
        try await engine.start()
        defer { Task { @MainActor in await engine.stop() } }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = try await LoopbackE2EEWebSocket.connect(session: urlSession, port: engine.port, token: secretToken)
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        var sentActions = false
        var diagnosticsReport: String?
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            let msg = try await ws.receive()
            if case .string(let text) = msg,
               let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
               let type = obj["type"] as? String {
                if type == "hello" && !sentActions {
                    sentActions = true
                    try await ws.send(.string(#"{"type":"clientHello","capabilities":{"webcodecs":true,"hevc":true,"hevc444":true,"crispQoiLzfse":true,"dirtyRects":true}}"#))
                    try await ws.send(.string(#"{"type":"typePassword","password":"\#(secretPassword)","submit":false}"#))
                    try await ws.send(.string(#"{"type":"promptInject","text":"\#(secretUserText)","submit":false}"#))
                    try await ws.send(.string(#"{"type":"clipboardSet","text":"\#(secretClipboard)","paste":false}"#))
                    try await ws.send(.string(#"{"type":"action","name":"getDiagnostics","params":{}}"#))
                } else if type == "actionResult",
                          (obj["name"] as? String) == "getDiagnostics",
                          (obj["ok"] as? Bool) == true {
                    diagnosticsReport = obj["message"] as? String
                    break
                }
            }
        }

        let report = try XCTUnwrap(diagnosticsReport, "Expected actionResult for getDiagnostics")
        XCTAssertTrue(report.contains("macOS Host v"), "Expected host header in diagnostics report")
        XCTAssertTrue(report.contains("[net] connect"), "Expected connect event in diagnostics report")
        XCTAssertTrue(report.contains("[caps]"), "Expected negotiated caps event in diagnostics report")
        XCTAssertFalse(report.contains(secretToken), "Diagnostics must NEVER leak pairing token")
        XCTAssertFalse(report.contains("token="), "Diagnostics must NEVER leak token URLs")
        XCTAssertFalse(report.contains(secretPassword), "Diagnostics must NEVER leak passwords")
        XCTAssertFalse(report.contains(secretUserText), "Diagnostics must NEVER leak typed/dictated text")
        XCTAssertFalse(report.contains(secretClipboard), "Diagnostics must NEVER leak clipboard contents")
    }

    // MARK: - 44. Apple-Native NWProtocolQUIC 4-Stream Transport, Mutual HMAC Auth, Security & Zero-HoL Benchmark

    private final class LoopbackQUICClient: @unchecked Sendable {
        let queue = DispatchQueue(label: "test.quic.client")
        let group: NWConnectionGroup
        var streams: [QUICFraming.StreamRole: NWConnection] = [:]

        init(port: UInt16, expectedCertSHA256: String) {
            let quicOpts = NWProtocolQUIC.Options(alpn: [QUICFraming.alpn])
            quicOpts.initialMaxStreamsBidirectional = 16
            quicOpts.initialMaxData = 16_000_000
            quicOpts.initialMaxStreamDataBidirectionalLocal = 4_000_000
            quicOpts.initialMaxStreamDataBidirectionalRemote = 4_000_000
            quicOpts.idleTimeout = 30_000
            sec_protocol_options_set_verify_block(quicOpts.securityProtocolOptions, { _, trust, complete in
                let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
                guard let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate],
                      let leaf = chain.first else {
                    complete(false)
                    return
                }
                let der = SecCertificateCopyData(leaf) as Data
                let got = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
                complete(QUICFraming.constantTimeEqual(got, expectedCertSHA256))
            }, queue)
            let params = NWParameters(quic: quicOpts)
            params.serviceClass = .interactiveVideo
            let mux = NWMultiplexGroup(to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!))
            self.group = NWConnectionGroup(with: mux, using: params)
        }

        func connect(roles: [QUICFraming.StreamRole] = [.control, .video, .crisp, .audio]) async throws {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let once = OSAllocatedUnfairLock(initialState: false)
                group.setReceiveHandler(maximumMessageSize: 65536, rejectOversizedMessages: false) { _, _, _ in }
                group.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if once.withLock({ let d = $0; $0 = true; return !d }) {
                            cont.resume()
                        }
                    case .failed(let err):
                        if once.withLock({ let d = $0; $0 = true; return !d }) {
                            cont.resume(throwing: err)
                        }
                    default:
                        break
                    }
                }
                group.start(queue: queue)
            }

            for role in roles {
                let sOpts = NWProtocolQUIC.Options(alpn: [QUICFraming.alpn])
                sOpts.direction = .bidirectional
                guard let conn = NWConnection(from: group, using: sOpts) else {
                    throw NSError(domain: "QUICTest", code: -1)
                }
                streams[role] = conn
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    let once = OSAllocatedUnfairLock(initialState: false)
                    conn.stateUpdateHandler = { st in
                        switch st {
                        case .ready:
                            conn.send(content: Data([role.rawValue]), completion: .contentProcessed { err in
                                if once.withLock({ let d = $0; $0 = true; return !d }) {
                                    if let err { cont.resume(throwing: err) } else { cont.resume() }
                                }
                            })
                        case .failed(let err):
                            if once.withLock({ let d = $0; $0 = true; return !d }) {
                                cont.resume(throwing: err)
                            }
                        default:
                            break
                        }
                    }
                    conn.start(queue: queue)
                }
            }
        }

        func sendJSON(_ obj: [String: Any], on role: QUICFraming.StreamRole = .control) async throws {
            guard let conn = streams[role] else { throw NSError(domain: "QUICTest", code: -2) }
            let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
            let frame = QUICFraming.encodeFrame(kind: .textJSON, payload: data)
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                conn.send(content: frame, completion: .contentProcessed { err in
                    if let err { cont.resume(throwing: err) } else { cont.resume() }
                })
            }
        }

        func sendBinary(_ payload: Data, on role: QUICFraming.StreamRole) async throws {
            guard let conn = streams[role] else { throw NSError(domain: "QUICTest", code: -2) }
            let frame = QUICFraming.encodeFrame(kind: .binaryJR, payload: payload)
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                conn.send(content: frame, completion: .contentProcessed { err in
                    if let err { cont.resume(throwing: err) } else { cont.resume() }
                })
            }
        }

        func readFrame(on role: QUICFraming.StreamRole) async throws -> (QUICFraming.FrameKind, Data) {
            guard let conn = streams[role] else { throw NSError(domain: "QUICTest", code: -2) }
            let hdr = try await readExact(on: conn, count: QUICFraming.headerSize)
            guard let (len, kind) = QUICFraming.decodeHeader(hdr) else {
                throw NSError(domain: "QUICTest", code: -3)
            }
            let body = len > 0 ? try await readExact(on: conn, count: len) : Data()
            return (kind, body)
        }

        private func readExact(on conn: NWConnection, count: Int) async throws -> Data {
            var acc = Data()
            while acc.count < count {
                let chunk: Data = try await withCheckedThrowingContinuation { cont in
                    conn.receive(minimumIncompleteLength: 1, maximumLength: count - acc.count) { data, _, isComplete, err in
                        if let err {
                            cont.resume(throwing: err)
                        } else if let data, !data.isEmpty {
                            cont.resume(returning: data)
                        } else if isComplete {
                            cont.resume(throwing: NSError(domain: "QUICTest", code: -4))
                        } else {
                            cont.resume(returning: Data())
                        }
                    }
                }
                acc.append(chunk)
            }
            return acc
        }

        func authenticate(
            token: String,
            proofCertSHA256: String,
            transportHint: String = "lan"
        ) async throws -> (challenge: [String: Any], response: [String: Any], clientNonce: String, serverNonce: String) {
            let (_, chData) = try await readFrame(on: .control)
            let ch = try XCTUnwrap(try JSONSerialization.jsonObject(with: chData) as? [String: Any])
            let srvNonce = try XCTUnwrap(ch["nonce"] as? String)
            let cliNonce = QUICFraming.randomNonceHex()
            let proof = QUICFraming.clientProof(pairingToken: token, serverNonce: srvNonce, clientNonce: cliNonce, certSHA256: proofCertSHA256)
            try await sendJSON(["type": "quicAuth", "clientNonce": cliNonce, "proof": proof, "transportHint": transportHint])
            let (_, respData) = try await readFrame(on: .control)
            let resp = try XCTUnwrap(try JSONSerialization.jsonObject(with: respData) as? [String: Any])
            return (ch, resp, cliNonce, srvNonce)
        }

        func readControlJSON(type expectedType: String, maxMessages: Int = 12) async throws -> [String: Any] {
            for _ in 0..<maxMessages {
                let (_, data) = try await readFrame(on: .control)
                if let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   (obj["type"] as? String) == expectedType {
                    return obj
                }
            }
            XCTFail("Expected control message type=\(expectedType)")
            return [:]
        }

        func close() {
            for s in streams.values { s.cancel() }
            streams.removeAll()
            group.cancel()
        }
    }

    @MainActor
    func testQUICMultiStreamLoopbackAuthSecurityAndZeroHoLBlocking() async throws {
        // 1) Framing & mutual HMAC unit invariants
        let sample = Data("hello-quic".utf8)
        let encoded = QUICFraming.encodeFrame(kind: .textJSON, payload: sample)
        let decodedHdr = try XCTUnwrap(QUICFraming.decodeHeader(encoded))
        XCTAssertEqual(decodedHdr.length, sample.count)
        XCTAssertEqual(decodedHdr.kind, .textJSON)
        XCTAssertNil(QUICFraming.decodeHeader(Data([0xFF, 0xFF, 0xFF, 0xFF, 0x01])), "Oversized payload must be rejected")
        XCTAssertNil(QUICFraming.decodeHeader(Data([0x00, 0x00, 0x00, 0x04, 0x99])), "Unknown frame kind must be rejected")

        // 2) Start host and verify `/api/ping` advertises `quicPort` + 64-hex `quicCertSHA256`
        let token = "quic-test-token-2026"
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: token)
        try await engine.start()
        defer { Task { @MainActor in await engine.stop() } }

        let quicInfo = try XCTUnwrap(engine.quicDiscoveryInfo, "QUIC server must start alongside WebSocket server")
        XCTAssertEqual(quicInfo.certSHA256.count, 64)
        XCTAssertGreaterThan(quicInfo.port, 0)

        let (pingData, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(engine.port)/api/ping")!)
        let pingJSON = try XCTUnwrap(try JSONSerialization.jsonObject(with: pingData) as? [String: Any])
        XCTAssertEqual(pingJSON["quicPort"] as? Int, Int(quicInfo.port))
        XCTAssertEqual(pingJSON["quicCertSHA256"] as? String, quicInfo.certSHA256)

        // 3) Security: wrong pairing token & tampered certSHA256 MUST both be rejected with quicAuthError (4001)
        for (badTok, badHash) in [("wrong-token", quicInfo.certSHA256), (token, String(repeating: "a", count: 64))] {
            let badClient = LoopbackQUICClient(port: quicInfo.port, expectedCertSHA256: quicInfo.certSHA256)
            defer { badClient.close() }
            try await badClient.connect(roles: [.control])
            let auth = try await badClient.authenticate(token: badTok, proofCertSHA256: badHash)
            XCTAssertEqual(auth.response["type"] as? String, "quicAuthError")
            XCTAssertEqual(auth.response["code"] as? Int, 4001)
        }

        // 4) Valid 4-stream QUIC connect, mutual HMAC verification, hello(wireProtocol="quic"), video & crisp delivery
        let client = LoopbackQUICClient(port: quicInfo.port, expectedCertSHA256: quicInfo.certSHA256)
        defer { client.close() }
        try await client.connect()
        let auth = try await client.authenticate(token: token, proofCertSHA256: quicInfo.certSHA256)
        XCTAssertEqual(auth.challenge["type"] as? String, "quicChallenge")
        XCTAssertEqual(auth.challenge["certSHA256"] as? String, quicInfo.certSHA256)
        XCTAssertEqual(auth.response["type"] as? String, "quicAuthOk")
        XCTAssertEqual(
            auth.response["serverProof"] as? String,
            QUICFraming.serverProof(pairingToken: token, clientNonce: auth.clientNonce, serverNonce: auth.serverNonce, certSHA256: quicInfo.certSHA256)
        )

        // Send clientHello immediately after quicAuthOk (before Mac hello arrives) to reproduce the real LAN QUIC race.
        try await client.sendJSON([
            "type": "clientHello",
            "capabilities": ["webcodecs": true, "hevc": true, "crispQoiLzfse": true, "dirtyRects": true]
        ])

        let hello = try await client.readControlJSON(type: "hello")
        XCTAssertEqual(hello["wireProtocol"] as? String, "quic")

        try await client.sendJSON(["type": "requestCrisp"])

        let (vKind, vData) = try await client.readFrame(on: .video)
        XCTAssertEqual(vKind, .binaryJR)
        XCTAssertEqual(try FrameCodec.unpack(vData).header.frameType, .hardwareH264)

        let (cKind, cData) = try await client.readFrame(on: .crisp)
        XCTAssertEqual(cKind, .binaryJR)
        let cUnpacked = try FrameCodec.unpack(cData)
        XCTAssertEqual(cUnpacked.header.frameType, .viewportCrisp)
        XCTAssertEqual(cUnpacked.header.encoding, .qoiLzfse)
        XCTAssertTrue(engine.diagnosticLog.formattedSnapshot().contains("[caps]"), "Early QUIC clientHello must be applied and logged")

        // 5) Intentional host disconnect MUST deliver explicit `quicClose` (1008) on Control stream 0x01
        let activeClientID = try XCTUnwrap(engine.connectedClients.first?.id)
        XCTAssertTrue(engine.disconnectClient(id: activeClientID))
        let closeObj = try await client.readControlJSON(type: "quicClose")
        XCTAssertEqual(closeObj["code"] as? Int, 1008)
        XCTAssertEqual(closeObj["reason"] as? String, "Disconnected by host")
    }

    // MARK: - 52. Input-Triggered Crisp Settle, Capture Dedupe Bypass & Prompt Completion

    @MainActor
    func testInputCrispSettleCaptureBypassAndPromptCompletion() async throws {
        // 1) ScreenCaptureKitProvider.shouldSkipDuplicateFrame:
        //    Idle desktops still dedupe empty dirtyRects and matching 24x24 sparse hashes,
        //    while post-input windows MUST bypass both so 1-glyph Backspace edits never drop.
        XCTAssertFalse(
            ScreenCaptureKitProvider.shouldSkipDuplicateFrame(
                hasPreviousFrame: false,
                rawDirtyRectsCount: 0,
                sameSize: true,
                contentHash: 0xABCD,
                lastContentHash: 0xABCD,
                isInputBypassActive: false
            )
        )
        XCTAssertTrue(
            ScreenCaptureKitProvider.shouldSkipDuplicateFrame(
                hasPreviousFrame: true,
                rawDirtyRectsCount: 0,
                sameSize: true,
                contentHash: nil,
                lastContentHash: nil,
                isInputBypassActive: false
            ),
            "Idle desktop must still skip empty dirtyRects"
        )
        XCTAssertFalse(
            ScreenCaptureKitProvider.shouldSkipDuplicateFrame(
                hasPreviousFrame: true,
                rawDirtyRectsCount: 0,
                sameSize: true,
                contentHash: nil,
                lastContentHash: nil,
                isInputBypassActive: true
            ),
            "Post-input window must NOT drop empty-dirtyRect frames"
        )
        XCTAssertTrue(
            ScreenCaptureKitProvider.shouldSkipDuplicateFrame(
                hasPreviousFrame: true,
                rawDirtyRectsCount: nil,
                sameSize: true,
                contentHash: 0x1234,
                lastContentHash: 0x1234,
                isInputBypassActive: false
            ),
            "Idle desktop must still dedupe matching content hashes"
        )
        XCTAssertFalse(
            ScreenCaptureKitProvider.shouldSkipDuplicateFrame(
                hasPreviousFrame: true,
                rawDirtyRectsCount: nil,
                sameSize: true,
                contentHash: 0x1234,
                lastContentHash: 0x1234,
                isInputBypassActive: true
            ),
            "Post-input window must NOT drop frames whose 1-char edit missed the 24x24 sparse hash grid"
        )

        // 2) ClientStreamTracker bounded input crisp coalescing (caps continuous Backspace repeat wait)
        let (dummyConn, _, tracker) = Self.makeDummyTracker(remoteIP: "192.168.1.50")
        defer { dummyConn.cancel() }
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(tracker.recordInputCrispDelayMs(baseDelayMs: 75, now: t0), 75)
        XCTAssertEqual(tracker.recordInputCrispDelayMs(baseDelayMs: 75, now: t0.addingTimeInterval(0.08)), 75)
        XCTAssertEqual(
            tracker.recordInputCrispDelayMs(baseDelayMs: 75, now: t0.addingTimeInterval(0.19)),
            35,
            "Continuous Backspace/typing beyond 180ms coalesce cap must flush within 35ms (2 VSyncs)"
        )
        let token = tracker.bumpCrispToken()
        tracker.recordCrispSent(bytes: 100_000, crispMs: 8.0, token: token)
        XCTAssertEqual(
            tracker.recordInputCrispDelayMs(baseDelayMs: 75, now: t0.addingTimeInterval(0.25)),
            75,
            "recordCrispSent must reset firstUnflushedInputAt"
        )

        // 3) InputInjector.injectPrompt completion callback fires for single-char, multi-line & empty inputs
        let injector = InputInjector(isDryRun: true)
        let completionCount = OSAllocatedUnfairLock(initialState: 0)
        injector.injectPrompt(text: "a", submit: false, deleteCount: 0) {
            completionCount.withLock { $0 += 1 }
        }
        injector.injectPrompt(text: "line1\nline2\nline3", submit: false, deleteCount: 2) {
            completionCount.withLock { $0 += 1 }
        }
        injector.injectPrompt(text: "", submit: false, deleteCount: 0) {
            completionCount.withLock { $0 += 1 }
        }
        XCTAssertEqual(completionCount.withLock { $0 }, 3)

        // 4) Live mock RemoteEngine:
        //    - Individual keyCombo("Backspace") keeps lightweight microDirty patches (NO unnecessary forced crisp tile)
        //    - Multi-line promptInject completion STILL emits a forced viewportCrisp tile!
        let mockCap = MockCaptureProvider()
        let engine = RemoteEngine(
            port: 0,
            mockMode: true,
            tokenOverride: "input-crisp-tok",
            captureSource: mockCap,
            inputHandler: injector
        )
        try await engine.start()
        defer { Task { @MainActor in await engine.stop() } }

        let qInfo = try XCTUnwrap(engine.quicDiscoveryInfo)
        let client = LoopbackQUICClient(port: qInfo.port, expectedCertSHA256: qInfo.certSHA256)
        defer { client.close() }
        try await client.connect()
        let (_, chData) = try await client.readFrame(on: .control)
        let srvNonce = try XCTUnwrap((try JSONSerialization.jsonObject(with: chData) as? [String: Any])?["nonce"] as? String)
        let cliNonce = QUICFraming.randomNonceHex()
        let proof = QUICFraming.clientProof(
            pairingToken: "input-crisp-tok",
            serverNonce: srvNonce,
            clientNonce: cliNonce,
            certSHA256: qInfo.certSHA256
        )
        try await client.sendJSON([
            "type": "quicAuth",
            "clientNonce": cliNonce,
            "proof": proof,
            "transportHint": "lan"
        ])
        _ = try await client.readFrame(on: .control) // quicAuthOk
        _ = try await client.readFrame(on: .control) // hello

        try await client.sendJSON([
            "type": "clientHello",
            "capabilities": [
                "webcodecs": true,
                "hevc": true,
                "hevc444": true,
                "dirtyRects": true,
                "crispQoiLzfse": true,
                "decoupledCursor": true
            ]
        ])

        func readNextCrispTile(expectForced: Bool, maxFrames: Int = 24) async throws -> BinaryFrameHeader {
            for _ in 0..<maxFrames {
                let (kind, data) = try await client.readFrame(on: .crisp)
                XCTAssertEqual(kind, .binaryJR)
                let hdr = (try FrameCodec.unpack(data)).header
                try await client.sendJSON([
                    "type": "ack",
                    "frameId": Int(hdr.frameId),
                    "frameType": Int(hdr.frameType.rawValue)
                ])
                if hdr.frameType == .viewportCrisp && (!expectForced || hdr.flags.contains(.forcedCrisp)) {
                    return hdr
                }
            }
            XCTFail("Expected viewportCrisp (forced=\(expectForced)) within \(maxFrames) crisp-stream frames")
            throw NSError(domain: "JustRemoteCoreTests", code: 1)
        }

        // Wait for the initial settle crisp tile so `hasActiveCrispScreen == true`
        let initHeader = try await readNextCrispTile(expectForced: false)
        XCTAssertEqual(initHeader.frameType, .viewportCrisp)

        // Send Backspace keyCombo -> must still be delivered to InputInjector cleanly without wasting bandwidth
        // on a forced full-screen crisp tile (handled by lightweight microDirty patches + 600ms dedupe bypass).
        try await client.sendJSON([
            "type": "keyCombo",
            "key": "Backspace",
            "code": "Backspace",
            "modifiers": []
        ])

        // Send a multi-line promptInject -> MUST produce a forced viewportCrisp tile after completion!
        try await client.sendJSON([
            "type": "promptInject",
            "text": "First half of paragraph\nSecond half of paragraph",
            "submit": false
        ])
        let promptHeader = try await readNextCrispTile(expectForced: true)
        XCTAssertEqual(promptHeader.frameType, .viewportCrisp)
        XCTAssertTrue(promptHeader.flags.contains(.forcedCrisp), "promptInject completion must trigger a forced crisp tile")
        XCTAssertTrue(
            injector.recordedActions.contains(where: {
                if case .keyCombo(let keyCode, _) = $0 { return keyCode == 51 } // kVK_Delete (Backspace)
                return false
            }),
            "Backspace keyCombo must still be dispatched to InputInjector"
        )
    }

    // MARK: - 53. InputFocusProbe Classification, Dedupe, Protocol & Live RemoteEngine Delivery

    @MainActor
    func testInputFocusProbeClassificationDedupeAndLiveEngineDelivery() async throws {
        // 1) Protocol contract: feature flag advertised, protocolVersion stays 1, wire JSON matches schema
        XCTAssertEqual(JustRemoteProtocol.version, 1)
        XCTAssertTrue(ServerCapabilities().features.contains("inputFocus"))

        let wireMsg = InputFocusMessage(editable: true, secure: true, trigger: .poll)
        let encoded = try JSONEncoder().encode(wireMsg)
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(obj["type"] as? String, "inputFocus")
        XCTAssertEqual(obj["editable"] as? Bool, true)
        XCTAssertEqual(obj["secure"] as? Bool, true)
        XCTAssertEqual(obj["trigger"] as? String, "poll")

        // 2) Table-driven classification: secure fields, Chromium residual guard, SecurityAgent/PID corroboration,
        //    read-only/disabled filters, strict AXWebArea/AXGroup/AXEditable checks, click bounding-box + hit-test
        //    corroboration, and zero I-beam fallback
        let secureState = InputFocusState(editable: true, secure: true)
        let editableState = InputFocusState(editable: true, secure: false)
        let bottomInput = AXFocusedElementSnapshot(role: "AXTextArea", isEnabled: true, isEditable: true, isValueSettable: true, frame: CGRect(x: 100, y: 600, width: 800, height: 80))
        let largeEditor = AXFocusedElementSnapshot(role: "AXTextArea", isEnabled: true, isEditable: true, isValueSettable: true, frame: CGRect(x: 0, y: 40, width: 1440, height: 860))
        let framelessInput = AXFocusedElementSnapshot(role: "AXTextArea", isEnabled: true, isEditable: true, isValueSettable: true, frame: nil)
        let secureBox = AXFocusedElementSnapshot(role: "AXTextField", subrole: "AXSecureTextField", isEnabled: true, frame: CGRect(x: 100, y: 400, width: 300, height: 32))
        let compactHitField = AXFocusedElementSnapshot(role: "AXTextField", isEnabled: true, isEditable: true, isValueSettable: true, frame: CGRect(x: 200, y: 500, width: 300, height: 36))
        let terminalSecureEnv = SecureInputEnvironmentSnapshot(isSecureEventInputEnabled: true, frontmostAppBundleID: "com.apple.Terminal", frontmostAppPID: 1234, topmostVisibleWindowBundleID: "com.apple.Terminal", consoleSecureInputPIDs: [1234])
        let cases: [(AXFocusedElementSnapshot?, SecureInputEnvironmentSnapshot, InputFocusTrigger, CGPoint?, AXFocusedElementSnapshot?, InputFocusState, String)] = [
            (AXFocusedElementSnapshot(role: "AXTextField", subrole: "AXSecureTextField", isEnabled: true), .inactive, .click, nil, nil, secureState, "secure subrole"),
            (AXFocusedElementSnapshot(role: "AXSecureTextField", subrole: nil, isEnabled: true), .inactive, .poll, nil, nil, secureState, "secure role"),
            (AXFocusedElementSnapshot(role: "AXTextField", subrole: "AXSecureTextField", isEnabled: false), .inactive, .click, nil, nil, .none, "disabled secure"),
            (AXFocusedElementSnapshot(role: "AXButton", isEnabled: true), SecureInputEnvironmentSnapshot(isSecureEventInputEnabled: true, frontmostAppBundleID: "com.google.Chrome", frontmostAppPID: 4200, topmostVisibleWindowBundleID: "com.google.Chrome", consoleSecureInputPIDs: [9999]), .poll, nil, nil, .none, "Chromium residual secure input"),
            (nil, SecureInputEnvironmentSnapshot(isSecureEventInputEnabled: true, frontmostAppBundleID: "com.apple.Terminal", frontmostAppPID: 1234, topmostVisibleWindowBundleID: "com.apple.SecurityAgent", consoleSecureInputPIDs: []), .poll, nil, nil, secureState, "SecurityAgent"),
            (nil, terminalSecureEnv, .poll, nil, nil, secureState, "matching consoleSecureInputPID on poll"),
            (nil, terminalSecureEnv, .click, CGPoint(x: 400, y: 200), nil, .none, "matching consoleSecureInputPID on click with nil AX must not pop keyboard anywhere"),
            (AXFocusedElementSnapshot(role: "AXTextField", isEnabled: true, isValueSettable: true), .inactive, .click, nil, nil, editableState, "settable text field"),
            (AXFocusedElementSnapshot(role: "AXTextField", isEnabled: true, isEditable: false, isValueSettable: false), .inactive, .click, nil, nil, .none, "read-only text field"),
            (AXFocusedElementSnapshot(role: "AXTextArea", isEnabled: true, isEditable: false, isValueSettable: true), .inactive, .click, nil, nil, .none, "explicit AXEditable=false overrides isValueSettable"),
            (AXFocusedElementSnapshot(role: "AXTextArea", isEnabled: false, isEditable: true, isValueSettable: true), .inactive, .click, nil, nil, .none, "disabled text area"),
            (AXFocusedElementSnapshot(role: "AXWebArea", isEnabled: true, isEditable: true, isValueSettable: true, hasSelectedTextRange: true), .inactive, .click, nil, nil, .none, "AXWebArea document root must never classify as editable"),
            (AXFocusedElementSnapshot(role: "AXGroup", isEnabled: true, isValueSettable: true, hasSelectedTextRange: true), .inactive, .click, nil, nil, .none, "AXGroup without explicit AXEditable=true must not classify as editable"),
            (AXFocusedElementSnapshot(role: "AXGroup", isEnabled: true, isEditable: true, hasSelectedTextRange: true), .inactive, .click, nil, nil, editableState, "explicitly editable contenteditable AXGroup"),
            (AXFocusedElementSnapshot(role: "AXGroup", isEnabled: true, hasEditableAncestor: true, hasSelectedTextRange: true), .inactive, .click, nil, nil, editableState, "AXEditableAncestor contenteditable AXGroup"),
            (AXFocusedElementSnapshot(role: "AXWebArea", isEnabled: true, isEditable: false, isValueSettable: false, hasSelectedTextRange: true), .inactive, .click, nil, nil, .none, "non-editable web area"),
            (bottomInput, .inactive, .click, CGPoint(x: 400, y: 200), nil, .none, "click outside bottom input"),
            (bottomInput, .inactive, .click, CGPoint(x: 400, y: 640), nil, editableState, "click inside bottom input"),
            (bottomInput, .inactive, .click, CGPoint(x: 93, y: 640), nil, editableState, "click within 8pt edge tolerance"),
            (bottomInput, .inactive, .click, CGPoint(x: 88, y: 640), nil, .none, "click 12pt outside edge must not trigger"),
            (bottomInput, .inactive, .click, CGPoint(x: 400, y: 640), AXFocusedElementSnapshot(role: "AXWebArea", isEnabled: true), editableState, "compact focused input tolerates opaque AXWebArea hit"),
            (bottomInput, .inactive, .click, CGPoint(x: 400, y: 640), AXFocusedElementSnapshot(role: "AXStaticText", isEnabled: true, frame: CGRect(x: 120, y: 630, width: 256, height: 18)), editableState, "compact focused input tolerates inline AXStaticText placeholder/text hit"),
            (bottomInput, .inactive, .click, CGPoint(x: 400, y: 640), AXFocusedElementSnapshot(role: "AXGroup", isEnabled: true, frame: CGRect(x: 105, y: 620, width: 742, height: 24)), editableState, "compact focused input tolerates nested layout AXGroup hit"),
            (bottomInput, .inactive, .click, CGPoint(x: 400, y: 640), AXFocusedElementSnapshot(role: "AXStaticText", isEnabled: true, isEditable: false), .none, "compact focused input still vetoes explicit isEditable=false static text"),
            (bottomInput, .inactive, .click, CGPoint(x: 400, y: 640), AXFocusedElementSnapshot(role: "AXStaticText", isEnabled: false), .none, "compact focused input still vetoes disabled static text"),
            (bottomInput, .inactive, .click, CGPoint(x: 400, y: 640), AXFocusedElementSnapshot(role: "AXGroup", isEnabled: true, isEditable: false), .none, "compact focused input still vetoes explicit isEditable=false group"),
            (bottomInput, .inactive, .click, CGPoint(x: 400, y: 640), AXFocusedElementSnapshot(role: "AXButton", isEnabled: true), .none, "compact focused input vetoes explicit AXButton hit"),
            (bottomInput, .inactive, .click, CGPoint(x: 400, y: 640), AXFocusedElementSnapshot(role: "AXPopUpButton", isEnabled: true), .none, "compact focused input vetoes explicit AXPopUpButton hit"),
            (AXFocusedElementSnapshot(role: "AXTextArea", isEnabled: true, isEditable: true, isValueSettable: true, frame: CGRect(x: 0, y: 40, width: 500, height: 860)), .inactive, .click, CGPoint(x: 200, y: 300), AXFocusedElementSnapshot(role: "AXStaticText", isEnabled: true), .none, "portrait full-pane focused frame vetoes non-editable static text hit"),
            (largeEditor, .inactive, .click, CGPoint(x: 400, y: 300), nil, .none, "nil hit inside large focused frame must not trigger"),
            (largeEditor, .inactive, .click, CGPoint(x: 400, y: 300), AXFocusedElementSnapshot(role: "AXButton", isEnabled: true), .none, "button hit inside large focused frame must not trigger"),
            (largeEditor, .inactive, .click, CGPoint(x: 400, y: 300), AXFocusedElementSnapshot(role: "AXStaticText", isEnabled: true), .none, "non-editable static text hit inside large focused frame must not trigger"),
            (largeEditor, .inactive, .click, CGPoint(x: 400, y: 300), AXFocusedElementSnapshot(role: "AXWebArea", isEnabled: true, isEditable: true), .none, "AXWebArea hit inside large focused frame must not trigger"),
            (largeEditor, .inactive, .click, CGPoint(x: 400, y: 640), bottomInput, editableState, "editable hit corroborated inside focused frame"),
            (framelessInput, .inactive, .click, CGPoint(x: 400, y: 200), AXFocusedElementSnapshot(role: "AXStaticText", isEnabled: true), .none, "frameless non-editable hit-test"),
            (framelessInput, .inactive, .click, CGPoint(x: 400, y: 640), AXFocusedElementSnapshot(role: "AXTextArea", isEnabled: true, isEditable: true), editableState, "frameless editable hit-test"),
            (nil, .inactive, .click, CGPoint(x: 400, y: 200), nil, .none, "no I-beam fallback on nil AX"),
            (nil, .inactive, .click, CGPoint(x: 300, y: 518), compactHitField, editableState, "nil focused AX allows standard text field hit containing click"),
            (nil, .inactive, .click, CGPoint(x: 300, y: 200), compactHitField, .none, "nil focused AX rejects standard text field hit outside click"),
            (nil, .inactive, .click, CGPoint(x: 300, y: 518), AXFocusedElementSnapshot(role: "AXGroup", isEnabled: true, isEditable: true, hasSelectedTextRange: true, frame: CGRect(x: 0, y: 0, width: 1000, height: 800)), .none, "nil focused AX never falls back to AXGroup container"),
            (secureBox, .inactive, .click, CGPoint(x: 500, y: 100), nil, .none, "click outside secure box"),
            (secureBox, .inactive, .poll, nil, nil, secureState, "poll secure box")
        ]
        for (el, env, trigger, pt, hitEl, expected, label) in cases {
            XCTAssertEqual(
                InputFocusProbe.evaluate(element: el, environment: env, trigger: trigger, clickPoint: pt, elementAtClickPoint: hitEl),
                expected,
                label
            )
        }
        XCTAssertTrue(InputFocusProbe.canClimbFromHitLeaf(AXFocusedElementSnapshot(role: "AXStaticText")))
        XCTAssertFalse(InputFocusProbe.canClimbFromHitLeaf(AXFocusedElementSnapshot(role: "AXStaticText", isEditable: false)))
        XCTAssertTrue(InputFocusProbe.canClimbFromHitLeaf(AXFocusedElementSnapshot(role: "AXGroup")))
        XCTAssertFalse(InputFocusProbe.canClimbFromHitLeaf(AXFocusedElementSnapshot(role: "AXGroup", isEditable: false)))
        XCTAssertFalse(InputFocusProbe.canClimbFromHitLeaf(AXFocusedElementSnapshot(role: "AXButton")))
        XCTAssertFalse(InputFocusProbe.canClimbFromHitLeaf(AXFocusedElementSnapshot(role: "AXWebArea")))
        XCTAssertFalse(InputFocusProbe.canClimbFromHitLeaf(AXFocusedElementSnapshot(role: "AXLink")))
        XCTAssertFalse(InputFocusProbe.canClimbFromHitLeaf(AXFocusedElementSnapshot(role: "AXScrollArea")))

        // Direct CFEqual hit on compact focused input tolerates >8pt modal/HiDPI frame offset, but oversized still rejects
        XCTAssertEqual(
            InputFocusProbe.evaluate(element: compactHitField, environment: .inactive, trigger: .click, clickPoint: CGPoint(x: 250, y: 560), elementAtClickPoint: compactHitField, hitMatchesFocused: true),
            editableState,
            "direct CFEqual hit on compact focused field tolerates frame offset"
        )
        XCTAssertEqual(
            InputFocusProbe.evaluate(element: compactHitField, environment: .inactive, trigger: .click, clickPoint: CGPoint(x: 250, y: 560), elementAtClickPoint: compactHitField, hitMatchesFocused: false),
            .none,
            "non-matching hit with offset frame must still reject"
        )
        XCTAssertEqual(
            InputFocusProbe.evaluate(element: largeEditor, environment: .inactive, trigger: .click, clickPoint: CGPoint(x: 400, y: 950), elementAtClickPoint: largeEditor, hitMatchesFocused: true),
            .none,
            "oversized container outside frame must still reject even on CFEqual hit"
        )
        XCTAssertTrue(InputFocusProbe.shouldCacheManualAXStatus(.success))
        XCTAssertTrue(InputFocusProbe.shouldCacheManualAXStatus(.attributeUnsupported))
        XCTAssertFalse(InputFocusProbe.shouldCacheManualAXStatus(.cannotComplete))
        XCTAssertFalse(InputFocusProbe.shouldCacheManualAXStatus(.apiDisabled))

        // 3) Deduplicator: poll emits strictly on changes; click re-emits when editable == true
        var dedupe = InputFocusDeduplicator()
        XCTAssertFalse(dedupe.shouldEmit(.none, trigger: .poll))
        XCTAssertTrue(dedupe.shouldEmit(editableState, trigger: .click))
        XCTAssertTrue(dedupe.shouldEmit(editableState, trigger: .click), "Re-tapping same editable box must re-emit click")
        XCTAssertFalse(dedupe.shouldEmit(editableState, trigger: .poll))
        XCTAssertTrue(dedupe.shouldEmit(secureState, trigger: .poll))
        XCTAssertFalse(dedupe.shouldEmit(secureState, trigger: .poll))
        XCTAssertTrue(dedupe.shouldEmit(.none, trigger: .click))
        XCTAssertFalse(dedupe.shouldEmit(.none, trigger: .click))

        // 3b) Delayed first-click focus commit: initial probe returns .none, follow-up retry sees editable -> emits click
        let delayedAttempts = OSAllocatedUnfairLock(initialState: 0)
        let delayedEmitted = OSAllocatedUnfairLock<[InputFocusMessage]>(initialState: [])
        let delayedProbe = InputFocusProbe(isMock: true) { trigger, _ in
            guard trigger == .click else { return .none }
            let attempt = delayedAttempts.withLock { n -> Int in
                n += 1
                return n
            }
            return attempt == 1 ? .none : editableState
        }
        delayedProbe.scheduleClickProbe(
            delayMs: 15,
            retryDelayMs: 25,
            clickPoint: CGPoint(x: 400, y: 640),
            shouldContinue: { true },
            onEmit: { msg in
                delayedEmitted.withLock { $0.append(msg) }
            }
        )
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(delayedAttempts.withLock { $0 }, 2)
        XCTAssertEqual(delayedEmitted.withLock { $0 }, [
            InputFocusMessage(editable: false, secure: false, trigger: .click),
            InputFocusMessage(editable: true, secure: false, trigger: .click)
        ])

        // 4) Live mock RemoteEngine end-to-end: click (50ms debounce), re-tap, drag ignore, and 750ms poll transition
        let probeState = OSAllocatedUnfairLock(initialState: editableState)
        let clickProbeCount = OSAllocatedUnfairLock(initialState: 0)
        let scriptedProbe = InputFocusProbe(isMock: true) { trigger, _ in
            if trigger == .click { clickProbeCount.withLock { $0 += 1 } }
            return probeState.withLock { $0 }
        }
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: "focus-probe-tok", inputFocusProbe: scriptedProbe)
        try await engine.start()
        defer { Task { @MainActor in await engine.stop() } }

        let qInfo = try XCTUnwrap(engine.quicDiscoveryInfo)
        let client = LoopbackQUICClient(port: qInfo.port, expectedCertSHA256: qInfo.certSHA256)
        defer { client.close() }
        try await client.connect()
        _ = try await client.authenticate(token: "focus-probe-tok", proofCertSHA256: qInfo.certSHA256)
        let resolvedHello = try await client.readControlJSON(type: "hello")
        let features = try XCTUnwrap((resolvedHello["capabilities"] as? [String: Any])?["features"] as? [String])
        XCTAssertTrue(features.contains("inputFocus"))

        func readNextInputFocus(maxMessages: Int = 20) async throws -> InputFocusMessage {
            for _ in 0..<maxMessages {
                let (_, data) = try await client.readFrame(on: .control)
                if let msg = try? JSONDecoder().decode(InputFocusMessage.self, from: data), msg.type == "inputFocus" {
                    return msg
                }
            }
            XCTFail("Expected inputFocus message within \(maxMessages) control messages")
            throw NSError(domain: "JustRemoteCoreTests", code: 2)
        }

        // Left click -> debounced 50ms -> emits inputFocus(editable: true, secure: false, trigger: .click)
        try await client.sendJSON(["type": "click", "x": 0.5, "y": 0.5, "button": "left", "clickCount": 1])
        let firstClick = try await readNextInputFocus()
        XCTAssertEqual(firstClick, InputFocusMessage(editable: true, secure: false, trigger: .click))

        // Dragging mouseDown -> distant mouseUp must NOT trigger click probe
        let countBeforeDrag = clickProbeCount.withLock { $0 }
        try await client.sendJSON(["type": "mouseDown", "x": 0.2, "y": 0.2, "button": "left"])
        try await client.sendJSON(["type": "mouseUp", "x": 0.7, "y": 0.7, "button": "left"])
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(clickProbeCount.withLock { $0 }, countBeforeDrag, "Mouse drag must NOT trigger click inputFocus probe")

        // Non-drag mouseDown -> mouseUp on same editable box MUST re-emit click inputFocus
        try await client.sendJSON(["type": "mouseDown", "x": 0.5, "y": 0.5, "button": "left"])
        try await client.sendJSON(["type": "mouseUp", "x": 0.502, "y": 0.501, "button": "left"])
        let secondClick = try await readNextInputFocus()
        XCTAssertEqual(secondClick, InputFocusMessage(editable: true, secure: false, trigger: .click))

        // Transition to secure field -> 750ms poll emits inputFocus(editable: true, secure: true, trigger: .poll)
        probeState.withLock { $0 = InputFocusState(editable: true, secure: true) }
        let pollSecure = try await readNextInputFocus()
        XCTAssertEqual(pollSecure, InputFocusMessage(editable: true, secure: true, trigger: .poll))
    }

    // MARK: - 54. Auto-Lock on Disconnect (Immediate + Grace Period + Cancel) & setCursorVisible

    @MainActor
    func testAutoLockOnDisconnectGracePeriodAndCursorVisibilityControl() async throws {
        // 1) Protocol action parsing & capabilities
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"action","name":"setAutoLockOnDisconnect","params":{"enabled":"true"}}"#),
            .action(name: "setAutoLockOnDisconnect", params: ["enabled": "true"])
        )
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"action","name":"setCursorVisible","params":{"visible":"false"}}"#),
            .action(name: "setCursorVisible", params: ["visible": "false"])
        )
        XCTAssertTrue(ServerCapabilities().features.contains("autoLockOnDisconnect"))
        XCTAssertTrue(ServerCapabilities().features.contains("cursorVisibility"))

        // 2) Live mock RemoteEngine: autoLockOnDisconnect + setCursorVisible + disconnect restore
        let lockCount = OSAllocatedUnfairLock(initialState: 0)
        let mockCap = MockCaptureProvider()
        let engine = RemoteEngine(
            port: 0, mockMode: true, tokenOverride: "autolock-cursor-tok",
            captureSource: mockCap, autoLockGraceSeconds: 0.25,
            lockScreenAction: { lockCount.withLock { $0 += 1 } }
        )
        try await engine.start()
        defer { Task { @MainActor in await engine.stop() } }
        XCTAssertFalse(engine.isAutoLockOnDisconnectEnabled)

        func connectQUIC() async throws -> LoopbackQUICClient {
            let qInfo = try XCTUnwrap(engine.quicDiscoveryInfo)
            let c = LoopbackQUICClient(port: qInfo.port, expectedCertSHA256: qInfo.certSHA256)
            try await c.connect()
            _ = try await c.authenticate(token: "autolock-cursor-tok", proofCertSHA256: qInfo.certSHA256)
            return c
        }

        let c1 = try await connectQUIC()
        let hello1 = try await c1.readControlJSON(type: "hello")
        XCTAssertEqual(hello1["autoLockOnDisconnect"] as? Bool, false)
        let feats1 = try XCTUnwrap((hello1["capabilities"] as? [String: Any])?["features"] as? [String])
        XCTAssertTrue(feats1.contains("autoLockOnDisconnect") && feats1.contains("cursorVisibility"))

        try await c1.sendJSON(["type": "clientHello", "capabilities": ["webcodecs": true, "decoupledCursor": false, "dirtyRects": true]])
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(mockCap.currentShowsCursor)

        try await c1.sendJSON(["type": "action", "name": "setCursorVisible", "params": ["visible": "false"]])
        _ = try await c1.readControlJSON(type: "actionResult")
        XCTAssertFalse(mockCap.currentShowsCursor)
        let updatesAfterHide = mockCap.showsCursorUpdateCount
        try await c1.sendJSON(["type": "action", "name": "setCursorVisible", "params": ["visible": "false"]])
        _ = try await c1.readControlJSON(type: "actionResult")
        XCTAssertEqual(mockCap.showsCursorUpdateCount, updatesAfterHide, "Redundant setCursorVisible(false) must not reconfigure stream")

        try await c1.sendJSON(["type": "action", "name": "setAutoLockOnDisconnect", "params": ["enabled": "true"]])
        let actionRes = try await c1.readControlJSON(type: "actionResult")
        XCTAssertEqual(actionRes["ok"] as? Bool, true)
        XCTAssertEqual(actionRes["autoLockOnDisconnect"] as? Bool, true)
        XCTAssertTrue(engine.isAutoLockOnDisconnectEnabled)

        c1.close()
        try await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertTrue(mockCap.currentShowsCursor)
        XCTAssertEqual(lockCount.withLock { $0 }, 1)

        let c2 = try await connectQUIC()
        let hello2 = try await c2.readControlJSON(type: "hello")
        XCTAssertEqual(hello2["autoLockOnDisconnect"] as? Bool, true)
        let c3 = try await connectQUIC()
        _ = try await c3.readControlJSON(type: "hello")
        c2.close()
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(lockCount.withLock { $0 }, 1, "Takeover/reconnect must NOT trigger auto-lock")

        try await c3.sendJSON(["type": "action", "name": "setAutoLockOnDisconnect", "params": ["enabled": "false"]])
        _ = try await c3.readControlJSON(type: "actionResult")
        c3.close()
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(lockCount.withLock { $0 }, 1)
    }

    // MARK: - 55. VirtualMicBridge, BinaryFrameHeader (.micAudio/.pcmS16LE), QUIC 0x04 Uplink & Disconnect Restore

    @MainActor
    func testVirtualMicFrameCodecQUICUplinkSetMicAndDisconnectDefaultInputRestore() async throws {
        // 1) BinaryFrameHeader pack/unpack for frameType = 7 (.micAudio), encoding = 8 (.pcmS16LE)
        let sampleCount = 960 // 20ms @ 48kHz Mono
        var pcm = Data(capacity: sampleCount * 2)
        for i in 0..<sampleCount {
            let s: Int16 = (i % 2 == 0) ? 16_384 : -16_384 // +0.5 / -0.5
            pcm.append(UInt8(truncatingIfNeeded: UInt16(bitPattern: s)))
            pcm.append(UInt8(truncatingIfNeeded: UInt16(bitPattern: s) >> 8))
        }
        let header = BinaryFrameHeader(
            frameType: .micAudio,
            encoding: .pcmS16LE,
            flags: [],
            frameId: 7,
            displayW: 48_000,
            displayH: 1,
            tileX: 0,
            tileY: 0,
            tileW: 0,
            tileH: 0,
            timestampMs: 1_700_000_000_000
        )
        let packed = FrameCodec.pack(header: header, payload: pcm)
        let unpacked = try FrameCodec.unpack(packed)
        XCTAssertEqual(unpacked.header, header)
        XCTAssertEqual(unpacked.payload, pcm)
        XCTAssertEqual(packed[3], 7)
        XCTAssertEqual(packed[4], 8)
        XCTAssertTrue(ServerCapabilities().features.contains("micForwarding"))

        // 2) Pure mock backend (never touches real CoreAudio or osascript)
        final class MockMicBackend: VirtualMicHardwareBackend, @unchecked Sendable {
            private struct State {
                var installed: Bool = true
                var defaultInputUID: String = "BuiltInMicrophoneDevice"
                var availableInputUIDs: [String] = ["BuiltInMicrophoneDevice"]
                var sinkStarted: Bool = false
                var startCount: Int = 0
                var stopCount: Int = 0
            }
            private let lock = OSAllocatedUnfairLock(initialState: State())

            var installed: Bool {
                get { lock.withLock { $0.installed } }
                set { lock.withLock { $0.installed = newValue } }
            }
            var defaultInputUID: String {
                get { lock.withLock { $0.defaultInputUID } }
                set { lock.withLock { $0.defaultInputUID = newValue } }
            }
            var availableInputUIDs: [String] {
                get { lock.withLock { $0.availableInputUIDs } }
                set { lock.withLock { $0.availableInputUIDs = newValue } }
            }
            var sinkStarted: Bool { lock.withLock { $0.sinkStarted } }

            func isDriverInstalled() -> Bool { lock.withLock { $0.installed } }
            func currentDefaultInputDeviceUID() -> String? { lock.withLock { $0.defaultInputUID } }
            @discardableResult func setDefaultInputDevice(uid: String) -> Bool {
                lock.withLock { state in
                    guard uid == CoreAudioVirtualMicBackend.micDeviceUID || state.availableInputUIDs.contains(uid) else {
                        return false
                    }
                    state.defaultInputUID = uid
                    return true
                }
            }
            func fallbackInputDeviceUID(excludingUIDs: Set<String>) -> String? {
                lock.withLock { state in
                    state.availableInputUIDs.first { !excludingUIDs.contains($0) }
                }
            }
            func startSinkOutput(renderCallback: @escaping @Sendable (UnsafeMutablePointer<Float>, Int) -> Void) throws {
                lock.withLock { state in
                    state.sinkStarted = true
                    state.startCount += 1
                }
            }
            func stopSinkOutput() {
                lock.withLock { state in
                    state.sinkStarted = false
                    state.stopCount += 1
                }
            }
        }

        let backend = MockMicBackend()
        let bridge = VirtualMicBridge(backend: backend)

        // Driver missing -> enable throws .driverNotInstalled and leaves default input untouched
        backend.installed = false
        XCTAssertThrowsError(try bridge.enable(switchDefaultInput: true)) { err in
            XCTAssertEqual(err as? VirtualMicError, .driverNotInstalled)
        }
        XCTAssertEqual(backend.defaultInputUID, "BuiltInMicrophoneDevice")
        XCTAssertFalse(bridge.isEnabled)

        // Driver installed -> live RemoteEngine QUIC 0x04 bidirectional uplink + live driver toggle + disconnect restore
        backend.installed = true
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: "mic-uplink-tok", virtualMicBridge: bridge)
        try await engine.start()
        defer { Task { @MainActor in await engine.stop() } }

        let qInfo = try XCTUnwrap(engine.quicDiscoveryInfo)
        let client = LoopbackQUICClient(port: qInfo.port, expectedCertSHA256: qInfo.certSHA256)
        try await client.connect()
        _ = try await client.authenticate(token: "mic-uplink-tok", proofCertSHA256: qInfo.certSHA256)

        let hello = try await client.readControlJSON(type: "hello")
        let features = try XCTUnwrap((hello["capabilities"] as? [String: Any])?["features"] as? [String])
        XCTAssertTrue(features.contains("micForwarding"))
        XCTAssertEqual(hello["micDriverInstalled"] as? Bool, true)
        XCTAssertEqual(hello["micEnabled"] as? Bool, false)

        try await client.sendJSON(["type": "action", "name": "setMic", "params": ["enabled": "true", "switchDefault": "true"]])
        let enableRes = try await client.readControlJSON(type: "actionResult")
        XCTAssertEqual(enableRes["ok"] as? Bool, true)
        XCTAssertEqual(enableRes["micDriverInstalled"] as? Bool, true)
        XCTAssertEqual(enableRes["micEnabled"] as? Bool, true)
        XCTAssertTrue(backend.sinkStarted)
        XCTAssertEqual(backend.defaultInputUID, CoreAudioVirtualMicBackend.micDeviceUID)

        // Send 5× 20ms packets (100ms = 4800 < 5760 priming cushion) -> holds silence without dropping samples
        try await Task.sleep(nanoseconds: 40_000_000)
        for _ in 0..<5 {
            try await client.sendBinary(packed, on: .audio)
        }
        for _ in 0..<40 where bridge.totalEnqueuedSamples < UInt64(sampleCount * 5) {
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        XCTAssertEqual(bridge.totalEnqueuedSamples, UInt64(sampleCount * 5))
        XCTAssertEqual(bridge.pullSamplesForTesting(frameCount: 4), [0, 0, 0, 0], "Ring must hold silence while below 120ms priming cushion")

        // Send 6th packet (total 5760 == 120ms) -> exits priming and streams exact polarity continuously
        try await client.sendBinary(packed, on: .audio)
        for _ in 0..<30 where bridge.totalEnqueuedSamples < UInt64(sampleCount * 6) {
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        let pulled6 = bridge.pullSamplesForTesting(frameCount: 5760)
        XCTAssertEqual(pulled6[0], 0.5, accuracy: 0.001)
        XCTAssertEqual(pulled6[1], -0.5, accuracy: 0.001)
        XCTAssertEqual(pulled6[5759], -0.5, accuracy: 0.001)

        // Underrun re-enters priming, then realistic 100ms iOS installTap cadence (5×20ms sine bursts every 100ms)
        // pulled continuously at 512 frames (10.67ms) for 1+ second MUST have 0 underruns and 0 silence cliffs!
        XCTAssertEqual(bridge.pullSamplesForTesting(frameCount: 512), [Float](repeating: 0, count: 512))
        var phase = 0
        func makeSinePacket() -> Data {
            var d = Data(capacity: sampleCount * 2)
            for _ in 0..<sampleCount {
                let s = Int16((sin(2.0 * Double.pi * 440.0 * Double(phase) / 48_000.0) * 0.6 * 32_767.0).rounded())
                d.append(UInt8(truncatingIfNeeded: UInt16(bitPattern: s)))
                d.append(UInt8(truncatingIfNeeded: UInt16(bitPattern: s) >> 8))
                phase += 1
            }
            return d
        }
        var startedStreaming = false
        var activeBlockCount = 0
        var elapsedSamples = 0
        var pulledSamples = 0
        for burst in 0..<12 {
            // Every 100 ms, iOS installTap synchronously delivers 5 × 20 ms packets (4800 samples)
            for _ in 0..<5 {
                bridge.enqueuePCMS16LE(makeSinePacket())
            }
            elapsedSamples += 4_800
            // AUHAL pulls 512-sample blocks (~10.67 ms) continuously across each 100 ms interval
            while pulledSamples + 512 <= elapsedSamples {
                let block = bridge.pullSamplesForTesting(frameCount: 512)
                pulledSamples += 512
                let rms = sqrt(block.reduce(0.0) { $0 + Double($1 * $1) } / Double(block.count))
                if burst == 0 {
                    XCTAssertEqual(rms, 0.0, accuracy: 1e-6, "First 100ms burst (< 120ms priming) must hold silence")
                } else {
                    startedStreaming = true
                    activeBlockCount += 1
                    XCTAssertGreaterThan(rms, 0.35, "Continuous 100ms iOS burst stream must have ZERO underruns / silence cliffs (burst \(burst))")
                }
            }
        }
        XCTAssertTrue(startedStreaming)
        XCTAssertGreaterThanOrEqual(activeBlockCount, 100, "Expected >1s of continuous 512-frame non-silent audio blocks")
        XCTAssertEqual(bridge.recentPeak, 0.60, accuracy: 0.02)
        XCTAssertEqual(bridge.maxPeak, 0.60, accuracy: 0.02)
        // Trailing silence packet zeroes lastPeak while preserving session maxPeak for post-speech diagnostics
        bridge.enqueuePCMS16LE(Data(count: sampleCount * 2))
        XCTAssertEqual(bridge.recentPeak, 0.0, accuracy: 0.001)
        XCTAssertEqual(bridge.maxPeak, 0.60, accuracy: 0.02)

        // Diagnostics summary includes privacy-safe `mic=on(samples=...,maxPeak=...,lastPeak=...)` when mic is enabled
        try await client.sendJSON(["type": "action", "name": "getDiagnostics", "params": [:]])
        let diagRes = try await client.readControlJSON(type: "actionResult")
        let diagMsg = try XCTUnwrap(diagRes["message"] as? String)
        XCTAssertTrue(
            diagMsg.contains("mic=on(samples=\(bridge.totalEnqueuedSamples),maxPeak=0.60,lastPeak=0.00)"),
            "Diagnostics summary must expose privacy-safe mic sample count, maxPeak & lastPeak: \(diagMsg)"
        )

        // Live uninstall / reinstall push sync without reconnect
        backend.installed = false
        engine.refreshMicDriverStatus()
        let uninstallSync = try await client.readControlJSON(type: "actionResult")
        XCTAssertEqual(uninstallSync["name"] as? String, "setMic")
        XCTAssertEqual(uninstallSync["micDriverInstalled"] as? Bool, false)
        XCTAssertEqual(uninstallSync["micEnabled"] as? Bool, false)
        XCTAssertFalse(engine.isMicEnabled)
        XCTAssertEqual(backend.defaultInputUID, "BuiltInMicrophoneDevice")

        backend.installed = true
        engine.refreshMicDriverStatus()
        let installSync = try await client.readControlJSON(type: "actionResult")
        XCTAssertEqual(installSync["name"] as? String, "setMic")
        XCTAssertEqual(installSync["micDriverInstalled"] as? Bool, true)
        XCTAssertEqual(installSync["micEnabled"] as? Bool, false)

        // Re-enable mic then verify rapid takeover synchronously disables mic BEFORE new client's hello
        try await client.sendJSON(["type": "action", "name": "setMic", "params": ["enabled": "true", "switchDefault": "true"]])
        _ = try await client.readControlJSON(type: "actionResult")
        XCTAssertEqual(backend.defaultInputUID, CoreAudioVirtualMicBackend.micDeviceUID)
        XCTAssertTrue(engine.isMicEnabled)

        let client2 = LoopbackQUICClient(port: qInfo.port, expectedCertSHA256: qInfo.certSHA256)
        try await client2.connect()
        _ = try await client2.authenticate(token: "mic-uplink-tok", proofCertSHA256: qInfo.certSHA256)
        let hello2 = try await client2.readControlJSON(type: "hello")
        XCTAssertEqual(hello2["micEnabled"] as? Bool, false, "Rapid reconnect/takeover must synchronously disable virtual mic before sending hello")
        XCTAssertFalse(engine.isMicEnabled)
        XCTAssertFalse(backend.sinkStarted)
        XCTAssertEqual(backend.defaultInputUID, "BuiltInMicrophoneDevice")
        client.close()
        client2.close()

        // Unplugged original mic (e.g. AirPods/USB mic removed mid-session) must fall back to BuiltIn instead of leaving JustRemoteMic.input stuck
        backend.availableInputUIDs = ["BluetoothAirPodsMic", "BuiltInMicrophoneDevice"]
        backend.defaultInputUID = "BluetoothAirPodsMic"
        try bridge.enable(switchDefaultInput: true)
        XCTAssertEqual(backend.defaultInputUID, CoreAudioVirtualMicBackend.micDeviceUID)
        backend.availableInputUIDs = ["BuiltInMicrophoneDevice"] // BluetoothAirPodsMic unplugged!
        bridge.disable()
        XCTAssertEqual(backend.defaultInputUID, "BuiltInMicrophoneDevice", "Unplugged saved mic must fall back to an available non-JustRemote input device")

        // Verify centralized protocol transfer/clipboard size constants stay aligned across modules
        XCTAssertEqual(FileDropReceiver.maxFileBytes, JustRemoteProtocol.maxFileTransferBytes)
        XCTAssertEqual(InputInjector.maxClipboardImageBytes, JustRemoteProtocol.maxClipboardImageBytes)
        XCTAssertEqual(JustRemoteProtocol.fileTransferChunkBytes, 512 * 1024)
    }

    // MARK: - 56. QUICCertificateManager Pure In-Memory Zero-File Identity

    func testQUICCertificateManagerPureInMemoryZeroKeychainFilesAndMultiHandshake() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
        let certMgr = try QUICCertificateManager()
        XCTAssertEqual(certMgr.certSHA256Hex.count, 64)

        let authStore = AuthStore.ephemeral(token: "mem-identity-tok")
        let server = QUICServer(authStore: authStore, rateLimiter: AuthRateLimiter())
        let info = try await server.start(preferredPort: 0)
        defer { server.stop() }

        for _ in 0..<2 {
            let client = LoopbackQUICClient(port: info.port, expectedCertSHA256: info.certSHA256)
            defer { client.close() }
            try await client.connect()
            let auth = try await client.authenticate(token: "mem-identity-tok", proofCertSHA256: info.certSHA256)
            XCTAssertEqual(auth.response["type"] as? String, "quicAuthOk")
        }

        let afterHandshakeKeychains = (try? FileManager.default.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil))?
            .filter { $0.lastPathComponent.hasPrefix("justremote-quic-") && $0.pathExtension == "keychain-db" } ?? []
        XCTAssertTrue(afterHandshakeKeychains.isEmpty, "Zero .keychain-db files must exist after QUIC TLS 1.3 handshakes")
    }

    // MARK: - 57. PrivacyCurtain Non-Occlusion Invariants & Zero-Flash In-Place Window Reuse (Headless)

    @MainActor
    func testPrivacyCurtainWindowDoesNotOccludeUnderlyingWindows() throws {
        let f1 = NSRect(x: 40, y: 40, width: 120, height: 120)
        let f2 = NSRect(x: 40, y: 40, width: 160, height: 140)
        let f3 = NSRect(x: 220, y: 40, width: 120, height: 120)

        let curtain = PrivacyCurtainController.makeCurtainWindow(frame: f1, isChinese: true)
        defer { curtain.close() }
        XCTAssertFalse(curtain.isOpaque, "Privacy curtain must be non-opaque so WindowServer does not occlude Electron/WeChat windows")
        XCTAssertLessThan(curtain.alphaValue, 1.0, "Privacy curtain alphaValue must be strictly < 1.0")
        XCTAssertGreaterThanOrEqual(curtain.alphaValue, 0.99, "Privacy curtain must remain visually pure black (>= 0.99)")
        XCTAssertEqual(curtain.sharingType, .none, "Privacy curtain must stay excluded from ScreenCaptureKit")

        let step1 = PrivacyCurtainController.reconcileCurtainWindows(existing: [], targetFrames: [f1], isChinese: true)
        XCTAssertEqual(step1.kept.count, 1)
        XCTAssertTrue(step1.retired.isEmpty)
        let original = step1.kept[0]
        defer { original.close() }

        let step2 = PrivacyCurtainController.reconcileCurtainWindows(existing: step1.kept, targetFrames: [f2], isChinese: true)
        XCTAssertTrue(step2.kept.count == 1 && step2.retired.isEmpty && step2.kept[0] === original)
        XCTAssertEqual(step2.kept[0].frame.size, f2.size)

        let step3 = PrivacyCurtainController.reconcileCurtainWindows(existing: step2.kept, targetFrames: [f2, f3], isChinese: true)
        XCTAssertTrue(step3.kept.count == 2 && step3.retired.isEmpty && step3.kept[0] === original)
        let second = step3.kept[1]
        defer { second.close() }

        let step4 = PrivacyCurtainController.reconcileCurtainWindows(existing: step3.kept, targetFrames: [f2], isChinese: true)
        XCTAssertTrue(step4.kept.count == 1 && step4.kept[0] === original && step4.retired.count == 1 && step4.retired[0] === second)
    }

    // MARK: - 61. Focus-Mode Virtual Display Chrome Sizing & Display-Backed Window Capture Region

    func testFocusModeVirtualDisplayChromeSizingAndDisplayBackedWindowCaptureRegion() {
        let vdSize = WindowFocusManager.focusModeVirtualDisplaySize(requestedWidth: 1018, requestedHeight: 716, verticalChromeInset: 30)
        XCTAssertEqual(vdSize.width, 1018)
        XCTAssertEqual(vdSize.height, 746)
        let targetFrame = WindowFocusManager.computeTargetFrame(
            requestedWidth: 1018, requestedHeight: 716,
            visibleDisplayBounds: CGRect(x: 0, y: 30, width: vdSize.width, height: vdSize.height - 30)
        )
        XCTAssertEqual(targetFrame, CGRect(x: 0, y: 30, width: 1018, height: 716))
        XCTAssertLessThan(abs(Double(targetFrame.width) / Double(targetFrame.height) - 2000.0 / 1406.0) / (2000.0 / 1406.0), 0.005)
        XCTAssertEqual(WindowFocusManager.focusModeVirtualDisplaySize(requestedWidth: 1018, requestedHeight: 716, verticalChromeInset: 31).height, 748)
        XCTAssertEqual(WindowFocusManager.focusModeVirtualDisplaySize(requestedWidth: 1018, requestedHeight: 716, verticalChromeInset: 0).height, 716)

        // Table-driven display-backed `.window` capture region checks
        let regionCases: [(CGRect, CGRect, CGRect?, CGRect?, Int?, Int?)] = [
            (CGRect(x: 0, y: 30, width: 1018, height: 716), CGRect(x: 0, y: 0, width: 1018, height: 746), CGRect(x: 0, y: 30, width: 1018, height: 716), CGRect(x: 0, y: 30, width: 1018, height: 716), 2036, 1432),
            (CGRect(x: 1540, y: 50, width: 1000, height: 700), CGRect(x: 1440, y: 0, width: 1920, height: 1080), CGRect(x: 100, y: 50, width: 1000, height: 700), CGRect(x: 1540, y: 50, width: 1000, height: 700), 2000, 1400),
            (CGRect(x: -50, y: 30, width: 600, height: 500), CGRect(x: 0, y: 0, width: 1018, height: 746), CGRect(x: 0, y: 30, width: 550, height: 500), CGRect(x: 0, y: 30, width: 550, height: 500), 1100, 1000),
            (CGRect(x: 3000, y: 0, width: 500, height: 500), CGRect(x: 0, y: 0, width: 1018, height: 746), nil, nil, nil, nil)
        ]
        for (win, disp, expSrc, expGlobal, expW, expH) in regionCases {
            let r = ScreenCaptureKitProvider.computeWindowCaptureRegion(windowFrame: win, displayBounds: disp, displayScale: 2.0)
            XCTAssertEqual(r?.sourceRect, expSrc)
            XCTAssertEqual(r?.globalBounds, expGlobal)
            XCTAssertEqual(r?.pixelWidth, expW)
            XCTAssertEqual(r?.pixelHeight, expH)
        }

        let installCmd = VirtualMicBridge.buildInstallDriverShellCommand(sourcePath: "/Applications/JustRemote.app/Contents/Library/Audio/Plug-Ins/HAL/JustRemoteMic.driver")
        let reload = "(/usr/bin/killall -9 coreaudiod || /bin/launchctl kickstart -kp system/com.apple.audio.coreaudiod || true)"
        XCTAssertTrue(installCmd.contains("xattr -cr ") && installCmd.contains(reload))
        let uninstallCmd = VirtualMicBridge.buildUninstallDriverShellCommand()
        XCTAssertTrue(uninstallCmd.contains("rm -rf ") && uninstallCmd.contains(reload))
        XCTAssertTrue(VirtualMicBridge.isUserAuthorizationCanceledError(VirtualMicError.installFailed("execution error: User canceled. (-128)")))
        XCTAssertFalse(VirtualMicBridge.isUserAuthorizationCanceledError(VirtualMicError.installFailed("osascript exit 1")))
    }

    // MARK: - 62. Standalone Modifier / Fn Key Mapping, flagsChanged Flags & Disconnect Release

    func testStandaloneModifierAndFnKeyMappingFlagsAndDisconnectRelease() {
        // 1) KeyCodeMapper resolves Fn/Function (exact + lowercase) and right-side modifiers
        let mapped: [(String, Int, CGEventFlags)] = [
            ("Fn", kVK_Function, .maskSecondaryFn),
            ("fn", kVK_Function, .maskSecondaryFn),
            ("Function", kVK_Function, .maskSecondaryFn),
            ("function", kVK_Function, .maskSecondaryFn),
            ("AltRight", kVK_RightOption, .maskAlternate),
            ("MetaRight", kVK_RightCommand, .maskCommand),
            ("ControlRight", kVK_RightControl, .maskControl),
            ("ShiftRight", kVK_RightShift, .maskShift)
        ]
        for (name, expectedCode, expectedFlag) in mapped {
            let code = KeyCodeMapper.virtualKeyCode(for: name)
            XCTAssertEqual(code, UInt16(expectedCode), "KeyCodeMapper(\(name))")
            XCTAssertTrue(InputInjector.isStandaloneModifierKeyCode(UInt16(expectedCode)), "isStandaloneModifierKeyCode(\(name))")
            XCTAssertEqual(InputInjector.standaloneModifierFlag(for: UInt16(expectedCode)), expectedFlag)
            XCTAssertEqual(
                InputInjector.standaloneModifierFlags(forKeyCode: UInt16(expectedCode), keyDown: true),
                expectedFlag
            )
            XCTAssertEqual(
                InputInjector.standaloneModifierFlags(forKeyCode: UInt16(expectedCode), keyDown: false),
                []
            )
        }
        XCTAssertFalse(InputInjector.isStandaloneModifierKeyCode(UInt16(kVK_ANSI_A)))
        XCTAssertFalse(InputInjector.isStandaloneModifierKeyCode(UInt16(kVK_Space)))

        // 2) Concurrent held modifiers merge cleanly on press and preserve sibling flags on release
        let fnCode = UInt16(kVK_Function)
        let rOptCode = UInt16(kVK_RightOption)
        let lOptCode = UInt16(kVK_Option)
        XCTAssertEqual(
            InputInjector.standaloneModifierFlags(forKeyCode: fnCode, keyDown: true, otherModifiers: [.command], pressedKeyCodes: [rOptCode, fnCode]),
            [.maskSecondaryFn, .maskCommand, .maskAlternate]
        )
        XCTAssertEqual(
            InputInjector.standaloneModifierFlags(forKeyCode: fnCode, keyDown: false, otherModifiers: [.command], pressedKeyCodes: [rOptCode]),
            [.maskCommand, .maskAlternate]
        )
        // Releasing AltRight while AltLeft is still held keeps .maskAlternate; releasing when alone clears it
        XCTAssertEqual(
            InputInjector.standaloneModifierFlags(forKeyCode: rOptCode, keyDown: false, pressedKeyCodes: [lOptCode]),
            [.maskAlternate]
        )
        XCTAssertEqual(
            InputInjector.standaloneModifierFlags(forKeyCode: rOptCode, keyDown: false, otherModifiers: [.option], pressedKeyCodes: []),
            []
        )

        // 3) Actual CGEvent construction (in-memory, never posted): standalone modifiers emit .flagsChanged + magic tag
        if let fnDown = InputInjector.makeKeyEvent(keyCode: fnCode, keyDown: true),
           let fnUp = InputInjector.makeKeyEvent(keyCode: fnCode, keyDown: false),
           let rOptDown = InputInjector.makeKeyEvent(keyCode: rOptCode, keyDown: true) {
            XCTAssertEqual(fnDown.type, .flagsChanged)
            XCTAssertEqual(fnDown.getIntegerValueField(.keyboardEventKeycode), Int64(kVK_Function))
            XCTAssertTrue(fnDown.flags.contains(.maskSecondaryFn))
            XCTAssertEqual(fnDown.getIntegerValueField(.eventSourceUserData), PrivacyInputFilter.remoteEventMagicTag)

            XCTAssertEqual(fnUp.type, .flagsChanged)
            XCTAssertFalse(fnUp.flags.contains(.maskSecondaryFn))
            XCTAssertEqual(fnUp.getIntegerValueField(.eventSourceUserData), PrivacyInputFilter.remoteEventMagicTag)

            XCTAssertEqual(rOptDown.type, .flagsChanged)
            XCTAssertEqual(rOptDown.getIntegerValueField(.keyboardEventKeycode), Int64(kVK_RightOption))
            XCTAssertTrue(rOptDown.flags.contains(.maskAlternate))
        }

        // 4) Dry-run Hold-to-Talk keyDown + disconnect releaseAllInputs prevents stuck Fn / Right Option
        let injector = InputInjector(isDryRun: true)
        injector.keyDown(code: "Fn", modifiers: [])
        injector.keyDown(code: "AltRight", modifiers: [])
        injector.releaseAllInputs()
        XCTAssertEqual(injector.recordedActions, [
            .keyDown(keyCode: fnCode, modifiers: []),
            .keyDown(keyCode: rOptCode, modifiers: []),
            .keyUp(keyCode: rOptCode, modifiers: []),
            .keyUp(keyCode: fnCode, modifiers: [])
        ])
    }

    // MARK: - 57. Wave 1 macOS P0/P1 Regressions

    @MainActor
    func testWave1MacOSP0P1Regressions() async throws {
        // 1) InputInjector sticky-key P0: held standalone modifiers stay solely in `pressedKeyCodes`
        let injector = InputInjector(isDryRun: true)
        let cmdCode = UInt16(kVK_Command)
        let cCode = UInt16(kVK_ANSI_C)

        // Holding MetaLeft while pressing/releasing KeyC with [.command] MUST preserve MetaLeft as held
        injector.keyDown(code: "MetaLeft", modifiers: [])
        injector.keyDown(code: "KeyC", modifiers: [.command])
        injector.keyUp(code: "KeyC", modifiers: [.command])
        XCTAssertEqual(injector.pressedKeyCodesSnapshot, [cmdCode])
        XCTAssertEqual(InputInjector.heldStandaloneModifiers(from: injector.pressedKeyCodesSnapshot), [.command])
        injector.keyUp(code: "MetaLeft", modifiers: [])
        XCTAssertTrue(injector.pressedKeyCodesSnapshot.isEmpty)

        // Pressing KeyC with [.command] and releasing with [] (no standalone MetaLeft pressed) MUST NOT stick Command
        injector.clearRecordedActions()
        injector.keyDown(code: "KeyC", modifiers: [.command])
        injector.keyUp(code: "KeyC", modifiers: [])
        XCTAssertTrue(injector.pressedKeyCodesSnapshot.isEmpty)
        injector.releaseAllInputs()
        XCTAssertEqual(injector.recordedActions, [
            .keyDown(keyCode: cCode, modifiers: [.command]),
            .keyUp(keyCode: cCode, modifiers: [])
        ], "releaseAllInputs must not emit bogus extra modifier keyUp when no standalone modifier was held")

        // Consolidated KeyCodeMapper parity check
        XCTAssertEqual(KeyCodeMapper.virtualKeyCode(for: "KeyZ"), UInt16(kVK_ANSI_Z))
        XCTAssertEqual(KeyCodeMapper.virtualKeyCode(for: "z"), UInt16(kVK_ANSI_Z))
        XCTAssertEqual(KeyCodeMapper.virtualKeyCode(for: "slash"), UInt16(kVK_ANSI_Slash))
        XCTAssertEqual(KeyCodeMapper.virtualKeyCode(for: "/"), UInt16(kVK_ANSI_Slash))
        XCTAssertEqual(KeyCodeMapper.asciiKeyChord(for: "@")?.keyCode, UInt16(kVK_ANSI_2))
        XCTAssertEqual(KeyCodeMapper.asciiKeyChord(for: "@")?.modifiers, [.shift])
        XCTAssertEqual(KeyCodeMapper.asciiKeyChord(for: "2")?.modifiers, [])
        XCTAssertEqual(injector.mockClipboard, "https://github.com/zju-SWJ/JustRemote")

        // 2) WindowFocusManager Left/Right/Bottom Dock + Menu Bar visibleBounds calculation
        let full = CGRect(x: 0, y: 0, width: 1512, height: 982)
        // Left Dock (64pt) + Top Menu Bar (38pt)
        let leftDockVis = WindowFocusManager.visibleBounds(
            fullFrame: full,
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleScreenFrame: CGRect(x: 64, y: 0, width: 1448, height: 944)
        )
        XCTAssertEqual(leftDockVis, CGRect(x: 64, y: 38, width: 1448, height: 944))

        // Right Dock (72pt) + Top Menu Bar (30pt)
        let rightDockVis = WindowFocusManager.visibleBounds(
            fullFrame: full,
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleScreenFrame: CGRect(x: 0, y: 0, width: 1440, height: 952)
        )
        XCTAssertEqual(rightDockVis, CGRect(x: 0, y: 30, width: 1440, height: 952))

        // Bottom Dock (70pt) + Top Menu Bar (30pt)
        let bottomDockVis = WindowFocusManager.visibleBounds(
            fullFrame: full,
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleScreenFrame: CGRect(x: 0, y: 70, width: 1512, height: 882)
        )
        XCTAssertEqual(bottomDockVis, CGRect(x: 0, y: 30, width: 1512, height: 882))

        // 3) InputFocusProbe Terminal.app sudo (editable AXTextArea + corroborated consoleSecureInputPIDs) & SecurityAgent click
        let terminalArea = AXFocusedElementSnapshot(
            role: "AXTextArea",
            isEnabled: true,
            isEditable: true,
            isValueSettable: true,
            frame: CGRect(x: 100, y: 100, width: 800, height: 500)
        )
        let terminalSudoEnv = SecureInputEnvironmentSnapshot(
            isSecureEventInputEnabled: true,
            frontmostAppBundleID: "com.apple.Terminal",
            frontmostAppPID: 4321,
            topmostVisibleWindowBundleID: "com.apple.Terminal",
            consoleSecureInputPIDs: [4321]
        )
        XCTAssertEqual(
            InputFocusProbe.evaluate(element: terminalArea, environment: terminalSudoEnv, trigger: .poll),
            InputFocusState(editable: true, secure: true),
            "Terminal.app editable AXTextArea with matching consoleSecureInputPID must upgrade to secure: true"
        )
        let securityAgentEnv = SecureInputEnvironmentSnapshot(
            isSecureEventInputEnabled: true,
            frontmostAppBundleID: "com.apple.SecurityAgent",
            frontmostAppPID: 5555,
            topmostVisibleWindowBundleID: "com.apple.SecurityAgent",
            consoleSecureInputPIDs: []
        )
        XCTAssertEqual(
            InputFocusProbe.evaluate(
                element: AXFocusedElementSnapshot(role: "AXGroup", isEnabled: true),
                environment: securityAgentEnv,
                trigger: .click
            ),
            InputFocusState(editable: true, secure: true),
            "Clicking inside SecurityAgent modal must still report secure password focus"
        )

        // 4) PrivacyCurtainController emergency unlock idempotency (second call does not double-fire callback)
        let curtain = PrivacyCurtainController(isDryRun: true)
        var unlockCount = 0
        curtain.onEmergencyUnlock = { unlockCount += 1 }
        _ = curtain.enable()
        curtain.simulateLocalEmergencyUnlock()
        curtain.simulateLocalEmergencyUnlock()
        XCTAssertFalse(curtain.isEnabled)
        XCTAssertEqual(unlockCount, 1)

        // 5) NetworkDiscovery.extractRemoteIP strips ::ffff: and zone IDs consistently
        XCTAssertEqual(
            NetworkDiscovery.extractRemoteIP(from: .hostPort(host: .name("::ffff:100.64.1.9%utun4", nil), port: 9876)),
            "100.64.1.9"
        )
        XCTAssertEqual(
            NetworkDiscovery.extractRemoteIP(from: .hostPort(host: .ipv4(.loopback), port: 9876)),
            "127.0.0.1"
        )

        // 6) FrameCodec over-budget direct QOI keeps lossless when JPEG doesn't save >= 25%,
        // and falls back cleanly to JPEG for high-entropy photographic content where JPEG saves heavily.
        let mockCap = MockCaptureProvider()
        _ = try await mockCap.start(target: nil)
        let sampleFrame = try XCTUnwrap(mockCap.latestFrame())
        let codec = ImageIOFrameEncoder()
        let flatCrisp = try XCTUnwrap(codec.encodeViewportCrisp(
            frame: sampleFrame,
            frameId: 11,
            viewport: .full,
            maxLongEdge: 3840,
            pngByteBudget: 128,
            jpegFallbackQuality: 0.85,
            forced: true,
            preferQOILZFSE: true
        ))
        let unpackedFlat = try FrameCodec.unpack(flatCrisp)
        XCTAssertEqual(unpackedFlat.header.encoding, .qoiLzfse, "Flat UI frame where lossless already beats/matches JPEG must stay lossless")

        // High-entropy noise buffer: lossless QOI+LZFSE is huge, while JPEG is far smaller (< 75% of lossless).
        let noiseW = 480, noiseH = 320
        var noisePB: CVPixelBuffer?
        let pbStatus = CVPixelBufferCreate(
            kCFAllocatorDefault,
            noiseW,
            noiseH,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary,
            &noisePB
        )
        XCTAssertEqual(pbStatus, kCVReturnSuccess)
        let unwrappedNoisePB = try XCTUnwrap(noisePB)
        CVPixelBufferLockBaseAddress(unwrappedNoisePB, [])
        if let base = CVPixelBufferGetBaseAddress(unwrappedNoisePB) {
            let bpr = CVPixelBufferGetBytesPerRow(unwrappedNoisePB)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            var rng: UInt64 = 0x1234_5678_9ABC_DEF0
            for y in 0..<noiseH {
                let row = ptr + y * bpr
                for x in 0..<noiseW {
                    rng = rng &* 6364136223846793005 &+ 1442695040888963407
                    row[x * 4 + 0] = UInt8(truncatingIfNeeded: rng >> 24)
                    row[x * 4 + 1] = UInt8(truncatingIfNeeded: rng >> 32)
                    row[x * 4 + 2] = UInt8(truncatingIfNeeded: rng >> 40)
                    row[x * 4 + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(unwrappedNoisePB, [])
        let noiseFrame = CapturedFrame(
            image: nil,
            pixelBuffer: unwrappedNoisePB,
            nativeWidth: noiseW,
            nativeHeight: noiseH,
            target: ActiveTarget(type: .display, id: 1),
            logicalBounds: CGRect(x: 0, y: 0, width: noiseW, height: noiseH),
            dirtyRects: [],
            timestampMs: 1234
        )
        let overBudgetCrisp = try XCTUnwrap(codec.encodeViewportCrisp(
            frame: noiseFrame,
            frameId: 12,
            viewport: .full,
            maxLongEdge: 3840,
            pngByteBudget: 128,
            jpegFallbackQuality: 0.85,
            forced: true,
            preferQOILZFSE: true
        ))
        let unpackedCrisp = try FrameCodec.unpack(overBudgetCrisp)
        XCTAssertEqual(unpackedCrisp.header.encoding, .jpeg)
        XCTAssertFalse(unpackedCrisp.header.flags.contains(.retinaNativeCrop), "Downscaled JPEG fallback must not claim retinaNativeCrop")

        // Desktop-sized (>1440px) high-entropy JPEG fallback must never downscale below 1440px long edge (e.g. blurry 885x622).
        let deskW = 2284, deskH = 1604
        var deskPB: CVPixelBuffer?
        XCTAssertEqual(
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                deskW,
                deskH,
                kCVPixelFormatType_32BGRA,
                [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary,
                &deskPB
            ),
            kCVReturnSuccess
        )
        let unwrappedDeskPB = try XCTUnwrap(deskPB)
        CVPixelBufferLockBaseAddress(unwrappedDeskPB, [])
        if let base = CVPixelBufferGetBaseAddress(unwrappedDeskPB) {
            let bpr = CVPixelBufferGetBytesPerRow(unwrappedDeskPB)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            var rng: UInt64 = 0xCAFE_BABE_1234_5678
            for y in 0..<deskH {
                let row = ptr + y * bpr
                for x in 0..<deskW {
                    rng = rng &* 6364136223846793005 &+ 1442695040888963407
                    row[x * 4 + 0] = UInt8(truncatingIfNeeded: rng >> 24)
                    row[x * 4 + 1] = UInt8(truncatingIfNeeded: rng >> 32)
                    row[x * 4 + 2] = UInt8(truncatingIfNeeded: rng >> 40)
                    row[x * 4 + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(unwrappedDeskPB, [])
        let deskFrame = CapturedFrame(
            image: nil,
            pixelBuffer: unwrappedDeskPB,
            nativeWidth: deskW,
            nativeHeight: deskH,
            target: ActiveTarget(type: .window, id: 1),
            logicalBounds: CGRect(x: 0, y: 0, width: deskW / 2, height: deskH / 2),
            dirtyRects: [],
            timestampMs: 1235
        )
        let deskCrisp = try XCTUnwrap(codec.encodeViewportCrisp(
            frame: deskFrame,
            frameId: 13,
            viewport: .full,
            maxLongEdge: 1600,
            minLongEdge: 1440,
            pngByteBudget: 120_000,
            jpegFallbackQuality: 0.86,
            forced: false,
            preferQOILZFSE: true
        ))
        let unpackedDesk = try FrameCodec.unpack(deskCrisp)
        XCTAssertEqual(unpackedDesk.header.encoding, .jpeg)
        let deskImgSrc = try XCTUnwrap(CGImageSourceCreateWithData(unpackedDesk.payload as CFData, nil))
        let deskDecoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(deskImgSrc, 0, nil))
        XCTAssertGreaterThanOrEqual(max(deskDecoded.width, deskDecoded.height), 1440, "Crisp JPEG fallback must never downscale below videoMaxLongEdge")

        // 7) RemoteEngine.formatStatusSummary consistency
        XCTAssertEqual(RemoteEngine.formatStatusSummary(isRunning: false, isPaused: true, clientCount: 0, isChinese: true), "已暂停")
        XCTAssertEqual(RemoteEngine.formatStatusSummary(isRunning: false, isPaused: false, clientCount: 0, isChinese: false), "Stopped")
        XCTAssertEqual(RemoteEngine.formatStatusSummary(isRunning: true, isPaused: false, clientCount: 0, isChinese: false), "Ready")
        XCTAssertEqual(RemoteEngine.formatStatusSummary(isRunning: true, isPaused: false, clientCount: 1, isChinese: true), "已连接 1 台")
    }

    func testCrispPatchBackpressureAdaptiveOWDJitterCodecHysteresisAndDiagnosticPersistence() throws {
        // 1) Queue isolation: `.crispPatch` must NEVER overwrite a parked `.crisp` tile, and
        // `reserveDynamicFrameWithSkipped` must pace micro-dirty patches when `hasPendingCrisp` is true
        // while keeping full-frame video unblocked.
        let (conn, session, tracker) = Self.makeDummyTracker(remoteIP: "100.64.0.9", transportHint: "tailscale", tailscaleRelay: "derp")
        defer { conn.cancel() }
        tracker.recordPingRTT(ms: 90.0)

        let first = session.sendBinaryWithOutcome(Data([1, 2, 3]), priority: .crisp)
        XCTAssertTrue(first.accepted)
        XCTAssertFalse(session.hasPendingCrisp)

        let parkedTile = session.sendBinaryWithOutcome(Data([4, 5, 6]), priority: .crisp)
        XCTAssertTrue(parkedTile.accepted)
        XCTAssertTrue(parkedTile.queuedInPendingCrisp)
        XCTAssertTrue(session.hasPendingCrisp)

        let rejectedPatch = session.sendBinaryWithOutcome(Data([7, 8, 9]), priority: .crispPatch)
        XCTAssertFalse(rejectedPatch.accepted, "Micro-dirty patch must never overwrite an unsent crisp tile in pendingCrisp")
        XCTAssertEqual(session.overwrittenCrispFrames, 0)

        let smallDirty = [CGRect(x: 40, y: 40, width: 60, height: 30)]
        XCTAssertNil(
            tracker.reserveDynamicFrameWithSkipped(
                dirtyRects: smallDirty,
                microDirtyDisplaySize: CGSize(width: 2284, height: 1574)
            ),
            "Micro-dirty patch must pace before encoding while hasPendingCrisp is true"
        )
        let videoReservation = tracker.reserveDynamicFrameWithSkipped(dirtyRects: [])
        XCTAssertNotNil(videoReservation, "Full-frame video must NOT be blocked by hasPendingCrisp")
        XCTAssertTrue(session.discardPendingCrisp(), "Sending newer video must discard obsolete pendingCrisp")
        XCTAssertFalse(session.hasPendingCrisp)

        // Evicted pending crisp tile must be purged from inFlightCrisp and deferred skipped rects must survive recordCrispSent.
        let tok = tracker.bumpCrispToken()
        let evictedTileId: UInt32 = 555
        tracker.registerCrispInFlight(frameId: evictedTileId, bytes: 200_000)
        _ = tracker.recordCrispSent(frameId: evictedTileId, bytes: 200_000, crispMs: 10.0, token: tok, queuedInPendingCrisp: true)
        let deferredRect = CGRect(x: 10, y: 20, width: 50, height: 40)
        let tok2 = tracker.bumpCrispToken()
        _ = tracker.deferMicroDirtyPatch(frameId: 556, dirtyRects: [deferredRect])
        let catchUp = tracker.recordCrispSent(frameId: 557, bytes: 200_000, crispMs: 10.0, token: tok2, queuedInPendingCrisp: true, overwrotePendingCrisp: true)
        XCTAssertEqual(catchUp, deferredRect, "Deferred micro-dirty rect must be returned as catchUpRect instead of wiped by recordCrispSent")

        // 2) Adaptive OWD jitter + crisp-overlap exclusion + post-backoff crispAck damping
        let (jConn, _, jTracker) = Self.makeDummyTracker(remoteIP: "100.64.0.9", transportHint: "tailscale", tailscaleRelay: "derp")
        defer { jConn.cancel() }
        let t0 = Date(timeIntervalSince1970: 5_000)
        // Video frame overlapping an in-flight crisp tile (500ms OWD) must NOT trigger owdBackoff.
        jTracker.registerCrispInFlight(frameId: 900, bytes: 277_000, now: t0)
        let overlap1 = try XCTUnwrap(jTracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: t0, sentTimeUs: 1_000_000))
        jTracker.markDynamicDispatchTime(frameId: overlap1.frameId, videoBytes: 120_000, now: t0, sentTimeUs: 1_000_000)
        jTracker.handleAck(frameId: overlap1.frameId, recvTimeUs: 1_500_000, now: t0.addingTimeInterval(0.6))
        jTracker.handleAck(frameId: 900, recvTimeUs: 1_520_000, now: t0.addingTimeInterval(0.62))
        let bpsBeforeOverlap = jTracker.currentBitrateBps
        _ = jTracker.sampleStats(now: t0.addingTimeInterval(1.0))
        XCTAssertEqual(jTracker.currentBitrateBps, bpsBeforeOverlap, "Crisp-overlapped video frame must not trigger false owdBackoff")

        // Isolated 45ms spike that drains on the very next clean video frame must NOT fire owdBackoff.
        let baseT = t0.addingTimeInterval(2.0)
        let fBase = try XCTUnwrap(jTracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: baseT, sentTimeUs: 3_000_000))
        jTracker.markDynamicDispatchTime(frameId: fBase.frameId, videoBytes: 120_000, now: baseT, sentTimeUs: 3_000_000)
        jTracker.handleAck(frameId: fBase.frameId, recvTimeUs: 3_050_000, now: baseT.addingTimeInterval(0.09))

        let fSpike = try XCTUnwrap(jTracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: baseT.addingTimeInterval(0.1), sentTimeUs: 3_100_000))
        jTracker.markDynamicDispatchTime(frameId: fSpike.frameId, videoBytes: 120_000, now: baseT.addingTimeInterval(0.1), sentTimeUs: 3_100_000)
        jTracker.handleAck(frameId: fSpike.frameId, recvTimeUs: 3_195_000, now: baseT.addingTimeInterval(0.22))

        let fDrain = try XCTUnwrap(jTracker.reserveDynamicFrameWithSkipped(dirtyRects: [], now: baseT.addingTimeInterval(0.25), sentTimeUs: 3_250_000))
        jTracker.markDynamicDispatchTime(frameId: fDrain.frameId, videoBytes: 120_000, now: baseT.addingTimeInterval(0.25), sentTimeUs: 3_250_000)
        jTracker.handleAck(frameId: fDrain.frameId, recvTimeUs: 3_305_000, now: baseT.addingTimeInterval(0.34))
        _ = jTracker.sampleStats(now: baseT.addingTimeInterval(0.8))
        XCTAssertGreaterThanOrEqual(jTracker.currentBitrateBps, bpsBeforeOverlap, "Drained single-frame spike must not trigger owdBackoff")

        // RFC 3550 jitter scaling raises OWD threshold naturally without magic transport tables.
        let jitteredThreshold = AdaptiveLinkController.owdThresholdMs(forBaselineRTTMs: 95.0, owdJitterMs: 22.0)
        XCTAssertEqual(jitteredThreshold, 77.0, accuracy: 0.01)

        // Post-backoff crispAck damping: no jump during 2s cooldown, retraces at +50% up to recoveryTargetBps,
        // and probes conservatively at +20% above recoveryTargetBps.
        var link = AdaptiveLinkController(hint: .tailscaleDERP)
        link.recordImmediateDrop() // 6M -> 4.5M (recoveryTargetBps = 6M)
        let backedOff = link.bitrateBps
        link.recordMeasuredTransfer(bps: 20_000_000, rttMs: 60.0)
        XCTAssertEqual(link.bitrateBps, backedOff, "crispAck during 2s post-backoff cooldown must not spike bitrate")
        // End the backoff interval, then let 2.5s of clean time elapse.
        link.update(droppedFrames: 0, queueSaturated: false, rttMs: 90.0, elapsedSeconds: 0.5, deliveredVideoBps: 0)
        link.update(droppedFrames: 0, queueSaturated: false, rttMs: 90.0, elapsedSeconds: 2.5, deliveredVideoBps: 0)
        link.recordMeasuredTransfer(bps: 20_000_000, rttMs: 60.0)
        XCTAssertEqual(link.bitrateBps, 6_000_000, "Post-backoff crispAck below recoveryTargetBps must retrace cleanly up to recoveryTargetBps")
        // Next crispAck after another 2.5s cooldown probes conservatively at +20% above recoveryTargetBps.
        link.update(droppedFrames: 0, queueSaturated: false, rttMs: 90.0, elapsedSeconds: 2.5, deliveredVideoBps: 0)
        link.recordMeasuredTransfer(bps: 20_000_000, rttMs: 60.0)
        XCTAssertEqual(link.bitrateBps, 7_200_000, "Post-recovery crispAck must cap probing to +20% AIMD step")

        // Floor-locked backoff & application-limited idle video (e.g. 187 kbps hover P-frames on 5G) must not trap crispAck recovery.
        var floorLink = AdaptiveLinkController(hint: .tailscaleDERP)
        for _ in 0..<20 {
            floorLink.update(droppedFrames: 1, queueSaturated: false, rttMs: 50.0, elapsedSeconds: 1.0, deliveredVideoBps: 1_000_000)
        }
        let compactFloor = AdaptiveLinkController.minBitrateBps(for: .compact)
        XCTAssertEqual(floorLink.bitrateBps, compactFloor)
        floorLink.update(droppedFrames: 0, queueSaturated: false, rttMs: 40.0, elapsedSeconds: 2.5, deliveredVideoBps: 0)
        floorLink.recordMeasuredTransfer(bps: 12_000_000, rttMs: 60.0)
        let steppedUp = floorLink.bitrateBps
        XCTAssertGreaterThan(steppedUp, compactFloor, "crispAck after floor must recover above 1.0 Mbps")
        floorLink.update(
            droppedFrames: 0,
            queueSaturated: false,
            rttMs: 45.0,
            elapsedSeconds: 1.0,
            deliveredVideoBps: 187_000,
            deliveryLimited: false,
            queueDelayMs: 70.0,
            owdConsecutiveElevated: true
        )
        XCTAssertEqual(floorLink.bitrateBps, steppedUp, "Application-limited 187 kbps hover video must NOT trigger owdBackoff")

        // 3) Codec switching hysteresis: down < 2.5M, hold .hevc until >= 4.0M
        let hevc444Caps = ClientHelloCapabilities(webcodecs: true, hevc: true, hevc444: true, h264Profiles: [], decoupledCursor: true, dirtyRects: true)
        XCTAssertEqual(RemoteEngine.resolvedVideoCodec(for: hevc444Caps, bitrateBps: 2_400_000, forceStandardHEVCFallback: false, currentCodec: .hevc444), .hevc)
        XCTAssertEqual(RemoteEngine.resolvedVideoCodec(for: hevc444Caps, bitrateBps: 3_200_000, forceStandardHEVCFallback: false, currentCodec: .hevc), .hevc)
        XCTAssertEqual(RemoteEngine.resolvedVideoCodec(for: hevc444Caps, bitrateBps: 4_000_000, forceStandardHEVCFallback: false, currentCodec: .hevc), .hevc444)

        // 4) DiagnosticLog milestone preservation + consecutive coalescing + DiagnosticRecordStore persistence
        let diag = DiagnosticLog(maxEntries: 5, maxMilestones: 8)
        diag.recordMilestone("net", "connect proto=quic")
        for _ in 0..<15 {
            diag.record("crisp", "overwrotePendingCrisp recoveryMs=147")
        }
        for i in 0..<10 {
            diag.record("link", "owdBackoff #\(i)")
        }
        let snap = diag.formattedSnapshot(summary: "macOS Host v1.0.0")
        XCTAssertTrue(snap.contains("[net] connect proto=quic"), "Pinned milestones must never be evicted by high-frequency spam")
        XCTAssertTrue(snap.contains("earlier detail events omitted"), "Snapshot must report omitted rolling detail count")

        let coalesceLog = DiagnosticLog(maxEntries: 10)
        for _ in 0..<6 {
            coalesceLog.record("crisp", "overwrotePendingCrisp recoveryMs=147")
        }
        XCTAssertEqual(coalesceLog.formattedEntries().count, 1)
        XCTAssertTrue(coalesceLog.formattedEntries()[0].contains("(×6)"))

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("jr-diag-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = DiagnosticRecordStore(directoryURL: tempDir, maxRecords: 3)
        let saved1 = store.save(sessionID: "2026-12-23_110001_0001", content: "=== JustRemote Diagnostics ===\nstate=connected transport=lan\n")
        let saved2 = store.save(sessionID: "2026-12-23_110002_0002", content: "=== JustRemote Diagnostics ===\nstate=connected transport=tailscale\n")
        let saved3 = store.save(sessionID: "2026-12-23_110003_0003", content: "=== JustRemote Diagnostics ===\nstate=connected wire=quic\n")
        let saved4 = store.save(sessionID: "2026-12-23_110004_0004", content: "=== JustRemote Diagnostics ===\nstate=not_connected\n")
        XCTAssertNotNil(saved1)
        XCTAssertNotNil(saved2)
        XCTAssertNotNil(saved3)
        XCTAssertNotNil(saved4)
        let listed = store.listRecords()
        XCTAssertEqual(listed.count, 3, "Store must prune oldest records beyond maxRecords")
        XCTAssertEqual(listed.map(\.id), ["2026-12-23_110004_0004", "2026-12-23_110003_0003", "2026-12-23_110002_0002"])
        XCTAssertEqual(listed[1].subtitle, "state=connected wire=quic")
        XCTAssertTrue(store.readContent(for: listed[0])?.hasPrefix("=== JustRemote Diagnostics ===") == true)
        store.delete(id: "2026-12-23_110003_0003")
        XCTAssertEqual(store.listRecords().count, 2)
        store.deleteAll()
        XCTAssertTrue(store.listRecords().isEmpty)
    }

    func testASTMagicNumbersAndFunctionRegistry() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // JustRemoteCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // repo root
        let scriptURL = repoRoot.appendingPathComponent("scripts/ast_audit.py")
        XCTAssertTrue(FileManager.default.fileExists(atPath: scriptURL.path), "Missing AST audit script at \(scriptURL.path)")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-B", scriptURL.path, "--check"]
        proc.currentDirectoryURL = repoRoot
        let outPipe = Pipe(), errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        let stdout = String(data: outData, encoding: .utf8) ?? ""
        let stderr = String(data: errData, encoding: .utf8) ?? ""
        XCTAssertEqual(
            proc.terminationStatus, 0,
            "AST magic-number / function-registry gate failed!\nSTDOUT:\n\(stdout)\nSTDERR:\n\(stderr)"
        )
    }

    // MARK: - Shared Test Helpers

    private static func makeDummyTracker(
        remoteIP: String = "127.0.0.1",
        transportHint: String = "lan",
        tailscaleRelay: String = "unavailable",
        initialQuality: QualityMode = .auto
    ) -> (NWConnection, WebSocketClientSession, ClientStreamTracker) {
        let conn = NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
        let session = WebSocketClientSession(connection: conn, remoteIP: remoteIP, transportHint: transportHint, onClosed: { _ in })
        return (conn, session, ClientStreamTracker(session: session, initialQuality: initialQuality, tailscaleRelay: tailscaleRelay))
    }

    private static func extractAnnexBNALTypes(from data: Data, isHEVC: Bool) -> [UInt8] {
        var types: [UInt8] = []
        let bytes = Array(data)
        var i = 0
        while i + 4 < bytes.count {
            if bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                types.append(isHEVC ? ((bytes[i + 4] >> 1) & 0x3F) : (bytes[i + 4] & 0x1F))
                i += 4
            } else {
                i += 1
            }
        }
        return types
    }
}
