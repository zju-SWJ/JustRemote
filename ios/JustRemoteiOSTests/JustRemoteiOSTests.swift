import AVFoundation
import Compression
import CoreGraphics
import CoreMedia
import CryptoKit
import Foundation
import ImageIO
import Network
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
import os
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
        XCTAssertEqual(caps["hevc444"] as? Bool, false)
        XCTAssertEqual(caps["hevc42210"] as? Bool, false)
        XCTAssertEqual(caps["crispQoiLzfse"] as? Bool, true)
        XCTAssertEqual(caps["decoupledCursor"] as? Bool, true)
        XCTAssertEqual(caps["dirtyRects"] as? Bool, true)

        let customCapsJSON = try XCTUnwrap(ClientMessageEncoder.encodeJSON(
            ClientMessageEncoder.ClientHelloMessage(
                capabilities: ClientHelloCapabilitiesPayload(hevc: true, hevc444: true, hevc42210: true, crispQoiLzfse: true)
            )
        ))
        let customCapsDict = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(customCapsJSON.utf8)) as? [String: Any])
        let customCaps = try XCTUnwrap(customCapsDict["capabilities"] as? [String: Any])
        XCTAssertEqual(customCaps["hevc444"] as? Bool, true)
        XCTAssertEqual(customCaps["hevc42210"] as? Bool, true)
        XCTAssertEqual(customCaps["crispQoiLzfse"] as? Bool, true)

        // Verify AckMessage encodes pre-decode `recvTimeUs`
        let ackJSON = try XCTUnwrap(ClientMessageEncoder.encodeJSON(
            ClientMessageEncoder.AckMessage(frameId: 77, frameType: 3, receivedAt: 1_734_655_200_000, decodeMs: 1.2, recvTimeUs: 987_654_321)
        ))
        let ackDict = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(ackJSON.utf8)) as? [String: Any])
        XCTAssertEqual(ackDict["type"] as? String, "ack")
        XCTAssertEqual(ackDict["recvTimeUs"] as? UInt64, 987_654_321)

        // Verify ConnectionStatusView codec labels
        XCTAssertEqual(ConnectionStatusView.formattedCodecName("videotoolbox-hevc-444"), "HEVC 4:4:4")
        XCTAssertEqual(ConnectionStatusView.formattedCodecName("videotoolbox-hevc-422"), "HEVC 4:2:2")
        XCTAssertEqual(ConnectionStatusView.formattedCodecName("videotoolbox-hevc"), "HEVC")
        XCTAssertEqual(ConnectionStatusView.formattedCodecName("videotoolbox-h264"), "H.264")
        XCTAssertEqual(ConnectionStatusView.formattedCodecName(nil), "—")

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

    @MainActor
    func testCanvasOnlyRemovesFullyCoveredPatches() throws {
        let store = HostStore(storageKeyPrefix: UUID().uuidString)
        let client = RemoteClient(hostStore: store, processArguments: [])
        let canvas = RemoteCanvasViewController(client: client, zoomController: RemoteCanvasZoomController())
        canvas.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        canvas.view.layoutIfNeeded()
        canvas.beginAppearanceTransition(true, animated: false)
        canvas.endAppearanceTransition()
        defer {
            canvas.beginAppearanceTransition(false, animated: false)
            canvas.endAppearanceTransition()
        }

        let png = try makeSolidPNG(width: 8, height: 8)
        let image = try XCTUnwrap(UIImage(data: png)?.cgImage)
        let append = try XCTUnwrap(client.onCrispPatch)
        func countPatches(_ layer: CALayer) -> Int {
            if layer.contents as AnyObject? === image {
                XCTAssertEqual(layer.magnificationFilter, .linear)
                return 1
            }
            return (layer.sublayers ?? []).reduce(0) { $0 + countPatches($1) }
        }
        let caret = CGRect(x: 0, y: 0, width: 0.25, height: 0.25)
        for id in 1...60 {
            append(CrispPatch(image: image, normalizedRect: caret, frameId: UInt32(id)))
        }
        XCTAssertEqual(countPatches(canvas.view.layer), 1)
        append(CrispPatch(image: image, normalizedRect: caret.offsetBy(dx: 0.125, dy: 0), frameId: 61))
        append(CrispPatch(image: image, normalizedRect: caret.offsetBy(dx: 0.75, dy: 0), frameId: 62))
        XCTAssertEqual(countPatches(canvas.view.layer), 3)
        let covering = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        append(CrispPatch(image: image, normalizedRect: covering, frameId: 63))
        XCTAssertEqual(countPatches(canvas.view.layer), 2)
    }

    func testReconnectPreservesCrispPixelsButResetsTheirFrameOrder() throws {
        let image = try XCTUnwrap(UIImage(data: makeSolidPNG(width: 8, height: 8))?.cgImage)
        let viewport = CGRect(x: 0.5, y: 0.25, width: 0.5, height: 0.5)
        let previous = CrispTileOverlay(image: image, normalizedRect: viewport, frameId: 128)
        let placeholder = previous.reconnectPlaceholder
        XCTAssertTrue(placeholder.image === image)
        XCTAssertEqual(placeholder.normalizedRect, viewport)
        XCTAssertLessThan(placeholder.frameId, 1)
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
        let customItem = QuickDockItem.customShortcut(title: "⌘⇧P", key: "p", code: "KeyP", modifiers: ["cmd", "shift"])
        store.addCustomQuickItem(customItem)

        let reloaded = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "test")
        XCTAssertEqual(reloaded.savedHosts.count, 1)
        XCTAssertEqual(reloaded.savedHosts.first?.token, "tokA")
        XCTAssertEqual(reloaded.preferences.trackpadSensitivity, 1.8, accuracy: 0.001)
        XCTAssertFalse(reloaded.preferences.naturalScroll)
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

        // 1. Custom shortcuts persist in `customQuickItems: [QuickDockItem]`
        let store = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "intent")
        let customItem = QuickDockItem.customShortcut(title: "⌘B", key: "b", code: "KeyB", modifiers: ["cmd"])
        store.addCustomQuickItem(customItem)
        let reloadedStore = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "intent")
        XCTAssertEqual(reloadedStore.preferences.customQuickItems.count, 1)
        let persisted = try XCTUnwrap(reloadedStore.preferences.customQuickItems.first)
        XCTAssertEqual(persisted.title, "⌘B")
        if case .shortcut(let key, let code, let modifiers) = persisted.kind {
            XCTAssertEqual(key, "b")
            XCTAssertEqual(code, "KeyB")
            XCTAssertEqual(modifiers, ["cmd"])
        } else {
            XCTFail("Expected .shortcut for persisted custom shortcut")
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
        XCTAssertTrue(tcpOpts.disableAckStretching)
        XCTAssertTrue(tcpOpts.enableKeepalive)
        XCTAssertTrue(wsParams.defaultProtocolStack.applicationProtocols.first is NWProtocolWebSocket.Options)

        let pairingToken = "super-secret-pairing-token-v13"
        let serverHandshake = E2EESession.ServerHandshake()

        let clientStart = try E2EESession.beginClientHandshake(
            challenge: serverHandshake.challengeMessage,
            pairingToken: pairingToken
        )

        let (serverSession, authOk) = try serverHandshake.complete(
            response: clientStart.responseMessage,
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

    func testConcurrentControlAndFrameAcknowledgmentsPreserveWireOrder() throws {
        let handshake = E2EESession.ServerHandshake()
        let client = try E2EESession.beginClientHandshake(challenge: handshake.challengeMessage, pairingToken: "test")
        let (server, ok) = try handshake.complete(
            response: client.responseMessage,
            pairingToken: "test"
        )
        try client.session.verifyServerProof(ok.serverProof)

        let submitted = OSAllocatedUnfairLock(initialState: [Data]())
        let messages = [Data(repeating: 1, count: 65536), Data(repeating: 2, count: 64)]
        DispatchQueue.concurrentPerform(iterations: 2) { sender in
            for _ in 0..<128 {
                do {
                    try client.session.send(opcode: .jsonText, plaintext: messages[sender]) { envelope in
                        submitted.withLock { $0.append(envelope) }
                    }
                } catch {
                    XCTFail("Control send failed: \(error)")
                }
            }
        }
        let frames = submitted.withLock { $0 }
        XCTAssertEqual(frames.count, 256)
        for frame in frames {
            let decoded = try server.open(envelope: frame)
            XCTAssertEqual(decoded.opcode, .jsonText)
            XCTAssertTrue(messages.contains(decoded.plaintext))
        }
    }

    func testIntentionalDisconnectStopsRetriesWithoutInvalidatingPairing() {
        let ended = RemoteClient.socketCloseFailure(.protocolCode(.policyViolation), reason: "Disconnected by host")
        let replaced = RemoteClient.socketCloseFailure(.protocolCode(.policyViolation), reason: "Replaced by another device")
        XCTAssertFalse(ended.retry)
        XCTAssertFalse(replaced.retry)
        XCTAssertNotEqual(ended.message, replaced.message)
        XCTAssertTrue(RemoteClient.socketCloseFailure(.protocolCode(.normalClosure), reason: nil).retry)
        XCTAssertTrue(RemoteClient.socketCloseFailure(.protocolCode(.goingAway), reason: "Server stopped").retry)
    }

    func testSocketCloseDistinguishesExpiredCredentialsFromSessionFailures() {
        XCTAssertFalse(RemoteClient.socketCloseFailure(.privateCode(4001), reason: nil).retry)
        XCTAssertFalse(RemoteClient.socketCloseFailure(.privateCode(4029), reason: nil).retry)
        XCTAssertFalse(RemoteClient.socketCloseFailure(.privateCode(4001), reason: "Pairing token regenerated").retry)
        XCTAssertTrue(RemoteClient.socketCloseFailure(.privateCode(4008), reason: nil).retry)
        XCTAssertTrue(RemoteClient.socketCloseFailure(.protocolCode(.protocolError), reason: nil).retry)
    }

    func testE2EERejectsWrongTokenTamperAndReplay() throws {
        let serverHandshake = E2EESession.ServerHandshake()

        // Wrong pairing token fails handshake proof
        let badClient = try E2EESession.beginClientHandshake(
            challenge: serverHandshake.challengeMessage,
            pairingToken: "wrong-token"
        )
        XCTAssertThrowsError(try serverHandshake.complete(
            response: badClient.responseMessage,
            pairingToken: "real-token"
        )) { error in
            XCTAssertEqual(error as? E2EEError, .proofMismatch)
        }

        // Establish valid session to test tamper & replay defenses
        let goodClient = try E2EESession.beginClientHandshake(
            challenge: serverHandshake.challengeMessage,
            pairingToken: "real-token"
        )
        let (serverSession, authOk) = try serverHandshake.complete(
            response: goodClient.responseMessage,
            pairingToken: "real-token"
        )
        try goodClient.session.verifyServerProof(authOk.serverProof)

        let envelope1 = try goodClient.session.seal(opcode: .jsonText, plaintext: Data("{\"type\":\"ping\"}".utf8))

        // Tampered ciphertext byte must fail GCM auth without advancing replay counter
        var tamperedCipher = envelope1
        tamperedCipher[10] ^= 0xFF
        XCTAssertThrowsError(try serverSession.open(envelope: tamperedCipher)) { error in
            XCTAssertEqual(error as? E2EEError, .decryptionFailed)
        }

        // Tampered AAD innerOpcode byte must also fail GCM auth
        var tamperedAAD = envelope1
        tamperedAAD[0] = E2EEInnerOpcode.binaryFrame.rawValue
        XCTAssertThrowsError(try serverSession.open(envelope: tamperedAAD)) { error in
            XCTAssertEqual(error as? E2EEError, .decryptionFailed)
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

        // Tokens are stored strictly in Keychain and never written to UserDefaults
        let store = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "mig")
        let saved = try XCTUnwrap(store.importPairingURL(
            "justremote://pair?token=keychain-secret-99&lan=http://192.168.1.9:9876&host=KeychainMac"
        ))
        defer { keychain.delete(account: saved.id.uuidString) }
        XCTAssertEqual(keychain.load(account: saved.id.uuidString), "keychain-secret-99")
        let rawData = try XCTUnwrap(defaults.data(forKey: "mig.hosts"))
        let rawText = try XCTUnwrap(String(data: rawData, encoding: .utf8))
        XCTAssertFalse(rawText.contains("keychain-secret-99"))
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
        XCTAssertNil(decoder.createSampleBuffer(fromAnnexB: pAnnexB, encoding: .hevcAnnexB, isKeyframeHint: false))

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
        let deltaSample = try XCTUnwrap(decoder.createSampleBuffer(fromAnnexB: pAnnexB, encoding: .hevcAnnexB, isKeyframeHint: false))
        let deltaHEVCPTS = CMSampleBufferGetPresentationTimeStamp(deltaSample)
        XCTAssertGreaterThan(CMTimeCompare(deltaHEVCPTS, idrHEVCPTS), 0)
        let deltaAtts = try XCTUnwrap(CMSampleBufferGetSampleAttachmentsArray(deltaSample, createIfNecessary: false))
        let deltaDict = unsafeBitCast(CFArrayGetValueAtIndex(deltaAtts, 0), to: CFDictionary.self) as NSDictionary
        XCTAssertNil(deltaDict[kCMSampleAttachmentKey_DisplayImmediately as NSString])
        XCTAssertEqual(deltaDict[kCMSampleAttachmentKey_NotSync as NSString] as? Bool, true)
    }

    @MainActor
    func testManualDisconnectClearsStateWithoutEnteringFailed() throws {
        let (_, client, _, _) = try makeIsolatedClient(prefix: "disc")

        let host = SavedMacHost(hostName: "TestMac", lanURL: "http://127.0.0.1:1", token: "tok")
        client.connect(to: host)
        XCTAssertEqual(client.activeHost?.id, host.id)

        client.disconnect()
        // Late reachability notifications must not revive a session the user closed.
        client.handleNetworkPath(satisfied: false, interfaces: [])
        client.handleNetworkPath(satisfied: true, interfaces: [.wifi])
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

        // Verify live bilingual L10n & CapsuleActionID localization
        XCTAssertEqual(L10n.tr("断开连接", "Disconnect", language: .zhHans), "断开连接")
        XCTAssertEqual(L10n.tr("断开连接", "Disconnect", language: .en), "Disconnect")
        XCTAssertEqual(CapsuleActionID.missionControl.localizedTitle(in: .zhHans), "调度中心")
        XCTAssertEqual(CapsuleActionID.missionControl.localizedTitle(in: .en), "Mission Control")
        XCTAssertEqual(AppLanguage.system.displayName(in: .zhHans), "跟随系统")
        XCTAssertEqual(AppLanguage.system.displayName(in: .en), "System")
    }

    func testNativeKeyboardRouterStickyModifiersIMEAndPromptWireContract() throws {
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

        // Case 7: Regression — new Chinese sentence sharing opening char ("我") or common 2-char starter ("这个")
        // MUST bank previous sentence instead of overwriting it and sending only the last segment!
        var acc6 = VoiceTranscriptAccumulator()
        XCTAssertEqual(acc6.ingest(rawText: "我今天去买了一杯咖啡", firstSegmentTimestamp: 0, now: 300.0), "我今天去买了一杯咖啡")
        XCTAssertEqual(acc6.ingest(rawText: "我等会儿回来", firstSegmentTimestamp: 0, now: 301.2), "我今天去买了一杯咖啡 我等会儿回来")

        var acc7 = VoiceTranscriptAccumulator()
        XCTAssertEqual(acc7.ingest(rawText: "这个功能好像有问题", firstSegmentTimestamp: 0, now: 400.0), "这个功能好像有问题")
        XCTAssertEqual(acc7.ingest(rawText: "这个页面点不动", firstSegmentTimestamp: 0, now: 400.5), "这个功能好像有问题 这个页面点不动")

        // Case 8: Homophone correction where replaced char appears later in extended text stays in-place (LCS)
        var acc8 = VoiceTranscriptAccumulator()
        XCTAssertEqual(acc8.ingest(rawText: "清远控怎么用", firstSegmentTimestamp: 0, now: 500.0), "清远控怎么用")
        XCTAssertEqual(acc8.ingest(rawText: "轻远控怎么用清楚", firstSegmentTimestamp: 0, now: 500.2), "轻远控怎么用清楚")

        // Case 9: Sentence terminator + pause banks even when next sentence starts similarly
        var acc9 = VoiceTranscriptAccumulator()
        XCTAssertEqual(acc9.ingest(rawText: "好的。", firstSegmentTimestamp: 0, now: 600.0), "好的。")
        XCTAssertEqual(acc9.ingest(rawText: "好吧。", firstSegmentTimestamp: 0, now: 601.1), "好的。好吧。")

        // Case 10: Apple Speech `addsPunctuation` period->comma continuation after >= 0.8s pause stays in-place
        var acc10 = VoiceTranscriptAccumulator()
        XCTAssertEqual(acc10.ingest(rawText: "帮我把胶囊居中对齐。", firstSegmentTimestamp: 0, now: 700.0), "帮我把胶囊居中对齐。")
        XCTAssertEqual(acc10.ingest(rawText: "帮我把胶囊居中对齐，然后再测试一下", firstSegmentTimestamp: 0, now: 700.9), "帮我把胶囊居中对齐，然后再测试一下")

        // Case 11: Rapid 1-2 char initial homophone revisions (< 0.8s) stay in-place without duplicating
        var acc11 = VoiceTranscriptAccumulator()
        XCTAssertEqual(acc11.ingest(rawText: "青元", firstSegmentTimestamp: 0, now: 800.0), "青元")
        XCTAssertEqual(acc11.ingest(rawText: "轻远控", firstSegmentTimestamp: 0, now: 800.15), "轻远控")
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
    func testAppUpdatesWithAndWithoutIcons() throws {
        let json = #"{"type":"appsUpdate","apps":[{"id":14,"name":"Notes","icon":"AQI="},{"id":9,"name":"Safari"}]}"#
        guard case .appsUpdate(let update) = ServerMessage.decode(from: json) else {
            return XCTFail("Missing app list")
        }
        XCTAssertEqual(update.apps.map(\.id), [14, 9])
        XCTAssertEqual(update.apps.first?.icon, Data([1, 2]))
        XCTAssertNil(update.apps.last?.icon)
    }

    @MainActor
    func testCapsuleLayoutConfigInvariantsPersistenceAndShortcutPruning() throws {
        // 1. Default minimalist layout
        var layout = CapsuleLayoutConfig.defaultLayout
        XCTAssertEqual(layout.collapsedItems, [.keyboard, .connectionStatus])
        XCTAssertEqual(layout.expandedItems, [.voice, .paste, .audio, .windowFocusMode, .settings])
        XCTAssertEqual(layout.backgroundTransparency, 0)

        // 2. Promoting .settings to collapsed automatically removes it from expanded (zero duplicates!)
        XCTAssertTrue(layout.moveToCollapsed(.settings, at: 0))
        XCTAssertEqual(layout.collapsedItems, [.settings, .keyboard, .connectionStatus])
        XCTAssertEqual(layout.expandedItems, [.voice, .paste, .audio, .windowFocusMode])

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
        XCTAssertTrue(layout.hide(.keyboard))
        XCTAssertTrue(layout.hide(.connectionStatus))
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
        let settingsIdx = try XCTUnwrap(layout.expandedItems.firstIndex(of: .settings))
        layout.reorderExpanded(fromOffsets: IndexSet(integer: settingsIdx), toOffset: layout.expandedItems.count)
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
            cfg.backgroundTransparency = 0.65
            cfg.moveToCollapsed(.shortcut(custom.id))
            cfg.moveToExpanded(.showDesktop)
        }

        let reloaded = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "cap")
        XCTAssertEqual(reloaded.preferences.capsuleLayout.backgroundTransparency, 0.65)
        XCTAssertEqual(reloaded.preferences.capsuleLayout.collapsedItems, [.keyboard, .connectionStatus, .shortcut(custom.id)])
        XCTAssertTrue(reloaded.preferences.capsuleLayout.expandedItems.contains(.showDesktop))
        XCTAssertNotNil(reloaded.preferences.resolveCapsuleShortcut(id: "preset.esc"))
        XCTAssertEqual(reloaded.preferences.resolveCapsuleShortcut(id: custom.id)?.title, "⌘B")

        reloaded.removeCustomQuickItem(id: custom.id)
        XCTAssertFalse(reloaded.preferences.capsuleLayout.contains(.shortcut(custom.id)))

        reloaded.resetCapsuleLayout()
        XCTAssertEqual(reloaded.preferences.capsuleLayout, .defaultLayout)

        // 7b. `.launchpad` built-in capsule action metadata, persistence & Observe-Only gating
        XCTAssertTrue(CapsuleActionID.allBuiltIns.contains(.launchpad))
        XCTAssertFalse(CapsuleLayoutConfig.defaultLayout.contains(.launchpad))
        XCTAssertEqual(CapsuleActionID.launchpad.id, "launchpad")
        XCTAssertEqual(CapsuleActionID.launchpad.systemImage(), "square.grid.3x3")
        XCTAssertEqual(CapsuleActionID.launchpad.localizedTitle(in: .zhHans), "启动台")
        XCTAssertEqual(CapsuleActionID.launchpad.localizedTitle(in: .en), "Launchpad")
        XCTAssertFalse(RemoteClient.isActionAllowedInObserveOnly(.launchpad))

        var launchpadLayout = CapsuleLayoutConfig.defaultLayout
        launchpadLayout.moveToExpanded(.launchpad)
        let roundTrippedLaunchpad = try JSONDecoder().decode(
            CapsuleLayoutConfig.self,
            from: JSONEncoder().encode(launchpadLayout)
        )
        XCTAssertTrue(roundTrippedLaunchpad.expandedItems.contains(.launchpad))

        // 7c. CustomizeCapsuleView.addableItems hides items placed in EITHER collapsed or expanded layers
        let defaultShortcuts = UserPreferences().allCapsuleShortcuts
        let defaultAddable = CustomizeCapsuleView.addableItems(for: .defaultLayout, shortcuts: defaultShortcuts)
        for placed in CapsuleLayoutConfig.defaultLayout.collapsedItems + CapsuleLayoutConfig.defaultLayout.expandedItems {
            XCTAssertFalse(defaultAddable.contains(placed), "Already placed item \(placed) must not appear in Available")
        }
        XCTAssertTrue(defaultAddable.contains(.launchpad))

        var allPlaced = CapsuleLayoutConfig.defaultLayout
        for item in defaultAddable {
            allPlaced.moveToExpanded(item)
        }
        XCTAssertTrue(
            CustomizeCapsuleView.addableItems(for: allPlaced, shortcuts: defaultShortcuts).isEmpty,
            "Available list must be empty once every built-in and shortcut is placed"
        )

        // 7d. `.connectionStatus` live status dot metadata & health thresholds
        XCTAssertTrue(CapsuleActionID.allBuiltIns.contains(.connectionStatus))
        XCTAssertTrue(CapsuleLayoutConfig.defaultLayout.collapsedItems.contains(.connectionStatus))
        XCTAssertEqual(CapsuleActionID.connectionStatus.id, "connectionStatus")
        XCTAssertEqual(CapsuleActionID.connectionStatus.systemImage(), "circle.fill")
        XCTAssertEqual(CapsuleActionID.connectionStatus.localizedTitle(in: .zhHans), "连接状态")
        XCTAssertEqual(CapsuleActionID.connectionStatus.localizedTitle(in: .en), "Connection")
        XCTAssertEqual(UnifiedFloatingPill.connectionHealth(isConnected: true, rttMs: 12), .good)
        XCTAssertEqual(UnifiedFloatingPill.connectionHealth(isConnected: true, rttMs: 60), .good)
        XCTAssertEqual(UnifiedFloatingPill.connectionHealth(isConnected: true, rttMs: 18, isLowQualityLink: true), .fair)
        XCTAssertEqual(UnifiedFloatingPill.connectionHealth(isConnected: true, rttMs: 61), .fair)
        XCTAssertEqual(UnifiedFloatingPill.connectionHealth(isConnected: true, rttMs: 180), .fair)
        XCTAssertEqual(UnifiedFloatingPill.connectionHealth(isConnected: true, rttMs: 181, isLowQualityLink: true), .poor)
        XCTAssertEqual(UnifiedFloatingPill.connectionHealth(isConnected: true, rttMs: nil), .unknown)
        XCTAssertEqual(UnifiedFloatingPill.connectionHealth(isConnected: false, rttMs: 5), .poor)
        let compactActiveStats = StatsMessage(
            type: "stats", fps: 20, rttMs: 16, bitrateKbps: 500,
            lastFrameBytes: nil, lastCrispBytes: nil, droppedFrames: 0,
            transport: "lan", wireProtocol: "quic", tailscaleRelay: "direct",
            qualityMode: .auto, keepAwake: nil, codec: "videotoolbox-hevc-444",
            encodeMs: nil, crispMs: nil
        )
        let midActiveStats = StatsMessage(
            type: "stats", fps: 20, rttMs: 16, bitrateKbps: 1_500,
            lastFrameBytes: nil, lastCrispBytes: nil, droppedFrames: 0,
            transport: "lan", wireProtocol: "quic", tailscaleRelay: "direct",
            qualityMode: .auto, keepAwake: nil, codec: "videotoolbox-hevc-444",
            encodeMs: nil, crispMs: nil
        )
        let h264FallbackStats = StatsMessage(
            type: "stats", fps: 4, rttMs: 14, bitrateKbps: 2_000,
            lastFrameBytes: nil, lastCrispBytes: nil, droppedFrames: 0,
            transport: "lan", wireProtocol: "quic", tailscaleRelay: "direct",
            qualityMode: .auto, keepAwake: nil, codec: "videotoolbox-h264",
            encodeMs: nil, crispMs: nil
        )
        let healthyIdleStats = StatsMessage(
            type: "stats", fps: 2, rttMs: 14, bitrateKbps: 180,
            lastFrameBytes: nil, lastCrispBytes: nil, droppedFrames: 0,
            transport: "lan", wireProtocol: "quic", tailscaleRelay: "direct",
            qualityMode: .auto, keepAwake: nil, codec: "videotoolbox-hevc-444",
            encodeMs: nil, crispMs: nil
        )
        // Adaptive 0.80 bps/px threshold: 500 kbps is healthy for 800x600 (1.04 bps/px) but starved for 1440x1012 (0.34 bps/px)
        XCTAssertFalse(UnifiedFloatingPill.isLowQualityLink(stats: compactActiveStats, videoDimensions: CGSize(width: 800, height: 600), hasActiveCrispTile: false))
        XCTAssertTrue(UnifiedFloatingPill.isLowQualityLink(stats: compactActiveStats, videoDimensions: CGSize(width: 1440, height: 1012), hasActiveCrispTile: false))
        // 1500 kbps is healthy for 1440x1012 (1.03 bps/px) but starved for 1920x1350 (0.58 bps/px)
        XCTAssertFalse(UnifiedFloatingPill.isLowQualityLink(stats: midActiveStats, videoDimensions: CGSize(width: 1440, height: 1012), hasActiveCrispTile: false))
        XCTAssertTrue(UnifiedFloatingPill.isLowQualityLink(stats: midActiveStats, videoDimensions: CGSize(width: 1920, height: 1350), hasActiveCrispTile: false))
        // Active lossless crisp tile (e.g. text/chat micro-dirty patches at 141 kbps) must NEVER false-alarm yellow even on legacy hosts
        XCTAssertFalse(UnifiedFloatingPill.isLowQualityLink(stats: compactActiveStats, videoDimensions: CGSize(width: 2284, height: 1604), hasActiveCrispTile: true))
        // Host-reported targetBitrateKbps distinguishes clean low-entropy LAN screens (141 kbps sent, 35.8 Mbps link capacity) from genuine congestion
        let healthyCleanScreenLANStats = StatsMessage(
            type: "stats", fps: 26.4, rttMs: 10, bitrateKbps: 141, targetBitrateKbps: 35_800,
            lastFrameBytes: nil, lastCrispBytes: nil, droppedFrames: 0,
            transport: "lan", wireProtocol: "quic", tailscaleRelay: "direct",
            qualityMode: .auto, keepAwake: nil, codec: "videotoolbox-hevc-444",
            encodeMs: nil, crispMs: nil
        )
        let congestedTargetStats = StatsMessage(
            type: "stats", fps: 24.0, rttMs: 38, bitrateKbps: 1_200, targetBitrateKbps: 1_400,
            lastFrameBytes: nil, lastCrispBytes: nil, droppedFrames: 2,
            transport: "tailscale", wireProtocol: "quic", tailscaleRelay: "derp",
            qualityMode: .auto, keepAwake: nil, codec: "videotoolbox-hevc-444",
            encodeMs: nil, crispMs: nil
        )
        XCTAssertFalse(UnifiedFloatingPill.isLowQualityLink(stats: healthyCleanScreenLANStats, videoDimensions: CGSize(width: 2284, height: 1604), hasActiveCrispTile: false))
        XCTAssertTrue(UnifiedFloatingPill.isLowQualityLink(stats: congestedTargetStats, videoDimensions: CGSize(width: 2284, height: 1604), hasActiveCrispTile: false))
        XCTAssertFalse(UnifiedFloatingPill.isLowQualityLink(stats: congestedTargetStats, videoDimensions: CGSize(width: 2284, height: 1604), hasActiveCrispTile: true))
        // H.264 / JPEG fallback marks degraded only while no crisp tile is holding sharp text
        XCTAssertTrue(UnifiedFloatingPill.isLowQualityLink(stats: h264FallbackStats, videoDimensions: CGSize(width: 1440, height: 1012), hasActiveCrispTile: false))
        XCTAssertFalse(UnifiedFloatingPill.isLowQualityLink(stats: h264FallbackStats, videoDimensions: CGSize(width: 1440, height: 1012), hasActiveCrispTile: true))
        XCTAssertFalse(UnifiedFloatingPill.isLowQualityLink(stats: healthyIdleStats, videoDimensions: CGSize(width: 1920, height: 1350), hasActiveCrispTile: false))
        XCTAssertFalse(UnifiedFloatingPill.isLowQualityLink(stats: nil, videoDimensions: CGSize(width: 1440, height: 1012), hasActiveCrispTile: false))
        // EWMA dampens a single 180ms Wi-Fi/crisp spike on a 12ms LAN so the green dot never flashes red
        let afterSpike = RemoteClient.smoothedRTT(previous: 12.0, sample: 180)
        XCTAssertEqual(afterSpike, 54.0, accuracy: 0.01)
        XCTAssertEqual(UnifiedFloatingPill.connectionHealth(isConnected: true, rttMs: Int(afterSpike.rounded())), .good)
        XCTAssertEqual(RemoteClient.smoothedRTT(previous: nil, sample: 18), 18.0, accuracy: 0.01)
        XCTAssertEqual(ConnectionStatusView.formattedResolution(CGSize(width: 2460, height: 1800)), "2460 × 1800")
        XCTAssertEqual(ConnectionStatusView.formattedResolution(.zero), "—")

        // 8. Legacy persisted `.privacy` and `.pip` entries are stripped cleanly on JSON decode
        let legacyCapsuleJSON = Data("""
        {
            "collapsedItems": [{"voice":{}}, {"privacy":{}}],
            "expandedItems": [{"pip":{}}, {"paste":{}}, {"settings":{}}]
        }
        """.utf8)
        let decodedLegacy = try JSONDecoder().decode(CapsuleLayoutConfig.self, from: legacyCapsuleJSON)
        XCTAssertEqual(decodedLegacy.collapsedItems, [.voice])
        XCTAssertEqual(decodedLegacy.expandedItems, [.paste, .settings])

        // 8b. TouchBarLayoutConfig reuses CapsuleActionID / LossyCapsuleAction / CapsuleActionListHelper
        XCTAssertEqual(
            TouchBarLayoutConfig.defaultLayout.items,
            [.keyboard, .voice, .phoneMic, .paste, .sendFile, .missionControl, .audio, .settings]
        )
        var tb = TouchBarLayoutConfig(items: [.voice, .voice, .paste])
        XCTAssertEqual(tb.items, [.voice, .paste, .settings], "Deduplicates and guarantees .settings invariant")
        XCTAssertFalse(tb.remove(.settings), ".settings can never be removed from Touch Bar")
        XCTAssertTrue(tb.contains(.settings))
        XCTAssertTrue(tb.remove(.paste))
        XCTAssertFalse(tb.contains(.paste))
        tb.add(.launchpad, at: 0)
        XCTAssertEqual(tb.items, [.launchpad, .voice, .settings])
        tb.reorder(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        XCTAssertEqual(tb.items, [.settings, .launchpad, .voice], ".settings is freely reorderable")
        let legacyTouchBarJSON = Data("""
        { "items": [{"keyboard":{}}, {"privacy":{}}, {"keyboard":{}}] }
        """.utf8)
        let decodedTB = try JSONDecoder().decode(TouchBarLayoutConfig.self, from: legacyTouchBarJSON)
        XCTAssertEqual(decodedTB.items, [.keyboard, .settings])
        // Legacy UserPreferences JSON without `touchBarLayout` cleanly falls back to `.defaultLayout`
        let legacyPrefsJSON = Data("""
        { "trackpadSensitivity": 1.1, "naturalScroll": true }
        """.utf8)
        let decodedPrefs = try JSONDecoder().decode(UserPreferences.self, from: legacyPrefsJSON)
        XCTAssertEqual(decodedPrefs.touchBarLayout, .defaultLayout)
        // Deleting a custom shortcut prunes BOTH capsuleLayout and touchBarLayout in lockstep
        let (tbStore, _, _, _) = try makeIsolatedClient(prefix: "touchbar")
        let customTalk = QuickDockItem.customShortcut(
            id: "custom.tb.opt",
            title: "Right ⌥",
            key: "Alt",
            code: "AltRight",
            modifiers: []
        )
        tbStore.addCustomQuickItem(customTalk)
        tbStore.updateCapsuleLayout { $0.moveToExpanded(.shortcut(customTalk.id)) }
        tbStore.updateTouchBarLayout { $0.add(.shortcut(customTalk.id)) }
        XCTAssertTrue(tbStore.preferences.capsuleLayout.contains(.shortcut(customTalk.id)))
        XCTAssertTrue(tbStore.preferences.touchBarLayout.contains(.shortcut(customTalk.id)))
        tbStore.removeCustomQuickItem(id: customTalk.id)
        XCTAssertFalse(tbStore.preferences.capsuleLayout.contains(.shortcut(customTalk.id)))
        XCTAssertFalse(tbStore.preferences.touchBarLayout.contains(.shortcut(customTalk.id)))
        tbStore.resetTouchBarLayout()
        XCTAssertEqual(tbStore.preferences.touchBarLayout, .defaultLayout)

        // 9. Standalone Fn / Left & Right modifier shortcuts support Hold-to-Talk (`isHoldableModifierShortcut`)
        let holdableSpecs: [(String, String)] = [
            ("Fn", "Fn"),
            ("Control", "ControlLeft"), ("Alt", "AltLeft"), ("Meta", "MetaLeft"), ("Shift", "ShiftLeft"),
            ("Control", "ControlRight"), ("Alt", "AltRight"), ("Meta", "MetaRight"), ("Shift", "ShiftRight")
        ]
        for (key, code) in holdableSpecs {
            let item = QuickDockItem.customShortcut(title: code, key: key, code: code, modifiers: [])
            XCTAssertTrue(item.isHoldableModifierShortcut, "\(code) should be holdable")
        }
        let comboFnItem = QuickDockItem.customShortcut(title: "⌘Fn", key: "Fn", code: "Fn", modifiers: ["cmd"])
        XCTAssertFalse(comboFnItem.isHoldableModifierShortcut)
        XCTAssertFalse(QuickDockItem.presetEsc.isHoldableModifierShortcut)
        XCTAssertFalse(QuickDockItem.presetCopy.isHoldableModifierShortcut)

        // 10. Vertical capsule sizing preserves full endcap padding & avoids keyboard-area clipping
        let sixButtonExpanded = UnifiedFloatingPill.expandedLength(buttonCount: 6)
        XCTAssertEqual(sixButtonExpanded, 300, accuracy: 0.5) // 6*44 + 5*4 + 16
        let keyboardShortArea = CGSize(width: 430, height: 340) // usable area above keyboard + draft composer bar
        let fittedExpanded = UnifiedFloatingPill.mainLength(
            naturalLength: sixButtonExpanded,
            expanded: true,
            isVertical: true,
            in: keyboardShortArea
        )
        XCTAssertEqual(fittedExpanded, sixButtonExpanded, accuracy: 0.5, "6 expanded buttons must fit unclipped above keyboard")

        let tenButtonExpanded = UnifiedFloatingPill.expandedLength(buttonCount: 10)
        let clampedExpanded = UnifiedFloatingPill.mainLength(
            naturalLength: tenButtonExpanded,
            expanded: true,
            isVertical: true,
            in: keyboardShortArea
        )
        XCTAssertLessThanOrEqual(clampedExpanded, keyboardShortArea.height - 16)
        XCTAssertGreaterThan(tenButtonExpanded, clampedExpanded, "Overflowing capsule activates clean Capsule-clipped scroll")
    }

    @MainActor
    func testPrivacyStateLocalOverrideAlertAndAudioPersistence() throws {
        // 1. Decode S2C privacyState with reason = localOverride -> sets privacyOverrideAlert = true
        let overrideJSON = #"{"type":"privacyState","enabled":false,"reason":"localOverride"}"#
        let decoded = try XCTUnwrap(ServerMessage.decode(from: overrideJSON))
        guard case .privacyState(let msg) = decoded else {
            return XCTFail("Expected .privacyState")
        }
        XCTAssertFalse(msg.enabled)
        XCTAssertEqual(msg.reason, "localOverride")

        let (store, client, defaults, suiteName) = try makeIsolatedClient(prefix: "priv")

        // 2. Apply localOverride -> triggers privacyOverrideAlert; re-locking clears it
        client.applyPrivacyState(PrivacyStateMessage(type: "privacyState", enabled: true, reason: "remote"))
        XCTAssertTrue(client.privacyModeEnabled)
        XCTAssertFalse(client.privacyOverrideAlert)

        client.applyPrivacyState(msg)
        XCTAssertFalse(client.privacyModeEnabled)
        XCTAssertTrue(client.privacyOverrideAlert)

        client.setPrivacyMode(enabled: true)
        XCTAssertTrue(client.privacyModeEnabled)
        XCTAssertFalse(client.privacyOverrideAlert)

        // 3. Audio defaults OFF (audioMuted = true); toggling unmutes & persists across disconnects & reloads
        XCTAssertTrue(client.isAudioMuted)
        XCTAssertTrue(store.preferences.audioMuted)
        client.toggleAudioMute()
        XCTAssertFalse(client.isAudioMuted)
        XCTAssertFalse(store.preferences.audioMuted)
        store.preferences.hoverKeyboardCollapsed = true

        client.disconnect()
        XCTAssertFalse(client.isAudioMuted)

        let reloadedStore = HostStore(userDefaults: defaults, keychain: KeychainStore(service: suiteName), storageKeyPrefix: "priv")
        XCTAssertFalse(reloadedStore.preferences.audioMuted)
        XCTAssertTrue(reloadedStore.preferences.hoverKeyboardCollapsed)
        let newClient = RemoteClient(hostStore: reloadedStore, processArguments: [])
        XCTAssertFalse(newClient.isAudioMuted)
    }

    @MainActor
    func testPasteClipboardToMacAndPiPWireEncoding() throws {
        // 1. Legacy unsolicited `clipboardSync` from older Mac decodes safely as `.unknown`
        let legacySyncJSON = #"{"type":"clipboardSync","text":"Copied on Mac — 轻远控"}"#
        XCTAssertEqual(ServerMessage.decode(from: legacySyncJSON), .unknown("clipboardSync"))

        let (_, client, _, _) = try makeIsolatedClient(prefix: "clip")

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
        XCTAssertFalse(RemoteClient.isActionAllowedInObserveOnly(.activateApp))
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
        XCTAssertEqual(BiometricKind.touchID.setupUnlockTitle(in: .zhHans), "设置触控 ID 解锁")
        XCTAssertEqual(BiometricKind.touchID.setupUnlockTitle(in: .en), "Set Up Touch ID Unlock")
        XCTAssertEqual(BiometricKind.faceID.systemImage, "faceid")
        XCTAssertEqual(BiometricKind.faceID.unlockTitle(in: .zhHans), "面容 ID 解锁 Mac")
        XCTAssertEqual(BiometricKind.faceID.unlockTitle(in: .en), "Face ID Mac Unlock")
        XCTAssertEqual(BiometricKind.faceID.setupUnlockTitle(in: .zhHans), "设置面容 ID 解锁")
        XCTAssertEqual(BiometricKind.faceID.setupUnlockTitle(in: .en), "Set Up Face ID Unlock")
        XCTAssertEqual(BiometricKind.passcode.systemImage, "lock.shield")
        XCTAssertEqual(BiometricKind.passcode.unlockTitle(in: .zhHans), "快捷解锁 Mac")
        XCTAssertEqual(BiometricKind.passcode.unlockTitle(in: .en), "Quick Mac Unlock")
        XCTAssertEqual(BiometricKind.passcode.setupUnlockTitle(in: .zhHans), "设置快捷解锁")
        XCTAssertEqual(BiometricKind.passcode.setupUnlockTitle(in: .en), "Set Up Quick Unlock")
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

        // Holistic anti-false-pinch & multi-touch regressions:
        // 1) Staggered 2-finger right-click tap with wide finger spacing (> 32pt) must still emit .rightClick
        _ = engine.touchesBegan([
            TouchSample(id: 30, location: CGPoint(x: 80, y: 200), timestamp: 4.00),
            TouchSample(id: 31, location: CGPoint(x: 190, y: 200), timestamp: 4.01)
        ])
        XCTAssertTrue(engine.touchesEnded([TouchSample(id: 30, location: CGPoint(x: 82, y: 201), timestamp: 4.08)]).isEmpty)
        let staggeredRightClick = engine.touchesEnded([TouchSample(id: 31, location: CGPoint(x: 191, y: 202), timestamp: 4.10)])
        XCTAssertTrue(staggeredRightClick.contains(.rightClick(nx: engine.cursor.x, ny: engine.cursor.y)))

        // 2) Parallel 2-finger drag with slight splay / uneven finger speed must NOT trigger pinch-zoom
        engine.isCanvasZoomed = false
        _ = engine.touchesBegan([
            TouchSample(id: 40, location: CGPoint(x: 100, y: 200), timestamp: 5.00),
            TouchSample(id: 41, location: CGPoint(x: 170, y: 200), timestamp: 5.00)
        ])
        let parallelMove = engine.touchesMoved([
            TouchSample(id: 40, location: CGPoint(x: 100, y: 172), timestamp: 5.03),
            TouchSample(id: 41, location: CGPoint(x: 182, y: 180), timestamp: 5.03)
        ])
        XCTAssertFalse(parallelMove.contains { if case .canvasPinch = $0 { return true }; return false })
        XCTAssertTrue(parallelMove.contains { if case .scroll(_, _, _, _, .began, _) = $0 { return true }; return false })
        // Lifting 1 finger early while the other wiggles must NOT jump into pinch or cancel scroll
        _ = engine.touchesEnded([TouchSample(id: 40, location: CGPoint(x: 100, y: 172), timestamp: 5.05)])
        let afterEarlyLift = engine.touchesMoved([TouchSample(id: 41, location: CGPoint(x: 183, y: 178), timestamp: 5.06)])
        XCTAssertFalse(afterEarlyLift.contains { if case .canvasPinch = $0 { return true }; return false })
        _ = engine.touchesEnded([TouchSample(id: 41, location: CGPoint(x: 183, y: 178), timestamp: 5.07)])

        // 3) Small 14pt splay during staggered 3-finger landing must NOT zoom-in before finger 3 arrives
        _ = engine.touchesBegan([TouchSample(id: 50, location: CGPoint(x: 100, y: 200), timestamp: 6.00)])
        _ = engine.touchesBegan([TouchSample(id: 51, location: CGPoint(x: 160, y: 200), timestamp: 6.01)])
        let preThirdFingerSlide = engine.touchesMoved([
            TouchSample(id: 50, location: CGPoint(x: 93, y: 202), timestamp: 6.02),
            TouchSample(id: 51, location: CGPoint(x: 167, y: 202), timestamp: 6.02)
        ])
        XCTAssertFalse(preThirdFingerSlide.contains { if case .canvasPinch = $0 { return true }; return false })
        _ = engine.touchesBegan([TouchSample(id: 52, location: CGPoint(x: 220, y: 202), timestamp: 6.03)])
        _ = engine.touchesEnded([
            TouchSample(id: 50, location: CGPoint(x: 93, y: 202), timestamp: 6.10),
            TouchSample(id: 51, location: CGPoint(x: 167, y: 202), timestamp: 6.10),
            TouchSample(id: 52, location: CGPoint(x: 220, y: 202), timestamp: 6.10)
        ])

        // 4) Deliberate symmetric zoom-in from 1.0x (>= 26pt & >= 16%) STILL zooms in cleanly
        _ = engine.touchesBegan([
            TouchSample(id: 60, location: CGPoint(x: 120, y: 200), timestamp: 7.00),
            TouchSample(id: 61, location: CGPoint(x: 220, y: 200), timestamp: 7.00)
        ])
        let deliberateZoomIn = engine.touchesMoved([
            TouchSample(id: 60, location: CGPoint(x: 104, y: 200), timestamp: 7.04),
            TouchSample(id: 61, location: CGPoint(x: 236, y: 200), timestamp: 7.04)
        ])
        XCTAssertTrue(deliberateZoomIn.contains {
            if case .canvasPinch(let scaleDelta, _) = $0 { return scaleDelta > 1.0 }
            return false
        })
        let zoomEnd = engine.touchesEnded([
            TouchSample(id: 60, location: CGPoint(x: 104, y: 200), timestamp: 7.08),
            TouchSample(id: 61, location: CGPoint(x: 236, y: 200), timestamp: 7.08)
        ])
        XCTAssertTrue(zoomEnd.contains(.canvasPinchEnded))

        // 5) Mature 1-finger move/drag ignores stray palm graze (including UIKit touchesCancelled of the palm!)
        _ = engine.touchesBegan([TouchSample(id: 70, location: CGPoint(x: 100, y: 100), timestamp: 8.00)])
        _ = engine.touchesMoved([TouchSample(id: 70, location: CGPoint(x: 140, y: 100), timestamp: 8.18)])
        let palmGraze = engine.touchesBegan([TouchSample(id: 71, location: CGPoint(x: 320, y: 280), timestamp: 8.20)])
        XCTAssertTrue(palmGraze.isEmpty)
        let palmCancelled = engine.touchesCancelled([TouchSample(id: 71, location: CGPoint(x: 320, y: 280), timestamp: 8.21)])
        XCTAssertTrue(palmCancelled.isEmpty, "Cancelling an ignored palm touch must not abort active 1-finger gesture")
        let continueMove = engine.touchesMoved([TouchSample(id: 70, location: CGPoint(x: 170, y: 100), timestamp: 8.22)])
        XCTAssertFalse(continueMove.contains { if case .canvasPinch = $0 { return true }; return false })
        XCTAssertTrue(continueMove.contains { if case .mouseMove = $0 { return true }; return false })
        _ = engine.touchesEnded([TouchSample(id: 70, location: CGPoint(x: 170, y: 100), timestamp: 8.25)])

        // 6) Fast 3-finger flick with an initial accelerating frame does NOT trap in threeFingerDragging
        engine.threeFingerDragEnabled = true
        _ = engine.touchesBegan([
            TouchSample(id: 80, location: CGPoint(x: 100, y: 200), timestamp: 9.00),
            TouchSample(id: 81, location: CGPoint(x: 140, y: 200), timestamp: 9.00),
            TouchSample(id: 82, location: CGPoint(x: 180, y: 200), timestamp: 9.00)
        ])
        let earlyAccel = engine.touchesMoved([
            TouchSample(id: 80, location: CGPoint(x: 100, y: 188), timestamp: 9.035),
            TouchSample(id: 81, location: CGPoint(x: 140, y: 188), timestamp: 9.035),
            TouchSample(id: 82, location: CGPoint(x: 180, y: 188), timestamp: 9.035)
        ])
        XCTAssertFalse(earlyAccel.contains { if case .mouseDown = $0 { return true }; return false })
        let fastSwipe = engine.touchesMoved([
            TouchSample(id: 80, location: CGPoint(x: 100, y: 140), timestamp: 9.08),
            TouchSample(id: 81, location: CGPoint(x: 140, y: 140), timestamp: 9.08),
            TouchSample(id: 82, location: CGPoint(x: 180, y: 140), timestamp: 9.08)
        ])
        XCTAssertTrue(fastSwipe.contains(.hostAction(.missionControl)))
        _ = engine.touchesEnded([
            TouchSample(id: 80, location: CGPoint(x: 100, y: 140), timestamp: 9.10),
            TouchSample(id: 81, location: CGPoint(x: 140, y: 140), timestamp: 9.10),
            TouchSample(id: 82, location: CGPoint(x: 180, y: 140), timestamp: 9.10)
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
        let (_, client, _, _) = try makeIsolatedClient(prefix: "lock")
        XCTAssertFalse(client.isMacScreenLocked)

        client.applyScreenLockState(locked: true, isFreshConnect: true)
        XCTAssertTrue(client.isMacScreenLocked)

        // Regression: unlocking Mac MUST NOT abort an active incoming file transfer or pending file offer
        let activeOffer = ClipboardFileOfferMessage(id: "offer-lock-safe", fileName: "notes.txt", totalBytes: 64)
        client.applyClipboardFileOffer(activeOffer)
        client.beginIncomingFileTransfer(for: activeOffer, sendRequest: false)
        XCTAssertNotNil(client.incomingFileProgress)

        client.applyScreenLockState(locked: false)
        XCTAssertFalse(client.isMacScreenLocked)
        XCTAssertNotNil(client.incomingFileProgress, "applyScreenLockState(locked: false) must not abort active file transfers")
        XCTAssertEqual(client.pendingMacFileOffer?.id, "offer-lock-safe")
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
        let (_, client, _, _) = try makeIsolatedClient(prefix: "ff")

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

    @MainActor
    func testAdaptiveDisplayScalePresetsAndAspectPreservingClamping() throws {
        // 1) Slab iPhone Portrait (393x852 @ 3x = 1179x2556 OLED): 1.0 locks 1:1 to OLED pixels (1278pt × 2 = 2556px),
        //    and scale factors (1.15 / 1.00 / 0.80) stay strictly ordered, even-aligned, and aspect-preserving.
        let slabPortrait = CGSize(width: 393, height: 852)
        let slabLarger = RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize(for: slabPortrait, screenScale: 3.0, scaleFactor: 1.15)
        let slabDefault = RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize(for: slabPortrait, screenScale: 3.0, scaleFactor: 1.0)
        let slabMore = RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize(for: slabPortrait, screenScale: 3.0, scaleFactor: 0.80)

        XCTAssertLessThan(slabLarger.height, slabDefault.height)
        XCTAssertLessThan(slabDefault.height, slabMore.height)
        XCTAssertLessThan(slabLarger.width, slabDefault.width)
        XCTAssertEqual(slabDefault.height, 1278)
        XCTAssertEqual(slabDefault.height * 2, 2556, "3× iPhone default must lock 1:1 to 2556px OLED")
        XCTAssertGreaterThan(slabMore.height, 1500)
        for dim in [slabLarger, slabDefault, slabMore] {
            XCTAssertEqual(dim.width % 2, 0)
            XCTAssertEqual(dim.height % 2, 0)
            XCTAssertEqual(Double(dim.width) / Double(dim.height), 393.0 / 852.0, accuracy: 0.015)
        }

        // Smooth OLED-anchored scaling across 2× and 3× devices
        let deviceChecks: [(CGSize, CGFloat, Int, Bool)] = [
            (CGSize(width: 390, height: 844), 2.0, 1180, false),
            (CGSize(width: 740, height: 540), 3.0, 1284, true),
            (CGSize(width: 750, height: 530), 3.0, 1278, true),
            (CGSize(width: 1194, height: 834), 2.0, 1440, true)
        ]
        for (size, scale, expectedLongEdge, isLandscape) in deviceChecks {
            let dim = RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize(for: size, screenScale: scale)
            XCTAssertEqual(isLandscape ? dim.width : dim.height, expectedLongEdge)
        }

        // Continuous displayScaleFactor (0.50...1.25) stays even & inside [380, 1920], clamping > 1.25 to 1.25
        XCTAssertEqual(UserPreferences.minDisplayScaleFactor, 0.50, accuracy: 0.001)
        XCTAssertEqual(UserPreferences.maxDisplayScaleFactor, 1.25, accuracy: 0.001)
        let duoSize = CGSize(width: 740, height: 540)
        let duoUnfolded = RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize(for: duoSize, screenScale: 3.0)
        let slab125 = RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize(for: slabPortrait, screenScale: 3.0, scaleFactor: 1.25)
        let slabAbove = RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize(for: slabPortrait, screenScale: 3.0, scaleFactor: 1.80)
        let slab050 = RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize(for: slabPortrait, screenScale: 3.0, scaleFactor: 0.50)
        let duo125 = RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize(for: duoSize, screenScale: 3.0, scaleFactor: 1.25)
        let duoAbove = RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize(for: duoSize, screenScale: 3.0, scaleFactor: 1.80)
        let duo050 = RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize(for: duoSize, screenScale: 3.0, scaleFactor: 0.50)
        for dim in [slab125, slabAbove, slab050, duo125, duoAbove, duo050] {
            XCTAssertEqual(dim.width % 2, 0)
            XCTAssertEqual(dim.height % 2, 0)
            XCTAssertGreaterThanOrEqual(min(dim.width, dim.height), 380)
            XCTAssertLessThanOrEqual(max(dim.width, dim.height), 1920)
        }
        XCTAssertLessThan(slab125.width, slabLarger.width)
        XCTAssertEqual(slabAbove.width, slab125.width)
        XCTAssertEqual(slabAbove.height, slab125.height)
        XCTAssertGreaterThan(slab050.height, slabMore.height)
        XCTAssertLessThan(duo125.width, duoUnfolded.width)
        XCTAssertEqual(duoAbove.width, duo125.width)
        XCTAssertGreaterThan(duo050.width, duoUnfolded.width)

        // 2) Slab iPhone Landscape (852x393 @ 3x): strictly symmetric with Portrait
        let landDefault = RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize(for: CGSize(width: 852, height: 393), screenScale: 3.0)
        XCTAssertEqual(landDefault.width, slabDefault.height)
        XCTAssertEqual(landDefault.height, slabDefault.width)

        // 3) UserPreferences persists continuous `displayScaleFactor` (0.50...1.25) & migrates legacy `displayScale` strings
        var prefs = UserPreferences()
        XCTAssertEqual(prefs.displayScaleFactor, 1.0, accuracy: 0.001)
        prefs.displayScaleFactor = 1.25
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: try JSONEncoder().encode(prefs))
        XCTAssertEqual(decoded.displayScaleFactor, 1.25, accuracy: 0.001)

        let clampedHigh = try JSONDecoder().decode(UserPreferences.self, from: Data(#"{"displayScaleFactor":1.80}"#.utf8))
        XCTAssertEqual(clampedHigh.displayScaleFactor, 1.25, accuracy: 0.001)

        let legacyDecoded = try JSONDecoder().decode(UserPreferences.self, from: Data("{}".utf8))
        XCTAssertEqual(legacyDecoded.displayScaleFactor, 1.0, accuracy: 0.001)
        XCTAssertEqual(legacyDecoded.touchInputMode, .trackpad)
        XCTAssertEqual(legacyDecoded.viewDisplayMode, .fullDesktop)

        // 5) UserPreferences persists habit-driven `viewDisplayMode` (.fullDesktop / .windowFocus) across HostStore reloads
        let suiteName = "com.sunwujie.justremote.tests.viewmode.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = HostStore(userDefaults: defaults, keychain: KeychainStore(service: suiteName), storageKeyPrefix: "vm")
        XCTAssertEqual(store.preferences.viewDisplayMode, .fullDesktop)
        store.preferences.viewDisplayMode = .windowFocus

        let reloaded = HostStore(userDefaults: defaults, keychain: KeychainStore(service: suiteName), storageKeyPrefix: "vm")
        XCTAssertEqual(reloaded.preferences.viewDisplayMode, .windowFocus)
        reloaded.preferences.viewDisplayMode = .fullDesktop
        let reloadedBack = HostStore(userDefaults: defaults, keychain: KeychainStore(service: suiteName), storageKeyPrefix: "vm")
        XCTAssertEqual(reloadedBack.preferences.viewDisplayMode, .fullDesktop)
    }

    func testDirectTouchModeTapScrollLongPressRightClickAndZoomedPan() throws {
        let engine = MacGestureEngine()
        engine.surfaceSize = CGSize(width: 400, height: 800)
        engine.touchInputMode = .direct

        // 1) 1-finger tap jumps cursor to exact tapped Mac coordinate and left-clicks there
        _ = engine.touchesBegan([TouchSample(id: 1, location: CGPoint(x: 100, y: 200), timestamp: 1.0)])
        let tapActions = engine.touchesEnded([TouchSample(id: 1, location: CGPoint(x: 100, y: 200), timestamp: 1.08)])
        XCTAssertTrue(tapActions.contains(.mouseMove(nx: 0.25, ny: 0.25)))
        XCTAssertTrue(tapActions.contains(.click(nx: 0.25, ny: 0.25, button: .left, clickCount: 1)))

        // 2) 1-finger swipe scrolls smoothly at touched anchor (phone glass direction) with inertia
        _ = engine.touchesBegan([TouchSample(id: 2, location: CGPoint(x: 200, y: 400), timestamp: 2.0)])
        let scrollBegan = engine.touchesMoved([TouchSample(id: 2, location: CGPoint(x: 200, y: 360), timestamp: 2.03)])
        let beganEvent = scrollBegan.first {
            if case .scroll(let nx, let ny, _, let dy, let phase, _) = $0 {
                return abs(nx - 0.5) < 0.01 && abs(ny - 0.5) < 0.01 && dy < 0 && phase == .began
            }
            return false
        }
        XCTAssertNotNil(beganEvent, "1-finger swipe up in Direct Touch must begin negative-dy scroll at finger anchor")
        _ = engine.touchesEnded([TouchSample(id: 2, location: CGPoint(x: 200, y: 340), timestamp: 2.05)])
        XCTAssertTrue(engine.isMomentumActive)

        // 3) 1-finger long press fires right-click at finger point, and lifting does NOT also left-click
        _ = engine.touchesBegan([TouchSample(id: 3, location: CGPoint(x: 300, y: 600), timestamp: 3.0)])
        let holdActions = engine.beginHoldDrag()
        XCTAssertTrue(holdActions.contains(.mouseMove(nx: 0.75, ny: 0.75)))
        XCTAssertTrue(holdActions.contains(.rightClick(nx: 0.75, ny: 0.75)))
        let liftAfterHold = engine.touchesEnded([TouchSample(id: 3, location: CGPoint(x: 300, y: 600), timestamp: 3.5)])
        XCTAssertFalse(liftAfterHold.contains { if case .click = $0 { return true }; return false })

        // 4) When zoomed in, 2-finger drag pans canvas instead of scrolling Mac
        engine.isCanvasZoomed = true
        _ = engine.touchesBegan([
            TouchSample(id: 4, location: CGPoint(x: 150, y: 300), timestamp: 4.0),
            TouchSample(id: 5, location: CGPoint(x: 250, y: 300), timestamp: 4.0)
        ])
        let panActions = engine.touchesMoved([
            TouchSample(id: 4, location: CGPoint(x: 180, y: 320), timestamp: 4.03),
            TouchSample(id: 5, location: CGPoint(x: 280, y: 320), timestamp: 4.03)
        ])
        XCTAssertTrue(panActions.contains(.canvasPan(dx: 30, dy: 20)))
        _ = engine.touchesEnded([
            TouchSample(id: 4, location: CGPoint(x: 180, y: 320), timestamp: 4.06),
            TouchSample(id: 5, location: CGPoint(x: 280, y: 320), timestamp: 4.06)
        ])

        // 5) CapsuleActionID.touchMode is in allBuiltIns, optional (not forced in defaultLayout), and persists
        XCTAssertTrue(CapsuleActionID.allBuiltIns.contains(.touchMode))
        XCTAssertFalse(CapsuleLayoutConfig.defaultLayout.contains(.touchMode))
        var prefs = UserPreferences()
        prefs.touchInputMode = .direct
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: JSONEncoder().encode(prefs))
        XCTAssertEqual(decoded.touchInputMode, .direct)
    }

    @MainActor
    func testWindowFocusProtocolContractsObserveOnlyGatingAndLookup() throws {
        // 1) Action names, peer mode enum, optional capsule button & Observe-Only gating
        XCTAssertEqual(HostAction.setWindowFocusMode.rawValue, "setWindowFocusMode")
        XCTAssertFalse(RemoteClient.isActionAllowedInObserveOnly(.setWindowFocusMode))
        XCTAssertTrue(CapsuleActionID.allBuiltIns.contains(.windowFocusMode))
        XCTAssertTrue(CapsuleLayoutConfig.defaultLayout.expandedItems.contains(.windowFocusMode))

        // 2) Wire JSON encoding for setWindowFocusMode
        let focusJSON = try XCTUnwrap(ClientMessageEncoder.encodeJSON(
            ClientMessageEncoder.ActionMessage(
                name: HostAction.setWindowFocusMode.rawValue,
                params: ["enabled": "true", "width": "544", "height": "1180"]
            )
        ))
        let focusDict = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(focusJSON.utf8)) as? [String: Any])
        XCTAssertEqual(focusDict["type"] as? String, "action")
        XCTAssertEqual(focusDict["name"] as? String, "setWindowFocusMode")
        let focusParams = try XCTUnwrap(focusDict["params"] as? [String: String])
        XCTAssertEqual(focusParams["enabled"], "true")
        XCTAssertEqual(focusParams["width"], "544")
        XCTAssertEqual(focusParams["height"], "1180")

        // 3) Server hello capability parsing for "windowFocusMode"
        let helloJSON = """
        {
          "type": "hello",
          "protocolVersion": 1,
          "capabilities": { "codecs": ["hevc"], "features": ["singleWindow", "windowFocusMode"] },
          "hostName": "Studio",
          "tailscaleRelay": "unavailable",
          "tailscaleRelayRegion": "",
          "transport": "lan",
          "mockMode": true,
          "displays": [{ "id": 1, "name": "Built-in", "width": 2560, "height": 1600, "logicalWidth": 1280, "logicalHeight": 800, "scale": 2, "isMain": true, "originX": 0, "originY": 0 }],
          "windows": [{ "id": 1024, "title": "README.md", "appName": "Xcode", "bundleId": "com.apple.dt.Xcode", "displayId": 1, "width": 1200, "height": 800 }],
          "activeTarget": { "type": "window", "id": 1024 },
          "qualityMode": "auto",
          "permissions": { "screenRecording": true, "accessibility": true }
        }
        """
        guard case .hello(let helloMsg) = ServerMessage.decode(from: helloJSON) else {
            return XCTFail("Expected .hello")
        }
        XCTAssertTrue(helloMsg.capabilities?.features.contains("windowFocusMode") == true)
        XCTAssertEqual(helloMsg.activeTarget, ActiveTarget(type: .window, id: 1024))

        // 4) Disconnected / observe-only guards for window focus
        let (_, client, _, _) = try makeIsolatedClient(prefix: "wf")

        // Calling setViewDisplayMode while disconnected must not mutate activeTarget
        client.setViewDisplayMode(.windowFocus, width: 544, height: 1180)
        XCTAssertNil(client.activeTarget)
        client.setViewDisplayMode(.fullDesktop, width: 544, height: 1180)
        XCTAssertNil(client.activeTarget)
    }

    @MainActor
    func testDiagnosticLogRingBufferSanitizationAndReportExport() async throws {
        // 1. Ring buffer caps cleanly at maxEntries (dropping oldest)
        let log = DiagnosticLog(maxEntries: 3)
        for i in 1...5 {
            log.record("video", "frame=\(i)")
        }
        let entries = log.snapshot()
        XCTAssertEqual(entries.count, 3)
        XCTAssertTrue(entries[0].contains("frame=3"))
        XCTAssertTrue(entries[2].contains("frame=5"))

        // 2. Privacy sanitization redacts tokens, passwords, proofs, Bearer, query strings, and flattens newlines
        let sanitized = DiagnosticLog.sanitize(
            "connect http://192.168.1.9:9876/ws?token=SECRET123\npassword=myP@ss proof=abcd Bearer xyz999"
        )
        XCTAssertFalse(sanitized.contains("SECRET123"))
        XCTAssertFalse(sanitized.contains("myP@ss"))
        XCTAssertFalse(sanitized.contains("abcd"))
        XCTAssertFalse(sanitized.contains("xyz999"))
        XCTAssertFalse(sanitized.contains("\n"))
        XCTAssertTrue(sanitized.contains("?<redacted>"))
        XCTAssertTrue(sanitized.contains("password=<redacted>"))

        // 3. `getDiagnostics` is allowed in Observe-Only mode
        XCTAssertTrue(RemoteClient.isActionAllowedInObserveOnly(.getDiagnostics))

        // 4. Offline export finishes immediately without hanging and never leaks saved host tokens
        let suiteName = "com.sunwujie.justremote.tests.diag.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let kcService = "com.sunwujie.justremote.tests.diag.kc.\(UUID().uuidString)"
        let keychain = KeychainStore(service: kcService)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "diag")
        let host = try XCTUnwrap(store.importPairingURL(
            "justremote://pair?token=SUPER_SECRET_TOKEN_42&lan=http://192.168.1.99:9876&host=PrivateMac"
        ))
        defer { keychain.delete(account: host.id.uuidString) }

        let client = RemoteClient(hostStore: store, processArguments: [])
        client.logDiagnostic("probe", "winner=lan elapsedMs=6")
        let report = await client.fetchDiagnosticReport(timeoutNanoseconds: 50_000_000)
        XCTAssertTrue(report.contains("=== JustRemote Diagnostics ==="))
        XCTAssertTrue(report.contains("winner=lan elapsedMs=6"))
        XCTAssertTrue(report.contains("--- Mac Host Diagnostics ---"))
        XCTAssertFalse(report.contains("SUPER_SECRET_TOKEN_42"))
        XCTAssertFalse(report.contains("PrivateMac"))
    }

    func testQUICWireFramingMutualHMACDiscoveryAndTransportLabel() throws {
        // 1. PingAPIResponse / HelloMessage / StatsMessage optional QUIC & wireProtocol decoding (present + omitted)
        let certHex = String(repeating: "a1", count: 32)
        let pingWithQUIC = Data("""
        {"ok":true,"app":"JustRemote","version":"1.0.0","protocolVersion":1,"hostName":"Mac","quicPort":9876,"quicCertSHA256":"\(certHex)"}
        """.utf8)
        let decodedPing = try JSONDecoder().decode(PingAPIResponse.self, from: pingWithQUIC)
        XCTAssertEqual(decodedPing.quicPort, 9876)
        XCTAssertEqual(decodedPing.quicCertSHA256, certHex)
        XCTAssertTrue(QUICWire.isValidCertSHA256Hex(certHex))
        XCTAssertFalse(QUICWire.isValidCertSHA256Hex("short"))
        XCTAssertFalse(QUICWire.isValidCertSHA256Hex(String(repeating: "z", count: 64)))

        let legacyPing = Data(#"{"ok":true,"app":"JustRemote"}"#.utf8)
        let decodedLegacyPing = try JSONDecoder().decode(PingAPIResponse.self, from: legacyPing)
        XCTAssertNil(decodedLegacyPing.quicPort)
        XCTAssertNil(decodedLegacyPing.quicCertSHA256)

        let quicStatsJSON = """
        {"type":"stats","fps":60.0,"rttMs":6,"bitrateKbps":14000,"droppedFrames":0,"transport":"lan","wireProtocol":"quic","tailscaleRelay":"direct","qualityMode":"auto","codec":"videotoolbox-hevc-444"}
        """
        guard case .stats(let quicStats) = ServerMessage.decode(from: quicStatsJSON) else {
            return XCTFail("Expected .stats")
        }
        XCTAssertEqual(quicStats.wireProtocol, "quic")

        let legacyStatsJSON = """
        {"type":"stats","fps":60.0,"rttMs":8,"droppedFrames":0,"transport":"lan","tailscaleRelay":"direct","qualityMode":"auto"}
        """
        guard case .stats(let legacyStats) = ServerMessage.decode(from: legacyStatsJSON) else {
            return XCTFail("Expected legacy .stats")
        }
        XCTAssertNil(legacyStats.wireProtocol)

        let quicHelloJSON = """
        {"type":"hello","protocolVersion":1,"hostName":"Air","tailscaleRelay":"direct","tailscaleRelayRegion":"","transport":"lan","wireProtocol":"quic","mockMode":false,"displays":[],"windows":[],"activeTarget":{"type":"display","id":1},"qualityMode":"auto","permissions":{"screenRecording":true,"accessibility":true}}
        """
        guard case .hello(let quicHello) = ServerMessage.decode(from: quicHelloJSON) else {
            return XCTFail("Expected .hello")
        }
        XCTAssertEqual(quicHello.wireProtocol, "quic")

        // 2. 5-byte BE framing encode/decode + bounds & kind validation
        let textPayload = Data(#"{"type":"ping","ts":1}"#.utf8)
        let framedText = QUICWire.encodeFrame(kind: .jsonText, payload: textPayload)
        XCTAssertEqual(framedText.count, 5 + textPayload.count)
        let parsedTextHeader = try XCTUnwrap(QUICWire.decodeHeader(framedText.prefix(5)))
        XCTAssertEqual(parsedTextHeader.length, textPayload.count)
        XCTAssertEqual(parsedTextHeader.kind, .jsonText)
        XCTAssertEqual(framedText.dropFirst(5), textPayload)

        let binPayload = Data([0x4A, 0x52, 0x01, 0x03])
        let framedBin = QUICWire.encodeFrame(kind: .binaryFrame, payload: binPayload)
        let parsedBinHeader = try XCTUnwrap(QUICWire.decodeHeader(framedBin.prefix(5)))
        XCTAssertEqual(parsedBinHeader.length, binPayload.count)
        XCTAssertEqual(parsedBinHeader.kind, .binaryFrame)

        // Reject oversized payload (> 16 MB) and unknown kind byte
        var oversizedHeader = Data()
        var bigLen = UInt32(QUICWire.maxPayloadBytes + 1).bigEndian
        withUnsafeBytes(of: &bigLen) { oversizedHeader.append(contentsOf: $0) }
        oversizedHeader.append(QUICFrameKind.binaryFrame.rawValue)
        XCTAssertNil(QUICWire.decodeHeader(oversizedHeader))
        XCTAssertNil(QUICWire.decodeHeader(Data([0, 0, 0, 4, 0x99])))

        // 3. Mutual HMAC-SHA256 client/server proofs bound to pairingToken + nonces + certSHA256
        let sNonce = "00112233445566778899aabbccddeeff"
        let cNonce = "ffeeddccbbaa99887766554433221100"
        let clientProof = QUICWire.computeClientProof(
            pairingToken: "pair-tok-123",
            serverNonce: sNonce,
            clientNonce: cNonce,
            certSHA256: certHex.uppercased()
        )
        let clientProofLower = QUICWire.computeClientProof(
            pairingToken: "pair-tok-123",
            serverNonce: sNonce,
            clientNonce: cNonce,
            certSHA256: certHex
        )
        let wrongTokenProof = QUICWire.computeClientProof(
            pairingToken: "wrong-tok",
            serverNonce: sNonce,
            clientNonce: cNonce,
            certSHA256: certHex
        )
        let tamperedCertProof = QUICWire.computeClientProof(
            pairingToken: "pair-tok-123",
            serverNonce: sNonce,
            clientNonce: cNonce,
            certSHA256: String(repeating: "b2", count: 32)
        )
        let serverProof = QUICWire.computeServerProof(
            pairingToken: "pair-tok-123",
            clientNonce: cNonce,
            serverNonce: sNonce,
            certSHA256: certHex
        )
        XCTAssertEqual(clientProof.count, 64)
        XCTAssertEqual(serverProof.count, 64)
        XCTAssertTrue(QUICWire.constantTimeEqual(clientProof, clientProofLower))
        XCTAssertFalse(QUICWire.constantTimeEqual(clientProof, wrongTokenProof))
        XCTAssertFalse(QUICWire.constantTimeEqual(clientProof, tamperedCertProof))
        XCTAssertFalse(QUICWire.constantTimeEqual(clientProof, serverProof))

        // 4. ConnectionStatusView transport label shows `· QUIC` only on QUIC
        XCTAssertEqual(
            ConnectionStatusView.formattedTransport(stats: quicStats, fallbackTransport: .lan, wireProtocol: "quic", language: .zhHans),
            "局域网直连 · QUIC"
        )
        XCTAssertEqual(
            ConnectionStatusView.formattedTransport(stats: quicStats, fallbackTransport: .lan, wireProtocol: "quic", language: .en),
            "LAN Direct · QUIC"
        )
        XCTAssertEqual(
            ConnectionStatusView.formattedTransport(stats: legacyStats, fallbackTransport: .lan, wireProtocol: "ws", language: .zhHans),
            "局域网直连"
        )
        XCTAssertEqual(
            ConnectionStatusView.formattedTransport(stats: nil, fallbackTransport: nil, wireProtocol: "quic", language: .zhHans),
            "—"
        )

        // 5. `quicClose` wire decode & non-retry semantics (1008 host disconnect / takeover, 4001, 4029 vs 4008 retryable)
        let closeJSON = Data(#"{"type":"quicClose","code":1008,"reason":"Replaced by another device"}"#.utf8)
        let decodedClose = try JSONDecoder().decode(QUICCloseMessage.self, from: closeJSON)
        XCTAssertEqual(decodedClose.type, "quicClose")
        XCTAssertEqual(decodedClose.code, 1008)
        XCTAssertEqual(decodedClose.reason, "Replaced by another device")

        XCTAssertFalse(RemoteClient.quicCloseFailure(code: 1008, reason: "Disconnected by host").retry)
        XCTAssertFalse(RemoteClient.quicCloseFailure(code: 1008, reason: "Replaced by another device").retry)
        XCTAssertFalse(RemoteClient.quicCloseFailure(code: 4001, reason: "Invalid token").retry)
        XCTAssertFalse(RemoteClient.quicCloseFailure(code: 4029, reason: "Too many attempts").retry)
        XCTAssertTrue(RemoteClient.quicCloseFailure(code: 4008, reason: "Timeout").retry)
    }

    @MainActor
    func testInputFocusDecodingAutoKeyboardCooldownAndSecurePasswordPillPolicy() throws {
        // 1. S2C `inputFocus` decode + RemoteClient state update & reset on disconnect
        let clickJSON = #"{"type":"inputFocus","editable":true,"secure":false,"trigger":"click"}"#
        guard case .inputFocus(let clickMsg) = ServerMessage.decode(from: clickJSON) else {
            return XCTFail("Expected .inputFocus")
        }
        XCTAssertTrue(clickMsg.editable)
        XCTAssertFalse(clickMsg.secure)
        XCTAssertEqual(clickMsg.trigger, "click")

        let securePollJSON = #"{"type":"inputFocus","editable":true,"secure":true,"trigger":"poll"}"#
        guard case .inputFocus(let secureMsg) = ServerMessage.decode(from: securePollJSON) else {
            return XCTFail("Expected secure .inputFocus")
        }
        XCTAssertTrue(secureMsg.secure)
        XCTAssertEqual(secureMsg.trigger, "poll")

        let suiteName = "com.sunwujie.justremote.tests.focus.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 2. Legacy UserPreferences JSON without `autoShowKeyboardOnTextFocus` defaults to `true`, and persists `false`
        defaults.set(Data(#"{"naturalScroll":true}"#.utf8), forKey: "focus.preferences")
        let store = HostStore(userDefaults: defaults, keychain: KeychainStore(service: suiteName), storageKeyPrefix: "focus")
        XCTAssertTrue(store.preferences.autoShowKeyboardOnTextFocus)
        store.preferences.autoShowKeyboardOnTextFocus = false
        let reloaded = HostStore(userDefaults: defaults, keychain: KeychainStore(service: suiteName), storageKeyPrefix: "focus")
        XCTAssertFalse(reloaded.preferences.autoShowKeyboardOnTextFocus)

        let client = RemoteClient(hostStore: store, processArguments: [])
        XCTAssertEqual(client.macInputFocus, .idle)
        client.applyInputFocus(clickMsg)
        XCTAssertEqual(client.macInputFocus.sequence, 1)
        XCTAssertTrue(client.macInputFocus.editable)
        XCTAssertFalse(client.macInputFocus.secure)
        XCTAssertEqual(client.macInputFocus.trigger, "click")

        // 3. Auto-show keyboard gating & 1.2s manual-dismiss cooldown
        let focusEditableClick = client.macInputFocus
        var baseCtx = MacInputFocusPolicy.Context(hasBiometricPassword: true, now: 100.0)
        XCTAssertTrue(MacInputFocusPolicy.shouldAutoShowKeyboard(focus: focusEditableClick, context: baseCtx))

        var disabledPref = baseCtx; disabledPref.preferenceEnabled = false
        XCTAssertFalse(MacInputFocusPolicy.shouldAutoShowKeyboard(focus: focusEditableClick, context: disabledPref))
        var hoverCtx = baseCtx; hoverCtx.isHoverActive = true
        XCTAssertFalse(MacInputFocusPolicy.shouldAutoShowKeyboard(focus: focusEditableClick, context: hoverCtx))

        // Within 1.2s of manual dismiss -> suppressed; after 1.2s -> allowed again
        var recentDismiss = baseCtx; recentDismiss.lastManualDismissAt = 99.5
        XCTAssertFalse(MacInputFocusPolicy.shouldAutoShowKeyboard(focus: focusEditableClick, context: recentDismiss))
        var expiredDismiss = baseCtx; expiredDismiss.lastManualDismissAt = 98.5
        XCTAssertTrue(MacInputFocusPolicy.shouldAutoShowKeyboard(focus: focusEditableClick, context: expiredDismiss))

        // Secure click pops keyboard ONLY when no biometric password is saved
        let secureClick = MacInputFocusState(editable: true, secure: true, trigger: "click", sequence: 2)
        XCTAssertFalse(MacInputFocusPolicy.shouldAutoShowKeyboard(focus: secureClick, context: baseCtx))
        baseCtx.hasBiometricPassword = false
        XCTAssertTrue(MacInputFocusPolicy.shouldAutoShowKeyboard(focus: secureClick, context: baseCtx))

        // Poll trigger NEVER auto-pops keyboard
        client.applyInputFocus(secureMsg)
        XCTAssertFalse(MacInputFocusPolicy.shouldAutoShowKeyboard(focus: client.macInputFocus, context: baseCtx))

        // 4. Compact secure password pill visibility & per-cycle dismissal
        let pillBase = MacInputFocusPolicy.Context(hasBiometricPassword: true)
        XCTAssertTrue(MacInputFocusPolicy.shouldShowSecurePasswordPill(focus: client.macInputFocus, context: pillBase))
        var pillKbd = pillBase; pillKbd.isKeyboardActive = true
        XCTAssertFalse(MacInputFocusPolicy.shouldShowSecurePasswordPill(focus: client.macInputFocus, context: pillKbd))
        var pillLocked = pillBase; pillLocked.isScreenLocked = true
        XCTAssertFalse(MacInputFocusPolicy.shouldShowSecurePasswordPill(focus: client.macInputFocus, context: pillLocked))
        var pillDismissed = pillBase; pillDismissed.dismissedForCurrentSecureCycle = true
        XCTAssertFalse(MacInputFocusPolicy.shouldShowSecurePasswordPill(focus: client.macInputFocus, context: pillDismissed))

        // Disconnect resets macInputFocus cleanly to .idle
        client.disconnect()
        XCTAssertEqual(client.macInputFocus, .idle)

        // 5. Auto-lock on disconnect & cursor visibility protocol decoding + Observe-Only gating + background privacy blur
        let helloWithAutoLockJSON = """
        {"type":"hello","protocolVersion":1,"hostName":"Air","tailscaleRelay":"direct","tailscaleRelayRegion":"","transport":"lan","mockMode":false,"displays":[],"windows":[],"activeTarget":{"type":"display","id":1},"qualityMode":"auto","permissions":{"screenRecording":true,"accessibility":true},"capabilities":{"codecs":["hevc"],"features":["inputFocus","autoLockOnDisconnect","cursorVisibility"]},"autoLockOnDisconnect":true}
        """
        guard case .hello(let autoLockHello) = ServerMessage.decode(from: helloWithAutoLockJSON) else {
            return XCTFail("Expected .hello with autoLockOnDisconnect")
        }
        XCTAssertEqual(autoLockHello.autoLockOnDisconnect, true)
        XCTAssertTrue(autoLockHello.capabilities?.features.contains("autoLockOnDisconnect") == true)
        XCTAssertTrue(autoLockHello.capabilities?.features.contains("cursorVisibility") == true)

        let actionResJSON = #"{"type":"actionResult","name":"setAutoLockOnDisconnect","ok":true,"message":"","autoLockOnDisconnect":true}"#
        guard case .actionResult(let actionRes) = ServerMessage.decode(from: actionResJSON) else {
            return XCTFail("Expected .actionResult with autoLockOnDisconnect")
        }
        XCTAssertEqual(actionRes.autoLockOnDisconnect, true)

        XCTAssertFalse(RemoteClient.isActionAllowedInObserveOnly(.setAutoLockOnDisconnect))
        XCTAssertTrue(RemoteClient.isActionAllowedInObserveOnly(.setCursorVisible))

        client.setAutoLockOnDisconnect(true)
        XCTAssertTrue(client.autoLockOnDisconnect)
        client.disconnect()
        XCTAssertFalse(client.autoLockOnDisconnect)
    }

    @MainActor
    func testPhoneMicPacketizerProtocolStateObserveOnlyAndLifecycle() throws {
        // 1. MicAudioPacketizer exact 20 ms (1920 B) framing across uneven hardware chunks
        var packetizer = MicAudioPacketizer()
        let chunkA = Data(repeating: 0x11, count: 1000)
        XCTAssertTrue(packetizer.appendPCMBytes(chunkA, timestampMs: 1000).isEmpty)

        let chunkB = Data(repeating: 0x22, count: 3000) // total 4000 B -> 2 full 1920 B packets + 160 B remainder
        let packets = packetizer.appendPCMBytes(chunkB, timestampMs: 1020)
        XCTAssertEqual(packets.count, 2)

        let parsed0 = try XCTUnwrap(BinaryFrameParser.parse(packets[0]))
        XCTAssertEqual(parsed0.header.frameType, .micAudio)
        XCTAssertEqual(parsed0.header.encoding, .pcmS16LE)
        XCTAssertEqual(parsed0.header.displayW, 48000)
        XCTAssertEqual(parsed0.header.displayH, 1)
        XCTAssertEqual(parsed0.header.tileX, 0)
        XCTAssertEqual(parsed0.header.tileY, 0)
        XCTAssertEqual(parsed0.header.tileW, 0)
        XCTAssertEqual(parsed0.header.tileH, 0)
        XCTAssertEqual(parsed0.header.frameId, 1)
        XCTAssertEqual(parsed0.header.timestampMs, 1020)
        XCTAssertEqual(parsed0.payload.count, MicAudioPacketizer.bytesPerPacket)
        XCTAssertEqual(parsed0.payload.prefix(1000), chunkA)
        XCTAssertEqual(parsed0.payload.dropFirst(1000), Data(repeating: 0x22, count: 920))

        let parsed1 = try XCTUnwrap(BinaryFrameParser.parse(packets[1]))
        XCTAssertEqual(parsed1.header.frameId, 2)
        XCTAssertEqual(parsed1.header.timestampMs, 1040)
        XCTAssertEqual(parsed1.payload.count, MicAudioPacketizer.bytesPerPacket)

        // 2. Hello & ActionResult `micDriverInstalled` / `micEnabled` decoding + CapsuleActionID.phoneMic metadata
        let helloMicJSON = """
        {"type":"hello","protocolVersion":1,"hostName":"Air","tailscaleRelay":"direct","tailscaleRelayRegion":"","transport":"lan","mockMode":false,"displays":[],"windows":[],"activeTarget":{"type":"display","id":1},"qualityMode":"auto","permissions":{"screenRecording":true,"accessibility":true},"capabilities":{"codecs":["hevc"],"features":["micForwarding"]},"micDriverInstalled":true,"micEnabled":false}
        """
        guard case .hello(let micHello) = ServerMessage.decode(from: helloMicJSON) else {
            return XCTFail("Expected .hello with micDriverInstalled")
        }
        XCTAssertEqual(micHello.micDriverInstalled, true)
        XCTAssertEqual(micHello.micEnabled, false)

        let actionResJSON = #"{"type":"actionResult","name":"setMic","ok":true,"message":"","micDriverInstalled":true,"micEnabled":true}"#
        guard case .actionResult(let micRes) = ServerMessage.decode(from: actionResJSON) else {
            return XCTFail("Expected .actionResult with micEnabled")
        }
        XCTAssertEqual(micRes.micDriverInstalled, true)
        XCTAssertEqual(micRes.micEnabled, true)

        XCTAssertTrue(CapsuleActionID.allBuiltIns.contains(.phoneMic))
        XCTAssertFalse(CapsuleLayoutConfig.defaultLayout.contains(.phoneMic))
        XCTAssertEqual(CapsuleActionID.phoneMic.systemImage(), "waveform.and.mic")
        XCTAssertEqual(CapsuleActionID.phoneMic.localizedTitle(in: .zhHans), "手机麦克风")
        XCTAssertEqual(CapsuleActionID.phoneMic.localizedTitle(in: .en), "Phone Mic")

        // 3. Observe-Only gating, AudioPlayer .playAndRecord coexistence & disconnect reset
        XCTAssertTrue(AudioPlayer.shouldPreserveRecordCategory(currentCategory: .playAndRecord, forcePlaybackCategory: false))
        XCTAssertFalse(AudioPlayer.shouldPreserveRecordCategory(currentCategory: .playAndRecord, forcePlaybackCategory: true))
        XCTAssertFalse(AudioPlayer.shouldPreserveRecordCategory(currentCategory: .playback, forcePlaybackCategory: false))
        XCTAssertFalse(RemoteClient.isActionAllowedInObserveOnly(.setMic))
        let (_, client, _, _) = try makeIsolatedClient(prefix: "mic")
        XCTAssertFalse(client.isMicDriverInstalled)
        XCTAssertFalse(client.isPhoneMicEnabled)
        XCTAssertFalse(client.setPhoneMicEnabled(true), "Disconnected client must reject enabling Phone Mic")
        client.disconnect()
        XCTAssertFalse(client.isPhoneMicEnabled)

        // 4. Hardware AEC multi-channel 24 kHz Float32 -> 48 kHz Mono Int16 LE resampling preserves ch0 amplitude without 1/N dilution
        let inputFormat = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 24_000,
            channels: 2,
            interleaved: false
        ))
        let targetFormat = try XCTUnwrap(AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 48_000,
            channels: 1,
            interleaved: true
        ))
        let converter = try XCTUnwrap(PhoneMicStreamer.makeConverter(from: inputFormat, to: targetFormat))
        XCTAssertEqual(converter.primeMethod, .none)
        XCTAssertEqual(converter.inputFormat.channelCount, 1, "Multi-channel Float32 must extract ch0 into standard Mono before SRC")

        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        var totalSamples = 0
        var peakAbs: Int32 = 0
        for chunkIdx in 0..<4 {
            let inputBuffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 480))
            inputBuffer.frameLength = 480 // 20 ms @ 24 kHz
            let ch0 = try XCTUnwrap(inputBuffer.floatChannelData?[0])
            let ch1 = try XCTUnwrap(inputBuffer.floatChannelData?[1])
            for i in 0..<480 {
                let sampleIdx = Double(chunkIdx * 480 + i)
                ch0[i] = Float(0.8 * sin(2.0 * Double.pi * 440.0 * sampleIdx / 24_000.0))
                ch1[i] = 0 // silent auxiliary / AEC reference channel
            }
            let pcmData = try XCTUnwrap(PhoneMicStreamer.convertToPCMInt16(
                inputBuffer: inputBuffer,
                converter: converter,
                targetFormat: targetFormat,
                sampleRateRatio: ratio
            ))
            let sampleCount = pcmData.count / MemoryLayout<Int16>.size
            totalSamples += sampleCount
            pcmData.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Int16.self)
                for s in samples {
                    peakAbs = max(peakAbs, abs(Int32(s)))
                }
            }
        }
        // 4 * 480 @ 24 kHz = 80 ms -> ~3840 samples @ 48 kHz; ch0 peak 0.8 * 32767 ≈ 26213 (no 1/2 dilution to ~13106)
        XCTAssertGreaterThanOrEqual(totalSamples, 3_600)
        XCTAssertLessThanOrEqual(totalSamples, 4_000)
        XCTAssertGreaterThan(peakAbs, 22_000, "Channel 0 must map 1:1 without 1/N silent-channel attenuation")

        // 4b. Direct 48 kHz multi-channel Float32 fast path (with discrete VoiceProcessingIO-style 4ch layout)
        // extracts & clamps ch0 directly without touching AVAudioConverter
        let discrete4Layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 4))
        let fast48kFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            interleaved: false,
            channelLayout: discrete4Layout
        )
        XCTAssertNotNil(PhoneMicStreamer.makeConverter(from: fast48kFormat, to: targetFormat))
        let fastBuf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fast48kFormat, frameCapacity: 4))
        fastBuf.frameLength = 4
        let fastCh0 = try XCTUnwrap(fastBuf.floatChannelData?[0])
        let fastCh1 = try XCTUnwrap(fastBuf.floatChannelData?[1])
        fastCh0[0] = 0.0
        fastCh0[1] = 0.5
        fastCh0[2] = 1.5   // clamps to +32767
        fastCh0[3] = -1.5  // clamps to -32767
        for i in 0..<4 { fastCh1[i] = 0.0 }
        let directPCM = try XCTUnwrap(PhoneMicStreamer.convertToPCMInt16(
            inputBuffer: fastBuf,
            converter: nil,
            targetFormat: targetFormat,
            sampleRateRatio: 1.0
        ))
        let directSamples: [Int16] = directPCM.withUnsafeBytes { raw in
            Array(raw.bindMemory(to: Int16.self)).map { Int16(littleEndian: $0) }
        }
        XCTAssertEqual(directSamples, [0, 16_384, 32_767, -32_767])

        // 5. Upstream AudioFrameSendQueue absorbs 100 ms (5-packet) installTap bursts with 0 drops & caps backlog at 12 (240 ms)
        XCTAssertEqual(QUICTransportClient.maxPendingAudioFrames, 12)
        var sendQueue = AudioFrameSendQueue()
        var drained: [UInt8] = []
        for idx: UInt8 in 0..<5 {
            if let immediate = sendQueue.enqueue(Data([idx])) {
                drained.append(immediate[0])
            }
        }
        XCTAssertEqual(drained, [0], "First packet dispatches immediately")
        XCTAssertEqual(sendQueue.pending.count, 4, "Remaining 4 burst packets buffer with 0 drops")
        XCTAssertEqual(sendQueue.droppedCount, 0)
        while let next = sendQueue.completeInFlight() {
            drained.append(next[0])
        }
        XCTAssertEqual(drained, [0, 1, 2, 3, 4], "All 5 packets from a 100 ms tap burst must drain in FIFO order")
        XCTAssertFalse(sendQueue.inFlight)

        // Overflow beyond 12 buffered packets drops oldest while preserving the newest 12 packets in order
        var overflowDrained: [UInt8] = []
        for idx: UInt8 in 0..<20 {
            if let immediate = sendQueue.enqueue(Data([idx])) {
                overflowDrained.append(immediate[0])
            }
        }
        XCTAssertEqual(overflowDrained, [0])
        XCTAssertEqual(sendQueue.pending.count, 12)
        XCTAssertEqual(sendQueue.droppedCount, 7) // packets 1...7 dropped; 8...19 kept
        while let next = sendQueue.completeInFlight() {
            overflowDrained.append(next[0])
        }
        XCTAssertEqual(overflowDrained, [0] + Array(UInt8(8)...UInt8(19)))
        XCTAssertFalse(sendQueue.inFlight)

        // reset() clears pending packets and inFlight cleanly on disconnect
        XCTAssertNotNil(sendQueue.enqueue(Data([99])))
        XCTAssertNil(sendQueue.enqueue(Data([100])))
        sendQueue.reset()
        XCTAssertFalse(sendQueue.inFlight)
        XCTAssertTrue(sendQueue.pending.isEmpty)

        // 6. Adaptive PhoneMicGainStage boosts quiet speech into normal Mac mic loudness (~0.30-0.60),
        //    leaves room noise floor (< 0.002) unboosted, and soft-limits loud peaks cleanly (< 0.99, zero hard clip).
        var gainStage = PhoneMicGainStage()
        XCTAssertEqual(gainStage.nextGain(forRawPeak: 0.0005), 1.0, accuracy: 0.01, "Noise floor must stay at unity gain")
        var speechGain: Float = 1.0
        for _ in 0..<12 {
            speechGain = gainStage.nextGain(forRawPeak: 0.035) // quiet speech (~-29 dBFS)
        }
        XCTAssertGreaterThan(speechGain, 8.0, "Quiet speech must ramp smoothly toward target level")
        XCTAssertLessThanOrEqual(speechGain, PhoneMicGainStage.maxGain)
        let boostedPeak = 0.035 * speechGain
        XCTAssertGreaterThan(boostedPeak, 0.30)
        XCTAssertLessThan(boostedPeak, 0.65)

        // Soft limiter is bit-transparent below 0.70 and smoothly bounded below 0.99 even at 10× overload
        XCTAssertEqual(PhoneMicGainStage.softLimit(0.5), 0.5, accuracy: 0.0001)
        XCTAssertEqual(PhoneMicGainStage.softLimit(-0.5), -0.5, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(PhoneMicGainStage.softLimit(10.0), 0.98)
        XCTAssertGreaterThan(PhoneMicGainStage.softLimit(10.0), 0.90)
        XCTAssertGreaterThanOrEqual(PhoneMicGainStage.softLimit(-10.0), -0.98)

        let quietBuf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fast48kFormat, frameCapacity: 4))
        quietBuf.frameLength = 4
        quietBuf.floatChannelData![0][0] = 0.0
        quietBuf.floatChannelData![0][1] = 0.05
        quietBuf.floatChannelData![0][2] = 0.5
        quietBuf.floatChannelData![0][3] = -0.5
        let boostedDirectPCM = try XCTUnwrap(PhoneMicStreamer.convertToPCMInt16(
            inputBuffer: quietBuf,
            converter: nil,
            targetFormat: targetFormat,
            sampleRateRatio: 1.0,
            gain: 6.0
        ))
        let boostedSamples: [Int16] = boostedDirectPCM.withUnsafeBytes { raw in
            Array(raw.bindMemory(to: Int16.self)).map { Int16(littleEndian: $0) }
        }
        XCTAssertEqual(boostedSamples[0], 0)
        XCTAssertEqual(Double(boostedSamples[1]) / 32767.0, 0.30, accuracy: 0.02, "Quiet sample below knee scales linearly by gain")
        XCTAssertGreaterThan(boostedSamples[2], 28_000, "Hot sample above knee stays strong")
        XCTAssertLessThan(boostedSamples[2], 32_500, "Soft limiter prevents harsh full-scale clipping")
        XCTAssertEqual(boostedSamples[3], -boostedSamples[2], accuracy: 2)
        XCTAssertEqual(PhoneMicGainStage.peakAmplitude(of: quietBuf), 0.5, accuracy: 0.0001)

        // 7. Audio interruption pauses capture on `.began` and auto-resumes on `.ended` (without killing mic intent)
        XCTAssertEqual(PhoneMicStreamer.interruptionAction(type: .began, isStreaming: false, isPaused: false), .ignore)
        XCTAssertEqual(PhoneMicStreamer.interruptionAction(type: .began, isStreaming: true, isPaused: false), .pause)
        XCTAssertEqual(PhoneMicStreamer.interruptionAction(type: .began, isStreaming: true, isPaused: true), .ignore)
        XCTAssertEqual(PhoneMicStreamer.interruptionAction(type: .ended, isStreaming: true, isPaused: true), .resume)
        XCTAssertEqual(PhoneMicStreamer.interruptionAction(type: .ended, isStreaming: true, isPaused: false), .ignore)

        // 8. SessionView auto-restores Phone Mic after brief auto-reconnect or seamless WS->QUIC upgrade
        XCTAssertTrue(SessionView.shouldAutoRestorePhoneMic(
            wantsPhoneMicActive: true,
            isConnected: true,
            isObserveOnly: false,
            isMicDriverInstalled: true,
            isPhoneMicEnabled: false,
            isStreaming: true,
            isVoiceDictationListening: false
        ), "WS->QUIC handoff resets Mac micEnabled=false while streaming -> must silently re-assert")
        XCTAssertTrue(SessionView.shouldAutoRestorePhoneMic(
            wantsPhoneMicActive: true,
            isConnected: true,
            isObserveOnly: false,
            isMicDriverInstalled: true,
            isPhoneMicEnabled: false,
            isStreaming: false,
            isVoiceDictationListening: false
        ), "Brief disconnect -> reconnect -> must silently restart capture and notify Mac")
        XCTAssertFalse(SessionView.shouldAutoRestorePhoneMic(
            wantsPhoneMicActive: true,
            isConnected: true,
            isObserveOnly: false,
            isMicDriverInstalled: true,
            isPhoneMicEnabled: true,
            isStreaming: true,
            isVoiceDictationListening: false
        ), "Already active on both sides -> no redundant restore")
        XCTAssertFalse(SessionView.shouldAutoRestorePhoneMic(
            wantsPhoneMicActive: false,
            isConnected: true,
            isObserveOnly: false,
            isMicDriverInstalled: true,
            isPhoneMicEnabled: false,
            isStreaming: false,
            isVoiceDictationListening: false
        ), "Manual off clears intent -> must never auto-restore")
        XCTAssertFalse(SessionView.shouldAutoRestorePhoneMic(
            wantsPhoneMicActive: true,
            isConnected: true,
            isObserveOnly: true,
            isMicDriverInstalled: true,
            isPhoneMicEnabled: false,
            isStreaming: false,
            isVoiceDictationListening: false
        ), "Observe-Only must block Phone Mic auto-restore")
        XCTAssertFalse(SessionView.shouldAutoRestorePhoneMic(
            wantsPhoneMicActive: true,
            isConnected: true,
            isObserveOnly: false,
            isMicDriverInstalled: true,
            isPhoneMicEnabled: false,
            isStreaming: false,
            isVoiceDictationListening: true
        ), "Active built-in VoiceDictation must block Phone Mic auto-restore")
    }

    @MainActor
    func testDirectNativeKeyboardStreamingIMECompositionBackspaceReturnAndManualDismiss() throws {
        let (_, client, _, _) = try makeIsolatedClient(prefix: "kbd")

        var isActive = true
        var manualDismissCount = 0
        let coordinator = NativeKeyboardInputView.Coordinator(
            client: client,
            isActiveBinding: Binding(get: { isActive }, set: { isActive = $0 }),
            onManualDismiss: { manualDismissCount += 1 }
        )
        var sentTexts: [(text: String, submit: Bool)] = []
        var sentCombos: [(key: String, code: String, modifiers: [String])] = []
        coordinator.onTextSent = { text, submit in
            sentTexts.append((text: text, submit: submit))
        }
        coordinator.onKeyComboSent = { key, code, modifiers in
            sentCombos.append((key: key, code: code, modifiers: modifiers))
        }
        let tv = RemoteNativeTextView()
        coordinator.attach(textView: tv)

        // 1. WeChat voice dictation & multi-pass polishing stay 100% local in draft box (ZERO premature/duplicate sends!)
        tv.insertText("今天天气")
        tv.deleteBackward()
        tv.insertText("气真好")
        tv.insertText("，我们去喝咖啡吧。")
        XCTAssertTrue(sentTexts.isEmpty, "Draft text & WeChat voice revisions must stay local until explicitly inserted/sent")
        XCTAssertTrue(sentCombos.isEmpty, "Backspace inside non-empty draft must edit locally, not send Mac Backspace")
        XCTAssertEqual(tv.text, "今天天气真好，我们去喝咖啡吧。")

        // Explicit Insert (`arrow.up`, submit: false) sends the polished sentence ONCE and clears draft
        coordinator.commitDraft(submit: false)
        XCTAssertEqual(sentTexts.count, 1)
        XCTAssertEqual(sentTexts[0].text, "今天天气真好，我们去喝咖啡吧。")
        XCTAssertFalse(sentTexts[0].submit)
        XCTAssertEqual(tv.text, "")

        // 2. Pinyin `markedText` stays local; explicit Insert & Send (`return`, submit: true) commits once with submit=true
        tv.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertEqual(sentTexts.count, 1)
        tv.deleteBackward()
        XCTAssertTrue(sentCombos.isEmpty, "Deleting Pinyin inside markedText must NOT send Mac Backspace")
        tv.setMarkedText("轻远控", selectedRange: NSRange(location: 3, length: 0))
        tv.unmarkText()
        XCTAssertEqual(sentTexts.count, 1, "Unmarking candidate keeps text in draft box for review/editing")
        XCTAssertEqual(tv.text, "轻远控")

        // Pressing Return on iOS keyboard with non-empty draft commits draft + Enter atomically
        let allowReturnWithDraft = coordinator.textView(tv, shouldChangeTextIn: NSRange(location: 3, length: 0), replacementText: "\n")
        XCTAssertFalse(allowReturnWithDraft)
        XCTAssertEqual(sentTexts.count, 2)
        XCTAssertEqual(sentTexts[1].text, "轻远控")
        XCTAssertTrue(sentTexts[1].submit)
        XCTAssertEqual(tv.text, "")

        // 3. When draft is EMPTY (including after zero-length ghost markedText), Backspace forwards directly to Mac
        tv.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        tv.deleteBackward()
        XCTAssertEqual(sentCombos.count, 1)
        XCTAssertEqual(sentCombos[0].code, "Backspace")
        XCTAssertEqual(sentCombos[0].modifiers, [])
        XCTAssertNil(tv.markedTextRange)

        // Sticky modifier + empty Backspace forwards modifier and clears sticky state
        coordinator.toggleModifier("opt")
        tv.deleteBackward()
        XCTAssertEqual(sentCombos.count, 2)
        XCTAssertEqual(sentCombos[1].code, "Backspace")
        XCTAssertEqual(sentCombos[1].modifiers, ["opt"])
        XCTAssertTrue(coordinator.stickyModifiers.isEmpty)

        // 4. Return when draft is EMPTY forwards Enter directly (honoring sticky modifiers)
        coordinator.toggleModifier("cmd")
        let allowCmdReturn = coordinator.textView(tv, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "\n")
        XCTAssertFalse(allowCmdReturn)
        XCTAssertEqual(sentCombos.count, 3)
        XCTAssertEqual(sentCombos[2].code, "Enter")
        XCTAssertEqual(sentCombos[2].modifiers, ["cmd"])
        XCTAssertTrue(coordinator.stickyModifiers.isEmpty)

        let allowPlainReturn = coordinator.textView(tv, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "\n")
        XCTAssertFalse(allowPlainReturn)
        XCTAssertEqual(sentCombos.count, 4)
        XCTAssertEqual(sentCombos[3].code, "Enter")
        XCTAssertEqual(sentCombos[3].modifiers, [])

        // 5. Clear draft & manual dismiss trigger clean cleanup
        tv.insertText("草稿")
        coordinator.clearDraft()
        XCTAssertEqual(tv.text, "")
        XCTAssertEqual(sentTexts.count, 2)

        coordinator.dismissKeyboard()
        XCTAssertEqual(manualDismissCount, 1)
        XCTAssertFalse(isActive)
        XCTAssertEqual(tv.text, "")

        // 6. Composer bar bottom padding tracks keyboard height directly in full-bleed coordinates (zero safe-area squeeze)
        XCTAssertEqual(SessionView.composerBottomPadding(keyboardHeight: 378), 382, accuracy: 0.01)
        XCTAssertEqual(SessionView.composerBottomPadding(keyboardHeight: 250), 254, accuracy: 0.01)
        XCTAssertEqual(SessionView.composerBottomPadding(keyboardHeight: 0), 8, accuracy: 0.01)
        XCTAssertEqual(SessionView.composerBottomPadding(keyboardHeight: 10), 8, accuracy: 0.01)

        // 7. Single-line empty draft uses symmetric `lineHeight + top + bottom` height (zero phantom bottom padding),
        //    long Chinese draft wraps strictly inside proposed width (never pushes buttons off-screen),
        //    and `dismantleUIView` unconditionally clears `inputAccessoryView` so it never leaks to DiscoveryView.
        let expectedSingleLineH = ceil((tv.font?.lineHeight ?? 18) + tv.textContainerInset.top + tv.textContainerInset.bottom)
        tv.frame = CGRect(x: 0, y: 0, width: 240, height: expectedSingleLineH)
        tv.text = ""
        let emptyFitted = NativeKeyboardInputView.fittedSize(
            for: ProposedViewSize(width: 240, height: nil),
            textView: tv
        )
        XCTAssertEqual(emptyFitted.width, 240, accuracy: 0.01)
        XCTAssertEqual(emptyFitted.height, expectedSingleLineH, accuracy: 0.5, "Empty draft uses symmetric lineHeight + insets without artificial 34pt bloat")
        XCTAssertEqual(tv.textContainerInset, UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0))
        XCTAssertEqual(tv.textContainer.lineFragmentPadding, 2, accuracy: 0.01)

        let longText = String(repeating: "这是一段很长的中文测试文本用来验证输入框绝对不会横向撑破屏幕边界", count: 4)
        XCTAssertGreaterThanOrEqual(longText.count, 120)
        tv.text = longText
        let fitted = NativeKeyboardInputView.fittedSize(
            for: ProposedViewSize(width: 240, height: nil),
            textView: tv
        )
        XCTAssertLessThanOrEqual(fitted.width, 240, "Long draft must never exceed proposed width")
        XCTAssertGreaterThan(fitted.height, expectedSingleLineH, "Long draft must wrap vertically across multiple lines")
        XCTAssertLessThanOrEqual(fitted.height, 84, "Wrapped height clamps cleanly at 84pt before scrolling")
        XCTAssertEqual(tv.contentCompressionResistancePriority(for: .horizontal), .defaultLow)
        XCTAssertTrue(tv.textContainer.widthTracksTextView)

        tv.inputAccessoryView = MacKeyboardAccessoryBar(
            onToggleModifier: { _ in },
            onSendKey: { _, _ in },
            onSendBiometricPassword: {},
            onDismiss: {}
        )
        XCTAssertNotNil(tv.inputAccessoryView)
        NativeKeyboardInputView.dismantleUIView(tv, coordinator: coordinator)
        XCTAssertNil(tv.inputAccessoryView, "dismantleUIView must clear inputAccessoryView so it never sticks on DiscoveryView")
    }

    @MainActor
    func testStickyModifierInterceptsMarkedTextShortcutsForChineseIME() {
        let client = RemoteClient()
        var isActive = true
        let coordinator = NativeKeyboardInputView.Coordinator(
            client: client,
            isActiveBinding: Binding(get: { isActive }, set: { isActive = $0 })
        )
        var sentTexts: [String] = []
        var sentCombos: [(key: String, code: String, modifiers: [String])] = []
        coordinator.onTextSent = { text, _ in sentTexts.append(text) }
        coordinator.onKeyComboSent = { key, code, modifiers in
            sentCombos.append((key: key, code: code, modifiers: modifiers))
        }
        let tv = RemoteNativeTextView()
        let bar = MacKeyboardAccessoryBar(
            onToggleModifier: { coordinator.toggleModifier($0) },
            onSendKey: { coordinator.sendAccessoryKey(key: $0, code: $1) },
            onSendBiometricPassword: {},
            onDismiss: {}
        )
        coordinator.accessoryBar = bar
        coordinator.attach(textView: tv)

        // 1. Context-aware MacKeyboardAccessoryBar switches action keys by armed sticky modifiers (zero keyboardType churn)
        XCTAssertEqual(bar.activeKeyGroup, .navigation)
        XCTAssertEqual(bar.visibleActionTitles, ["Esc", "Tab", "←", "↓", "↑", "→"])
        XCTAssertEqual(tv.keyboardType, .default)

        // Verify compact real Auto Layout widths in both portrait (390pt) and unfolded Duo (667pt)
        for containerWidth in [CGFloat(390), CGFloat(667)] {
            bar.frame = CGRect(x: 0, y: 0, width: containerWidth, height: 42)
            for activeMods in [Set<String>(), Set(["cmd"]), Set(["ctrl"])] {
                bar.syncModifiers(activeMods)
                bar.setNeedsLayout()
                bar.layoutIfNeeded()
                let frames = bar.measuredLayoutFrames
                XCTAssertGreaterThan(frames.scrollView.width, 150, "scrollView width at \(containerWidth)")
                for (mod, rect) in frames.modifiers {
                    XCTAssertLessThanOrEqual(rect.width, 38, "modifier \(mod) too wide (\(rect.width)) at \(containerWidth)")
                }
                for item in frames.actions {
                    if item.title == "Space" {
                        XCTAssertLessThanOrEqual(item.frame.width, 58, "Space too wide (\(item.frame.width)) at \(containerWidth)")
                    } else if item.title.count == 1 {
                        XCTAssertLessThanOrEqual(item.frame.width, 38, "key \(item.title) too wide (\(item.frame.width)) at \(containerWidth)")
                    }
                }
            }
        }
        bar.syncModifiers([])

        // Arming ⌘ switches to Command shortcut strip (C, V, A, Z, ...); stacking ⇧ keeps Command strip for ⌘⇧Z
        coordinator.toggleModifier("cmd")
        XCTAssertEqual(tv.keyboardType, .default, "Must not swap keyboardType or trigger reloadInputViews")
        XCTAssertEqual(bar.activeKeyGroup, .command)
        XCTAssertEqual(Array(bar.visibleActionTitles.prefix(5)), ["C", "V", "A", "Z", "X"])
        coordinator.toggleModifier("shift")
        XCTAssertEqual(bar.activeKeyGroup, .command)
        coordinator.sendAccessoryKey(key: "z", code: "KeyZ")
        XCTAssertEqual(sentCombos.count, 1)
        XCTAssertEqual(sentCombos[0].code, "KeyZ")
        XCTAssertEqual(Set(sentCombos[0].modifiers), Set(["cmd", "shift"]))
        XCTAssertTrue(coordinator.stickyModifiers.isEmpty)
        XCTAssertEqual(bar.activeKeyGroup, .navigation, "Must restore navigation keys immediately after combo fires")

        // Arming ⌃ or ⌥ alone switches to Control/Option strip; arming ⇧ alone keeps navigation strip
        coordinator.toggleModifier("ctrl")
        XCTAssertEqual(bar.activeKeyGroup, .controlOrOption)
        XCTAssertEqual(bar.visibleActionTitles, ["←", "↓", "↑", "→", "Space", "Tab", "C", "D", "Esc"])
        coordinator.toggleModifier("ctrl")
        XCTAssertEqual(bar.activeKeyGroup, .navigation)
        coordinator.toggleModifier("shift")
        XCTAssertEqual(bar.activeKeyGroup, .navigation)
        coordinator.toggleModifier("shift")

        // 2. Native Apple Pinyin `setMarkedText("c")` fallback still fires ⌘C directly and keeps buffer empty
        coordinator.toggleModifier("cmd")
        tv.setMarkedText("c", selectedRange: NSRange(location: 1, length: 0))
        XCTAssertEqual(sentCombos.count, 2)
        XCTAssertEqual(sentCombos[1].key, "c")
        XCTAssertEqual(sentCombos[1].code, "KeyC")
        XCTAssertEqual(sentCombos[1].modifiers, ["cmd"])
        XCTAssertTrue(sentTexts.isEmpty)
        XCTAssertTrue(coordinator.stickyModifiers.isEmpty, "Sticky modifiers must auto-clear after firing shortcut")
        XCTAssertEqual(bar.activeKeyGroup, .navigation)
        XCTAssertEqual(tv.text, "")
        XCTAssertNil(tv.markedTextRange)

        // 3. Subsequent normal Chinese Pinyin typing enters markedText composition normally without leaking text
        tv.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0))
        XCTAssertEqual(sentCombos.count, 2)
        XCTAssertTrue(sentTexts.isEmpty)
        XCTAssertEqual(tv.text, "n")
        XCTAssertNotNil(tv.markedTextRange)

        // 4. Multi-character marked text is NOT hijacked even if a sticky modifier is armed
        coordinator.toggleModifier("cmd")
        tv.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertEqual(sentCombos.count, 2)
        XCTAssertTrue(sentTexts.isEmpty)
        XCTAssertEqual(tv.text, "ni")
        XCTAssertEqual(coordinator.stickyModifiers, ["cmd"])

        // 5. Clearing marked text and firing ⌘ + uppercase Z via setMarkedText sends ⌘⇧Z and clears residual state
        tv.setMarkedText("Z", selectedRange: NSRange(location: 1, length: 0))
        XCTAssertEqual(sentCombos.count, 3)
        XCTAssertEqual(sentCombos[2].key, "z")
        XCTAssertEqual(sentCombos[2].code, "KeyZ")
        XCTAssertEqual(Set(sentCombos[2].modifiers), Set(["cmd", "shift"]))
        XCTAssertTrue(sentTexts.isEmpty)
        XCTAssertTrue(coordinator.stickyModifiers.isEmpty)
        XCTAssertEqual(bar.activeKeyGroup, .navigation)
        XCTAssertEqual(tv.text, "")
        XCTAssertNil(tv.markedTextRange)
    }

    @MainActor
    func testMacCursorRendererHandSymbolsAndHotspotAlignment() {
        let pointer = MacCursorRenderer.cursor(for: .pointer)
        XCTAssertEqual(pointer.size, CGSize(width: 24, height: 24))
        XCTAssertEqual(pointer.image.width, 72)
        XCTAssertEqual(pointer.image.height, 72)
        // Index fingertip sits in the upper-left-center of `hand.point.up` (roughly x: 0.25...0.55, y: 0.04...0.25)
        XCTAssertGreaterThan(pointer.anchorPoint.x, 0.25)
        XCTAssertLessThan(pointer.anchorPoint.x, 0.55)
        XCTAssertGreaterThan(pointer.anchorPoint.y, 0.04)
        XCTAssertLessThan(pointer.anchorPoint.y, 0.25)

        let grab = MacCursorRenderer.cursor(for: .grab)
        let grabbing = MacCursorRenderer.cursor(for: .grabbing)
        XCTAssertEqual(grab.size, CGSize(width: 24, height: 24))
        XCTAssertEqual(grabbing.size, CGSize(width: 24, height: 24))
        XCTAssertEqual(grab.anchorPoint.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(grab.anchorPoint.y, 0.5, accuracy: 0.001)
        XCTAssertEqual(grabbing.anchorPoint.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(grabbing.anchorPoint.y, 0.5, accuracy: 0.001)

        // RTT-adaptive cursor echo suppression window: snappy on LAN, absorbs full round-trip on high-RTT DERP, capped at 1.8s
        XCTAssertEqual(RemoteClient.cursorEchoSuppressionWindow(rttMs: nil), 0.16, accuracy: 0.001)
        XCTAssertEqual(RemoteClient.cursorEchoSuppressionWindow(rttMs: 10), 0.16, accuracy: 0.001)
        XCTAssertEqual(RemoteClient.cursorEchoSuppressionWindow(rttMs: 550), 0.925, accuracy: 0.001)
        XCTAssertEqual(RemoteClient.cursorEchoSuppressionWindow(rttMs: 2000), 1.8, accuracy: 0.001)
    }

    func testHoverModifierKeyPolicyHoldChordDoubleTapStickyAndLeftRightDistinction() {
        var policy = HoverModifierKeyPolicy()
        let altLeft = HoverModifierKeyPolicy.Descriptor(key: "Alt", code: "AltLeft", stickyModifier: "opt", isFn: false)
        let altRight = HoverModifierKeyPolicy.Descriptor(key: "Alt", code: "AltRight", stickyModifier: "opt", isFn: false)
        let cmdLeft = HoverModifierKeyPolicy.Descriptor(key: "Meta", code: "MetaLeft", stickyModifier: "cmd", isFn: false)
        let fnKey = HoverModifierKeyPolicy.Descriptor(key: "Fn", code: "Fn", stickyModifier: nil, isFn: true)

        // 1. Long hold (>= 220 ms) on Right Option: real keyDown + keyUp with distinct AltRight code, NO sticky latch!
        XCTAssertTrue(policy.beginPress(altRight, at: 10.0))
        XCTAssertFalse(policy.beginPress(altRight, at: 10.05), "Duplicate press while held must be idempotent")
        XCTAssertTrue(policy.isKeyHighlighted(code: "AltRight", stickyModifier: "opt", isFn: false))
        XCTAssertFalse(policy.isKeyHighlighted(code: "AltLeft", stickyModifier: "opt", isFn: false), "Holding AltRight must not light AltLeft")
        let releasedRightOpt = policy.endPress(code: "AltRight", at: 10.35)
        XCTAssertEqual(releasedRightOpt, altRight)
        XCTAssertNil(policy.endPress(code: "AltRight", at: 10.36), "Duplicate release must be idempotent")
        XCTAssertTrue(policy.stickyModifiers.isEmpty, "Hold >= 220 ms must NOT leave sticky modifier lit")
        XCTAssertTrue(policy.heldCodes.isEmpty)

        // 2. Two-handed chord (< 220 ms hold + tapping C): merges held `cmd` AND does NOT latch sticky on release!
        XCTAssertTrue(policy.beginPress(cmdLeft, at: 20.0))
        let chordMods = policy.consumeForKeyCombo(extraModifiers: [], preserveSticky: false)
        XCTAssertEqual(Set(chordMods), Set(["cmd"]))
        let releasedCmd = policy.endPress(code: "MetaLeft", at: 20.12) // < 220 ms, but chorded!
        XCTAssertEqual(releasedCmd, cmdLeft)
        XCTAssertTrue(policy.stickyModifiers.isEmpty, "Chorded modifier must NOT latch sticky even when held < 220 ms")

        // 3. Short tap (< 220 ms, unchorded) toggles sticky for single-handed combos, and rapid double-tap cleanly unlatches!
        XCTAssertTrue(policy.beginPress(altRight, at: 30.0))
        XCTAssertEqual(policy.endPress(code: "AltRight", at: 30.08), altRight)
        XCTAssertEqual(policy.stickyModifiers, ["opt"])

        // Second rapid tap (double-tap hands-free): emits second full keyDown+keyUp AND clears sticky back off!
        XCTAssertTrue(policy.beginPress(altRight, at: 30.16))
        XCTAssertEqual(policy.endPress(code: "AltRight", at: 30.22), altRight)
        XCTAssertTrue(policy.stickyModifiers.isEmpty)

        // Single-handed tap AltLeft -> tap key consumes sticky modifier
        XCTAssertTrue(policy.beginPress(altLeft, at: 40.0))
        XCTAssertEqual(policy.endPress(code: "AltLeft", at: 40.06), altLeft)
        XCTAssertEqual(policy.stickyModifiers, ["opt"])
        let singleHandMods = policy.consumeForKeyCombo(extraModifiers: [], preserveSticky: false)
        XCTAssertEqual(Set(singleHandMods), Set(["opt"]))
        XCTAssertTrue(policy.stickyModifiers.isEmpty)

        // 4. Fn key: holding activates Fn layer temporarily without latching; short tap toggles `fnLayerActive`
        XCTAssertTrue(policy.beginPress(fnKey, at: 50.0))
        XCTAssertTrue(policy.isFnActive)
        XCTAssertFalse(policy.fnLayerActive)
        XCTAssertEqual(policy.endPress(code: "Fn", at: 50.30), fnKey)
        XCTAssertFalse(policy.isFnActive)
        XCTAssertFalse(policy.fnLayerActive)

        XCTAssertTrue(policy.beginPress(fnKey, at: 51.0))
        XCTAssertEqual(policy.endPress(code: "Fn", at: 51.07), fnKey)
        XCTAssertTrue(policy.fnLayerActive)
        XCTAssertTrue(policy.isFnActive)

        // 5. Forced lifecycle release (`allowStickyToggle: false` / `releaseAllHeld`) emits keyUp & leaves zero stuck state
        XCTAssertTrue(policy.beginPress(altRight, at: 60.0))
        XCTAssertEqual(policy.endPress(code: "AltRight", at: 60.05, allowStickyToggle: false), altRight)
        XCTAssertTrue(policy.stickyModifiers.isEmpty, "Forced cancel must never latch sticky")

        XCTAssertTrue(policy.beginPress(cmdLeft, at: 61.0))
        XCTAssertTrue(policy.beginPress(altRight, at: 61.02))
        let releasedAll = policy.releaseAllHeld(clearStickyAndFn: true)
        XCTAssertEqual(Set(releasedAll.map(\.code)), Set(["MetaLeft", "AltRight"]))
        XCTAssertTrue(policy.releaseAllHeld(clearStickyAndFn: true).isEmpty, "releaseAllHeld must be idempotent")
        XCTAssertTrue(policy.heldCodes.isEmpty)
        XCTAssertTrue(policy.stickyModifiers.isEmpty)
        XCTAssertFalse(policy.fnLayerActive)
    }

    func testCrispMinificationFilterPixelSnappingAndUnzoomedViewportMetadata() {
        // 1. Minification filter: .linear for >=0.55× and invalid/zero geometry; .trilinear ONLY for extreme >1.8× reduction.
        let filterCases: [(Int, CGFloat, CALayerContentsFilter)] = [
            (2560, 740, .linear),
            (3656, 740, .linear),
            (2000, 740, .linear),
            (3840, 512, .trilinear),
            (0, 740, .linear)
        ]
        for (pxW, ptW, expected) in filterCases {
            XCTAssertEqual(
                RemoteCanvasZoomController.preferredMinificationFilter(imagePixelWidth: pxW, layerPointWidth: ptW, screenScale: 3.0),
                expected
            )
        }

        // 2. Physical-pixel grid snapping aligns to exact 1/3pt increments on 3× OLED
        let snapped = RemoteCanvasZoomController.snapToPixelGrid(100.15, screenScale: 3.0)
        XCTAssertEqual(snapped * 3.0, (snapped * 3.0).rounded(), accuracy: 1e-6)

        // 3. Unzoomed ViewportRect preserves full normalized rect (x=0, y=0, w=1, h=1) while reporting full canvas cssW/cssH/dpr/zoom
        let unzoomed = RemoteCanvasZoomController.unzoomedViewportRect(
            canvasWidth: 740,
            canvasHeight: 540,
            screenScale: 3.0,
            zoomScale: 1.0
        )
        XCTAssertEqual(unzoomed.x, 0)
        XCTAssertEqual(unzoomed.y, 0)
        XCTAssertEqual(unzoomed.w, 1)
        XCTAssertEqual(unzoomed.h, 1)
        XCTAssertEqual(unzoomed.cssW, 740)
        XCTAssertEqual(unzoomed.cssH, 540)
        XCTAssertEqual(unzoomed.dpr, 3.0)
        XCTAssertEqual(unzoomed.zoom, 1.0)

        // Zero-size canvas degrades safely to .full
        let empty = RemoteCanvasZoomController.unzoomedViewportRect(
            canvasWidth: 0,
            canvasHeight: 0,
            screenScale: 3.0
        )
        XCTAssertEqual(empty, .full)

        // 4. Zoomed viewport reports full canvas height (never clipped by software keyboard occlusion)
        let zoomed = RemoteCanvasZoomController.visibleViewportRect(
            canvasSize: CGSize(width: 740, height: 540),
            baseSize: CGSize(width: 740, height: 540),
            zoomScale: 1.5,
            panOffset: CGPoint(x: 0, y: -135),
            screenScale: 3.0
        )
        XCTAssertEqual(zoomed.cssH ?? 0, 540, accuracy: 0.5)
        XCTAssertEqual(zoomed.y + zoomed.h, 1.0, accuracy: 0.01, "Bottom input area must stay inside zoomed viewport")
    }

    func testRTTDrivenFilePacingAndParallelProbeCandidateSelection() async {
        // 1. Transport-agnostic RTT-driven file chunk pacing (2...12 ms), keyframe recovery cooldown & LAN/WAN QUIC timeout
        XCTAssertEqual(RemoteClient.fileChunkPacingNanoseconds(rttMs: nil), 2_000_000)
        XCTAssertEqual(RemoteClient.fileChunkPacingNanoseconds(rttMs: 5), 2_000_000)
        XCTAssertEqual(RemoteClient.fileChunkPacingNanoseconds(rttMs: 40), 4_800_000)
        XCTAssertEqual(RemoteClient.fileChunkPacingNanoseconds(rttMs: 150), 12_000_000)

        XCTAssertEqual(RemoteClient.recoveryKeyframeCooldownSeconds(rttMs: nil), 0.35, accuracy: 0.001)
        XCTAssertEqual(RemoteClient.recoveryKeyframeCooldownSeconds(rttMs: 10), 0.35, accuracy: 0.001)
        XCTAssertEqual(RemoteClient.recoveryKeyframeCooldownSeconds(rttMs: 600), 0.90, accuracy: 0.001)
        XCTAssertEqual(RemoteClient.recoveryKeyframeCooldownSeconds(rttMs: 3000), 2.5, accuracy: 0.001)

        XCTAssertEqual(RemoteClient.quicConnectTimeoutMilliseconds(isLocal: true), 1500)
        XCTAssertEqual(RemoteClient.quicConnectTimeoutMilliseconds(isLocal: false), 3000)

        // Probe timeouts & pure-cellular candidate filtering
        XCTAssertEqual(RemoteClient.probeTimeoutSeconds(isLocal: true, isPureCellular: false), 1.4, accuracy: 0.001)
        XCTAssertEqual(RemoteClient.probeTimeoutSeconds(isLocal: true, isPureCellular: true), 1.4, accuracy: 0.001)
        XCTAssertEqual(RemoteClient.probeTimeoutSeconds(isLocal: false, isPureCellular: false), 3.0, accuracy: 0.001)
        XCTAssertEqual(RemoteClient.probeTimeoutSeconds(isLocal: false, isPureCellular: true), 3.5, accuracy: 0.001)

        let lan = SavedMacHost.ProbeCandidate(baseURL: "http://192.168.1.42:9876", transport: .lan)
        let bonjour = SavedMacHost.ProbeCandidate(baseURL: "http://my-mac.local:9876", transport: .bonjour)
        let ts = SavedMacHost.ProbeCandidate(baseURL: "http://100.88.12.34:9876", transport: .tailscale)

        XCTAssertEqual(RemoteClient.filteredProbeCandidates([lan, bonjour, ts], isPureCellular: false), [lan, bonjour, ts])
        XCTAssertEqual(RemoteClient.filteredProbeCandidates([lan, bonjour, ts], isPureCellular: true), [ts])
        XCTAssertEqual(RemoteClient.filteredProbeCandidates([lan, bonjour], isPureCellular: true), [lan, bonjour])

        // 2. Tailscale replies fast while Wi-Fi wakes slightly later inside grace window -> LAN still wins!
        let lanWinsGrace = await RemoteClient.selectBestCandidate(
            candidates: [lan, ts],
            preferLocal: true,
            lanGraceNanoseconds: 200_000_000
        ) { candidate, timeout in
            if candidate.transport == .lan {
                XCTAssertEqual(timeout, 1.4, accuracy: 0.01)
                try? await Task.sleep(for: .milliseconds(40))
                return true
            } else {
                XCTAssertEqual(timeout, 3.0, accuracy: 0.01)
                return true
            }
        }
        XCTAssertEqual(lanWinsGrace, lan)

        // 3. Tailscale replies fast while LAN fails/hangs past grace -> falls back promptly to Tailscale!
        let tsFallbackAfterGrace = await RemoteClient.selectBestCandidate(
            candidates: [lan, ts],
            preferLocal: true,
            lanGraceNanoseconds: 40_000_000
        ) { candidate, _ in
            if candidate.transport == .lan {
                try? await Task.sleep(for: .milliseconds(250))
                return true
            }
            return true
        }
        XCTAssertEqual(tsFallbackAfterGrace, ts)

        // 4. Pure cellular (`preferLocal: false`) returns Tailscale immediately without waiting for LAN
        let cellularImmediate = await RemoteClient.selectBestCandidate(
            candidates: [ts, lan],
            preferLocal: false,
            lanGraceNanoseconds: 350_000_000
        ) { candidate, _ in
            if candidate.transport == .lan {
                try? await Task.sleep(for: .milliseconds(250))
                return true
            }
            return true
        }
        XCTAssertEqual(cellularImmediate, ts)

        // 5. All candidates unreachable -> returns nil cleanly
        let noneReachable = await RemoteClient.selectBestCandidate(
            candidates: [lan, ts],
            preferLocal: true,
            lanGraceNanoseconds: 40_000_000
        ) { _, _ in false }
        XCTAssertNil(noneReachable)
    }

    func testQOILZFSEBitExactRoundTripCrispPatchAndCorruptionSafety() throws {
        // Compact 8×1 QOI stream exercising all 6 opcodes (RGB, RUN, DIFF, LUMA, RGBA, INDEX)
        let w = 8, h = 1
        var qoi = Data([0x71, 0x6F, 0x69, 0x66, 0, 0, 0, 8, 0, 0, 0, 1, 4, 0])
        qoi.append(contentsOf: [
            0xFE, 40, 120, 220,     // pixel 0: RGB -> index[9]
            0xC1,                    // pixels 1..2: RUN(2)
            0x79,                    // pixel 3: DIFF(+1, 0, -1) -> (41, 120, 219, 255)
            0xAA, 0xA6,              // pixel 4: LUMA(dg=+10, dr-dg=+2, db-dg=-2) -> (53, 130, 227, 255)
            0xFF, 200, 100, 50, 128, // pixel 5: RGBA
            9,                       // pixel 6: INDEX(9) -> (40, 120, 220, 255)
            0xFE, 10, 20, 30,        // pixel 7: RGB
            0, 0, 0, 0, 0, 0, 0, 1   // end marker
        ])
        let srcRGBA: [UInt8] = [
            40, 120, 220, 255,
            40, 120, 220, 255,
            40, 120, 220, 255,
            41, 120, 219, 255,
            53, 130, 227, 255,
            200, 100, 50, 128,
            40, 120, 220, 255,
            10, 20, 30, 255
        ]
        let wirePayload = try compressLZFSEWithLengthPrefix(qoi)
        let decodedImage = try XCTUnwrap(HardwareVideoDecoder.decodeQOILZFSE(from: wirePayload))
        XCTAssertEqual(decodedImage.width, w)
        XCTAssertEqual(decodedImage.height, h)
        let decodedData = try XCTUnwrap(decodedImage.dataProvider?.data as Data?)
        XCTAssertEqual(decodedData.count, srcRGBA.count)
        for i in stride(from: 0, to: srcRGBA.count, by: 4) {
            XCTAssertEqual(decodedData[i], srcRGBA[i], "R mismatch at pixel \(i / 4)")
            XCTAssertEqual(decodedData[i + 1], srcRGBA[i + 1], "G mismatch at pixel \(i / 4)")
            XCTAssertEqual(decodedData[i + 2], srcRGBA[i + 2], "B mismatch at pixel \(i / 4)")
        }

        // Verify HardwareVideoDecoder handles encoding = .qoiLzfse (7) in BOTH .crispTile and .dirtyRectPatch
        let decoder = HardwareVideoDecoder()
        let crispHeader = BinaryFrameHeader(
            frameType: .crispTile,
            encoding: .qoiLzfse,
            flags: 0x01,
            frameId: 500,
            displayW: 128,
            displayH: 128,
            tileX: 0,
            tileY: 0,
            tileW: 128,
            tileH: 128,
            timestampMs: 1_000
        )
        let crispWire = BinaryFrameParser.encode(header: crispHeader, payload: wirePayload)
        let parsedCrisp = try XCTUnwrap(BinaryFrameParser.parse(crispWire))
        XCTAssertEqual(parsedCrisp.header.encoding, .qoiLzfse)
        guard case .crispTile(let tileImg, _, _, _) = decoder.decode(frame: parsedCrisp) else {
            return XCTFail("Expected .crispTile for qoiLzfse")
        }
        XCTAssertEqual(tileImg.width, w)

        let patchHeader = BinaryFrameHeader(
            frameType: .dirtyRectPatch,
            encoding: .qoiLzfse,
            flags: 0x01,
            frameId: 501,
            displayW: 128,
            displayH: 128,
            tileX: 16,
            tileY: 16,
            tileW: 16,
            tileH: 8,
            timestampMs: 1_020
        )
        let patchEvent = decoder.decode(frame: ParsedBinaryFrame(header: patchHeader, payload: wirePayload))
        guard case .crispPatch(let patchImg, _, _, _) = patchEvent else {
            return XCTFail("Expected .crispPatch for qoiLzfse micro-dirty patch")
        }
        XCTAssertEqual(patchImg.width, w)
        XCTAssertEqual(patchImg.height, h)

        // Corruption & bounds safety: empty, truncated, oversized header, bad magic, truncated QOI ops
        XCTAssertNil(HardwareVideoDecoder.decodeQOILZFSE(from: Data()))
        XCTAssertNil(HardwareVideoDecoder.decodeQOILZFSE(from: Data([0, 0, 0, 22])))
        XCTAssertNil(HardwareVideoDecoder.decodeQOILZFSE(from: Data([0x05, 0x00, 0x00, 0x00, 0x01, 0x02]))) // > 64 MB
        XCTAssertNil(HardwareVideoDecoder.decodeQOILZFSE(from: wirePayload.prefix(max(5, wirePayload.count / 2))))
        let badMagicRaw = Data("xxxx".utf8) + Data(repeating: 0, count: 17) + Data([1])
        let badMagicPayload = try compressLZFSEWithLengthPrefix(badMagicRaw)
        XCTAssertNil(HardwareVideoDecoder.decodeQOILZFSE(from: badMagicPayload))
        var truncatedQOI = Data([0x71, 0x6F, 0x69, 0x66, 0, 0, 0, 16, 0, 0, 0, 8, 4, 0, 0xFE, 1, 2])
        truncatedQOI.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 1])
        XCTAssertNil(HardwareVideoDecoder.decodeQOILZFSE(from: try compressLZFSEWithLengthPrefix(truncatedQOI)))

        // Runtime HEVC HW probe rejects malformed base64 and executes cleanly on host/simulator
        XCTAssertFalse(HardwareVideoDecoder.probeHEVCHardwareDecode(annexBBase64: "not-valid-base64"))
        _ = HardwareVideoDecoder.hardwareDecodeCapabilities()
    }

    @MainActor
    func testWave1P0P1RegressionsAndSharedPrimitives() async throws {
        // 1. P0 AudioPlayer playerNode.play() guard requires both running engine & configured graph
        XCTAssertFalse(AudioPlayer.canStartPlayerNode(engineRunning: false, isGraphConfigured: false))
        XCTAssertFalse(AudioPlayer.canStartPlayerNode(engineRunning: false, isGraphConfigured: true))
        XCTAssertFalse(AudioPlayer.canStartPlayerNode(engineRunning: true, isGraphConfigured: false))
        XCTAssertTrue(AudioPlayer.canStartPlayerNode(engineRunning: true, isGraphConfigured: true))

        // 2. AudioSessionLifecycle.RecordSessionLease guarantees restore after activation and never double-restores
        var lease = AudioSessionLifecycle.RecordSessionLease()
        XCTAssertFalse(lease.consumeRestoreNeeded(restoreAudioSession: true), "Inactive lease must not restore audio session")
        lease.markActivated()
        XCTAssertTrue(lease.consumeRestoreNeeded(restoreAudioSession: true), "Active lease must restore once")
        XCTAssertFalse(lease.consumeRestoreNeeded(restoreAudioSession: true), "Consumed lease must not double-restore")
        lease.markActivated()
        XCTAssertFalse(lease.consumeRestoreNeeded(restoreAudioSession: false), "Handoff release skips restore")
        XCTAssertFalse(lease.didActivateAudioSession)

        // 3. Observe-only permits disabling Phone Mic (`enabled=false`) while blocking enabling (`enabled=true`)
        XCTAssertTrue(RemoteClient.isActionAllowedInObserveOnly(.setMic, params: ["enabled": "false"]))
        XCTAssertFalse(RemoteClient.isActionAllowedInObserveOnly(.setMic, params: ["enabled": "true"]))
        XCTAssertFalse(RemoteClient.isActionAllowedInObserveOnly(.setMic))

        // 4. Single-candidate `selectBestCandidate` probes the candidate (enabling single-address WoL on failure)
        let singleLAN = SavedMacHost.ProbeCandidate(baseURL: "http://192.168.1.50:9876", transport: .lan)
        let probedFail = await RemoteClient.selectBestCandidate(candidates: [singleLAN]) { _, _ in false }
        XCTAssertNil(probedFail, "Single-candidate failure must return nil so Zero-Config WoL fires")
        let probedOK = await RemoteClient.selectBestCandidate(candidates: [singleLAN]) { _, _ in true }
        XCTAssertEqual(probedOK, singleLAN)

        // 5. QUIC stale crisp tile rejection tracks fast-path `lastVideoFrameId` even when `lastBaseFrameId == 0`,
        // while adapting cursor-blink lag tolerance to 1 RTT of 60fps frames (1...4) when no crisp tile is active.
        XCTAssertFalse(
            RemoteClient.shouldAcceptCrispTile(
                tileFrameId: 42,
                isForced: false,
                lastBaseFrameId: 0,
                lastVideoFrameId: 50
            ),
            "Stale crisp tile far behind fast-path video frame must be dropped"
        )
        // 10ms LAN -> maxLag = 1 frame
        XCTAssertTrue(
            RemoteClient.shouldAcceptCrispTile(
                tileFrameId: 49,
                isForced: false,
                lastBaseFrameId: 0,
                lastVideoFrameId: 50,
                hasActiveCrispTile: false,
                rttMs: 10
            ),
            "10ms LAN allows 1 frame of concurrent video lag when no crisp tile is active"
        )
        XCTAssertFalse(
            RemoteClient.shouldAcceptCrispTile(
                tileFrameId: 48,
                isForced: false,
                lastBaseFrameId: 0,
                lastVideoFrameId: 50,
                hasActiveCrispTile: false,
                rttMs: 10
            ),
            "10ms LAN drops crisp tile lagging 2 frames"
        )
        // 30ms Tailscale / default nil -> maxLag = 2 frames
        XCTAssertTrue(
            RemoteClient.shouldAcceptCrispTile(
                tileFrameId: 48,
                isForced: false,
                lastBaseFrameId: 0,
                lastVideoFrameId: 50,
                hasActiveCrispTile: false,
                rttMs: 30
            )
        )
        XCTAssertFalse(
            RemoteClient.shouldAcceptCrispTile(
                tileFrameId: 47,
                isForced: false,
                lastBaseFrameId: 0,
                lastVideoFrameId: 50,
                hasActiveCrispTile: false,
                rttMs: 30
            )
        )
        // 60ms / 150ms high-RTT -> capped at maxLag = 4 frames
        XCTAssertTrue(
            RemoteClient.shouldAcceptCrispTile(
                tileFrameId: 46,
                isForced: false,
                lastBaseFrameId: 0,
                lastVideoFrameId: 50,
                hasActiveCrispTile: false,
                rttMs: 60
            )
        )
        XCTAssertFalse(
            RemoteClient.shouldAcceptCrispTile(
                tileFrameId: 45,
                isForced: false,
                lastBaseFrameId: 0,
                lastVideoFrameId: 50,
                hasActiveCrispTile: false,
                rttMs: 150
            ),
            "High RTT tolerance is capped at 4 frames so fast scrolling still drops stale crisp tiles"
        )
        XCTAssertFalse(
            RemoteClient.shouldAcceptCrispTile(
                tileFrameId: 49,
                isForced: false,
                lastBaseFrameId: 0,
                lastVideoFrameId: 50,
                hasActiveCrispTile: true,
                rttMs: 60
            ),
            "When a crisp tile is already active, enforce strict >= frame ordering regardless of RTT"
        )
        XCTAssertTrue(
            RemoteClient.shouldAcceptCrispTile(
                tileFrameId: 42,
                isForced: true,
                lastBaseFrameId: 0,
                lastVideoFrameId: 50,
                hasActiveCrispTile: true,
                rttMs: 10
            ),
            "Forced crisp tile must still be accepted"
        )
        XCTAssertTrue(
            RemoteClient.shouldAcceptCrispTile(
                tileFrameId: 55,
                isForced: false,
                lastBaseFrameId: 40,
                lastVideoFrameId: 50,
                hasActiveCrispTile: true,
                rttMs: 10
            )
        )
        // Display adaptation timeout scales continuously with measured RTT (2.0s LAN -> 3.9s at 600ms DERP -> 5.0s cap)
        XCTAssertEqual(RemoteClient.displayAdaptationTimeoutSeconds(rttMs: nil), 2.0, accuracy: 0.001)
        XCTAssertEqual(RemoteClient.displayAdaptationTimeoutSeconds(rttMs: 15), 2.0, accuracy: 0.001)
        XCTAssertEqual(RemoteClient.displayAdaptationTimeoutSeconds(rttMs: 600), 3.9, accuracy: 0.001)
        XCTAssertEqual(RemoteClient.displayAdaptationTimeoutSeconds(rttMs: 1_200), 5.0, accuracy: 0.001)

        // 6. Path-traversal `offer.id` is sanitized cleanly inside `JustRemoteInbox`
        XCTAssertEqual(RemoteClient.sanitizeIncomingFileName("../../outside"), "outside")
        XCTAssertEqual(RemoteClient.sanitizeIncomingFileName(".."), "JustRemoteFile")
        let (_, client, _, _) = try makeIsolatedClient(prefix: "w1inbox")
        let evilOffer = ClipboardFileOfferMessage(
            type: "clipboardFileOffer",
            id: "../../escape",
            fileName: "../secret.txt",
            totalBytes: 4
        )
        client.beginIncomingFileTransfer(for: evilOffer, sendRequest: false)
        client.handleIncomingFileChunk(FileFetchChunkMessage(
            type: "fileFetchChunk",
            id: "../../escape",
            index: 0,
            totalChunks: 1,
            dataBase64: Data("test".utf8).base64EncodedString()
        ))
        client.handleIncomingFileResult(FileFetchResultMessage(
            type: "fileFetchResult",
            id: "../../escape",
            ok: true,
            message: "",
            sha256: nil
        ))
        let receivedURL = try XCTUnwrap(client.receivedMacFileURL)
        let inboxRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("JustRemoteInbox", isDirectory: true)
            .standardizedFileURL.path
        XCTAssertTrue(
            receivedURL.standardizedFileURL.path.hasPrefix(inboxRoot + "/"),
            "Incoming file must stay strictly inside JustRemoteInbox: \(receivedURL.path)"
        )
        client.clearReceivedMacFile()

        // 7. iPhone Duo HingePostureObserver: horizontal tabletop -> flat unfold restores full-screen immediately,
        //    vertical book fold stays full-screen, and `.zero` crease falls back to landscape orientation.
        let horizontalCrease = CGRect(x: 0, y: 330, width: 850, height: 12)
        let verticalCrease = CGRect(x: 330, y: 0, width: 12, height: 850)
        XCTAssertTrue(HingePostureObserver.isTabletopPosture(
            isPartiallyOpen: true,
            creaseFrame: horizontalCrease,
            isLandscapeFallback: false
        ), "Horizontal crease while partially open enters tabletop hover mode")
        XCTAssertFalse(HingePostureObserver.isTabletopPosture(
            isPartiallyOpen: false,
            creaseFrame: horizontalCrease,
            isLandscapeFallback: true
        ), "Unfolding flat immediately exits tabletop mode even if stale crease/landscape remain")
        XCTAssertFalse(HingePostureObserver.isTabletopPosture(
            isPartiallyOpen: true,
            creaseFrame: verticalCrease,
            isLandscapeFallback: true
        ), "Vertical book-mode crease stays full-screen")
        XCTAssertTrue(HingePostureObserver.isTabletopPosture(
            isPartiallyOpen: true,
            creaseFrame: .zero,
            isLandscapeFallback: true
        ), "Zero crease falls back to landscape orientation while partially open")
        XCTAssertFalse(HingePostureObserver.isTabletopPosture(
            isPartiallyOpen: true,
            creaseFrame: .zero,
            isLandscapeFallback: false
        ), "Zero crease in portrait stays full-screen")

        // 8. Shared JustRemoteProtocol constants & aligned 0.80 bps/px legibility floor + CapsuleShortcutFormatter.format
        XCTAssertEqual(JustRemoteProtocol.maxFileTransferBytes, 50 * 1024 * 1024)
        XCTAssertEqual(JustRemoteProtocol.fileTransferChunkBytes, 512 * 1024)
        XCTAssertEqual(JustRemoteProtocol.maxClipboardImageBytes, 6 * 1024 * 1024)
        XCTAssertEqual(JustRemoteProtocol.clamp01(-0.5), 0.0, accuracy: 0.0001)
        XCTAssertEqual(JustRemoteProtocol.clamp01(0.42), 0.42, accuracy: 0.0001)
        XCTAssertEqual(JustRemoteProtocol.clamp01(1.8), 1.0, accuracy: 0.0001)
        XCTAssertEqual(JustRemoteProtocol.minLegibleBitrateBps(width: 800, height: 600), 400_000)
        XCTAssertEqual(JustRemoteProtocol.minLegibleBitrateBps(width: 1440, height: 1012), 1_165_824)
        XCTAssertEqual(JustRemoteProtocol.minLegibleBitrateBps(width: 1920, height: 1350), 2_073_600)
        XCTAssertEqual(JustRemoteProtocol.minLegibleBitrateBps(width: 3840, height: 2400), 2_500_000)
        XCTAssertEqual(
            CapsuleShortcutFormatter.format(modifiers: ["cmd", "shift", "opt", "ctrl"], glyph: "S"),
            "⌃⌥⇧⌘S"
        )

        // 9. Observe-Only blocks sendMouseDown but allows sendMouseUp so pressed hardware/indirect buttons never stick
        let (_, obsClient, _, _) = try makeIsolatedClient(prefix: "w3obs")
        var recordedControlMessages: [String] = []
        obsClient.onSendControlForTesting = { json in
            recordedControlMessages.append(json)
        }
        obsClient.isObserveOnly = true
        obsClient.sendMouseDown(nx: 0.5, ny: 0.5, button: .left)
        XCTAssertTrue(recordedControlMessages.isEmpty, "sendMouseDown must remain blocked in Observe-Only")
        obsClient.sendMouseUp(nx: 0.5, ny: 0.5, button: .left)
        XCTAssertEqual(recordedControlMessages.count, 1, "sendMouseUp must pass through Observe-Only to release stuck drags")
        XCTAssertTrue(recordedControlMessages[0].contains("\"mouseUp\""))

        // 10. UIKit teardown clears every client callback on both RemoteCanvasViewController & ForceTouchTrackpadSurface
        let canvasZoom = RemoteCanvasZoomController()
        let canvasVC = RemoteCanvasViewController(client: obsClient, zoomController: canvasZoom)
        _ = canvasVC.view
        canvasVC.beginAppearanceTransition(true, animated: false)
        canvasVC.endAppearanceTransition()
        XCTAssertNotNil(obsClient.onFrameImageUpdate)
        XCTAssertNotNil(obsClient.onCursorUpdate)
        XCTAssertNotNil(obsClient.cancelCanvasInput)
        XCTAssertNotNil(obsClient.onPiPAudioSessionActivated)
        canvasVC.stopPictureInPictureIfActive()
        XCTAssertNil(obsClient.onFrameImageUpdate)
        XCTAssertNil(obsClient.onCrispPatch)
        XCTAssertNil(obsClient.onCursorUpdate)
        XCTAssertNil(obsClient.onRequiresDisplayLayerFlush)
        XCTAssertNil(obsClient.onVisualRipple)
        XCTAssertNil(obsClient.onCanvasPinch)
        XCTAssertNil(obsClient.onCanvasPan)
        XCTAssertNil(obsClient.cancelCanvasInput)
        XCTAssertNil(obsClient.onPiPAudioSessionActivated)

        let trackpadSurface = ForceTouchTrackpadSurface(client: obsClient)
        XCTAssertNotNil(obsClient.cancelTrackpadInput)
        trackpadSurface.detachTrackpadCallbacks()
        XCTAssertNil(obsClient.cancelTrackpadInput)

        // 11. `helloEpoch` increments monotonically on every `.hello` (enabling WS->QUIC state sync in SessionView)
        //     and RemoteClient no longer sends a competing `setCursorVisible` inside `.hello`.
        recordedControlMessages.removeAll()
        obsClient.isObserveOnly = false
        let helloJSON = """
        {"type":"hello","protocolVersion":1,"hostName":"TestMac","tailscaleRelay":"direct","tailscaleRelayRegion":"","transport":"lan","wireProtocol":"quic","mockMode":true,"displays":[],"windows":[],"activeTarget":{"type":"display","id":1},"qualityMode":"auto","permissions":{"screenRecording":true,"accessibility":true},"capabilities":{"codecs":[],"features":["cursorVisibility","windowFocusMode"]}}
        """
        XCTAssertEqual(obsClient.helloEpoch, 0)
        obsClient.handleTextMessage(helloJSON, nonce: 0)
        XCTAssertEqual(obsClient.helloEpoch, 1)
        obsClient.handleTextMessage(helloJSON, nonce: 0)
        XCTAssertEqual(obsClient.helloEpoch, 2)
        XCTAssertFalse(
            recordedControlMessages.contains(where: { $0.contains("\"setCursorVisible\"") }),
            "SessionView is the single source of truth for cursor visibility across hello/WS->QUIC handoffs"
        )

        // 7. Shared `CanvasGeometry` aspect-fit, normalized point, pan clamp, and viewport rect
        let fit = CanvasGeometry.aspectFitRect(
            videoDimensions: CGSize(width: 1920, height: 1080),
            in: CGSize(width: 400, height: 400),
            screenScale: 2.0
        )
        XCTAssertEqual(fit.width, 400, accuracy: 0.5)
        XCTAssertEqual(fit.height, 225, accuracy: 0.5)
        let geom = CanvasGeometry(
            boundsSize: CGSize(width: 400, height: 400),
            baseSize: fit.size,
            zoomScale: 2.0,
            panOffset: .zero,
            keyboardOcclusionHeight: 0
        )
        let centerNorm = try XCTUnwrap(geom.normalizedPoint(for: CGPoint(x: 200, y: 200)))
        XCTAssertEqual(centerNorm.0, 0.5, accuracy: 0.01)
        XCTAssertEqual(centerNorm.1, 0.5, accuracy: 0.01)
        let clamped = geom.clampedPan(CGPoint(x: 999, y: -999))
        XCTAssertEqual(clamped.x, 200, accuracy: 0.5)
        let vp = geom.visibleViewportRect(screenScale: 2.0)
        XCTAssertEqual(vp.x, 0.25, accuracy: 0.01)
        XCTAssertEqual(vp.w, 0.50, accuracy: 0.01)

        // 8. Unified `ANSIKeyMap` shifted symbols route with sticky modifiers (`⌘+`, `⌘?`, `⌘{`, `⌘_`)
        let shiftedCases: [(Character, String, String)] = [
            ("+", "=", "Equal"),
            ("_", "-", "Minus"),
            ("?", "/", "Slash"),
            ("{", "[", "BracketLeft"),
            ("}", "]", "BracketRight"),
            ("|", "\\", "Backslash"),
            (":", ";", "Semicolon"),
            ("\"", "'", "Quote"),
            ("<", ",", "Comma"),
            (">", ".", "Period"),
            ("~", "`", "Backquote"),
            ("!", "1", "Digit1"),
            ("@", "2", "Digit2"),
            (")", "0", "Digit0"),
        ]
        for (symbol, expectedKey, expectedCode) in shiftedCases {
            let mapped = try XCTUnwrap(ANSIKeyMap.mapASCII(symbol), "Missing ANSI mapping for \(symbol)")
            XCTAssertEqual(mapped.key, expectedKey)
            XCTAssertEqual(mapped.code, expectedCode)
            XCTAssertTrue(mapped.requiresShift)
        }
        let routedPlus = NativeKeyboardRouter.route(committed: "+", stickyModifiers: ["cmd"])
        XCTAssertEqual(routedPlus.events, [.keyCombo(key: "=", code: "Equal", modifiers: ["cmd", "shift"])])
        XCTAssertTrue(routedPlus.shouldClearStickyModifiers)

        // 9. Backward-compatible `UserPreferences` decoding ignores removed legacy keys & legacy `.hostAction` quick items
        let legacyRemovedKeysJSON = """
        {
          "trackpadSensitivity": 1.6,
          "naturalScroll": false,
          "threeFingerDragEnabled": false,
          "hapticsEnabled": false,
          "gestureMappings": {"fourFingerSpread": "missionControl"},
          "customQuickItems": [
            {"id":"old.host","title":"Old","symbol":"star","kind":{"hostAction":{"_0":"missionControl"}}},
            {"id":"keep.1","title":"⌘K","symbol":"command","kind":{"shortcut":{"key":"k","code":"KeyK","modifiers":["cmd"]}}}
          ]
        }
        """
        let decodedLegacy = try JSONDecoder().decode(UserPreferences.self, from: Data(legacyRemovedKeysJSON.utf8))
        XCTAssertEqual(decodedLegacy.trackpadSensitivity, 1.6, accuracy: 0.001)
        XCTAssertFalse(decodedLegacy.naturalScroll)
        XCTAssertEqual(decodedLegacy.customQuickItems.map(\.id), ["keep.1"])
    }

    // MARK: - Helpers

    @MainActor
    func testDiagnosticsPlainTextExportPersistenceAndPreDecodeCrispGating() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jr-ios-diag-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let diagStore = DiagnosticRecordStore(directoryURL: tempDir, maxRecords: 2)
        let (_, client, _, _) = try makeIsolatedClient(prefix: "diagpersist", diagnosticStore: diagStore)

        client.diagnosticLog.recordMilestone("probe", "winner=tailscale probed=true")
        for _ in 0..<4 {
            client.diagnosticLog.record("crisp", "tileDrop id=10 base=20 hasTile=false")
        }

        let exported = await client.exportDiagnosticReportFile(timeoutNanoseconds: 50_000_000)
        let fileURL = try XCTUnwrap(exported.fileURL)
        XCTAssertEqual(fileURL.pathExtension, "txt")
        let rawBytes = try Data(contentsOf: fileURL)
        XCTAssertFalse(rawBytes.starts(with: Data("bplist00".utf8)), "Exported diagnostics must be plain UTF-8 text, never NSKeyedArchiver bplist")
        let diskText = try XCTUnwrap(String(data: rawBytes, encoding: .utf8))
        XCTAssertTrue(diskText.contains("=== JustRemote Diagnostics ==="))
        XCTAssertTrue(diskText.contains("[probe] winner=tailscale probed=true"))
        XCTAssertTrue(diskText.contains("(×4)"))

        // Activity item source returns fileURL for AirDrop/Files and plain String for Copy.
        let source = PlainTextFileActivityItemSource(fileURL: fileURL, text: exported.report)
        let dummyVC = UIActivityViewController(activityItems: [source], applicationActivities: nil)
        XCTAssertEqual(source.activityViewController(dummyVC, itemForActivityType: .airDrop) as? URL, fileURL)
        XCTAssertEqual(source.activityViewController(dummyVC, itemForActivityType: .copyToPasteboard) as? String, exported.report)
        XCTAssertEqual(source.activityViewController(dummyVC, subjectForActivityType: nil), fileURL.lastPathComponent)

        // Disconnect persists latest state into the same session record without duplicating files.
        client.disconnect()
        let records = diagStore.listRecords()
        XCTAssertEqual(records.count, 1)
        XCTAssertTrue(diagStore.readContent(for: records[0])?.contains("disconnect userRequested") == true)

        // HardwareVideoDecoder crisp backing flag tracks active tile cleanly and ignores stale invalidations.
        let decoder = HardwareVideoDecoder()
        XCTAssertFalse(decoder.hasActiveCrispBacking)
        let png = try makeSolidPNG(width: 16, height: 16)
        let header = BinaryFrameHeader(
            frameType: .crispTile,
            encoding: .png,
            flags: 0x01,
            frameId: 10,
            displayW: 16,
            displayH: 16,
            tileX: 0,
            tileY: 0,
            tileW: 16,
            tileH: 16,
            timestampMs: 100
        )
        let decoded = decoder.decode(frame: ParsedBinaryFrame(header: header, payload: png))
        XCTAssertNotNil(decoded)
        XCTAssertTrue(decoder.hasActiveCrispBacking)
        decoder.invalidateCrispBacking(upToFrameId: 9)
        XCTAssertTrue(decoder.hasActiveCrispBacking, "Stale tileDrop/video invalidation must not wipe a newer decoded crisp tile")
        decoder.invalidateCrispBacking(upToFrameId: 10)
        XCTAssertFalse(decoder.hasActiveCrispBacking)
    }

    func testHardwareBluetoothMouseDragArbitrationBetweenGCMouseHoverAndIndirectPointer() {
        // 1) iPhone AssistiveTouch: hover is active, but NO real indirectPointer touches arrived ->
        // GCMouse button down and drag movement MUST NOT yield (so click-and-drag works!).
        XCTAssertFalse(
            RemoteCanvasViewController.shouldYieldHardwareMouseButtonDown(
                button: .left,
                isPointerLocked: false,
                isIndirectPointerTouchActiveOrRecent: false
            ),
            "UIHoverGestureRecognizer alone must never suppress GCMouse buttons on iPhone AssistiveTouch"
        )
        XCTAssertTrue(
            RemoteCanvasViewController.shouldYieldHardwareMouseMove(
                isPointerLocked: false,
                hasPressedHardwareButtons: false,
                hasActiveIndirectPointerTouch: false,
                isIndirectHoverRecent: true,
                isIndirectPointerTouchRecent: false
            ),
            "Idle hover aligns cursor to visible iOS pointer dot"
        )
        XCTAssertFalse(
            RemoteCanvasViewController.shouldYieldHardwareMouseMove(
                isPointerLocked: false,
                hasPressedHardwareButtons: true,
                hasActiveIndirectPointerTouch: false,
                isIndirectHoverRecent: true,
                isIndirectPointerTouchRecent: false
            ),
            "Once GCMouse button is pressed, GCMouse owns drag movement even if hover was recent"
        )

        // 2) Unlocked iPadOS with active indirectPointer touch: GCMouse yields both button & move.
        XCTAssertTrue(
            RemoteCanvasViewController.shouldYieldHardwareMouseButtonDown(
                button: .left,
                isPointerLocked: false,
                isIndirectPointerTouchActiveOrRecent: true
            )
        )
        XCTAssertFalse(
            RemoteCanvasViewController.shouldYieldHardwareMouseButtonDown(
                button: .middle,
                isPointerLocked: false,
                isIndirectPointerTouchActiveOrRecent: true
            ),
            "Middle mouse button always goes through GCMouse"
        )
        XCTAssertTrue(
            RemoteCanvasViewController.shouldYieldHardwareMouseMove(
                isPointerLocked: false,
                hasPressedHardwareButtons: true,
                hasActiveIndirectPointerTouch: true,
                isIndirectHoverRecent: false,
                isIndirectPointerTouchRecent: true
            )
        )

        // 3) Locked iPadOS pointer lock: GCMouse always owns both move and buttons.
        XCTAssertFalse(
            RemoteCanvasViewController.shouldYieldHardwareMouseButtonDown(
                button: .left,
                isPointerLocked: true,
                isIndirectPointerTouchActiveOrRecent: true
            )
        )
        XCTAssertFalse(
            RemoteCanvasViewController.shouldYieldHardwareMouseMove(
                isPointerLocked: true,
                hasPressedHardwareButtons: false,
                hasActiveIndirectPointerTouch: true,
                isIndirectHoverRecent: true,
                isIndirectPointerTouchRecent: true
            )
        )

        // 4) Hardware Bluetooth keyboard standalone modifiers map cleanly for Cmd+Click / Shift+Drag
        XCTAssertEqual(HardwareKeyMapper.protocolCode(for: .keyboardLeftGUI), "MetaLeft")
        XCTAssertEqual(HardwareKeyMapper.protocolCode(for: .keyboardRightGUI), "MetaRight")
        XCTAssertEqual(HardwareKeyMapper.protocolCode(for: .keyboardLeftControl), "ControlLeft")
        XCTAssertEqual(HardwareKeyMapper.protocolCode(for: .keyboardRightControl), "ControlRight")
        XCTAssertEqual(HardwareKeyMapper.protocolCode(for: .keyboardLeftAlt), "AltLeft")
        XCTAssertEqual(HardwareKeyMapper.protocolCode(for: .keyboardRightAlt), "AltRight")
        XCTAssertEqual(HardwareKeyMapper.protocolCode(for: .keyboardLeftShift), "ShiftLeft")
        XCTAssertEqual(HardwareKeyMapper.protocolCode(for: .keyboardRightShift), "ShiftRight")

        // 5) iPhone AssistiveTouch synthetic `.direct` Bluetooth mouse drag detection vs real capacitive finger
        XCTAssertTrue(
            RemoteCanvasViewController.isAssistiveTouchPointerPress(
                hasConnectedHardwareMouse: true,
                isPointerLocked: false,
                touchType: .direct,
                buttonMaskRawValue: 0,
                activeTouchCount: 1,
                touchLocation: CGPoint(x: 200, y: 300),
                touchMajorRadius: 0,
                lastHoverLocation: nil
            ),
            "Zero-radius synthetic AssistiveTouch mouse press must be treated as pointer drag"
        )
        XCTAssertTrue(
            RemoteCanvasViewController.isAssistiveTouchPointerPress(
                hasConnectedHardwareMouse: true,
                isPointerLocked: false,
                touchType: .direct,
                buttonMaskRawValue: 0,
                activeTouchCount: 1,
                touchLocation: CGPoint(x: 204, y: 298),
                touchMajorRadius: 12,
                lastHoverLocation: CGPoint(x: 200, y: 300)
            ),
            "Direct press matching last hover pointer location with Bluetooth mouse connected must be treated as pointer drag"
        )
        XCTAssertFalse(
            RemoteCanvasViewController.isAssistiveTouchPointerPress(
                hasConnectedHardwareMouse: true,
                isPointerLocked: false,
                touchType: .direct,
                buttonMaskRawValue: 0,
                activeTouchCount: 1,
                touchLocation: CGPoint(x: 50, y: 50),
                touchMajorRadius: 24,
                lastHoverLocation: CGPoint(x: 200, y: 300)
            ),
            "Real capacitive finger away from hover pointer must stay on trackpad gesture engine"
        )
        XCTAssertFalse(
            RemoteCanvasViewController.isAssistiveTouchPointerPress(
                hasConnectedHardwareMouse: false,
                isPointerLocked: false,
                touchType: .direct,
                buttonMaskRawValue: 0,
                activeTouchCount: 1,
                touchLocation: CGPoint(x: 200, y: 300),
                touchMajorRadius: 0,
                lastHoverLocation: CGPoint(x: 200, y: 300)
            ),
            "Without a connected Bluetooth mouse, direct touches never bypass MacGestureEngine"
        )
    }

    @MainActor
    private func makeIsolatedClient(
        prefix: String = "t",
        diagnosticStore: DiagnosticRecordStore? = nil
    ) throws -> (store: HostStore, client: RemoteClient, defaults: UserDefaults, suiteName: String) {
        let suiteName = "com.sunwujie.justremote.tests.\(prefix).\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let store = HostStore(userDefaults: defaults, keychain: KeychainStore(service: suiteName), storageKeyPrefix: prefix)
        return (store, RemoteClient(hostStore: store, processArguments: [], diagnosticStore: diagnosticStore), defaults, suiteName)
    }

    private func compressLZFSEWithLengthPrefix(_ raw: Data) throws -> Data {
        let dstCap = max(raw.count + 64, 256)
        var dst = [UInt8](repeating: 0, count: dstCap)
        let compressedLen = raw.withUnsafeBytes { srcRaw in
            let srcPtr = srcRaw.baseAddress!.assumingMemoryBound(to: UInt8.self)
            return dst.withUnsafeMutableBufferPointer { dstBuf in
                compression_encode_buffer(dstBuf.baseAddress!, dstCap, srcPtr, raw.count, nil, COMPRESSION_LZFSE)
            }
        }
        XCTAssertGreaterThan(compressedLen, 0)
        var out = Data(capacity: 4 + compressedLen)
        var lenBE = UInt32(raw.count).bigEndian
        withUnsafeBytes(of: &lenBE) { out.append(contentsOf: $0) }
        out.append(contentsOf: dst.prefix(compressedLen))
        return out
    }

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

    @MainActor
    func testTransientFailureAutoDismissesAndPersistentFailureRequiresExplicitDismiss() async throws {
        let suiteName = "com.sunwujie.justremote.tests.failure.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let keychain = KeychainStore(service: "\(suiteName).kc")
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "failure")
        let client = RemoteClient(hostStore: store, diagnosticStore: nil)

        // 1) Transient failure (e.g. "Mac ended connection") auto-dismisses cleanly
        XCTAssertFalse(RemoteClient.quicCloseFailure(code: 1008, reason: "Disconnected by host").persistent)
        XCTAssertTrue(RemoteClient.quicCloseFailure(code: 4001, reason: "Invalid token").persistent)
        client.enterFailedState("Mac 已断开连接", persistent: false, autoDismissSeconds: 0.05)
        XCTAssertEqual(client.connectionState, .failed("Mac 已断开连接"))
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(client.connectionState, .disconnected)

        // 2) Returning to foreground clears stale transient failures immediately
        client.enterFailedState("连接超时", persistent: false, autoDismissSeconds: 60)
        client.handleScenePhase(isActive: false)
        client.handleScenePhase(isActive: true)
        XCTAssertEqual(client.connectionState, .disconnected)

        // 3) Persistent auth failure survives timer and non-forced dismiss until explicitly dismissed
        client.enterFailedState("配对令牌无效", persistent: true, autoDismissSeconds: 0.03)
        try await Task.sleep(for: .milliseconds(100))
        client.dismissFailure(force: false)
        XCTAssertEqual(client.connectionState, .failed("配对令牌无效"))
        client.dismissFailure(force: true)
        XCTAssertEqual(client.connectionState, .disconnected)
    }

    @MainActor
    func testCustomizeCapsuleNewlyAddedItemShowsDeleteAndReorderAccessoriesImmediately() async throws {
        func assertTarget(
            _ target: CustomizeCapsuleView.Target,
            includedSectionIndex: Int,
            prepare: (HostStore) -> Void,
            addFromAvailable: (HostStore) -> Void
        ) async throws {
            let suiteName = "com.sunwujie.justremote.tests.capsule.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            let keychain = KeychainStore(service: "\(suiteName).kc")
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let store = HostStore(userDefaults: defaults, keychain: keychain, storageKeyPrefix: "capsule")
            store.resetCapsuleLayout()
            store.resetTouchBarLayout()
            prepare(store)

            let vc = UIHostingController(rootView: NavigationStack { CustomizeCapsuleView(hostStore: store, target: target) })
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
            window.rootViewController = vc
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }

            func pump(_ ms: Int = 250) async {
                vc.view.setNeedsLayout(); vc.view.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(ms))
                vc.view.layoutIfNeeded()
            }
            func findCollectionView(_ v: UIView) -> UICollectionView? {
                if let cv = v as? UICollectionView { return cv }
                for sub in v.subviews { if let found = findCollectionView(sub) { return found } }
                return nil
            }
            func hasReorderControl(in view: UIView) -> Bool {
                if String(describing: type(of: view)).contains("Reorder") { return true }
                return view.subviews.contains { hasReorderControl(in: $0) }
            }

            await pump(350)
            let cv = try XCTUnwrap(findCollectionView(vc.view), "Expected List UICollectionView")
            addFromAvailable(store)
            await pump(350)

            let count = cv.numberOfItems(inSection: includedSectionIndex)
            XCTAssertGreaterThan(count, 0)
            let lastCell = try XCTUnwrap(
                cv.cellForItem(at: IndexPath(item: count - 1, section: includedSectionIndex)) as? UICollectionViewListCell,
                "Expected newly added UICollectionViewListCell for \(target)"
            )
            XCTAssertTrue(lastCell.configurationState.isEditing, "Newly added cell for \(target) must be in editing state")
            XCTAssertGreaterThanOrEqual(lastCell.accessories.count, 2, "Newly added cell for \(target) must have delete and reorder accessories")
            XCTAssertTrue(hasReorderControl(in: lastCell), "Newly added cell for \(target) must show reorder drag handle immediately")
        }

        // 1) Edge Capsule (non-empty -> add from Available)
        try await assertTarget(.edgeCapsule, includedSectionIndex: 1, prepare: { store in
            store.updateCapsuleLayout { cfg in
                for item in Array(cfg.collapsedItems.dropFirst(1)) where item.isHideable { _ = cfg.hide(item) }
            }
        }, addFromAvailable: { store in
            if let addable = store.preferences.capsuleLayout.hiddenItems(allShortcuts: store.preferences.allCapsuleShortcuts).first {
                store.updateCapsuleLayout { cfg in _ = cfg.moveToCollapsed(addable) }
            }
        })

        // 2) Edge Capsule (empty -> add first item from Available)
        try await assertTarget(.edgeCapsule, includedSectionIndex: 1, prepare: { store in
            store.updateCapsuleLayout { cfg in
                for item in cfg.collapsedItems where item.isHideable { _ = cfg.hide(item) }
                cfg.moveToExpanded(.settings)
            }
        }, addFromAvailable: { store in
            if let addable = store.preferences.capsuleLayout.hiddenItems(allShortcuts: store.preferences.allCapsuleShortcuts).first {
                store.updateCapsuleLayout { cfg in _ = cfg.moveToCollapsed(addable) }
            }
        })

        // 3) Touch Bar (add from Available)
        try await assertTarget(.touchBar, includedSectionIndex: 0, prepare: { store in
            store.updateTouchBarLayout { cfg in
                for item in Array(cfg.items.dropFirst(1)) { cfg.remove(item) }
            }
        }, addFromAvailable: { store in
            if let addable = store.preferences.touchBarLayout.hiddenItems(allShortcuts: store.preferences.allCapsuleShortcuts).first {
                store.updateTouchBarLayout { $0.add(addable) }
            }
        })
    }
}
