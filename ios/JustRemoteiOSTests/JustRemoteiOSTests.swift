import CoreGraphics
import CoreMedia
import CryptoKit
import Foundation
import ImageIO
import Network
import UniformTypeIdentifiers
import XCTest
@testable import JustRemoteiOS

final class JustRemoteiOSTests: XCTestCase {

    // MARK: - 1. 32-Byte Big-Endian JR Binary Frame Parser

    func testBinaryFrameParserRoundTripAllFrameTypes() throws {
        let payload = Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE])

        // frameType = 3 (H.264), keyframe + hardware encoded flags
        let h264Header = BinaryFrameHeader(
            frameType: .h264Video,
            encoding: .h264AnnexB,
            flags: 0x03,
            frameId: 42,
            displayW: 3024,
            displayH: 1964,
            tileX: 0,
            tileY: 0,
            tileW: 3024,
            tileH: 1964,
            timestampMs: 1_734_655_200_123
        )
        let encoded = BinaryFrameParser.encode(header: h264Header, payload: payload)
        XCTAssertEqual(encoded.count, 32 + payload.count)
        XCTAssertEqual(encoded[0], 0x4A) // 'J'
        XCTAssertEqual(encoded[1], 0x52) // 'R'

        let parsed = try XCTUnwrap(BinaryFrameParser.parse(encoded))
        XCTAssertEqual(parsed.header, h264Header)
        XCTAssertEqual(parsed.payload, payload)
        // Verify zero-copy Data slice (startIndex == 32, sharing backing buffer with `encoded`)
        XCTAssertEqual(parsed.payload.startIndex, JustRemoteProtocol.binaryHeaderSize)
        XCTAssertTrue(parsed.header.isKeyframe)
        XCTAssertTrue(parsed.header.isHardwareEncoded)
        XCTAssertFalse(parsed.header.isRetinaNativeCrop)

        // frameType = 2 (Crisp Retina PNG tile) with sub-rect
        let crispHeader = BinaryFrameHeader(
            frameType: .crispTile,
            encoding: .png,
            flags: 0x03,
            frameId: 43,
            displayW: 2000,
            displayH: 1000,
            tileX: 500,
            tileY: 250,
            tileW: 1000,
            tileH: 500,
            timestampMs: 1_734_655_200_250
        )
        let crispParsed = try XCTUnwrap(BinaryFrameParser.parse(
            BinaryFrameParser.encode(header: crispHeader, payload: payload)
        ))
        XCTAssertTrue(crispParsed.header.isRetinaNativeCrop)
        XCTAssertTrue(crispParsed.header.isForcedCrisp)
        XCTAssertEqual(crispParsed.header.normalizedTileRect.origin.x, 0.25, accuracy: 1e-6)
        XCTAssertEqual(crispParsed.header.normalizedTileRect.origin.y, 0.25, accuracy: 1e-6)
        XCTAssertEqual(crispParsed.header.normalizedTileRect.size.width, 0.5, accuracy: 1e-6)
        XCTAssertEqual(crispParsed.header.normalizedTileRect.size.height, 0.5, accuracy: 1e-6)
    }

    func testBinaryFrameParserRejectsMalformedFrames() {
        // Too short
        XCTAssertNil(BinaryFrameParser.parse(Data(repeating: 0, count: 32)))

        // Bad magic
        var badMagic = Data(repeating: 0, count: 40)
        badMagic[0] = 0x58
        badMagic[1] = 0x59
        XCTAssertNil(BinaryFrameParser.parse(badMagic))

        // Tile out of bounds
        let badBounds = BinaryFrameHeader(
            frameType: .dirtyRectPatch,
            encoding: .jpeg,
            flags: 0,
            frameId: 1,
            displayW: 1000,
            displayH: 800,
            tileX: 900,
            tileY: 0,
            tileW: 200,
            tileH: 100,
            timestampMs: 1
        )
        XCTAssertNil(BinaryFrameParser.parse(BinaryFrameParser.encode(header: badBounds, payload: Data([1, 2]))))
    }

    // MARK: - 2. Protocol JSON Control Messages

    func testServerMessageDecodingAndNullStatsHonesty() throws {
        let statsJSON = """
        {
          "type": "stats",
          "fps": 59.8,
          "rttMs": null,
          "bitrateKbps": 2400,
          "lastFrameBytes": 12000,
          "lastCrispBytes": null,
          "droppedFrames": 0,
          "transport": "lan",
          "tailscaleRelay": "unavailable",
          "qualityMode": "auto",
          "keepAwake": true,
          "codec": "videotoolbox-h264",
          "encodeMs": 1.4,
          "crispMs": null
        }
        """
        let decoded = try XCTUnwrap(ServerMessage.decode(from: statsJSON))
        guard case .stats(let st) = decoded else {
            return XCTFail("Expected .stats message")
        }
        XCTAssertEqual(st.fps ?? 0, 59.8, accuracy: 0.01)
        XCTAssertNil(st.rttMs)
        XCTAssertNil(st.crispMs)
        XCTAssertEqual(st.codec, "videotoolbox-h264")

        let helloJSON = """
        {
          "type": "hello",
          "protocolVersion": 1,
          "hostName": "Wujie-Mac",
          "tailscaleRelay": "unavailable",
          "tailscaleRelayRegion": "",
          "transport": "lan",
          "mockMode": false,
          "displays": [],
          "windows": [],
          "activeTarget": { "type": "display", "id": 1 },
          "qualityMode": "auto",
          "permissions": { "screenRecording": true, "accessibility": true },
          "macNaturalScroll": false,
          "macThreeFingerDrag": true
        }
        """
        let decodedHello = try XCTUnwrap(ServerMessage.decode(from: helloJSON))
        guard case .hello(let h) = decodedHello else {
            return XCTFail("Expected .hello message")
        }
        XCTAssertEqual(h.macNaturalScroll, false)
        XCTAssertEqual(h.macThreeFingerDrag, true)
    }

    func testClientHelloAndNewMacActionsEncoding() throws {
        let helloJSON = try XCTUnwrap(ClientMessageEncoder.encodeJSON(ClientMessageEncoder.ClientHelloMessage()))
        let dict = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(helloJSON.utf8)) as? [String: Any]
        )
        XCTAssertEqual(dict["type"] as? String, "clientHello")
        let caps = try XCTUnwrap(dict["capabilities"] as? [String: Any])
        XCTAssertEqual(caps["webcodecs"] as? Bool, true)
        XCTAssertEqual(caps["hevc"] as? Bool, true)
        XCTAssertEqual(caps["decoupledCursor"] as? Bool, true)
        XCTAssertEqual(caps["dirtyRects"] as? Bool, true)

        // Verify all v1.2 Mac gesture action rawValues
        XCTAssertEqual(HostAction.appExpose.rawValue, "appExpose")
        XCTAssertEqual(HostAction.showDesktop.rawValue, "showDesktop")
        XCTAssertEqual(HostAction.launchpad.rawValue, "launchpad")
        XCTAssertEqual(HostAction.zoomIn.rawValue, "zoomIn")
        XCTAssertEqual(HostAction.zoomOut.rawValue, "zoomOut")
        XCTAssertEqual(HostAction.requestKeyframe.rawValue, "requestKeyframe")
    }

    // MARK: - 3. Annex-B -> AVCC H.264 CMSampleBuffer Creation & Image Decoding

    func testAnnexBNALUSplittingSupports3And4ByteStartCodes() {
        let stream = Data([
            0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E,
            0x00, 0x00, 0x01, 0x68, 0xCE, 0x3C, 0x80,
            0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84
        ])
        let nalus = HardwareVideoDecoder.extractAnnexBNALUs(from: stream)
        XCTAssertEqual(nalus.count, 3)
        XCTAssertEqual(nalus[0].first.map { $0 & 0x1F }, 7) // SPS
        XCTAssertEqual(nalus[1].first.map { $0 & 0x1F }, 8) // PPS
        XCTAssertEqual(nalus[2].first.map { $0 & 0x1F }, 5) // IDR
    }

    func testHardwareVideoDecoderAnnexBToAVCCSampleBufferAndRecovery() throws {
        // Real valid Baseline 320x240 H.264 SPS + PPS parameter sets
        let sps: [UInt8] = [0x67, 0x42, 0xC0, 0x1E, 0xD9, 0x01, 0x41, 0xFB, 0x01, 0x10, 0x00, 0x00, 0x03, 0x00, 0x10, 0x00, 0x00, 0x03, 0x03, 0xC0, 0xF1, 0x62, 0xE4, 0x80]
        let pps: [UInt8] = [0x68, 0xCB, 0x8C, 0xB2]
        let idrSlice: [UInt8] = [0x65, 0x88, 0x84, 0x00, 0x33, 0xFF]
        let pSlice: [UInt8] = [0x41, 0x9A, 0x24, 0x6C, 0x41]

        let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]

        var pFrameAnnexB = Data(startCode)
        pFrameAnnexB.append(contentsOf: pSlice)

        var idrAnnexB = Data(startCode)
        idrAnnexB.append(contentsOf: sps)
        idrAnnexB.append(contentsOf: startCode)
        idrAnnexB.append(contentsOf: pps)
        idrAnnexB.append(contentsOf: startCode)
        idrAnnexB.append(contentsOf: idrSlice)

        let decoder = HardwareVideoDecoder()
        XCTAssertTrue(decoder.isWaitingForKeyframe)

        // P-frame before first IDR must signal .awaitingKeyframe (triggering throttled requestKeyframe)
        XCTAssertNil(decoder.createSampleBuffer(fromAnnexB: pFrameAnnexB, isKeyframeHint: false))
        let pHeader = BinaryFrameHeader(
            frameType: .h264Video,
            encoding: .h264AnnexB,
            flags: 0x02,
            frameId: 1,
            displayW: 320,
            displayH: 240,
            tileX: 0,
            tileY: 0,
            tileW: 320,
            tileH: 240,
            timestampMs: 100
        )
        let awaitingEvent = decoder.decode(frame: ParsedBinaryFrame(header: pHeader, payload: pFrameAnnexB))
        if case .awaitingKeyframe(let h) = awaitingEvent {
            XCTAssertEqual(h.frameId, 1)
        } else {
            XCTFail("Expected .awaitingKeyframe when P-frame arrives before IDR")
        }

        // First IDR keyframe with inline SPS+PPS produces valid AVCC CMSampleBuffer
        let idrSample = try XCTUnwrap(decoder.createSampleBuffer(fromAnnexB: idrAnnexB, isKeyframeHint: true))
        XCTAssertFalse(decoder.isWaitingForKeyframe)

        let formatDesc = try XCTUnwrap(CMSampleBufferGetFormatDescription(idrSample))
        let dims = CMVideoFormatDescriptionGetDimensions(formatDesc)
        XCTAssertGreaterThan(dims.width, 0)
        XCTAssertGreaterThan(dims.height, 0)
        // H.264 fallback must carry identical full-range sRGB extensions as HEVC & crisp PNG tiles
        XCTAssertEqual(
            CMFormatDescriptionGetExtension(formatDesc, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String,
            kCMFormatDescriptionTransferFunction_sRGB as String
        )
        XCTAssertEqual(
            CMFormatDescriptionGetExtension(formatDesc, extensionKey: kCMFormatDescriptionExtension_FullRangeVideo) as? Bool,
            true
        )

        // Verify 4-byte Big-Endian AVCC length prefix inside CMBlockBuffer
        let blockBuffer = try XCTUnwrap(CMSampleBufferGetDataBuffer(idrSample))
        let totalLen = CMBlockBufferGetDataLength(blockBuffer)
        XCTAssertEqual(totalLen, 4 + idrSlice.count)

        var extracted = Data(count: totalLen)
        let copyStatus = extracted.withUnsafeMutableBytes { dst in
            CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: totalLen, destination: dst.baseAddress!)
        }
        XCTAssertEqual(copyStatus, kCMBlockBufferNoErr)
        let prefixLen = (UInt32(extracted[0]) << 24) | (UInt32(extracted[1]) << 16) | (UInt32(extracted[2]) << 8) | UInt32(extracted[3])
        XCTAssertEqual(Int(prefixLen), idrSlice.count)
        XCTAssertEqual(Array(extracted.dropFirst(4)), idrSlice)

        // Verify live host-clock PTS (no DisplayImmediately conflict with AVSampleBufferDisplayLayer.controlTimebase)
        let idrPTS = CMSampleBufferGetPresentationTimeStamp(idrSample)
        XCTAssertTrue(idrPTS.isValid)
        XCTAssertGreaterThan(idrPTS.seconds, 0)
        let idrAttachments = try XCTUnwrap(CMSampleBufferGetSampleAttachmentsArray(idrSample, createIfNecessary: false))
        let idrDict = unsafeBitCast(CFArrayGetValueAtIndex(idrAttachments, 0), to: CFDictionary.self) as NSDictionary
        XCTAssertNil(idrDict[kCMSampleAttachmentKey_DisplayImmediately as NSString])
        XCTAssertEqual(idrDict[kCMSampleAttachmentKey_NotSync as NSString] as? Bool, false)

        // Subsequent P-frame has strictly increasing host-clock PTS and NotSync = true
        let pSample = try XCTUnwrap(decoder.createSampleBuffer(fromAnnexB: pFrameAnnexB, isKeyframeHint: false))
        let pPTS = CMSampleBufferGetPresentationTimeStamp(pSample)
        XCTAssertTrue(pPTS.isValid)
        XCTAssertGreaterThan(CMTimeCompare(pPTS, idrPTS), 0)
        let pAttachments = try XCTUnwrap(CMSampleBufferGetSampleAttachmentsArray(pSample, createIfNecessary: false))
        let pDict = unsafeBitCast(CFArrayGetValueAtIndex(pAttachments, 0), to: CFDictionary.self) as NSDictionary
        XCTAssertNil(pDict[kCMSampleAttachmentKey_DisplayImmediately as NSString])
        XCTAssertEqual(pDict[kCMSampleAttachmentKey_NotSync as NSString] as? Bool, true)

        // After reset(), decoder must wait for IDR again
        decoder.reset(clearParameterSets: false)
        XCTAssertTrue(decoder.isWaitingForKeyframe)
        XCTAssertNil(decoder.createSampleBuffer(fromAnnexB: pFrameAnnexB, isKeyframeHint: false))
        XCTAssertNotNil(decoder.createSampleBuffer(fromAnnexB: idrAnnexB, isKeyframeHint: true))
    }

    func testCrispTilePNGAndDirtyRectDecoding() throws {
        let pngData = try makeSolidPNG(width: 64, height: 64)
        let decoder = HardwareVideoDecoder()

        let crispHeader = BinaryFrameHeader(
            frameType: .crispTile,
            encoding: .png,
            flags: 0x01,
            frameId: 2,
            displayW: 128,
            displayH: 128,
            tileX: 32,
            tileY: 32,
            tileW: 64,
            tileH: 64,
            timestampMs: 200
        )
        let crispEvent = try XCTUnwrap(decoder.decode(frame: ParsedBinaryFrame(header: crispHeader, payload: pngData)))
        if case .crispTile(let img, let h, let rect, _) = crispEvent {
            XCTAssertEqual(img.width, 64)
            XCTAssertEqual(rect.origin.x, 0.25, accuracy: 1e-6)
            XCTAssertEqual(rect.size.width, 0.5, accuracy: 1e-6)
            let overlay = CrispTileOverlay(image: img, normalizedRect: rect, frameId: h.frameId)
            XCTAssertTrue(overlay.isPartialViewport)
        } else {
            XCTFail("Expected .crispTile")
        }

        // Micro-dirty lossless PNG patch (frameType = 4, encoding = 2) inside active crisp tile
        // MUST emit zero-COW .crispPatch for lightweight child CALayer compositing (0 MB COW copy!)
        let patchPNG = try makeSolidPNG(width: 16, height: 16, r: 0.95, g: 0.2, b: 0.1)
        let microDirtyHeader = BinaryFrameHeader(
            frameType: .dirtyRectPatch,
            encoding: .png,
            flags: 0x01,
            frameId: 3,
            displayW: 128,
            displayH: 128,
            tileX: 32,
            tileY: 32,
            tileW: 16,
            tileH: 16,
            timestampMs: 250
        )
        let patchedEvent = try XCTUnwrap(decoder.decode(frame: ParsedBinaryFrame(header: microDirtyHeader, payload: patchPNG)))
        if case .crispPatch(let patchImg, _, let patchRect, _) = patchedEvent {
            XCTAssertEqual(patchImg.width, 16)
            XCTAssertEqual(patchImg.height, 16)
            XCTAssertEqual(patchRect.origin.x, 0.25, accuracy: 1e-6)
            XCTAssertEqual(patchRect.size.width, 0.125, accuracy: 1e-6)
        } else {
            XCTFail("Expected .crispPatch for zero-COW micro-dirty lossless PNG patch over active crisp tile")
        }

        // Off-viewport micro-dirty PNG patch must NOT wipe crisp backing or fall back to lossy base
        let offViewportHeader = BinaryFrameHeader(
            frameType: .dirtyRectPatch,
            encoding: .png,
            flags: 0x01,
            frameId: 4,
            displayW: 128,
            displayH: 128,
            tileX: 0,
            tileY: 0,
            tileW: 16,
            tileH: 16,
            timestampMs: 260
        )
        XCTAssertNil(decoder.decode(frame: ParsedBinaryFrame(header: offViewportHeader, payload: patchPNG)))
    }

    // MARK: - 4. HostStore & QR Pairing URL Parser

    func testPairingURLParserNativeDeepLinkAndFallbackOrder() throws {
        let nativeQR = "justremote://pair?token=secret123&lan=http://192.168.1.42:9876&bonjour=http://Wujie-Mac.local:9876&ts=http://100.88.12.34:9876&host=Wujie%20MacBook%20Pro"
        let host = try XCTUnwrap(PairingURLParser.parse(nativeQR))
        XCTAssertEqual(host.hostName, "Wujie MacBook Pro")
        XCTAssertEqual(host.token, "secret123")
        XCTAssertEqual(host.lanURL, "http://192.168.1.42:9876")
        XCTAssertEqual(host.bonjourURL, "http://Wujie-Mac.local:9876")
        XCTAssertEqual(host.tsURL, "http://100.88.12.34:9876")

        let candidates = host.probeCandidates
        XCTAssertEqual(candidates.map(\.transport), [.lan, .bonjour, .tailscale])

        // Direct localhost URL used by -JRAutoConnectURL simulator tests
        let simURL = "http://127.0.0.1:19876/?token=testtoken123"
        let simHost = try XCTUnwrap(PairingURLParser.parse(simURL))
        XCTAssertEqual(simHost.lanURL, "http://127.0.0.1:19876")
        XCTAssertEqual(simHost.token, "testtoken123")

        // Missing token is rejected
        XCTAssertNil(PairingURLParser.parse("justremote://pair?lan=http://192.168.1.42:9876"))
    }

    @MainActor
    func testHostStorePersistenceAndDeduplication() throws {
        let suiteName = "com.sunwujie.justremote.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let kcService = "com.sunwujie.justremote.tests.kc.\(UUID().uuidString)"
        let keychain = KeychainStore(service: kcService)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "test")
        let imported = try XCTUnwrap(store.importPairingURL(
            "justremote://pair?token=tokA&lan=http://192.168.1.10:9876&host=StudioMac"
        ))
        defer { keychain.delete(account: imported.id.uuidString) }
        XCTAssertEqual(store.savedHosts.count, 1)

        // Verify token is NEVER persisted in plaintext UserDefaults JSON
        let rawStored = try XCTUnwrap(defaults.data(forKey: "test.hosts"))
        let rawText = try XCTUnwrap(String(data: rawStored, encoding: .utf8))
        XCTAssertFalse(rawText.contains("tokA"), "Pairing token must never be stored in UserDefaults")
        XCTAssertEqual(keychain.load(account: imported.id.uuidString), "tokA")

        // Re-importing same token with an added Tailscale URL merges instead of duplicating
        _ = store.importPairingURL(
            "justremote://pair?token=tokA&ts=http://100.80.1.2:9876&host=StudioMac"
        )
        XCTAssertEqual(store.savedHosts.count, 1)
        XCTAssertEqual(store.savedHosts.first?.id, imported.id)
        XCTAssertEqual(store.savedHosts.first?.lanURL, "http://192.168.1.10:9876")
        XCTAssertEqual(store.savedHosts.first?.tsURL, "http://100.80.1.2:9876")

        // Preferences persistence
        store.preferences.trackpadSensitivity = 1.8
        store.preferences.naturalScroll = false
        store.preferences.gestureMappings.fourFingerSpread = .missionControl
        let customItem = QuickDockItem.customShortcut(title: "⌘⇧P", key: "p", code: "KeyP", modifiers: ["cmd", "shift"])
        store.addCustomQuickItem(customItem)

        let reloaded = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "test")
        XCTAssertEqual(reloaded.savedHosts.count, 1)
        XCTAssertEqual(reloaded.savedHosts.first?.token, "tokA")
        XCTAssertEqual(reloaded.preferences.trackpadSensitivity, 1.8, accuracy: 0.001)
        XCTAssertFalse(reloaded.preferences.naturalScroll)
        XCTAssertEqual(reloaded.preferences.gestureMappings.fourFingerSpread, .missionControl)
        XCTAssertEqual(reloaded.preferences.customQuickItems, [customItem])

        // Removing host also purges its Keychain token
        reloaded.removeHost(id: imported.id)
        XCTAssertNil(keychain.load(account: imported.id.uuidString))
    }

    @MainActor
    func testLegacyCustomShortcutsMigrationAndConnectMacIntent() async throws {
        let suiteName = "com.sunwujie.justremote.tests.intent.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let kcService = "com.sunwujie.justremote.tests.intent.kc.\(UUID().uuidString)"
        let keychain = KeychainStore(service: kcService)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. Legacy JSON with `customShortcuts` migrates into unified `customQuickItems: [QuickDockItem]`
        let legacyPrefJSON = """
        {
          "customShortcuts": [
            {"id":"11111111-1111-1111-1111-111111111111","label":"Build","symbol":"⌘B","key":"b","code":"KeyB","modifiers":["cmd"]}
          ]
        }
        """
        defaults.set(Data(legacyPrefJSON.utf8), forKey: "intent.preferences")

        let store = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "intent")
        XCTAssertEqual(store.preferences.customQuickItems.count, 1)
        let migrated = try XCTUnwrap(store.preferences.customQuickItems.first)
        XCTAssertEqual(migrated.title, "⌘B")
        if case .shortcut(let key, let code, let modifiers) = migrated.kind {
            XCTAssertEqual(key, "b")
            XCTAssertEqual(code, "KeyB")
            XCTAssertEqual(modifiers, ["cmd"])
        } else {
            XCTFail("Expected .shortcut for migrated custom shortcut")
        }

        // 2. Normal manual app launch MUST NOT auto-connect even when saved hosts exist
        let saved = try XCTUnwrap(store.importPairingURL(
            "justremote://pair?token=tokIntent&lan=http://127.0.0.1:1&host=IntentMac"
        ))
        defer { keychain.delete(account: saved.id.uuidString) }

        ConnectMacIntent.clearPendingConnectRequest()
        let client = RemoteClient(hostStore: store, processArguments: [])
        client.handleAutoLaunchIfNeeded()
        XCTAssertEqual(client.connectionState, .disconnected)
        XCTAssertNil(client.activeHost)

        // 3. Explicit ConnectMacIntent (Siri / Shortcuts / Action Button) connects to primary saved host
        _ = try await ConnectMacIntent().perform()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(client.activeHost?.id, saved.id)
        XCTAssertTrue(client.connectionState.isActiveOrConnecting)
        client.disconnect()
    }

    // MARK: - 6. Protocol v1.3 Zero-Cert CryptoKit E2EE + Keychain Migration + Hardware HEVC

    func testE2EEHandshakeAES256GCMRoundTripAndURLHygiene() throws {
        // Verify v1.3 WebSocket URL never leaks pairing token in query string
        let wsURL = try XCTUnwrap(RemoteClient.makeWebSocketURL(baseURL: "http://192.168.1.42:9876", transportHint: "lan"))
        XCTAssertTrue(wsURL.absoluteString.contains("v=1.3"))
        XCTAssertFalse(wsURL.absoluteString.contains("token="))

        // Verify Network.framework NWConnection WebSocket parameters enforce TCP_NODELAY + .interactiveVideo QoS
        let wsParams = RemoteClient.makeWebSocketParameters(isTLS: false)
        XCTAssertEqual(wsParams.serviceClass, .interactiveVideo)
        let tcpOpts = try XCTUnwrap(wsParams.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)
        XCTAssertTrue(tcpOpts.noDelay)
        XCTAssertTrue(tcpOpts.enableKeepalive)
        XCTAssertTrue(wsParams.defaultProtocolStack.applicationProtocols.first is NWProtocolWebSocket.Options)

        let pairingToken = "super-secret-pairing-token-v13"
        let serverChallenge = try E2EESession.ServerChallenge.create()

        let clientStart = try E2EESession.beginClientHandshake(
            challenge: serverChallenge.challengeMessage,
            pairingToken: pairingToken
        )

        let (serverSession, authOk) = try E2EESession.completeServerHandshake(
            challenge: serverChallenge,
            clientNonceB64: clientStart.responseMessage.clientNonce,
            clientPubKeyB64: clientStart.responseMessage.clientPubKey,
            clientProofB64: clientStart.responseMessage.proof,
            pairingToken: pairingToken
        )
        XCTAssertEqual(authOk.cipher, "aes-256-gcm")

        // Mutual authentication: client verifies serverProof
        try clientStart.session.verifyServerProof(authOk.serverProof)

        // C2S encrypted JSON control message round-trip
        let c2sPlain = Data("{\"type\":\"clientHello\",\"capabilities\":{\"hevc\":true}}".utf8)
        let c2sEnvelope = try clientStart.session.seal(opcode: .jsonText, plaintext: c2sPlain)
        XCTAssertEqual(c2sEnvelope.count, 9 + c2sPlain.count + 16)
        XCTAssertEqual(c2sEnvelope[0], E2EEInnerOpcode.jsonText.rawValue)

        let openedC2S = try serverSession.open(envelope: c2sEnvelope)
        XCTAssertEqual(openedC2S.opcode, .jsonText)
        XCTAssertEqual(openedC2S.plaintext, c2sPlain)

        // S2C encrypted binary JR frame round-trip
        let jrPayload = Data([0x4A, 0x52, 0x01, 0x03, 0x05, 0x03, 0x00, 0x00, 0xFF, 0xAA])
        let s2cEnvelope = try serverSession.seal(opcode: .binaryFrame, plaintext: jrPayload)
        XCTAssertEqual(s2cEnvelope[0], E2EEInnerOpcode.binaryFrame.rawValue)

        let openedS2C = try clientStart.session.open(envelope: s2cEnvelope)
        XCTAssertEqual(openedS2C.opcode, .binaryFrame)
        XCTAssertEqual(openedS2C.plaintext, jrPayload)
    }

    func testE2EERejectsWrongTokenTamperAndReplay() throws {
        let serverChallenge = try E2EESession.ServerChallenge.create()

        // Wrong pairing token fails handshake proof
        let badClient = try E2EESession.beginClientHandshake(
            challenge: serverChallenge.challengeMessage,
            pairingToken: "wrong-token"
        )
        XCTAssertThrowsError(try E2EESession.completeServerHandshake(
            challenge: serverChallenge,
            clientNonceB64: badClient.responseMessage.clientNonce,
            clientPubKeyB64: badClient.responseMessage.clientPubKey,
            clientProofB64: badClient.responseMessage.proof,
            pairingToken: "real-token"
        )) { error in
            XCTAssertEqual(error as? E2EEError, .invalidClientProof)
        }

        // Establish valid session to test tamper & replay defenses
        let goodClient = try E2EESession.beginClientHandshake(
            challenge: serverChallenge.challengeMessage,
            pairingToken: "real-token"
        )
        let (serverSession, authOk) = try E2EESession.completeServerHandshake(
            challenge: serverChallenge,
            clientNonceB64: goodClient.responseMessage.clientNonce,
            clientPubKeyB64: goodClient.responseMessage.clientPubKey,
            clientProofB64: goodClient.responseMessage.proof,
            pairingToken: "real-token"
        )
        try goodClient.session.verifyServerProof(authOk.serverProof)

        let envelope1 = try goodClient.session.seal(opcode: .jsonText, plaintext: Data("{\"type\":\"ping\"}".utf8))

        // Tampered ciphertext byte must fail GCM auth without advancing replay counter
        var tamperedCipher = envelope1
        tamperedCipher[10] ^= 0xFF
        XCTAssertThrowsError(try serverSession.open(envelope: tamperedCipher)) { error in
            XCTAssertEqual(error as? E2EEError, .authenticationFailed)
        }

        // Tampered AAD innerOpcode byte must also fail GCM auth
        var tamperedAAD = envelope1
        tamperedAAD[0] = E2EEInnerOpcode.binaryFrame.rawValue
        XCTAssertThrowsError(try serverSession.open(envelope: tamperedAAD)) { error in
            XCTAssertEqual(error as? E2EEError, .authenticationFailed)
        }

        // Genuine envelope1 succeeds, then immediate replay of envelope1 MUST be rejected!
        _ = try serverSession.open(envelope: envelope1)
        XCTAssertThrowsError(try serverSession.open(envelope: envelope1)) { error in
            XCTAssertEqual(error as? E2EEError, .replayDetected(received: 1, last: 1))
        }
    }

    @MainActor
    func testKeychainStoreAndLegacyUserDefaultsMigration() throws {
        let suiteName = "com.sunwujie.justremote.tests.mig.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let kcService = "com.sunwujie.justremote.tests.kc.\(UUID().uuidString)"
        let keychain = KeychainStore(service: kcService)
        let hostId = UUID()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            keychain.delete(account: hostId.uuidString)
        }

        // Direct Keychain save / update / load / delete check
        try keychain.save(token: "first-secret", account: "unit-acct")
        XCTAssertEqual(keychain.load(account: "unit-acct"), "first-secret")
        try keychain.save(token: "updated-secret", account: "unit-acct")
        XCTAssertEqual(keychain.load(account: "unit-acct"), "updated-secret")
        keychain.delete(account: "unit-acct")
        XCTAssertNil(keychain.load(account: "unit-acct"))

        // Seed legacy v2.0 UserDefaults payload containing a plaintext token
        let legacyJSON = """
        [{"id":"\(hostId.uuidString)","hostName":"LegacyMac","lanURL":"http://192.168.1.9:9876","token":"legacy-secret-99"}]
        """
        defaults.set(Data(legacyJSON.utf8), forKey: "mig.hosts")

        // Loading HostStore migrates the token into Keychain and strips it from UserDefaults!
        let store = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "mig")
        XCTAssertEqual(store.savedHosts.first?.token, "legacy-secret-99")
        XCTAssertEqual(keychain.load(account: hostId.uuidString), "legacy-secret-99")

        let scrubbedData = try XCTUnwrap(defaults.data(forKey: "mig.hosts"))
        let scrubbedText = try XCTUnwrap(String(data: scrubbedData, encoding: .utf8))
        XCTAssertFalse(scrubbedText.contains("legacy-secret-99"))
    }

    func testHardwareVideoDecoderSinglePassHEVCAndH264Switching() throws {
        // Real Apple Silicon VideoToolbox 320x240 HEVC VPS (32), SPS (33), PPS (34) parameter sets
        let vps: [UInt8] = [0x40, 0x01, 0x0C, 0x01, 0xFF, 0xFF, 0x01, 0x60, 0x00, 0x00, 0x03, 0x00, 0xB0, 0x00, 0x00, 0x03, 0x00, 0x00, 0x03, 0x00, 0x3C, 0x15, 0xC0, 0x90]
        let sps: [UInt8] = [0x42, 0x01, 0x01, 0x01, 0x60, 0x00, 0x00, 0x03, 0x00, 0xB0, 0x00, 0x00, 0x03, 0x00, 0x00, 0x03, 0x00, 0x3C, 0xA0, 0x0A, 0x08, 0x0F, 0x16, 0x20, 0x57, 0xB9, 0x16, 0x54, 0x40]
        let pps: [UInt8] = [0x44, 0x01, 0xC0, 0x2C, 0xBC, 0x14, 0xC9]
        let idrSlice: [UInt8] = [0x26, 0x01, 0xAF, 0x10, 0x22, 0x33, 0x44] // NAL type 19 (IDR_W_RADL)
        let trailSlice: [UInt8] = [0x02, 0x01, 0xD0, 0x55, 0x66]           // NAL type 1 (TRAIL_R)
        let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]

        var pAnnexB = Data(startCode)
        pAnnexB.append(contentsOf: trailSlice)

        var idrAnnexB = Data(startCode)
        idrAnnexB.append(contentsOf: vps)
        idrAnnexB.append(contentsOf: startCode)
        idrAnnexB.append(contentsOf: sps)
        idrAnnexB.append(contentsOf: startCode)
        idrAnnexB.append(contentsOf: pps)
        idrAnnexB.append(contentsOf: startCode)
        idrAnnexB.append(contentsOf: idrSlice)

        let decoder = HardwareVideoDecoder()
        XCTAssertTrue(decoder.isWaitingForKeyframe)
        XCTAssertNil(decoder.createHEVCSampleBuffer(fromAnnexB: pAnnexB, isKeyframeHint: false))

        let hevcHeader = BinaryFrameHeader(
            frameType: .h264Video,
            encoding: .hevcAnnexB,
            flags: 0x03,
            frameId: 100,
            displayW: 320,
            displayH: 240,
            tileX: 0,
            tileY: 0,
            tileW: 320,
            tileH: 240,
            timestampMs: 1_734_655_200_999
        )
        let event = try XCTUnwrap(decoder.decode(frame: ParsedBinaryFrame(header: hevcHeader, payload: idrAnnexB)))
        guard case .videoSample(let idrSample, _, _) = event else {
            return XCTFail("Expected .videoSample for HEVC encoding = 5")
        }

        let fmt = try XCTUnwrap(CMSampleBufferGetFormatDescription(idrSample))
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(fmt), kCMVideoCodecType_HEVC)
        let dims = CMVideoFormatDescriptionGetDimensions(fmt)
        XCTAssertEqual(dims.width, 320)
        XCTAssertEqual(dims.height, 240)
        XCTAssertEqual(
            CMFormatDescriptionGetExtension(fmt, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String,
            kCMFormatDescriptionTransferFunction_sRGB as String
        )
        XCTAssertEqual(
            CMFormatDescriptionGetExtension(fmt, extensionKey: kCMFormatDescriptionExtension_FullRangeVideo) as? Bool,
            true
        )

        // Verify 4-byte Big-Endian HVCC length prefix written directly into CMBlockBuffer
        let blockBuffer = try XCTUnwrap(CMSampleBufferGetDataBuffer(idrSample))
        let totalLen = CMBlockBufferGetDataLength(blockBuffer)
        XCTAssertEqual(totalLen, 4 + idrSlice.count)

        var extracted = Data(count: totalLen)
        XCTAssertEqual(
            extracted.withUnsafeMutableBytes { dst in
                CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: totalLen, destination: dst.baseAddress!)
            },
            kCMBlockBufferNoErr
        )
        let prefixLen = (UInt32(extracted[0]) << 24) | (UInt32(extracted[1]) << 16) | (UInt32(extracted[2]) << 8) | UInt32(extracted[3])
        XCTAssertEqual(Int(prefixLen), idrSlice.count)
        XCTAssertEqual(Array(extracted.dropFirst(4)), idrSlice)

        // Subsequent HEVC delta P-frame succeeds with strictly increasing host-clock PTS and NotSync = true
        let idrHEVCPTS = CMSampleBufferGetPresentationTimeStamp(idrSample)
        let deltaSample = try XCTUnwrap(decoder.createHEVCSampleBuffer(fromAnnexB: pAnnexB, isKeyframeHint: false))
        let deltaHEVCPTS = CMSampleBufferGetPresentationTimeStamp(deltaSample)
        XCTAssertGreaterThan(CMTimeCompare(deltaHEVCPTS, idrHEVCPTS), 0)
        let deltaAtts = try XCTUnwrap(CMSampleBufferGetSampleAttachmentsArray(deltaSample, createIfNecessary: false))
        let deltaDict = unsafeBitCast(CFArrayGetValueAtIndex(deltaAtts, 0), to: CFDictionary.self) as NSDictionary
        XCTAssertNil(deltaDict[kCMSampleAttachmentKey_DisplayImmediately as NSString])
        XCTAssertEqual(deltaDict[kCMSampleAttachmentKey_NotSync as NSString] as? Bool, true)
    }

    @MainActor
    func testManualDisconnectClearsStateWithoutEnteringFailed() {
        let suiteName = "com.sunwujie.justremote.tests.disc.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = HostStore(userDefaults: defaults, keychain: KeychainStore(service: suiteName), storageKeyPrefix: "disc")
        let client = RemoteClient(hostStore: store, processArguments: [])

        let host = SavedMacHost(hostName: "TestMac", lanURL: "http://127.0.0.1:1", token: "tok")
        client.connect(to: host)
        XCTAssertEqual(client.activeHost?.id, host.id)

        client.disconnect()
        XCTAssertEqual(client.connectionState, .disconnected)
        XCTAssertNil(client.activeHost)
        XCTAssertNil(client.activeTransport)
        XCTAssertNil(client.lastToast)
        XCTAssertFalse(client.isEncrypted)
        XCTAssertFalse(client.audioEnabled)
        XCTAssertFalse(client.privacyModeEnabled)
    }

    func testADTSAudioFrameParsingAndProtocolV14BinaryFrame() throws {
        // Construct a valid 7-byte ADTS header (48kHz = idx 3, stereo = 2ch, AAC-LC, 12B raw payload -> 19B total)
        let rawAAC = Data([0x21, 0x10, 0x04, 0x60, 0x8C, 0x1C, 0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF])
        let frameLen = 7 + rawAAC.count
        let header7: [UInt8] = [
            0xFF,
            0xF1, // MPEG-4, Layer 0, protection_absent = 1 (7B header)
            UInt8((1 << 6) | (3 << 2) | (2 >> 2)), // AAC-LC (1), 48kHz (3), channel high bit
            UInt8(((2 & 0x03) << 6) | ((frameLen >> 11) & 0x03)),
            UInt8((frameLen >> 3) & 0xFF),
            UInt8(((frameLen & 0x07) << 5) | 0x1F),
            0xFC
        ]
        var adtsPacket = Data(header7)
        adtsPacket.append(rawAAC)

        let parsedADTS = ADTSFrameParser.parseFrames(from: adtsPacket)
        XCTAssertEqual(parsedADTS.count, 1)
        XCTAssertEqual(parsedADTS[0].sampleRate, 48_000)
        XCTAssertEqual(parsedADTS[0].channels, 2)
        XCTAssertEqual(parsedADTS[0].payload, rawAAC)

        // Concatenated 2-frame ADTS buffer parses cleanly
        var doubled = adtsPacket
        doubled.append(adtsPacket)
        XCTAssertEqual(ADTSFrameParser.parseFrames(from: doubled).count, 2)

        // Wrap inside 32B JR binary frame (frameType = 5, encoding = 6, tileW = 0, tileH = 0)
        let audioHeader = BinaryFrameHeader(
            frameType: .audioFrame,
            encoding: .aacADTS,
            flags: 0,
            frameId: 777,
            displayW: 48_000,
            displayH: 2,
            tileX: 0,
            tileY: 0,
            tileW: 0,
            tileH: 0,
            timestampMs: 1_734_655_200_555
        )
        let wire = BinaryFrameParser.encode(header: audioHeader, payload: adtsPacket)
        let parsedWire = try XCTUnwrap(BinaryFrameParser.parse(wire))
        XCTAssertEqual(parsedWire.header.frameType, .audioFrame)
        XCTAssertEqual(parsedWire.header.encoding, .aacADTS)
        XCTAssertEqual(parsedWire.header.displayW, 48_000)
        XCTAssertEqual(parsedWire.header.displayH, 2)
        XCTAssertEqual(parsedWire.payload, adtsPacket)

        // Verify v1.4 actionResult with audioEnabled & privacyModeEnabled
        let actionResJSON = """
        {"type":"actionResult","name":"setPrivacyMode","ok":true,"message":"已开启隐私模式","audioEnabled":true,"privacyModeEnabled":true}
        """
        let decodedAction = try XCTUnwrap(ServerMessage.decode(from: actionResJSON))
        guard case .actionResult(let res) = decodedAction else {
            return XCTFail("Expected .actionResult")
        }
        XCTAssertEqual(res.audioEnabled, true)
        XCTAssertEqual(res.privacyModeEnabled, true)

        // Verify live bilingual L10n & QuickDockItem localization
        XCTAssertEqual(L10n.tr("断开连接", "Disconnect", language: .zhHans), "断开连接")
        XCTAssertEqual(L10n.tr("断开连接", "Disconnect", language: .en), "Disconnect")
        XCTAssertEqual(QuickDockItem.missionControl.localizedTitle(in: .zhHans), "调度中心")
        XCTAssertEqual(QuickDockItem.missionControl.localizedTitle(in: .en), "Mission Control")
        XCTAssertEqual(AppLanguage.system.displayName(in: .zhHans), "跟随系统")
        XCTAssertEqual(AppLanguage.system.displayName(in: .en), "System")
    }

    func testNativeKeyboardRouterStickyModifiersIMEAndDictation() {
        // ⌘ + c -> atomic keyCombo + clears sticky modifiers
        let cmdC = NativeKeyboardRouter.route(committed: "c", stickyModifiers: ["cmd"])
        XCTAssertEqual(cmdC.events, [.keyCombo(key: "c", code: "KeyC", modifiers: ["cmd"])])
        XCTAssertTrue(cmdC.shouldClearStickyModifiers)

        // ⌘ + Space -> Spotlight
        let cmdSpace = NativeKeyboardRouter.route(committed: " ", stickyModifiers: ["cmd"])
        XCTAssertEqual(cmdSpace.events, [.keyCombo(key: " ", code: "Space", modifiers: ["cmd"])])
        XCTAssertTrue(cmdSpace.shouldClearStickyModifiers)

        // ⌘ + uppercase Z -> adds shift (Redo)
        let cmdShiftZ = NativeKeyboardRouter.route(committed: "Z", stickyModifiers: ["cmd"])
        XCTAssertEqual(cmdShiftZ.events, [.keyCombo(key: "z", code: "KeyZ", modifiers: ["cmd", "shift"])])
        XCTAssertTrue(cmdShiftZ.shouldClearStickyModifiers)

        // Enter / Tab
        XCTAssertEqual(
            NativeKeyboardRouter.route(committed: "\n", stickyModifiers: []).events,
            [.keyCombo(key: "Enter", code: "Enter", modifiers: [])]
        )
        XCTAssertEqual(
            NativeKeyboardRouter.route(committed: "\t", stickyModifiers: ["cmd"]).events,
            [.keyCombo(key: "Tab", code: "Tab", modifiers: ["cmd"])]
        )

        // Mixed CN + EN third-party IME commit -> atomic UTF-8 text injection
        let mixed = NativeKeyboardRouter.route(committed: "帮我检查 Codex 的 Swift 代码", stickyModifiers: [])
        XCTAssertEqual(mixed.events, [.text("帮我检查 Codex 的 Swift 代码")])
        XCTAssertFalse(mixed.shouldClearStickyModifiers)

        // Dictation incremental delta avoids duplicate injection
        XCTAssertEqual(NativeKeyboardRouter.dictationDelta(previous: "", current: "你好"), "你好")
        XCTAssertEqual(NativeKeyboardRouter.dictationDelta(previous: "你好", current: "你好世界"), "世界")
        XCTAssertNil(NativeKeyboardRouter.dictationDelta(previous: "你好世界", current: "你好世界"))
    }

    func testStreamingVoiceASRShadowDiffZeroDuplication() throws {
        // Simulate WeChat Input 3-pass streaming Voice ASR refinement into a remote Mac text buffer
        var macBuffer = ""
        var shadow = ""

        func applyPass(_ nextUITextViewText: String) -> TextDiff {
            let d = NativeKeyboardRouter.diff(previous: shadow, current: nextUITextViewText)
            shadow = nextUITextViewText
            if d.deleteCount > 0 {
                macBuffer.removeLast(min(d.deleteCount, macBuffer.count))
            }
            macBuffer.append(d.insertText)
            return d
        }

        // Pass 1: Rough initial recognition
        let d1 = applyPass("不是你是，是怎么")
        XCTAssertEqual(d1, TextDiff(deleteCount: 0, insertText: "不是你是，是怎么"))
        XCTAssertEqual(macBuffer, "不是你是，是怎么")

        // Pass 2: Full sentence rewrite (common prefix = 0 -> deletes all 8 chars, inserts revised sentence)
        let d2 = applyPass("你是怎么区分这个的？")
        XCTAssertEqual(d2, TextDiff(deleteCount: 8, insertText: "你是怎么区分这个的？"))
        XCTAssertEqual(macBuffer, "你是怎么区分这个的？")

        // Pass 3: Partial refinement preserving common prefix "你是怎么区分" (6 chars)
        let d3 = applyPass("你是怎么区分到底要指纹解锁还是面部解锁的呢？")
        XCTAssertEqual(d3, TextDiff(deleteCount: 4, insertText: "到底要指纹解锁还是面部解锁的呢？"))
        XCTAssertEqual(macBuffer, "你是怎么区分到底要指纹解锁还是面部解锁的呢？")

        // Pass 4: No-op identical update -> empty diff
        let d4 = applyPass("你是怎么区分到底要指纹解锁还是面部解锁的呢？")
        XCTAssertTrue(d4.isEmpty)

        // Backspace-only & emoji grapheme cluster safety
        let dEmoji = NativeKeyboardRouter.diff(previous: "你好👨‍👩‍👧‍👦", current: "你好")
        XCTAssertEqual(dEmoji, TextDiff(deleteCount: 1, insertText: ""))

        // Verify wire JSON includes optional `deleteCount` when non-nil and omits when nil
        let withDeleteJSON = try XCTUnwrap(ClientMessageEncoder.encodeJSON(
            ClientMessageEncoder.PromptInjectMessage(text: "到底", submit: false, deleteCount: 4)
        ))
        let withDict = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(withDeleteJSON.utf8)) as? [String: Any])
        XCTAssertEqual(withDict["type"] as? String, "promptInject")
        XCTAssertEqual(withDict["text"] as? String, "到底")
        XCTAssertEqual(withDict["deleteCount"] as? Int, 4)

        let noDeleteJSON = try XCTUnwrap(ClientMessageEncoder.encodeJSON(
            ClientMessageEncoder.PromptInjectMessage(text: "hello", submit: false)
        ))
        let noDict = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(noDeleteJSON.utf8)) as? [String: Any])
        XCTAssertNil(noDict["deleteCount"])
    }

    @MainActor
    func testVoiceDictationEngineLocaleSanitizationAndLifecycle() async {
        // Locale mapping matches AppLanguage cleanly
        XCTAssertEqual(VoiceDictationEngine.locale(for: .zhHans).identifier, "zh-CN")
        XCTAssertEqual(VoiceDictationEngine.locale(for: .en).identifier, "en-US")

        // Transcript sanitization trims surrounding whitespace/newlines while preserving internal punctuation
        XCTAssertEqual(VoiceDictationEngine.sanitizeTranscript("  帮我把今天的会议纪要发给团队。 \n"), "帮我把今天的会议纪要发给团队。")
        XCTAssertEqual(VoiceDictationEngine.sanitizeTranscript("   \n\t "), "")

        // Idle stopAndCommit() / finishAndCommit() / cancel() remain safe no-ops without spurious audio session restore
        let engine = VoiceDictationEngine()
        var restoreCount = 0
        engine.onAudioSessionNeedsRestore = { restoreCount += 1 }
        XCTAssertFalse(engine.isListening)
        XCTAssertEqual(engine.audioLevel, 0)
        XCTAssertEqual(engine.stopAndCommit(), "")
        let asyncCommitted = await engine.finishAndCommit()
        XCTAssertEqual(asyncCommitted, "")
        engine.cancel()
        XCTAssertFalse(engine.isListening)
        XCTAssertEqual(engine.liveTranscript, "")
        XCTAssertEqual(restoreCount, 0)
    }

    func testVoiceTranscriptAccumulatorPreservesTextAcrossPauses() {
        var acc = VoiceTranscriptAccumulator()

        // Normal incremental Chinese ASR updates & homophone corrections stay in-place without duplication
        XCTAssertEqual(acc.ingest(rawText: "帮我吧", firstSegmentTimestamp: 0.2), "帮我吧")
        XCTAssertEqual(acc.ingest(rawText: "帮我把胶囊", firstSegmentTimestamp: 0.2), "帮我把胶囊")
        XCTAssertEqual(acc.ingest(rawText: "帮我把胶囊居中对齐", firstSegmentTimestamp: 0.2), "帮我把胶囊居中对齐")

        // Case 1: Empty partial callback emitted during silence/pause MUST NOT clear transcript
        XCTAssertEqual(acc.ingest(rawText: "", firstSegmentTimestamp: nil), "帮我把胶囊居中对齐")
        XCTAssertEqual(acc.ingest(rawText: "然后再测试一下", firstSegmentTimestamp: 3.1), "帮我把胶囊居中对齐 然后再测试一下")

        // Case 2: Timestamp rollover after a pause banks the previous utterance cleanly
        XCTAssertEqual(acc.ingest(rawText: "看看效果", firstSegmentTimestamp: 6.4), "帮我把胶囊居中对齐 然后再测试一下 看看效果")

        // Case 3: Disjoint partial collapse (with zero timestamp) after pause banks instead of wiping
        var acc2 = VoiceTranscriptAccumulator()
        XCTAssertEqual(acc2.ingest(rawText: "先把这个边缘胶囊调整到正中间", firstSegmentTimestamp: 0), "先把这个边缘胶囊调整到正中间")
        XCTAssertEqual(acc2.ingest(rawText: "不要考虑安全区", firstSegmentTimestamp: 0), "先把这个边缘胶囊调整到正中间 不要考虑安全区")

        // Case 4: Trailing CJK punctuation joins directly without extra space
        var acc3 = VoiceTranscriptAccumulator()
        XCTAssertEqual(acc3.ingest(rawText: "把猫狗居中，", firstSegmentTimestamp: 0.5, isFinal: true), "把猫狗居中，")
        XCTAssertEqual(acc3.ingest(rawText: "点击左右摇晃。", firstSegmentTimestamp: 2.0, isFinal: false), "把猫狗居中，点击左右摇晃。")

        // Case 5: Homophone correction on opening character does NOT falsely duplicate
        var acc4 = VoiceTranscriptAccumulator()
        XCTAssertEqual(acc4.ingest(rawText: "清远控怎么用", firstSegmentTimestamp: 0, now: 100.0), "清远控怎么用")
        XCTAssertEqual(acc4.ingest(rawText: "轻远控怎么用", firstSegmentTimestamp: 0, now: 100.2), "轻远控怎么用")

        // Case 6: Short 2-char phrase followed by >= 1.0s wall-clock pause banks cleanly instead of overwriting
        var acc5 = VoiceTranscriptAccumulator()
        XCTAssertEqual(acc5.ingest(rawText: "好的", firstSegmentTimestamp: 0, now: 200.0), "好的")
        XCTAssertEqual(acc5.ingest(rawText: "然后提交代码", firstSegmentTimestamp: 0, now: 201.4), "好的 然后提交代码")
    }

    @MainActor
    func testAuthBeforeSaveQRPairingAndPerHostZoomPersistence() throws {
        let suiteName = "com.sunwujie.justremote.tests.authsave.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let kcService = "com.sunwujie.justremote.tests.authsave.kc.\(UUID().uuidString)"
        let keychain = KeychainStore(service: kcService)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "authsave")
        let client = RemoteClient(hostStore: store, processArguments: [])

        // Scanning a QR / pairing URL MUST NOT mutate HostStore before encrypted `hello` succeeds
        let started = client.connect(pairingURLString: "justremote://pair?token=badtok&lan=http://127.0.0.1:1&host=StaleMac")
        XCTAssertTrue(started)
        XCTAssertTrue(store.savedHosts.isEmpty, "Unauthenticated QR pairing must not persist into HostStore before hello")
        client.disconnect()
        XCTAssertTrue(store.savedHosts.isEmpty)

        // Per-host reading zoom persists cleanly and clears when returning to 1.0x
        let saved = try XCTUnwrap(store.importPairingURL("justremote://pair?token=goodtok&lan=http://192.168.1.20:9876&host=ZoomMac"))
        defer { keychain.delete(account: saved.id.uuidString) }
        store.updatePreferredZoomScale(1.85, for: saved.id)

        let reloaded = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "authsave")
        XCTAssertEqual(reloaded.savedHosts.first?.preferredZoomScale ?? 0, 1.85, accuracy: 0.001)

        reloaded.updatePreferredZoomScale(1.0, for: saved.id)
        let reloadedReset = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "authsave")
        XCTAssertNil(reloadedReset.savedHosts.first?.preferredZoomScale)
    }

    @MainActor
    func testCapsuleLayoutConfigInvariantsPersistenceAndShortcutPruning() throws {
        // 1. Default minimalist layout
        var layout = CapsuleLayoutConfig.defaultLayout
        XCTAssertEqual(layout.collapsedItems, [.voice, .keyboard])
        XCTAssertEqual(layout.expandedItems, [.paste, .audio, .settings])

        // 2. Promoting .settings to collapsed automatically removes it from expanded (zero duplicates!)
        XCTAssertTrue(layout.moveToCollapsed(.settings, at: 0))
        XCTAssertEqual(layout.collapsedItems, [.settings, .voice, .keyboard])
        XCTAssertEqual(layout.expandedItems, [.paste, .audio])

        // 3. Max-4 collapsed cap accepts a 4th item and rejects a 5th cleanly
        XCTAssertTrue(layout.canAddToCollapsed)
        XCTAssertTrue(layout.moveToCollapsed(.showDesktop))
        XCTAssertFalse(layout.canAddToCollapsed)
        XCTAssertFalse(layout.moveToCollapsed(.paste))
        XCTAssertEqual(layout.collapsedItems.count, 4)

        // 4. `.settings` can NEVER be hidden from either layer
        XCTAssertFalse(layout.hide(.settings))
        XCTAssertTrue(layout.contains(.settings))

        // 5. Hiding other collapsed items is allowed (0-item or 1-item collapsed works!)
        XCTAssertTrue(layout.hide(.showDesktop))
        XCTAssertTrue(layout.hide(.voice))
        XCTAssertTrue(layout.hide(.keyboard))
        XCTAssertEqual(layout.collapsedItems, [.settings])
        layout.moveToExpanded(.settings)
        XCTAssertEqual(layout.collapsedItems, [])
        XCTAssertTrue(layout.expandedItems.contains(.settings))

        // 6. Reordering works cleanly in both layers
        XCTAssertTrue(layout.moveToCollapsed(.paste))
        XCTAssertTrue(layout.moveToCollapsed(.audio))
        layout.reorderCollapsed(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        XCTAssertEqual(layout.collapsedItems, [.audio, .paste])

        layout.moveToExpanded(.disconnect)
        layout.reorderExpanded(fromOffsets: IndexSet(integer: 0), toOffset: layout.expandedItems.count)
        XCTAssertEqual(layout.expandedItems.last, .settings)

        // 7. Backward-compatible decode when `capsuleLayout` key is absent defaults cleanly,
        // and HostStore persists + prunes deleted custom shortcuts automatically
        let suiteName = "com.sunwujie.justremote.tests.capsule.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let kcService = "com.sunwujie.justremote.tests.capsule.kc.\(UUID().uuidString)"
        let keychain = KeychainStore(service: kcService)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(Data(#"{"naturalScroll":true}"#.utf8), forKey: "cap.preferences")
        let store = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "cap")
        XCTAssertEqual(store.preferences.capsuleLayout, .defaultLayout)

        let custom = QuickDockItem.customShortcut(title: "⌘B", key: "b", code: "KeyB", modifiers: ["cmd"])
        store.addCustomQuickItem(custom)
        store.updateCapsuleLayout { cfg in
            cfg.moveToCollapsed(.shortcut(custom.id))
            cfg.moveToExpanded(.showDesktop)
        }

        let reloaded = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "cap")
        XCTAssertEqual(reloaded.preferences.capsuleLayout.collapsedItems, [.voice, .keyboard, .shortcut(custom.id)])
        XCTAssertTrue(reloaded.preferences.capsuleLayout.expandedItems.contains(.showDesktop))
        XCTAssertNotNil(reloaded.preferences.resolveCapsuleShortcut(id: "preset.esc"))
        XCTAssertEqual(reloaded.preferences.resolveCapsuleShortcut(id: custom.id)?.title, "⌘B")

        reloaded.removeCustomQuickItem(id: custom.id)
        XCTAssertFalse(reloaded.preferences.capsuleLayout.contains(.shortcut(custom.id)))

        reloaded.resetCapsuleLayout()
        XCTAssertEqual(reloaded.preferences.capsuleLayout, .defaultLayout)

        // 8. Legacy persisted `.privacy` and `.pip` entries are stripped cleanly on init & JSON decode
        let normalizedFromInit = CapsuleLayoutConfig(
            collapsedItems: [.voice, .privacy, .keyboard],
            expandedItems: [.pip, .audio]
        )
        XCTAssertEqual(normalizedFromInit.collapsedItems, [.voice, .keyboard])
        XCTAssertEqual(normalizedFromInit.expandedItems, [.audio, .settings])
        XCTAssertFalse(normalizedFromInit.contains(.privacy))
        XCTAssertFalse(normalizedFromInit.contains(.pip))

        let legacyCapsuleJSON = Data("""
        {
            "collapsedItems": [{"voice":{}}, {"privacy":{}}],
            "expandedItems": [{"pip":{}}, {"paste":{}}, {"settings":{}}]
        }
        """.utf8)
        let decodedLegacy = try JSONDecoder().decode(CapsuleLayoutConfig.self, from: legacyCapsuleJSON)
        XCTAssertEqual(decodedLegacy.collapsedItems, [.voice])
        XCTAssertEqual(decodedLegacy.expandedItems, [.paste, .settings])
        XCTAssertFalse(decodedLegacy.contains(.privacy))
        XCTAssertFalse(decodedLegacy.contains(.pip))
    }

    @MainActor
    func testPrivacyStateLocalOverrideAlertAndLegacyQuickDockMigration() throws {
        // 1. Decode S2C privacyState with reason = localOverride -> sets privacyOverrideAlert = true
        let overrideJSON = #"{"type":"privacyState","enabled":false,"reason":"localOverride"}"#
        let decoded = try XCTUnwrap(ServerMessage.decode(from: overrideJSON))
        guard case .privacyState(let msg) = decoded else {
            return XCTFail("Expected .privacyState")
        }
        XCTAssertFalse(msg.enabled)
        XCTAssertEqual(msg.reason, "localOverride")

        let suiteName = "com.sunwujie.justremote.tests.priv.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 2. Legacy persisted UserPreferences containing builtin.prompt + 6 items migrates cleanly to 2-item default
        let legacyPrompt = QuickDockItem(id: "builtin.prompt", title: "输入", symbol: "keyboard", kind: .promptComposer)
        let legacyPrefs = UserPreferences(
            pinnedQuickDockItems: [.missionControl, .spaceLeft, .spaceRight, .spotlight, .appSwitcher, legacyPrompt]
        )
        let encoded = try JSONEncoder().encode(legacyPrefs)
        defaults.set(encoded, forKey: "priv.preferences")

        let store = HostStore(userDefaults: defaults, keychain: KeychainStore(service: suiteName), storageKeyPrefix: "priv")
        XCTAssertEqual(store.preferences.pinnedQuickDockItems, [.missionControl, .showDesktop])
        XCTAssertFalse(store.preferences.pinnedQuickDockItems.contains { $0.id == "builtin.prompt" || $0.kind == .promptComposer })

        // Power users can pin more than 3 items with no artificial cap
        store.preferences.pinnedQuickDockItems = [.missionControl, .showDesktop, .appExpose, .spaceLeft, .spaceRight]
        let reloadedUncapped = HostStore(userDefaults: defaults, keychain: KeychainStore(service: suiteName), storageKeyPrefix: "priv")
        XCTAssertEqual(reloadedUncapped.preferences.pinnedQuickDockItems.count, 5)

        // 3. Apply localOverride -> triggers privacyOverrideAlert; re-locking clears it
        let client = RemoteClient(hostStore: store, processArguments: [])
        client.applyPrivacyState(PrivacyStateMessage(type: "privacyState", enabled: true, reason: "remote"))
        XCTAssertTrue(client.privacyModeEnabled)
        XCTAssertFalse(client.privacyOverrideAlert)

        client.applyPrivacyState(msg)
        XCTAssertFalse(client.privacyModeEnabled)
        XCTAssertTrue(client.privacyOverrideAlert)

        client.setPrivacyMode(enabled: true)
        XCTAssertTrue(client.privacyModeEnabled)
        XCTAssertFalse(client.privacyOverrideAlert)

        // 4. Audio defaults OFF (audioMuted = true); toggling unmutes & persists across disconnects & reloads
        XCTAssertTrue(client.isAudioMuted)
        XCTAssertTrue(store.preferences.audioMuted)
        client.toggleAudioMute()
        XCTAssertFalse(client.isAudioMuted)
        XCTAssertFalse(store.preferences.audioMuted)
        store.preferences.hoverKeyboardCollapsed = true

        client.disconnect()
        // Audio preference stays remembered across disconnects!
        XCTAssertFalse(client.isAudioMuted)

        let reloadedStore = HostStore(userDefaults: defaults, keychain: KeychainStore(service: suiteName), storageKeyPrefix: "priv")
        XCTAssertFalse(reloadedStore.preferences.audioMuted)
        XCTAssertTrue(reloadedStore.preferences.hoverKeyboardCollapsed)
        let newClient = RemoteClient(hostStore: reloadedStore, processArguments: [])
        XCTAssertFalse(newClient.isAudioMuted)
    }

    @MainActor
    func testSilentClipboardSyncAndPasteClipboardToMacEncoding() throws {
        // 1. Decode S2C clipboardSync both without and with optional `ts`
        let minimalSyncJSON = #"{"type":"clipboardSync","text":"Copied on Mac — 轻远控"}"#
        let decoded = try XCTUnwrap(ServerMessage.decode(from: minimalSyncJSON))
        guard case .clipboardSync(let syncMsg) = decoded else {
            return XCTFail("Expected .clipboardSync")
        }
        XCTAssertEqual(syncMsg.text, "Copied on Mac — 轻远控")
        XCTAssertNil(syncMsg.ts)

        let suiteName = "com.sunwujie.justremote.tests.clip.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = HostStore(userDefaults: defaults, keychain: KeychainStore(service: suiteName), storageKeyPrefix: "clip")
        let client = RemoteClient(hostStore: store, processArguments: [])

        // Silent sync updates latestClipboardText without showing any noisy toast
        client.applyClipboardSync(syncMsg)
        XCTAssertEqual(client.latestClipboardText, "Copied on Mac — 轻远控")
        XCTAssertNil(client.lastToast)

        // 2. Verify C2S clipboardSet { text, paste: true } encoding
        let setJSON = try XCTUnwrap(ClientMessageEncoder.encodeJSON(
            ClientMessageEncoder.ClipboardSetMessage(text: "Paste from iPhone", paste: true)
        ))
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(setJSON.utf8)) as? [String: Any])
        XCTAssertEqual(dict["type"] as? String, "clipboardSet")
        XCTAssertEqual(dict["text"] as? String, "Paste from iPhone")
        XCTAssertEqual(dict["paste"] as? Bool, true)

        // 3. Verify C2S setPiPMode action encoding & state transitions
        XCTAssertEqual(HostAction.setPiPMode.rawValue, "setPiPMode")
        let pipOnJSON = try XCTUnwrap(ClientMessageEncoder.encodeJSON(
            ClientMessageEncoder.ActionMessage(name: HostAction.setPiPMode.rawValue, params: ["enabled": "true"])
        ))
        let pipDict = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(pipOnJSON.utf8)) as? [String: Any])
        XCTAssertEqual(pipDict["type"] as? String, "action")
        XCTAssertEqual(pipDict["name"] as? String, "setPiPMode")
        XCTAssertEqual((pipDict["params"] as? [String: String])?["enabled"], "true")

        client.setPiPMode(true)
        XCTAssertTrue(client.isPiPActive)
        client.setPiPMode(false)
        XCTAssertFalse(client.isPiPActive)
        client.setPiPMode(true)
        client.disconnect()
        XCTAssertFalse(client.isPiPActive)
        XCTAssertFalse(client.isAdaptingDisplay)
        XCTAssertEqual(DisplayAdaptationReason.initialConnect.localizedLabel, L10n.tr("正在适配画面…", "Adapting Display…"))
        XCTAssertEqual(DisplayAdaptationReason.layoutChange.localizedLabel, L10n.tr("正在调整布局…", "Adjusting Layout…"))
    }

    @MainActor
    func testStage2WakeOnLANObserveOnlyHelloAutoSyncAndWireContracts() throws {
        // 1. WakeOnLAN 102-byte magic packet builder & MAC address validation
        XCTAssertEqual(WakeOnLAN.normalizeMACAddress("AA-BB-CC-DD-EE-FF"), "aa:bb:cc:dd:ee:ff")
        XCTAssertNil(WakeOnLAN.normalizeMACAddress("00:00:00:00:00:00"))
        XCTAssertNil(WakeOnLAN.normalizeMACAddress("ff:ff:ff:ff:ff:ff"))
        XCTAssertNil(WakeOnLAN.normalizeMACAddress("not-a-mac"))

        let magic = try XCTUnwrap(WakeOnLAN.buildMagicPacket(macAddress: "AA:BB:CC:DD:EE:FF"))
        XCTAssertEqual(magic.count, 102)
        XCTAssertEqual(Array(magic.prefix(6)), [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        let expectedMAC: [UInt8] = [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]
        for i in 0..<16 {
            let start = 6 + i * 6
            XCTAssertEqual(Array(magic[start..<(start + 6)]), expectedMAC)
        }

        // 2. HelloMessage auto-syncs `macAddress` + `tailscaleIP` onto SavedMacHost without QR re-scan
        let suiteName = "com.sunwujie.justremote.tests.stage2.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let kcService = "com.sunwujie.justremote.tests.stage2.kc.\(UUID().uuidString)"
        let keychain = KeychainStore(service: kcService)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "stage2")
        let host = try XCTUnwrap(store.importPairingURL(
            "justremote://pair?token=tokS2&lan=http://192.168.1.50:19891&host=AirM5"
        ))
        defer {
            keychain.delete(account: host.id.uuidString)
            keychain.deleteBiometricPassword(forHostID: host.id)
        }
        XCTAssertNil(host.macAddress)
        XCTAssertNil(host.tsURL)

        let helloJSON = """
        {
          "type": "hello",
          "protocolVersion": 1,
          "hostName": "AirM5",
          "lanUrl": "http://192.168.1.50:19891",
          "macAddress": "12:34:56:78:9A:BC",
          "tailscaleIP": "100.88.77.66",
          "tailscaleRelay": "direct",
          "tailscaleRelayRegion": "",
          "transport": "lan",
          "mockMode": false,
          "displays": [],
          "windows": [],
          "activeTarget": { "type": "display", "id": 1 },
          "qualityMode": "auto",
          "permissions": { "screenRecording": true, "accessibility": true }
        }
        """
        let decodedHello = try XCTUnwrap(ServerMessage.decode(from: helloJSON))
        guard case .hello(let helloMsg) = decodedHello else {
            return XCTFail("Expected .hello")
        }
        store.updateHostMetadata(id: host.id, from: helloMsg)
        let synced = try XCTUnwrap(store.savedHosts.first(where: { $0.id == host.id }))
        XCTAssertEqual(synced.macAddress, "12:34:56:78:9a:bc")
        XCTAssertEqual(synced.tsURL, "http://100.88.77.66:19891")

        // 3. Observe-Only gating allows system/stream actions & local pinch while blocking user remote actions
        XCTAssertTrue(RemoteClient.isActionAllowedInObserveOnly(.requestKeyframe))
        XCTAssertTrue(RemoteClient.isActionAllowedInObserveOnly(.setPiPMode))
        XCTAssertTrue(RemoteClient.isActionAllowedInObserveOnly(.setVirtualDisplay))
        XCTAssertTrue(RemoteClient.isActionAllowedInObserveOnly(.setPrivacyMode))
        XCTAssertFalse(RemoteClient.isActionAllowedInObserveOnly(.missionControl))
        XCTAssertFalse(RemoteClient.isActionAllowedInObserveOnly(.lockScreen))
        XCTAssertFalse(RemoteClient.isActionAllowedInObserveOnly(.showDesktop))

        let client = RemoteClient(hostStore: store, processArguments: [])
        client.isObserveOnly = true
        var pinchReceived = false
        var cursorUpdated = false
        client.onCanvasPinch = { _, _ in pinchReceived = true }
        client.onCursorUpdate = { _ in cursorUpdated = true }
        client.dispatchGestureAction(.canvasPinch(scaleDelta: 1.2, center: CGPoint(x: 100, y: 100)))
        client.dispatchGestureAction(.mouseMove(nx: 0.3, ny: 0.4))
        XCTAssertTrue(pinchReceived)
        XCTAssertFalse(cursorUpdated)
        client.disconnect()
        XCTAssertFalse(client.isObserveOnly)

        // 4. Stage-2 wire contracts: frameType = 6 (clipboardImage), typePassword, clipboardImageSet, fileDrop*
        let pngData = try makeSolidPNG(width: 8, height: 8)
        let clipImgHeader = BinaryFrameHeader(
            frameType: .clipboardImage,
            encoding: .png,
            flags: 0,
            frameId: 9,
            displayW: 8,
            displayH: 8,
            tileX: 0,
            tileY: 0,
            tileW: 0,
            tileH: 0,
            timestampMs: 999
        )
        let parsedClipImg = try XCTUnwrap(BinaryFrameParser.parse(
            BinaryFrameParser.encode(header: clipImgHeader, payload: pngData)
        ))
        XCTAssertEqual(parsedClipImg.header.frameType, .clipboardImage)
        XCTAssertEqual(parsedClipImg.payload, pngData)

        let pwJSON = try XCTUnwrap(ClientMessageEncoder.encodeJSON(
            ClientMessageEncoder.TypePasswordMessage(password: "p@ss", submit: true)
        ))
        let pwDict = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(pwJSON.utf8)) as? [String: Any])
        XCTAssertEqual(pwDict["type"] as? String, "typePassword")
        XCTAssertEqual(pwDict["password"] as? String, "p@ss")
        XCTAssertEqual(pwDict["submit"] as? Bool, true)

        let imgSetJSON = try XCTUnwrap(ClientMessageEncoder.encodeJSON(
            ClientMessageEncoder.ClipboardImageSetMessage(dataBase64: "iVBORw==", paste: true)
        ))
        let imgDict = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(imgSetJSON.utf8)) as? [String: Any])
        XCTAssertEqual(imgDict["type"] as? String, "clipboardImageSet")
        XCTAssertEqual(imgDict["paste"] as? Bool, true)

        let startJSON = try XCTUnwrap(ClientMessageEncoder.encodeJSON(
            ClientMessageEncoder.FileDropStartMessage(id: "tx-1", fileName: "spec.pdf", totalBytes: 1024)
        ))
        let startDict = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(startJSON.utf8)) as? [String: Any])
        XCTAssertEqual(startDict["type"] as? String, "fileDropStart")
        XCTAssertEqual(startDict["fileName"] as? String, "spec.pdf")

        let dropResJSON = #"{"type":"fileDropResult","id":"tx-1","ok":true,"savedName":"spec.pdf","message":""}"#
        let decodedDropRes = try XCTUnwrap(ServerMessage.decode(from: dropResJSON))
        guard case .fileDropResult(let dropRes) = decodedDropRes else {
            return XCTFail("Expected .fileDropResult")
        }
        XCTAssertTrue(dropRes.ok)
        XCTAssertEqual(dropRes.savedName, "spec.pdf")

        // 5. Dynamic Touch ID vs Face ID vs Passcode biometric branding
        XCTAssertEqual(BiometricKind.touchID.systemImage, "touchid")
        XCTAssertEqual(BiometricKind.touchID.unlockTitle(in: .zhHans), "触控 ID 解锁 Mac")
        XCTAssertEqual(BiometricKind.touchID.unlockTitle(in: .en), "Touch ID Mac Unlock")
        XCTAssertEqual(BiometricKind.faceID.systemImage, "faceid")
        XCTAssertEqual(BiometricKind.faceID.unlockTitle(in: .zhHans), "面容 ID 解锁 Mac")
        XCTAssertEqual(BiometricKind.faceID.unlockTitle(in: .en), "Face ID Mac Unlock")
        XCTAssertEqual(BiometricKind.passcode.systemImage, "lock.shield")
        XCTAssertEqual(BiometricKind.passcode.unlockTitle(in: .zhHans), "快捷解锁 Mac")
        XCTAssertEqual(BiometricKind.passcode.unlockTitle(in: .en), "Quick Mac Unlock")
    }

    // MARK: - 5. MacGestureEngine 1/2/3/4-Finger Gesture Recognition

    func testSingleFingerTapDoubleTapAndDoubleTapHoldDrag() {
        let engine = MacGestureEngine()
        engine.surfaceSize = CGSize(width: 400, height: 300)
        engine.cursor = CGPoint(x: 0.5, y: 0.5)

        // Tap 1 -> clickCount: 1
        _ = engine.touchesBegan([TouchSample(id: 1, location: CGPoint(x: 100, y: 100), timestamp: 1.00)])
        let tap1 = engine.touchesEnded([TouchSample(id: 1, location: CGPoint(x: 101, y: 101), timestamp: 1.08)])
        XCTAssertTrue(tap1.contains(.click(nx: 0.5, ny: 0.5, button: .left, clickCount: 1)))

        // Fast Tap 2 -> native double-click (clickCount: 2)
        _ = engine.touchesBegan([TouchSample(id: 2, location: CGPoint(x: 102, y: 101), timestamp: 1.20)])
        let tap2 = engine.touchesEnded([TouchSample(id: 2, location: CGPoint(x: 102, y: 102), timestamp: 1.26)])
        XCTAssertTrue(tap2.contains(.click(nx: 0.5, ny: 0.5, button: .left, clickCount: 2)))

        // Double-tap-and-hold drag
        _ = engine.touchesBegan([TouchSample(id: 3, location: CGPoint(x: 102, y: 102), timestamp: 1.40)])
        let moveDrag = engine.touchesMoved([TouchSample(id: 3, location: CGPoint(x: 140, y: 120), timestamp: 1.46)])
        XCTAssertTrue(moveDrag.contains { if case .mouseDown(_, _, .left) = $0 { return true }; return false })
        XCTAssertTrue(moveDrag.contains { if case .mouseMove = $0 { return true }; return false })
        XCTAssertTrue(engine.isDragging)

        let endDrag = engine.touchesEnded([TouchSample(id: 3, location: CGPoint(x: 140, y: 120), timestamp: 1.50)])
        XCTAssertTrue(endDrag.contains { if case .mouseUp(_, _, .left) = $0 { return true }; return false })
        XCTAssertFalse(engine.isDragging)
    }

    func testTwoFingerRightClickScrollAndInertiaMomentum() {
        let engine = MacGestureEngine()
        engine.naturalScroll = true

        // 2-finger tap -> rightClick
        _ = engine.touchesBegan([
            TouchSample(id: 1, location: CGPoint(x: 100, y: 100), timestamp: 1.0),
            TouchSample(id: 2, location: CGPoint(x: 150, y: 100), timestamp: 1.0)
        ])
        let rightTap = engine.touchesEnded([
            TouchSample(id: 1, location: CGPoint(x: 101, y: 101), timestamp: 1.09),
            TouchSample(id: 2, location: CGPoint(x: 151, y: 101), timestamp: 1.09)
        ])
        XCTAssertTrue(rightTap.contains(.rightClick(nx: 0.5, ny: 0.5)))

        // 2-finger smooth scroll with Apple phases + momentum
        _ = engine.touchesBegan([
            TouchSample(id: 10, location: CGPoint(x: 100, y: 200), timestamp: 2.00),
            TouchSample(id: 11, location: CGPoint(x: 150, y: 200), timestamp: 2.00)
        ])
        let began = engine.touchesMoved([
            TouchSample(id: 10, location: CGPoint(x: 100, y: 170), timestamp: 2.02),
            TouchSample(id: 11, location: CGPoint(x: 150, y: 170), timestamp: 2.02)
        ])
        XCTAssertTrue(began.contains {
            if case .scroll(_, _, _, let dy, .began, .none) = $0 { return dy < 0 }
            return false
        })

        let changed = engine.touchesMoved([
            TouchSample(id: 10, location: CGPoint(x: 100, y: 120), timestamp: 2.04),
            TouchSample(id: 11, location: CGPoint(x: 150, y: 120), timestamp: 2.04)
        ])
        XCTAssertTrue(changed.contains {
            if case .scroll(_, _, _, let dy, .changed, .none) = $0 { return dy < 0 }
            return false
        })

        let ended = engine.touchesEnded([
            TouchSample(id: 10, location: CGPoint(x: 100, y: 120), timestamp: 2.05),
            TouchSample(id: 11, location: CGPoint(x: 150, y: 120), timestamp: 2.05)
        ])
        XCTAssertTrue(ended.contains {
            if case .scroll(_, _, _, _, .ended, .none) = $0 { return true }
            return false
        })
        XCTAssertTrue(engine.isMomentumActive)

        let m1 = engine.tickMomentum(dt: 1.0 / 60.0)
        XCTAssertTrue(m1.contains {
            if case .scroll(_, _, _, _, .none, .begin) = $0 { return true }
            return false
        })
        let m2 = engine.tickMomentum(dt: 1.0 / 60.0)
        XCTAssertTrue(m2.contains {
            if case .scroll(_, _, _, _, .none, .continue) = $0 { return true }
            return false
        })

        // Asymmetric (thumb-anchored) 2-finger pinch IN must enter pinch cleanly without trapping in scroll
        _ = engine.touchesBegan([
            TouchSample(id: 20, location: CGPoint(x: 100, y: 200), timestamp: 3.00),
            TouchSample(id: 21, location: CGPoint(x: 220, y: 200), timestamp: 3.00)
        ])
        let pinchIn = engine.touchesMoved([
            TouchSample(id: 20, location: CGPoint(x: 100, y: 200), timestamp: 3.03),
            TouchSample(id: 21, location: CGPoint(x: 195, y: 200), timestamp: 3.03)
        ])
        XCTAssertTrue(pinchIn.contains {
            if case .canvasPinch(let scaleDelta, _) = $0 { return scaleDelta < 1.0 }
            return false
        })
        let pinchOut = engine.touchesMoved([
            TouchSample(id: 20, location: CGPoint(x: 100, y: 200), timestamp: 3.06),
            TouchSample(id: 21, location: CGPoint(x: 245, y: 200), timestamp: 3.06)
        ])
        XCTAssertTrue(pinchOut.contains {
            if case .canvasPinch(let scaleDelta, _) = $0 { return scaleDelta > 1.0 }
            return false
        })
        _ = engine.touchesEnded([
            TouchSample(id: 20, location: CGPoint(x: 100, y: 200), timestamp: 3.09),
            TouchSample(id: 21, location: CGPoint(x: 245, y: 200), timestamp: 3.09)
        ])
    }

    func testThreeFingerDragAndFastMacSwipes() {
        let engine = MacGestureEngine()
        engine.threeFingerDragEnabled = true
        engine.naturalScroll = true

        // Steady controlled 3-finger glide -> Three-Finger Drag (mouseDown -> mouseMove -> mouseUp)
        _ = engine.touchesBegan([
            TouchSample(id: 1, location: CGPoint(x: 100, y: 150), timestamp: 1.00),
            TouchSample(id: 2, location: CGPoint(x: 140, y: 150), timestamp: 1.00),
            TouchSample(id: 3, location: CGPoint(x: 180, y: 150), timestamp: 1.00)
        ])
        let dragStart = engine.touchesMoved([
            TouchSample(id: 1, location: CGPoint(x: 118, y: 152), timestamp: 1.12),
            TouchSample(id: 2, location: CGPoint(x: 158, y: 152), timestamp: 1.12),
            TouchSample(id: 3, location: CGPoint(x: 198, y: 152), timestamp: 1.12)
        ])
        XCTAssertTrue(dragStart.contains { if case .mouseDown(_, _, .left) = $0 { return true }; return false })
        XCTAssertTrue(dragStart.contains { if case .mouseMove = $0 { return true }; return false })
        let dragEnd = engine.touchesEnded([
            TouchSample(id: 1, location: CGPoint(x: 118, y: 152), timestamp: 1.20),
            TouchSample(id: 2, location: CGPoint(x: 158, y: 152), timestamp: 1.20),
            TouchSample(id: 3, location: CGPoint(x: 198, y: 152), timestamp: 1.20)
        ])
        XCTAssertTrue(dragEnd.contains { if case .mouseUp(_, _, .left) = $0 { return true }; return false })

        // Fast 3-finger flick UP -> missionControl
        _ = engine.touchesBegan([
            TouchSample(id: 4, location: CGPoint(x: 100, y: 200), timestamp: 2.00),
            TouchSample(id: 5, location: CGPoint(x: 140, y: 200), timestamp: 2.00),
            TouchSample(id: 6, location: CGPoint(x: 180, y: 200), timestamp: 2.00)
        ])
        let flickUp = engine.touchesMoved([
            TouchSample(id: 4, location: CGPoint(x: 100, y: 130), timestamp: 2.06),
            TouchSample(id: 5, location: CGPoint(x: 140, y: 130), timestamp: 2.06),
            TouchSample(id: 6, location: CGPoint(x: 180, y: 130), timestamp: 2.06)
        ])
        XCTAssertTrue(flickUp.contains(.hostAction(.missionControl)))
        _ = engine.touchesEnded([
            TouchSample(id: 4, location: CGPoint(x: 100, y: 130), timestamp: 2.08),
            TouchSample(id: 5, location: CGPoint(x: 140, y: 130), timestamp: 2.08),
            TouchSample(id: 6, location: CGPoint(x: 180, y: 130), timestamp: 2.08)
        ])

        // Fast 3-finger flick DOWN -> appExpose
        _ = engine.touchesBegan([
            TouchSample(id: 7, location: CGPoint(x: 100, y: 100), timestamp: 3.00),
            TouchSample(id: 8, location: CGPoint(x: 140, y: 100), timestamp: 3.00),
            TouchSample(id: 9, location: CGPoint(x: 180, y: 100), timestamp: 3.00)
        ])
        let flickDown = engine.touchesMoved([
            TouchSample(id: 7, location: CGPoint(x: 100, y: 170), timestamp: 3.06),
            TouchSample(id: 8, location: CGPoint(x: 140, y: 170), timestamp: 3.06),
            TouchSample(id: 9, location: CGPoint(x: 180, y: 170), timestamp: 3.06)
        ])
        XCTAssertTrue(flickDown.contains(.hostAction(.appExpose)))
        _ = engine.touchesEnded([
            TouchSample(id: 7, location: CGPoint(x: 100, y: 170), timestamp: 3.08),
            TouchSample(id: 8, location: CGPoint(x: 140, y: 170), timestamp: 3.08),
            TouchSample(id: 9, location: CGPoint(x: 180, y: 170), timestamp: 3.08)
        ])

        // Fast 3-finger flick LEFT (naturalScroll ON) -> spaceRight; flick RIGHT -> spaceLeft
        _ = engine.touchesBegan([
            TouchSample(id: 10, location: CGPoint(x: 200, y: 150), timestamp: 4.00),
            TouchSample(id: 11, location: CGPoint(x: 230, y: 150), timestamp: 4.00),
            TouchSample(id: 12, location: CGPoint(x: 260, y: 150), timestamp: 4.00)
        ])
        let flickLeft = engine.touchesMoved([
            TouchSample(id: 10, location: CGPoint(x: 130, y: 150), timestamp: 4.06),
            TouchSample(id: 11, location: CGPoint(x: 160, y: 150), timestamp: 4.06),
            TouchSample(id: 12, location: CGPoint(x: 190, y: 150), timestamp: 4.06)
        ])
        XCTAssertTrue(flickLeft.contains(.hostAction(.spaceRight)))
        _ = engine.touchesEnded([
            TouchSample(id: 10, location: CGPoint(x: 130, y: 150), timestamp: 4.08),
            TouchSample(id: 11, location: CGPoint(x: 160, y: 150), timestamp: 4.08),
            TouchSample(id: 12, location: CGPoint(x: 190, y: 150), timestamp: 4.08)
        ])

        _ = engine.touchesBegan([
            TouchSample(id: 13, location: CGPoint(x: 100, y: 150), timestamp: 5.00),
            TouchSample(id: 14, location: CGPoint(x: 130, y: 150), timestamp: 5.00),
            TouchSample(id: 15, location: CGPoint(x: 160, y: 150), timestamp: 5.00)
        ])
        let flickRight = engine.touchesMoved([
            TouchSample(id: 13, location: CGPoint(x: 175, y: 150), timestamp: 5.06),
            TouchSample(id: 14, location: CGPoint(x: 205, y: 150), timestamp: 5.06),
            TouchSample(id: 15, location: CGPoint(x: 235, y: 150), timestamp: 5.06)
        ])
        XCTAssertTrue(flickRight.contains(.hostAction(.spaceLeft)))
        _ = engine.touchesEnded([
            TouchSample(id: 13, location: CGPoint(x: 175, y: 150), timestamp: 5.08),
            TouchSample(id: 14, location: CGPoint(x: 205, y: 150), timestamp: 5.08),
            TouchSample(id: 15, location: CGPoint(x: 235, y: 150), timestamp: 5.08)
        ])
    }

    func testThreeFingerTapTogglesKeyboardWithoutAffectingSwipeOrDrag() {
        let engine = MacGestureEngine()
        engine.threeFingerDragEnabled = true

        // 1. Simultaneous clean 3-finger stationary tap -> .toggleKeyboard
        _ = engine.touchesBegan([
            TouchSample(id: 1, location: CGPoint(x: 100, y: 200), timestamp: 1.00),
            TouchSample(id: 2, location: CGPoint(x: 150, y: 200), timestamp: 1.00),
            TouchSample(id: 3, location: CGPoint(x: 200, y: 200), timestamp: 1.00)
        ])
        let tapActions = engine.touchesEnded([
            TouchSample(id: 1, location: CGPoint(x: 103, y: 202), timestamp: 1.09),
            TouchSample(id: 2, location: CGPoint(x: 152, y: 201), timestamp: 1.09),
            TouchSample(id: 3, location: CGPoint(x: 201, y: 199), timestamp: 1.09)
        ])
        XCTAssertTrue(tapActions.contains(.toggleKeyboard))
        XCTAssertFalse(tapActions.contains { if case .hostAction = $0 { return true }; return false })

        // 2. Real-world staggered 3-finger landing & lift -> still cleanly emits .toggleKeyboard
        _ = engine.touchesBegan([TouchSample(id: 10, location: CGPoint(x: 90, y: 180), timestamp: 2.00)])
        _ = engine.touchesBegan([TouchSample(id: 11, location: CGPoint(x: 150, y: 180), timestamp: 2.01)])
        _ = engine.touchesBegan([TouchSample(id: 12, location: CGPoint(x: 210, y: 180), timestamp: 2.02)])
        XCTAssertTrue(engine.touchesEnded([TouchSample(id: 10, location: CGPoint(x: 92, y: 181), timestamp: 2.10)]).isEmpty)
        XCTAssertTrue(engine.touchesEnded([TouchSample(id: 11, location: CGPoint(x: 151, y: 182), timestamp: 2.11)]).isEmpty)
        let staggeredTap = engine.touchesEnded([TouchSample(id: 12, location: CGPoint(x: 212, y: 181), timestamp: 2.12)])
        XCTAssertTrue(staggeredTap.contains(.toggleKeyboard))

        // 3. Fast 3-finger swipe up STILL emits .hostAction(.missionControl) and NEVER .toggleKeyboard
        _ = engine.touchesBegan([
            TouchSample(id: 20, location: CGPoint(x: 100, y: 220), timestamp: 3.00),
            TouchSample(id: 21, location: CGPoint(x: 150, y: 220), timestamp: 3.00),
            TouchSample(id: 22, location: CGPoint(x: 200, y: 220), timestamp: 3.00)
        ])
        let swipeUp = engine.touchesMoved([
            TouchSample(id: 20, location: CGPoint(x: 100, y: 140), timestamp: 3.06),
            TouchSample(id: 21, location: CGPoint(x: 150, y: 140), timestamp: 3.06),
            TouchSample(id: 22, location: CGPoint(x: 200, y: 140), timestamp: 3.06)
        ])
        let swipeEnd = engine.touchesEnded([
            TouchSample(id: 20, location: CGPoint(x: 100, y: 140), timestamp: 3.09),
            TouchSample(id: 21, location: CGPoint(x: 150, y: 140), timestamp: 3.09),
            TouchSample(id: 22, location: CGPoint(x: 200, y: 140), timestamp: 3.09)
        ])
        XCTAssertTrue(swipeUp.contains(.hostAction(.missionControl)))
        XCTAssertFalse(swipeUp.contains(.toggleKeyboard))
        XCTAssertFalse(swipeEnd.contains(.toggleKeyboard))
    }

    func testFourFingerGrabLaunchpadAndSpreadShowDesktop() {
        let engine = MacGestureEngine()

        // 4-finger pinch/grab inward -> launchpad
        _ = engine.touchesBegan([
            TouchSample(id: 1, location: CGPoint(x: 100, y: 100), timestamp: 1.00),
            TouchSample(id: 2, location: CGPoint(x: 260, y: 100), timestamp: 1.00),
            TouchSample(id: 3, location: CGPoint(x: 100, y: 260), timestamp: 1.00),
            TouchSample(id: 4, location: CGPoint(x: 260, y: 260), timestamp: 1.00)
        ])
        let pinchIn = engine.touchesMoved([
            TouchSample(id: 1, location: CGPoint(x: 155, y: 155), timestamp: 1.08),
            TouchSample(id: 2, location: CGPoint(x: 205, y: 155), timestamp: 1.08),
            TouchSample(id: 3, location: CGPoint(x: 155, y: 205), timestamp: 1.08),
            TouchSample(id: 4, location: CGPoint(x: 205, y: 205), timestamp: 1.08)
        ])
        XCTAssertTrue(pinchIn.contains(.hostAction(.launchpad)))
        _ = engine.touchesEnded([
            TouchSample(id: 1, location: CGPoint(x: 155, y: 155), timestamp: 1.12),
            TouchSample(id: 2, location: CGPoint(x: 205, y: 155), timestamp: 1.12),
            TouchSample(id: 3, location: CGPoint(x: 155, y: 205), timestamp: 1.12),
            TouchSample(id: 4, location: CGPoint(x: 205, y: 205), timestamp: 1.12)
        ])

        // 4-finger spread outward -> showDesktop
        _ = engine.touchesBegan([
            TouchSample(id: 5, location: CGPoint(x: 160, y: 160), timestamp: 2.00),
            TouchSample(id: 6, location: CGPoint(x: 200, y: 160), timestamp: 2.00),
            TouchSample(id: 7, location: CGPoint(x: 160, y: 200), timestamp: 2.00),
            TouchSample(id: 8, location: CGPoint(x: 200, y: 200), timestamp: 2.00)
        ])
        let spreadOut = engine.touchesMoved([
            TouchSample(id: 5, location: CGPoint(x: 100, y: 100), timestamp: 2.08),
            TouchSample(id: 6, location: CGPoint(x: 260, y: 100), timestamp: 2.08),
            TouchSample(id: 7, location: CGPoint(x: 100, y: 260), timestamp: 2.08),
            TouchSample(id: 8, location: CGPoint(x: 260, y: 260), timestamp: 2.08)
        ])
        XCTAssertTrue(spreadOut.contains(.hostAction(.showDesktop)))
    }

    func testUnifiedHoldDragAndScrollBrakeWithZeroDelayRightClick() {
        let engine = MacGestureEngine()
        engine.surfaceSize = CGSize(width: 400, height: 240)
        engine.syncRemoteCursor(nx: 0.4, ny: 0.5)

        // 1. Hold finger 1 -> beginHoldDrag -> slide finger 2 -> lift finger 2 (drag stays alive) -> lift finger 1 (releases!)
        _ = engine.touchesBegan([TouchSample(id: 1, location: CGPoint(x: 100, y: 120), timestamp: 1.0)])
        let downActions = engine.beginHoldDrag()
        XCTAssertTrue(downActions.contains(where: {
            if case .mouseDown(_, _, .left) = $0 { return true }
            return false
        }))
        XCTAssertTrue(engine.isDragging)

        _ = engine.touchesBegan([TouchSample(id: 2, location: CGPoint(x: 200, y: 120), timestamp: 1.3)])
        let moveActions = engine.touchesMoved([TouchSample(id: 2, location: CGPoint(x: 240, y: 120), timestamp: 1.35)])
        XCTAssertTrue(moveActions.contains(where: {
            if case .mouseMove(let nx, _) = $0 { return nx > 0.4 }
            return false
        }))

        // Lifting second finger keeps anchor drag active so user can reposition and keep selecting
        let liftSecond = engine.touchesEnded([TouchSample(id: 2, location: CGPoint(x: 240, y: 120), timestamp: 1.4)])
        XCTAssertTrue(liftSecond.isEmpty)
        XCTAssertTrue(engine.isDragging)

        // Lifting anchor finger immediately sends left mouseUp
        let liftAnchor = engine.touchesEnded([TouchSample(id: 1, location: CGPoint(x: 100, y: 120), timestamp: 1.5)])
        XCTAssertTrue(liftAnchor.contains(where: {
            if case .mouseUp(_, _, .left) = $0 { return true }
            return false
        }))
        XCTAssertFalse(engine.isDragging)

        // 2. Two-finger tap fires 0ms instant right click (no 280ms smart-zoom delay!)
        _ = engine.touchesBegan([
            TouchSample(id: 10, location: CGPoint(x: 120, y: 100), timestamp: 2.0),
            TouchSample(id: 11, location: CGPoint(x: 160, y: 100), timestamp: 2.0)
        ])
        let rightTap = engine.touchesEnded([
            TouchSample(id: 10, location: CGPoint(x: 121, y: 100), timestamp: 2.08),
            TouchSample(id: 11, location: CGPoint(x: 161, y: 100), timestamp: 2.08)
        ])
        XCTAssertTrue(rightTap.contains(where: {
            if case .rightClick = $0 { return true }
            return false
        }))

        // 3. Pausing fingers >100ms before lifting brakes scroll inertia cleanly
        _ = engine.touchesBegan([
            TouchSample(id: 20, location: CGPoint(x: 100, y: 100), timestamp: 3.0),
            TouchSample(id: 21, location: CGPoint(x: 140, y: 100), timestamp: 3.0)
        ])
        _ = engine.touchesMoved([
            TouchSample(id: 20, location: CGPoint(x: 100, y: 160), timestamp: 3.05),
            TouchSample(id: 21, location: CGPoint(x: 140, y: 160), timestamp: 3.05)
        ])
        _ = engine.touchesEnded([
            TouchSample(id: 20, location: CGPoint(x: 100, y: 160), timestamp: 3.25),
            TouchSample(id: 21, location: CGPoint(x: 140, y: 160), timestamp: 3.25)
        ])
        XCTAssertFalse(engine.isMomentumActive)
    }

    @MainActor
    func testScreenLockStateAndHelloScreenLockedDecoding() throws {
        // 1. HelloMessage decodes `screenLocked: true` cleanly (and remains backward-compatible when omitted)
        let helloLockedJSON = """
        {
          "type": "hello",
          "protocolVersion": 1,
          "hostName": "Studio-Mac",
          "tailscaleRelay": "direct",
          "tailscaleRelayRegion": "",
          "transport": "lan",
          "mockMode": false,
          "displays": [{"id": 1, "name": "Main", "width": 1920, "height": 1080, "logicalWidth": 960, "logicalHeight": 540, "scale": 2, "isMain": true, "originX": 0, "originY": 0}],
          "windows": [],
          "activeTarget": {"type": "display", "id": 1},
          "qualityMode": "auto",
          "permissions": {"screenRecording": true, "accessibility": true},
          "screenLocked": true
        }
        """
        let decodedHello = try XCTUnwrap(ServerMessage.decode(from: helloLockedJSON))
        guard case .hello(let helloMsg) = decodedHello else {
            return XCTFail("Expected .hello")
        }
        XCTAssertEqual(helloMsg.screenLocked, true)

        // 2. Real-time S2C `screenLockState` messages decode both locked=true and locked=false
        let lockedMsg = try XCTUnwrap(ServerMessage.decode(from: #"{"type":"screenLockState","locked":true}"#))
        XCTAssertEqual(lockedMsg, .screenLockState(ScreenLockStateMessage(locked: true)))

        let unlockedMsg = try XCTUnwrap(ServerMessage.decode(from: #"{"type":"screenLockState","locked":false}"#))
        XCTAssertEqual(unlockedMsg, .screenLockState(ScreenLockStateMessage(locked: false)))

        // 3. RemoteClient reflects lock/unlock transitions cleanly without requiring active socket
        let suiteName = "com.sunwujie.justremote.tests.lockstate.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = HostStore(userDefaults: defaults, keychain: KeychainStore(service: suiteName), storageKeyPrefix: "lock")
        let client = RemoteClient(hostStore: store, processArguments: [])
        XCTAssertFalse(client.isMacScreenLocked)

        client.applyScreenLockState(locked: true, isFreshConnect: true)
        XCTAssertTrue(client.isMacScreenLocked)

        client.applyScreenLockState(locked: false)
        XCTAssertFalse(client.isMacScreenLocked)
    }

    @MainActor
    func testMacToPhoneFileOfferDecodingSanitizationAndChunkAssembly() async throws {
        // 1. Decode S2C clipboardFileOffer, fileFetchChunk, fileFetchResult
        let offerJSON = #"{"type":"clipboardFileOffer","id":"offer-42","fileName":"report.pdf","totalBytes":11,"ts":1700000000}"#
        let decodedOffer = try XCTUnwrap(ServerMessage.decode(from: offerJSON))
        guard case .clipboardFileOffer(let offer) = decodedOffer else {
            XCTFail("Expected .clipboardFileOffer")
            return
        }
        XCTAssertEqual(offer.id, "offer-42")
        XCTAssertEqual(offer.fileName, "report.pdf")
        XCTAssertEqual(offer.totalBytes, 11)

        // 2. Filename sanitization strips path traversal & dangerous separators
        XCTAssertEqual(RemoteClient.sanitizeIncomingFileName("../../etc/passwd"), "passwd")
        XCTAssertEqual(RemoteClient.sanitizeIncomingFileName(".."), "JustRemoteFile")
        XCTAssertEqual(RemoteClient.sanitizeIncomingFileName("   "), "JustRemoteFile")
        XCTAssertEqual(RemoteClient.sanitizeIncomingFileName("Desktop/我的报告.pdf"), "我的报告.pdf")

        // 3. Multi-chunk assembly with valid SHA-256 writes exact bytes and cleans up on dismissal
        let suiteName = "com.sunwujie.justremote.tests.filefetch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = HostStore(userDefaults: defaults, keychain: KeychainStore(service: suiteName), storageKeyPrefix: "ff")
        let client = RemoteClient(hostStore: store, processArguments: [])

        client.applyClipboardFileOffer(offer)
        XCTAssertEqual(client.pendingMacFileOffer?.id, "offer-42")

        client.beginIncomingFileTransfer(for: offer, sendRequest: false)
        XCTAssertNotNil(client.incomingFileProgress)

        let fullData = Data("Hello World".utf8)
        let validSHA256 = SHA256.hash(data: fullData).map { String(format: "%02x", $0) }.joined()
        let part1 = Data("Hello ".utf8).base64EncodedString()
        let part2 = Data("World".utf8).base64EncodedString()
        client.handleIncomingFileChunk(FileFetchChunkMessage(type: "fileFetchChunk", id: "offer-42", index: 0, totalChunks: 2, dataBase64: part1))
        client.handleIncomingFileChunk(FileFetchChunkMessage(type: "fileFetchChunk", id: "offer-42", index: 1, totalChunks: 2, dataBase64: part2))
        client.handleIncomingFileResult(FileFetchResultMessage(type: "fileFetchResult", id: "offer-42", ok: true, message: "", sha256: validSHA256))

        XCTAssertNil(client.incomingFileProgress)
        let savedURL = try XCTUnwrap(client.receivedMacFileURL)
        XCTAssertEqual(savedURL.lastPathComponent, "report.pdf")
        XCTAssertEqual(try Data(contentsOf: savedURL), fullData)

        client.clearReceivedMacFile()
        XCTAssertNil(client.receivedMacFileURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: savedURL.path))

        // 4. Regression: iPhone expects 11 bytes, receives only 6 bytes, server sends ok=true -> MUST reject & NEVER open Share Sheet
        let shortOffer = ClipboardFileOfferMessage(id: "offer-short", fileName: "short.pdf", totalBytes: 11)
        client.beginIncomingFileTransfer(for: shortOffer, sendRequest: false)
        client.handleIncomingFileChunk(FileFetchChunkMessage(type: "fileFetchChunk", id: "offer-short", index: 0, totalChunks: 2, dataBase64: part1))
        client.handleIncomingFileResult(FileFetchResultMessage(type: "fileFetchResult", id: "offer-short", ok: true, message: ""))
        XCTAssertNil(client.receivedMacFileURL, "Truncated 6/11-byte file must NEVER be offered to Share Sheet")
        XCTAssertNil(client.incomingFileProgress)

        // 5. Regression: SHA-256 mismatch rejects even when byte count & chunk count match
        let badHashOffer = ClipboardFileOfferMessage(id: "offer-badhash", fileName: "tampered.pdf", totalBytes: 11)
        client.beginIncomingFileTransfer(for: badHashOffer, sendRequest: false)
        client.handleIncomingFileChunk(FileFetchChunkMessage(type: "fileFetchChunk", id: "offer-badhash", index: 0, totalChunks: 2, dataBase64: part1))
        client.handleIncomingFileChunk(FileFetchChunkMessage(type: "fileFetchChunk", id: "offer-badhash", index: 1, totalChunks: 2, dataBase64: part2))
        client.handleIncomingFileResult(FileFetchResultMessage(type: "fileFetchResult", id: "offer-badhash", ok: true, message: "", sha256: "0000000000000000000000000000000000000000000000000000000000000000"))
        XCTAssertNil(client.receivedMacFileURL, "Corrupted SHA-256 file must NEVER be offered to Share Sheet")

        // 6. Regression: per-chunk inactivity timeout cleans up stalled transfer automatically
        client.incomingFileIdleTimeoutSeconds = 0.12
        let stallOffer = ClipboardFileOfferMessage(id: "offer-stall", fileName: "stall.pdf", totalBytes: 1024)
        client.beginIncomingFileTransfer(for: stallOffer, sendRequest: false)
        XCTAssertNotNil(client.incomingFileProgress)
        try? await Task.sleep(for: .milliseconds(260))
        XCTAssertNil(client.incomingFileProgress, "Stalled file fetch must auto-timeout and clear progress spinner")
        XCTAssertNil(client.receivedMacFileURL)
    }

    // MARK: - Helpers

    private func makeSolidPNG(
        width: Int,
        height: Int,
        r: CGFloat = 0.1,
        g: CGFloat = 0.4,
        b: CGFloat = 0.9
    ) throws -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ))
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try XCTUnwrap(ctx.makeImage())

        let data = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }
}
