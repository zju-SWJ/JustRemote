import CoreGraphics
import CryptoKit
import Foundation
import Network
import XCTest
@testable import JustRemoteCore

final class JustRemoteCoreTests: XCTestCase {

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
        let readBack = await injector.readClipboard()
        XCTAssertEqual(readBack, "clipboard-sync-测试")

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
            tokenOverride: token,
            allowLegacyPlaintextAuth: true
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

        // 3) /api/info rejects missing/wrong token with 401 and accepts valid query & Bearer tokens with 200
        let (_, unauthInfoResp) = try await urlSession.data(from: URL(string: "\(baseURL)/api/info")!)
        XCTAssertEqual((unauthInfoResp as? HTTPURLResponse)?.statusCode, 401)

        var bearerReq = URLRequest(url: URL(string: "\(baseURL)/api/info")!)
        bearerReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (authInfoData, authInfoResp) = try await urlSession.data(for: bearerReq)
        XCTAssertEqual((authInfoResp as? HTTPURLResponse)?.statusCode, 200)
        let infoJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: authInfoData) as? [String: Any])
        XCTAssertEqual(infoJSON["mockMode"] as? Bool, true)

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

        // 4) /ws rejects wrong token with 401 before WebSocket upgrade
        let (_, badWSResp) = try await urlSession.data(from: URL(string: "\(baseURL)/ws?token=wrong")!)
        XCTAssertEqual((badWSResp as? HTTPURLResponse)?.statusCode, 401)

        // 5) Authenticated WebSocket round-trip
        let wsURL = URL(string: "ws://127.0.0.1:\(port)/ws?token=\(token)&transport=lan")!
        let ws = urlSession.webSocketTask(with: wsURL)
        ws.maximumMessageSize = 16 * 1024 * 1024
        ws.resume()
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
            idleTimeoutSeconds: 0.70,
            allowLegacyPlaintextAuth: true
        )
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let port = engine.port
        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }

        // 1) Test live disconnectClient(id:) + stream interruption auto-fallback to primary display
        let ws = urlSession.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/ws?token=reaper-tok")!)
        ws.maximumMessageSize = 16 * 1024 * 1024
        ws.resume()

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
        XCTAssertEqual(engine.activeTargetLabel, "Codex — JustRemote") // deduplicated!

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
            "GET /ws?token=reaper-tok HTTP/1.1\r\n" +
            "Host: 127.0.0.1:\(port)\r\n" +
            "Upgrade: websocket\r\n" +
            "Connection: Upgrade\r\n" +
            "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n" +
            "Sec-WebSocket-Version: 13\r\n\r\n"
        _ = req.withCString { send(fd, $0, strlen($0), 0) }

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
        XCTAssertTrue(idr.codecString.hasPrefix("avc1."), "Expected RFC 6381 avc1 codec string, got \(idr.codecString)")
        XCTAssertEqual(idr.annexBData.prefix(4), Data([0x00, 0x00, 0x00, 0x01]))

        // Parse Annex-B NAL types and verify SPS (7), PPS (8), and IDR (5) are all present!
        let idrNALTypes = Self.extractAnnexBNALTypes(from: idr.annexBData)
        XCTAssertTrue(idrNALTypes.contains(7), "IDR keyframe must contain inline SPS (NAL 7), got \(idrNALTypes)")
        XCTAssertTrue(idrNALTypes.contains(8), "IDR keyframe must contain inline PPS (NAL 8), got \(idrNALTypes)")
        XCTAssertTrue(idrNALTypes.contains(5), "IDR keyframe must contain IDR slice (NAL 5), got \(idrNALTypes)")

        // Pack & unpack frameType = 3 (hardwareH264)
        let packed = ImageIOFrameEncoder.packH264Frame(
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
            idr.codecString,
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
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: "apple-v1-tok", allowLegacyPlaintextAuth: true)
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let port = engine.port
        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }

        // Client A: WebCodecs H.264 + Decoupled 120Hz Cursor + Apple Host Actions
        let wsA = urlSession.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/ws?token=apple-v1-tok")!)
        wsA.maximumMessageSize = 16 * 1024 * 1024
        wsA.resume()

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
        let hevcNALTypes = Self.extractAnnexBHEVCNALTypes(from: idr.annexBData)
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
            idr.codecString,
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
            allowLegacyPlaintextAuth: true,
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

        // Verify per-IP HTTP rate limiting returns 429 after 3 bad auth attempts
        let badURL = URL(string: "http://127.0.0.1:\(port)/api/info?token=wrong")!
        let (_, r1) = try await urlSession.data(from: badURL)
        let (_, r2) = try await urlSession.data(from: badURL)
        let (_, r3) = try await urlSession.data(from: badURL)
        let (_, r4) = try await urlSession.data(from: badURL)
        XCTAssertEqual((r1 as? HTTPURLResponse)?.statusCode, 401)
        XCTAssertEqual((r2 as? HTTPURLResponse)?.statusCode, 401)
        XCTAssertEqual((r3 as? HTTPURLResponse)?.statusCode, 429)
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
        XCTAssertEqual(tinyClamped.width, 640)
        XCTAssertEqual(tinyClamped.height, 960)

        let hugeClamped = VirtualDisplayManager.clampLogicalSize(width: 3840, height: 2160)
        XCTAssertEqual(hugeClamped.width, 1920)
        XCTAssertEqual(hugeClamped.height, 1080)

        // Verify all Apple form-factor aspect ratios stay exact & even-aligned inside [640, 1920]:
        // iPhone Duo half-fold top half (~2.15:1)
        let duoHalfFold = VirtualDisplayManager.clampLogicalSize(width: 1336, height: 620)
        XCTAssertEqual(duoHalfFold.height, 640)
        XCTAssertEqual(duoHalfFold.width % 2, 0)
        XCTAssertEqual(Double(duoHalfFold.width) / Double(duoHalfFold.height), 1336.0 / 620.0, accuracy: 0.01)

        // iPhone 18 Pro slab landscape (19.5:9) & portrait (9:19.5)
        let slabLandscape = VirtualDisplayManager.clampLogicalSize(width: 874, height: 402)
        XCTAssertEqual(slabLandscape.height, 640)
        XCTAssertEqual(Double(slabLandscape.width) / Double(slabLandscape.height), 874.0 / 402.0, accuracy: 0.01)

        let slabPortrait = VirtualDisplayManager.clampLogicalSize(width: 402, height: 874)
        XCTAssertEqual(slabPortrait.width, 640)
        XCTAssertEqual(Double(slabPortrait.width) / Double(slabPortrait.height), 402.0 / 874.0, accuracy: 0.01)

        // Verify CGVirtualDisplay SPI class exists in CoreGraphics on this macOS host
        XCTAssertNotNil(NSClassFromString("CGVirtualDisplay"))

        // Live loopback test: enable virtual display, rotate/resize, renegotiate HEVC -> H.264, then disconnect auto-cleanup
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: "vd-fallback-tok", allowLegacyPlaintextAuth: true)
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = urlSession.webSocketTask(with: URL(string: "ws://127.0.0.1:\(engine.port)/ws?token=vd-fallback-tok")!)
        ws.maximumMessageSize = 16 * 1024 * 1024
        ws.resume()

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
        muter.muteIfNeeded()
        XCTAssertTrue(muter.isMutedByEngine)
        muter.restoreIfNeeded()
        XCTAssertFalse(muter.isMutedByEngine)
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

        // Untagged local physical mouse/keyboard input MUST be suppressed
        XCTAssertEqual(
            filter.evaluate(eventType: .leftMouseDown, userData: 0, keyCode: nil, flags: [], now: t0),
            .suppress
        )
        XCTAssertEqual(
            filter.evaluate(eventType: .keyDown, userData: 0, keyCode: 0, flags: [], now: t0),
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
            inputHandler: injector,
            allowLegacyPlaintextAuth: true
        )
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }

        // Session 1: verify default OFF, toggle setAudio + setPrivacyMode ON, then disconnect
        let ws1 = urlSession.webSocketTask(with: URL(string: "ws://127.0.0.1:\(engine.port)/ws?token=v14-live-tok")!)
        ws1.maximumMessageSize = 16 * 1024 * 1024
        ws1.resume()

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
        let ws2 = urlSession.webSocketTask(with: URL(string: "ws://127.0.0.1:\(engine.port)/ws?token=v14-live-tok")!)
        ws2.maximumMessageSize = 16 * 1024 * 1024
        ws2.resume()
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
            inputHandler: InputInjector(isDryRun: true),
            allowLegacyPlaintextAuth: true
        )
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = urlSession.webSocketTask(with: URL(string: "ws://127.0.0.1:\(engine.port)/ws?token=zero-blur-tok")!)
        ws.maximumMessageSize = 16 * 1024 * 1024
        ws.resume()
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

        // 3) Serialized ClipboardPasteCoordinator: back-to-back Chinese burst snapshots ONCE, paces FIFO, and restores cleanly
        var fakeClipboard = "user-original-clipboard"
        var fakeChangeCount = 10
        var snapshotCount = 0
        var pasteEvents: [(text: String, at: Date)] = []
        var returnCount = 0

        let coordinator = ClipboardPasteCoordinator<String>(
            minBurstSpacingMs: 30,
            submitDelayMs: 20,
            restoreDelayMs: 90,
            readChangeCount: { fakeChangeCount },
            captureSnapshot: {
                snapshotCount += 1
                return fakeClipboard
            },
            writeString: { text in
                fakeClipboard = text
                fakeChangeCount += 1
                return fakeChangeCount
            },
            restoreSnapshot: { saved in
                fakeClipboard = saved
                fakeChangeCount += 1
            },
            performPaste: {
                pasteEvents.append((fakeClipboard, Date()))
            },
            performReturn: {
                returnCount += 1
            }
        )

        coordinator.enqueue(text: "你好", submit: false)
        coordinator.enqueue(text: "世界", submit: true)

        // Wait for burst + restore window
        try await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertEqual(snapshotCount, 1, "Back-to-back burst MUST snapshot user clipboard exactly ONCE")
        XCTAssertEqual(pasteEvents.map(\.text), ["你好", "世界"], "Bursted pastes must deliver in exact FIFO order without overwriting #1")
        XCTAssertGreaterThanOrEqual(
            pasteEvents[1].at.timeIntervalSince(pasteEvents[0].at),
            0.025,
            "Back-to-back pastes must pace >= 25ms so focused Mac apps finish reading Cmd+V #1"
        )
        XCTAssertEqual(returnCount, 1)
        XCTAssertEqual(fakeClipboard, "user-original-clipboard", "User clipboard must be restored after idle window")

        // 4) External Mac copy during restore window MUST NOT be clobbered!
        coordinator.enqueue(text: "测试不覆盖", submit: false)
        try await Task.sleep(nanoseconds: 20_000_000)
        // Simulate user pressing Cmd+C locally on Mac before 90ms restore fires
        fakeClipboard = "user-fresh-local-copy"
        fakeChangeCount += 1
        try await Task.sleep(nanoseconds: 140_000_000)
        XCTAssertEqual(fakeClipboard, "user-fresh-local-copy", "Restore timer must respect changeCount and never clobber fresh Mac copy")
    }

    // MARK: - 24. Real-Time `privacyState` Remote & Mac Local-Override Alert Broadcast

    @MainActor
    func testPrivacyStateRemoteAndLocalOverrideBroadcast() async throws {
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: "priv-sync-tok", allowLegacyPlaintextAuth: true)
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = urlSession.webSocketTask(with: URL(string: "ws://127.0.0.1:\(engine.port)/ws?token=priv-sync-tok")!)
        ws.maximumMessageSize = 16 * 1024 * 1024
        ws.resume()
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

        // Verify localized OLED Privacy Curtain resolution & offscreen vector rendering (ZH + EN)
        XCTAssertTrue(PrivacyCurtainController.resolvedIsChinese(storedLanguage: "zh-Hans", preferredLanguages: ["en-US"]))
        XCTAssertFalse(PrivacyCurtainController.resolvedIsChinese(storedLanguage: "en", preferredLanguages: ["zh-Hans-CN"]))
        XCTAssertTrue(PrivacyCurtainController.resolvedIsChinese(storedLanguage: "system", preferredLanguages: ["zh-Hans-CN"]))
        XCTAssertFalse(PrivacyCurtainController.resolvedIsChinese(storedLanguage: "system", preferredLanguages: ["en-US"]))

        let zhPNG = try XCTUnwrap(PrivacyCurtainController.renderPreviewPNG(size: CGSize(width: 640, height: 400), isChinese: true))
        let enPNG = try XCTUnwrap(PrivacyCurtainController.renderPreviewPNG(size: CGSize(width: 640, height: 400), isChinese: false))
        XCTAssertEqual(zhPNG.prefix(8), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        XCTAssertEqual(enPNG.prefix(8), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
    }

    // MARK: - 25. Universal-Clipboard Auto-Sync (Concealed Filter, Anti-Echo) & Direct `clipboardSet(paste: true)`

    @MainActor
    func testUniversalClipboardAutoSyncConcealedFilterAntiEchoAndDirectPaste() async throws {
        // 1) Pure ClipboardSyncEvaluator safety checks
        var evaluator = ClipboardSyncEvaluator()
        evaluator.seed(changeCount: 100)

        // Same changeCount -> nil (O(1) fast path)
        XCTAssertNil(evaluator.evaluate(changeCount: 100, isInternalWrite: false, types: ["public.utf8-plain-text"], text: "old"))

        // Internal JustRemote write -> nil (anti-echo!)
        XCTAssertNil(evaluator.evaluate(changeCount: 101, isInternalWrite: true, types: ["public.utf8-plain-text"], text: "from-iphone"))

        // Password managers (1Password / Apple Passwords / Bitwarden) -> nil!
        for secretType in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"] {
            XCTAssertNil(
                evaluator.evaluate(changeCount: 102 + secretType.count, isInternalWrite: false, types: [secretType, "public.utf8-plain-text"], text: "s3cr3t!"),
                "Must NEVER sync pasteboard item containing \(secretType)"
            )
        }

        // Oversized (>256 KB) or empty text -> nil
        XCTAssertNil(evaluator.evaluate(changeCount: 200, isInternalWrite: false, types: ["public.utf8-plain-text"], text: ""))
        XCTAssertNil(evaluator.evaluate(changeCount: 201, isInternalWrite: false, types: ["public.utf8-plain-text"], text: String(repeating: "a", count: 262_145)))

        // Valid new Mac copy -> emits once, then suppresses identical consecutive text
        XCTAssertEqual(
            evaluator.evaluate(changeCount: 202, isInternalWrite: false, types: ["public.utf8-plain-text"], text: "https://apple.com"),
            "https://apple.com"
        )
        XCTAssertNil(
            evaluator.evaluate(changeCount: 203, isInternalWrite: false, types: ["public.utf8-plain-text"], text: "https://apple.com")
        )

        // 2) Control message parsing for `clipboardSet` (`paste: true` and default `paste: false`)
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"clipboardSet","text":"hello","paste":true}"#),
            .clipboardSet(text: "hello", paste: true)
        )
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"clipboardSet","text":"plain"}"#),
            .clipboardSet(text: "plain", paste: false)
        )

        // 3) Live loopback WebSocket test: `clipboardSet(paste: true)` + silent Mac -> iPhone `clipboardSync` broadcast
        let injector = InputInjector(isDryRun: true)
        let engine = RemoteEngine(port: 0, mockMode: true, tokenOverride: "uclip-tok", inputHandler: injector, allowLegacyPlaintextAuth: true)
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = urlSession.webSocketTask(with: URL(string: "ws://127.0.0.1:\(engine.port)/ws?token=uclip-tok")!)
        ws.maximumMessageSize = 16 * 1024 * 1024
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        var sentPaste = false
        var sawClipboardAck = false
        var triggeredMacCopy = false
        var sawMacClipboardSync = false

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
                    if !triggeredMacCopy {
                        triggeredMacCopy = true
                        // Concealed item must be silently skipped
                        engine.processClipboardSnapshotForTesting(
                            changeCount: 500,
                            types: ["org.nspasteboard.ConcealedType", "public.utf8-plain-text"],
                            text: "top-secret-password"
                        )
                        // Normal Mac Cmd+C must broadcast immediately!
                        engine.processClipboardSnapshotForTesting(
                            changeCount: 501,
                            types: ["public.utf8-plain-text"],
                            text: "Mac复制的段落"
                        )
                    }
                } else if type == "clipboardSync" {
                    let syncedText = obj["text"] as? String
                    XCTAssertNotEqual(syncedText, "top-secret-password", "Concealed password must never reach iPhone!")
                    if syncedText == "Mac复制的段落" {
                        sawMacClipboardSync = true
                    }
                }
            }
            if sawClipboardAck && sawMacClipboardSync {
                break
            }
        }

        XCTAssertTrue(sawClipboardAck, "Expected clipboardAck for clipboardSet(paste: true)")
        XCTAssertTrue(sawMacClipboardSync, "Expected silent Mac -> iPhone clipboardSync broadcast")
        let stored = await injector.readClipboard()
        XCTAssertEqual(stored, "从iPhone直接粘贴到Mac")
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
            inputHandler: InputInjector(isDryRun: true),
            allowLegacyPlaintextAuth: true
        )
        try await engine.start()
        defer {
            Task { @MainActor in await engine.stop() }
        }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = urlSession.webSocketTask(with: URL(string: "ws://127.0.0.1:\(engine.port)/ws?token=pip-mode-tok")!)
        ws.maximumMessageSize = 16 * 1024 * 1024
        ws.resume()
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
        // 1) Smart LAN vs Tailscale Direct vs Tailscale DERP encoding profiles
        let lanAuto = RemoteEngine.videoEncodingProfile(quality: .auto, isTailscale: false, tailscaleRelay: "unavailable")
        XCTAssertEqual(lanAuto.maxLongEdge, 2880)
        XCTAssertEqual(lanAuto.bitrateBps, 16_000_000)

        let tsDirectAuto = RemoteEngine.videoEncodingProfile(quality: .auto, isTailscale: true, tailscaleRelay: "direct")
        XCTAssertEqual(tsDirectAuto.maxLongEdge, 1920)
        XCTAssertEqual(tsDirectAuto.bitrateBps, 8_000_000)

        let tsDirectCrisp = RemoteEngine.videoEncodingProfile(quality: .crisp, isTailscale: true, tailscaleRelay: "direct")
        XCTAssertEqual(tsDirectCrisp.maxLongEdge, 1920)
        XCTAssertEqual(tsDirectCrisp.bitrateBps, 10_000_000)

        let tsDerpAuto = RemoteEngine.videoEncodingProfile(quality: .auto, isTailscale: true, tailscaleRelay: "derp")
        XCTAssertEqual(tsDerpAuto.maxLongEdge, 1440)
        XCTAssertEqual(tsDerpAuto.bitrateBps, 2_500_000)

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

        // Changing geometry (`maxLongEdge`) DOES cleanly recreate the session
        _ = try XCTUnwrap(encoder.encode(pixelBuffer: pb, preferredCodec: .hevc, maxLongEdge: 1024, bitrateBps: 8_000_000, quality: 0.78, forceKeyframe: false))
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

        // 2) LAN video & crisp profiles allow full 2880px long-edge (1:1 native 2× Retina in BOTH orientations!)
        let lanVideo = RemoteEngine.videoEncodingProfile(quality: .auto, isTailscale: false, tailscaleRelay: "unavailable")
        let lanCrisp = RemoteEngine.crispEncodingProfile(isTailscale: false, tailscaleRelay: "unavailable")
        XCTAssertEqual(lanVideo.maxLongEdge, 2880)
        XCTAssertEqual(lanCrisp.maxLongEdge, 2880)
        XCTAssertGreaterThanOrEqual(lanCrisp.pngByteBudget, 2_000_000)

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
            maxLongEdge: lanVideo.maxLongEdge,
            bitrateBps: lanVideo.bitrateBps,
            quality: lanVideo.quality,
            forceKeyframe: true
        ))
        let landCrispData = try XCTUnwrap(frameEncoder.encodeViewportCrisp(
            frame: landFrame,
            frameId: 1,
            viewport: .full,
            maxLongEdge: lanCrisp.maxLongEdge,
            pngByteBudget: lanCrisp.pngByteBudget,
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
            maxLongEdge: lanVideo.maxLongEdge,
            bitrateBps: lanVideo.bitrateBps,
            quality: lanVideo.quality,
            forceKeyframe: true
        ))
        let portCrispData = try XCTUnwrap(frameEncoder.encodeViewportCrisp(
            frame: portFrame,
            frameId: 2,
            viewport: .full,
            maxLongEdge: lanCrisp.maxLongEdge,
            pngByteBudget: lanCrisp.pngByteBudget,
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

    func testAdaptiveLinkControllerFastDERPRampUpCongestedLANBackoffAndHysteresis() async throws {
        // 1) Fast DERP link (25ms RTT, 0 drops) starts at 4 Mbps / compact, ramps up smoothly up to 14 Mbps,
        //    and unlocks full 2200px -> 2880px Retina clarity!
        var derp = AdaptiveLinkController(isTailscale: true, tailscaleRelay: "derp")
        XCTAssertEqual(derp.bitrateBps, 4_000_000)
        XCTAssertEqual(derp.resolutionTier, .compact)

        for _ in 0..<14 {
            derp.update(droppedFrames: 0, queueSaturated: false, rttMs: 25.0, elapsedSeconds: 2.0)
        }
        XCTAssertEqual(derp.bitrateBps, 14_000_000, "Fast DERP link must ramp all the way up to 14 Mbps ceiling")
        XCTAssertEqual(derp.resolutionTier, .ultra, "Fast 25ms DERP link must unlock full 2880px Retina clarity!")
        let fastDERPProfile = derp.encodingProfile(quality: .auto)
        XCTAssertEqual(fastDERPProfile.videoMaxLongEdge, 2880)
        XCTAssertEqual(fastDERPProfile.crispMaxLongEdge, 2880)
        XCTAssertEqual(fastDERPProfile.crispPNGBudget, 2_400_000)

        // 2) Congested LAN backs off multiplicatively (0.75×) without tearing down VTCompressionSession
        var lan = AdaptiveLinkController(isTailscale: false, tailscaleRelay: "unavailable")
        XCTAssertEqual(lan.bitrateBps, 16_000_000)
        XCTAssertEqual(lan.resolutionTier, .ultra)

        let mock = MockCaptureProvider()
        _ = try await mock.start(target: ActiveTarget(type: .display, id: 1))
        let frame = try XCTUnwrap(mock.latestFrame())
        let pb = try XCTUnwrap(frame.pixelBuffer)
        await mock.stop()

        let encoder = HardwareVideoEncoder()
        defer { encoder.reset() }
        let p0 = lan.encodingProfile(quality: .auto)
        _ = try XCTUnwrap(encoder.encode(pixelBuffer: pb, preferredCodec: .hevc, maxLongEdge: p0.videoMaxLongEdge, bitrateBps: p0.bitrateBps, quality: p0.videoQuality, forceKeyframe: true))
        XCTAssertEqual(encoder.sessionCreationCount, 1)

        // Single congestion tick (dropped frames) -> bitrate drops 16M -> 12M, resolution tier stays stable (hysteresis!)
        lan.update(droppedFrames: 2, queueSaturated: true, rttMs: 18.0, elapsedSeconds: 1.8)
        XCTAssertEqual(lan.bitrateBps, 12_000_000)
        XCTAssertEqual(lan.resolutionTier, .ultra)

        // Live bitrate update on HardwareVideoEncoder MUST reuse session (zero teardown!)
        let p1 = lan.encodingProfile(quality: .auto)
        let u1 = try XCTUnwrap(encoder.encode(pixelBuffer: pb, preferredCodec: .hevc, maxLongEdge: p1.videoMaxLongEdge, bitrateBps: p1.bitrateBps, quality: p1.videoQuality, forceKeyframe: false))
        XCTAssertEqual(encoder.sessionCreationCount, 1, "Congestion bitrate backoff must NOT tear down VTCompressionSession")
        XCTAssertFalse(u1.isKeyframe)

        // 3) Hysteresis prevents resolution-tier thrashing on brief 1-2s congestion blips
        lan.update(droppedFrames: 1, queueSaturated: false, rttMs: 18.0, elapsedSeconds: 1.8) // 12M -> 9M (wants .high, 1.8s < 4.0s)
        XCTAssertEqual(lan.bitrateBps, 9_000_000)
        XCTAssertEqual(lan.resolutionTier, .ultra, "1.8s blip below 10 Mbps must NOT thrash resolution tier yet!")

        // Link recovers quickly -> stays .ultra cleanly
        lan.update(droppedFrames: 0, queueSaturated: false, rttMs: 12.0, elapsedSeconds: 2.0) // 9M -> 10.35M
        XCTAssertGreaterThanOrEqual(lan.bitrateBps, 10_000_000)
        XCTAssertEqual(lan.resolutionTier, .ultra)

        // Sustained severe congestion (>= 4.0s below 5 Mbps) DOES step resolution down cleanly to protect 60fps
        for _ in 0..<8 {
            lan.update(droppedFrames: 3, queueSaturated: true, rttMs: 220.0, elapsedSeconds: 1.5)
        }
        XCTAssertEqual(lan.bitrateBps, 4_000_000, "LAN congestion must clamp cleanly at 4 Mbps floor")
        XCTAssertEqual(lan.resolutionTier, .compact, "Sustained >= 4s congestion must step down to compact 1440px/1600px tier")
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

        // 2) Default RemoteEngine (allowLegacyPlaintextAuth == false) MUST reject plaintext /api/info & /ws?token=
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
        let originalClip = await injector.readClipboard()
        injector.typePassword("S3cr3t!Pass9", submit: true)
        let afterClip = await injector.readClipboard()
        XCTAssertEqual(afterClip, originalClip, "typePassword must NEVER touch clipboard")
        XCTAssertEqual(injector.recordedActions, [.typePassword(length: 12, submit: true)])
        XCTAssertEqual(
            ClientControlMessage.parse(jsonText: #"{"type":"typePassword","password":"abc","submit":true}"#),
            .typePassword(password: "abc", submit: true)
        )

        // 2) ClipboardSyncEvaluator image anti-echo, concealed filter, and 6 MB cap
        var eval = ClipboardSyncEvaluator()
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03])
        XCTAssertNil(eval.evaluateImage(changeCount: 1, isInternalWrite: true, types: ["public.png"], pngData: pngBytes))
        XCTAssertNil(eval.evaluateImage(changeCount: 2, isInternalWrite: false, types: ["org.nspasteboard.ConcealedType", "public.png"], pngData: pngBytes))
        eval.noteRemoteImageWrite(pngData: pngBytes)
        XCTAssertNil(eval.evaluateImage(changeCount: 3, isInternalWrite: false, types: ["public.png"], pngData: pngBytes), "Anti-echo must suppress recently pushed iPhone image")
        let freshPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xAA, 0xBB])
        XCTAssertEqual(eval.evaluateImage(changeCount: 4, isInternalWrite: false, types: ["public.png"], pngData: freshPNG), freshPNG)
        XCTAssertNil(eval.evaluateImage(changeCount: 5, isInternalWrite: false, types: ["public.png"], pngData: freshPNG), "Duplicate SHA-256 digest must dedupe")
        let oversized = Data(repeating: 0x11, count: ClipboardSyncEvaluator.maxImageBytes + 1)
        XCTAssertNil(eval.evaluateImage(changeCount: 6, isInternalWrite: false, types: ["public.png"], pngData: oversized))

        // 3) FileDropReceiver sanitization, chunking, auto-dedupe, 50 MB limit, and disconnect cleanup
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
        let macScreenshotPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xDE, 0xAD, 0xBE, 0xEF])
        let filePart1 = Data("Stage2 ".utf8)
        let filePart2 = Data("AirDrop!".utf8)

        var sentCommands = false
        var sawImageAck = false
        var sawMacClipboardImageFrame = false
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
                    engine.processClipboardImageSnapshotForTesting(
                        changeCount: 777,
                        types: ["public.png"],
                        pngData: macScreenshotPNG,
                        width: 640,
                        height: 480
                    )
                } else if type == "fileDropResult" && (obj["id"] as? String) == "fd-1" {
                    XCTAssertEqual(obj["ok"] as? Bool, true)
                    XCTAssertEqual(obj["savedName"] as? String, "demo.txt")
                    sawFileDropSuccess = true
                }
            case .binaryJR:
                let decoded = try FrameCodec.unpack(plain)
                if decoded.header.frameType == .clipboardImage && decoded.header.encoding == .png {
                    XCTAssertEqual(decoded.payload, macScreenshotPNG)
                    XCTAssertEqual(decoded.header.displayW, 640)
                    XCTAssertEqual(decoded.header.displayH, 480)
                    sawMacClipboardImageFrame = true
                }
            }

            if sawImageAck && sawMacClipboardImageFrame && sawFileDropSuccess {
                break
            }
        }

        XCTAssertTrue(sawImageAck, "Expected clipboardAck for clipboardImageSet")
        XCTAssertTrue(sawMacClipboardImageFrame, "Expected Mac -> iPhone frameType=6 clipboardImage PNG frame")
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

        // 3) Simulated 3-pass WeChat Voice ASR rapid revision burst + delete-only pass inside ClipboardPasteCoordinator
        var macTextBuffer = ""
        var fakeClipboard = "user-original-clipboard"
        var fakeChangeCount = 20
        var snapshotCount = 0
        var writeCount = 0
        var eventLog: [String] = []

        let coordinator = ClipboardPasteCoordinator<String>(
            minBurstSpacingMs: 12,
            backspaceDelayMs: 1,
            submitDelayMs: 10,
            restoreDelayMs: 70,
            readChangeCount: { fakeChangeCount },
            captureSnapshot: {
                snapshotCount += 1
                return fakeClipboard
            },
            writeString: { text in
                writeCount += 1
                fakeClipboard = text
                fakeChangeCount += 1
                return fakeChangeCount
            },
            restoreSnapshot: { saved in
                fakeClipboard = saved
                fakeChangeCount += 1
            },
            performBackspace: {
                eventLog.append("BS")
                if !macTextBuffer.isEmpty {
                    macTextBuffer.removeLast()
                }
            },
            performPaste: {
                eventLog.append("PASTE:\(fakeClipboard)")
                macTextBuffer.append(fakeClipboard)
            },
            performReturn: {
                eventLog.append("RET")
            }
        )

        // Rapid back-to-back streaming ASR revisions queued simultaneously:
        // Pass 1: "不是你是，是怎么" (8 chars)
        coordinator.enqueue(text: "不是你是，是怎么", submit: false, deleteCount: 0)
        // Pass 2: replace all 8 chars -> "你是怎么区分这个的？" (10 chars)
        coordinator.enqueue(text: "你是怎么区分这个的？", submit: false, deleteCount: 8)
        // Pass 3: keep common prefix "你是怎么区分" (6 chars), delete 4 chars ("这个的？"), insert "到底要指纹解锁还是面部解锁的呢？"
        coordinator.enqueue(text: "到底要指纹解锁还是面部解锁的呢？", submit: false, deleteCount: 4)
        // Pass 4: delete-only trailing "？" (must NOT touch clipboard!)
        coordinator.enqueue(text: "", submit: false, deleteCount: 1)

        try await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertEqual(
            macTextBuffer,
            "你是怎么区分到底要指纹解锁还是面部解锁的呢",
            "Reconstructed Mac text after 3-pass Voice ASR burst must have ZERO duplication"
        )
        XCTAssertEqual(snapshotCount, 1, "Whole Voice ASR burst must snapshot user clipboard once")
        XCTAssertEqual(writeCount, 3, "Delete-only request must NOT mutate clipboard")
        XCTAssertEqual(fakeClipboard, "user-original-clipboard", "User clipboard must be cleanly restored after burst")
        // Verify exact serialized ordering: Pass 1 paste -> 8x BS -> Pass 2 paste -> 4x BS -> Pass 3 paste -> 1x BS
        XCTAssertEqual(eventLog.first, "PASTE:不是你是，是怎么")
        XCTAssertEqual(eventLog.last, "BS")
        XCTAssertEqual(eventLog.filter { $0 == "BS" }.count, 13)
    }

    // MARK: - 38. Pinch-Zoom 1:1 Native Retina Viewport Crisp Over 5G / Tailscale DERP + Sticky Settle

    @MainActor
    func testZoomedViewportRetina1to1CrispCropOverDERPLinkAndStickyMotionSettle() async throws {
        // 1) Verify AdaptiveLinkController DERP compact profile caps full-screen crisp at 1600px,
        //    while zoomed sub-viewports unlock 1:1 native Retina (up to 3200px) & lossless PNG headroom!
        let derpProfile = AdaptiveLinkController(hint: .tailscaleDERP).encodingProfile(quality: .auto)
        XCTAssertEqual(derpProfile.videoMaxLongEdge, 1440)
        XCTAssertEqual(derpProfile.crispMaxLongEdge, 1600)

        let fullLimits = RemoteEngine.resolvedCrispLimits(viewport: .full, profile: derpProfile)
        XCTAssertEqual(fullLimits.maxLongEdge, 1600)
        XCTAssertEqual(fullLimits.pngBudget, 500_000)

        let zoom25x = ViewportRect(x: 0.25, y: 0.25, w: 0.4, h: 0.4)
        XCTAssertTrue(zoom25x.isZoomed)
        let zoomLimits = RemoteEngine.resolvedCrispLimits(viewport: zoom25x, profile: derpProfile)
        XCTAssertGreaterThanOrEqual(zoomLimits.maxLongEdge, 3200)
        XCTAssertGreaterThanOrEqual(zoomLimits.pngBudget, 1_200_000)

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
            captureSource: mockSource,
            allowLegacyPlaintextAuth: true
        )
        try await engine.start()
        defer { Task { @MainActor in await engine.stop() } }

        let urlSession = URLSession(configuration: .ephemeral)
        defer { urlSession.invalidateAndCancel() }
        let ws = urlSession.webSocketTask(with: URL(string: "ws://127.0.0.1:\(engine.port)/ws?token=zoom-crisp-tok&transport=tailscale")!)
        ws.maximumMessageSize = 16 * 1024 * 1024
        ws.resume()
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
        // 1) Dynamic maxInFlightDynamic(forRTTMs:) thresholds: <25ms -> 2, 25...65ms -> 3, >65ms -> 4
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: nil), 2)
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: 8.0), 2)
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: 24.9), 2)
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: 25.0), 3)
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: 50.0), 3)
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: 65.0), 3)
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: 65.1), 4)
        XCTAssertEqual(RemoteEngine.maxInFlightDynamic(forRTTMs: 80.0), 4)

        // 2) Live ClientStreamTracker at 80ms 5G/DERP RTT: allows 4 in-flight frames & separates window-full skips from AIMD drops
        let q = DispatchQueue(label: "test.ws.congestion")
        let dummyConn = NWConnection(host: "127.0.0.1", port: 9, using: .tcp)
        defer { dummyConn.cancel() }
        let session = WebSocketClientSession(
            connection: dummyConn,
            queue: q,
            remoteIP: "100.64.10.20",
            transportHint: "tailscale",
            userAgent: "JustRemoteTest",
            onClosed: { _ in }
        )

        let tracker = ClientStreamTracker(session: session, initialQuality: .auto, tailscaleRelay: "derp")
        let initialBitrate = tracker.currentBitrateBps
        tracker.recordPingRTT(ms: 80.0)

        let f1 = tracker.tryReserveDynamicFrame()
        let f2 = tracker.tryReserveDynamicFrame()
        let f3 = tracker.tryReserveDynamicFrame()
        let f4 = tracker.tryReserveDynamicFrame()
        let f5 = tracker.tryReserveDynamicFrame() // window-full pacing skip (NOT congestion!)
        XCTAssertNotNil(f1)
        XCTAssertNotNil(f2)
        XCTAssertNotNil(f3)
        XCTAssertNotNil(f4)
        XCTAssertNil(f5, "5th concurrent frame at 80ms RTT should wait on the 4-frame window")
        XCTAssertEqual(tracker.inFlightDynamicCount, 4)
        XCTAssertEqual(tracker.windowFullSkipCount, 1)

        // Wait past the 0.5s AIMD update interval and verify window-full skip NEVER lowers bitrate or increments droppedFrames!
        try await Task.sleep(nanoseconds: 550_000_000)
        let statsAfterWindowSkip = tracker.sampleStats()
        XCTAssertEqual(statsAfterWindowSkip.droppedFrames, 0, "Window-full pacing skip must NOT count as a congestion drop")
        XCTAssertGreaterThanOrEqual(tracker.currentBitrateBps, initialBitrate, "Window-full pacing skip must NOT trigger AIMD 0.75x backoff")

        // Verify a genuine outbound send rejection DOES count as a drop and backs off bitrate
        _ = tracker.recordDynamicSent(frameId: f1!, bytes: 0, accepted: false, codec: "hevc", encodeMs: nil, markBaseInitialized: false)
        try await Task.sleep(nanoseconds: 550_000_000)
        let statsAfterGenuineDrop = tracker.sampleStats()
        XCTAssertEqual(statsAfterGenuineDrop.droppedFrames, 1, "Genuine send rejection must be counted")
        XCTAssertLessThan(tracker.currentBitrateBps, initialBitrate, "Genuine send rejection must trigger AIMD backoff")

        // 3) Weak-network micro-dirty patch overwrite detection, inFlightDynamic eviction & full crisp recovery lifecycle
        // Clear prior inFlightDynamic entries cleanly via acks first
        tracker.handleAck(frameId: f2!)
        tracker.handleAck(frameId: f3!)
        tracker.handleAck(frameId: f4!)
        XCTAssertEqual(tracker.inFlightDynamicCount, 0)

        // On an unstarted NWConnection, first .crisp occupies `isSending`, second occupies `pendingCrisp`,
        // and third overwrites `pendingCrisp` (`overwrotePendingCrisp == true`).
        let p1 = try XCTUnwrap(tracker.tryReserveDynamicFrame())
        let out1 = session.sendBinaryWithOutcome(Data([1, 2, 3]), priority: .crisp)
        XCTAssertTrue(out1.accepted)
        XCTAssertFalse(out1.queuedInPendingCrisp)
        XCTAssertFalse(out1.overwrotePendingCrisp)
        XCTAssertNil(tracker.recordMicroDirtyPatchSent(
            frameId: p1,
            bytes: 2048,
            accepted: out1.accepted,
            queuedInPendingCrisp: out1.queuedInPendingCrisp,
            overwrotePendingCrisp: out1.overwrotePendingCrisp,
            encodeMs: 0.3
        ))
        XCTAssertEqual(tracker.inFlightDynamicCount, 1)

        let p2 = try XCTUnwrap(tracker.tryReserveDynamicFrame())
        let out2 = session.sendBinaryWithOutcome(Data([4, 5, 6]), priority: .crisp)
        XCTAssertTrue(out2.accepted)
        XCTAssertTrue(out2.queuedInPendingCrisp)
        XCTAssertFalse(out2.overwrotePendingCrisp)
        XCTAssertNil(tracker.recordMicroDirtyPatchSent(
            frameId: p2,
            bytes: 2048,
            accepted: out2.accepted,
            queuedInPendingCrisp: out2.queuedInPendingCrisp,
            overwrotePendingCrisp: out2.overwrotePendingCrisp,
            encodeMs: 0.3
        ))
        XCTAssertEqual(tracker.inFlightDynamicCount, 2)

        // Third micro-dirty patch overwrites unsent p2 in pendingCrisp: p2 MUST be evicted immediately
        // from inFlightDynamic (staying at 2 instead of leaking to 3 and stalling for 1.5s!).
        let p3 = try XCTUnwrap(tracker.tryReserveDynamicFrame())
        let out3 = session.sendBinaryWithOutcome(Data([7, 8, 9]), priority: .crisp)
        XCTAssertTrue(out3.accepted)
        XCTAssertTrue(out3.queuedInPendingCrisp)
        XCTAssertTrue(out3.overwrotePendingCrisp, "Overwriting unsent pendingCrisp slot must be reported")
        XCTAssertEqual(session.overwrittenCrispFrames, 1)

        XCTAssertFalse(tracker.needsFullCrispRecovery)
        let recoveryToken1 = tracker.recordMicroDirtyPatchSent(
            frameId: p3,
            bytes: 4096,
            accepted: true,
            queuedInPendingCrisp: out3.queuedInPendingCrisp,
            overwrotePendingCrisp: out3.overwrotePendingCrisp,
            encodeMs: 0.4
        )
        XCTAssertNotNil(recoveryToken1, "Overwritten micro-dirty patch must return a full crisp recovery token")
        XCTAssertTrue(tracker.needsFullCrispRecovery)
        XCTAssertEqual(tracker.inFlightDynamicCount, 2, "Overwritten unsent micro-dirty frameId (p2) must be evicted immediately from inFlightDynamic!")

        // Subsequent clean micro-patch must NOT silently clear needsFullCrispRecovery before full viewport crisp heals!
        let recoveryToken2 = tracker.recordMicroDirtyPatchSent(
            frameId: 101,
            bytes: 3200,
            accepted: true,
            queuedInPendingCrisp: false,
            overwrotePendingCrisp: false,
            encodeMs: 0.3
        )
        XCTAssertNotNil(recoveryToken2, "Pending full crisp recovery must remain armed until full crisp tile sends")
        XCTAssertTrue(tracker.needsFullCrispRecovery)
        XCTAssertTrue(tracker.shouldEmitCrisp(forToken: recoveryToken2!))

        // Full current-viewport crisp tile overwriting unsent p3 ALSO evicts p3 from inFlightDynamic and clears recovery!
        tracker.recordCrispSent(bytes: 95_000, crispMs: 9.2, clearedFullRecovery: true, overwrotePendingCrisp: true)
        XCTAssertFalse(tracker.needsFullCrispRecovery)
        XCTAssertEqual(tracker.inFlightDynamicCount, 1, "Full crisp overwriting unsent p3 must evict p3, leaving only live in-flight p1")
        tracker.handleAck(frameId: p1)
        XCTAssertEqual(tracker.inFlightDynamicCount, 0)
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
            captureSource: MockCaptureProvider(),
            allowLegacyPlaintextAuth: true
        )
        try await engine.start()
        defer { Task { @MainActor in await engine.stop() } }

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let ws = session.webSocketTask(with: URL(string: "ws://127.0.0.1:\(engine.port)/ws?token=file-fetch-tok")!)
        ws.maximumMessageSize = 8 * 1024 * 1024
        ws.resume()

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

    private static func extractAnnexBNALTypes(from data: Data) -> [UInt8] {
        var types: [UInt8] = []
        let bytes = Array(data)
        var i = 0
        while i + 4 < bytes.count {
            if bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                types.append(bytes[i + 4] & 0x1F)
                i += 4
            } else {
                i += 1
            }
        }
        return types
    }

    private static func extractAnnexBHEVCNALTypes(from data: Data) -> [UInt8] {
        var types: [UInt8] = []
        let bytes = Array(data)
        var i = 0
        while i + 4 < bytes.count {
            if bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 0 && bytes[i + 3] == 1 {
                types.append((bytes[i + 4] >> 1) & 0x3F)
                i += 4
            } else {
                i += 1
            }
        }
        return types
    }
}
