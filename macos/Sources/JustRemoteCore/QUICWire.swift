import CryptoKit
import Foundation
import Security

/// Shared wire constants, framing, control message models, and mutual HMAC auth helpers for
/// JustRemote's Apple-native `NWProtocolQUIC` 4-stream transport (`ALPN = "justremote-quic-v1"`).
/// Compiled directly into both macOS (`JustRemoteCore`) and iOS (`JustRemoteiOS`).
public enum QUICFraming {
    public static let alpn: String = "justremote-quic-v1"
    public static let maxPayloadBytes: Int = 16_000_000
    public static let headerSize: Int = 5
    public static let headerBytes: Int = 5

    public enum StreamRole: UInt8, Sendable, CaseIterable, Equatable {
        case control = 0x01
        case video = 0x02
        case crisp = 0x03
        case audio = 0x04
    }

    public enum FrameKind: UInt8, Sendable, Equatable {
        case textJSON = 0x01
        case binaryJR = 0x02

        public static let jsonText: Self = .textJSON
        public static let binaryFrame: Self = .binaryJR
    }

    /// Encodes the 5-byte stream frame header: `[4-byte BE UInt32 payloadLength][1-byte kind]`.
    public static func encodeHeader(kind: FrameKind, payloadLength: Int) -> Data {
        var hdr = Data(count: headerSize)
        let len = UInt32(clamping: max(0, payloadLength))
        hdr[0] = UInt8((len >> 24) & 0xFF)
        hdr[1] = UInt8((len >> 16) & 0xFF)
        hdr[2] = UInt8((len >> 8) & 0xFF)
        hdr[3] = UInt8(len & 0xFF)
        hdr[4] = kind.rawValue
        return hdr
    }

    public static func encodeFrame(kind: FrameKind, payload: Data) -> Data {
        var out = encodeHeader(kind: kind, payloadLength: payload.count)
        out.append(payload)
        return out
    }

    public static func decodeHeader(_ data: Data) -> (length: Int, kind: FrameKind)? {
        guard data.count >= headerSize else { return nil }
        return data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let len = Int((UInt32(ptr[0]) << 24) | (UInt32(ptr[1]) << 16) | (UInt32(ptr[2]) << 8) | UInt32(ptr[3]))
            guard len <= maxPayloadBytes, let kind = FrameKind(rawValue: ptr[4]) else { return nil }
            return (len, kind)
        }
    }

    public static func deriveTokenKey(_ pairingToken: String) -> SymmetricKey {
        SymmetricKey(data: Data(SHA256.hash(data: Data(pairingToken.utf8))))
    }

    private static func hmacHex(pairingToken: String, message: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: deriveTokenKey(pairingToken))
        return hexEncode(mac)
    }

    /// Client HMAC proof binding the pairing token to both nonces and the pinned TLS 1.3 certificate SHA-256.
    public static func clientProof(
        pairingToken: String,
        serverNonce: String,
        clientNonce: String,
        certSHA256: String
    ) -> String {
        hmacHex(pairingToken: pairingToken, message: "jr-quic-v1|\(serverNonce)|\(clientNonce)|\(certSHA256.lowercased())")
    }

    public static func computeClientProof(
        pairingToken: String,
        serverNonce: String,
        clientNonce: String,
        certSHA256: String
    ) -> String {
        clientProof(pairingToken: pairingToken, serverNonce: serverNonce, clientNonce: clientNonce, certSHA256: certSHA256)
    }

    /// Server HMAC proof confirming host possession of the pairing token for the pinned certificate.
    public static func serverProof(
        pairingToken: String,
        clientNonce: String,
        serverNonce: String,
        certSHA256: String
    ) -> String {
        hmacHex(pairingToken: pairingToken, message: "jr-quic-v1-srv|\(clientNonce)|\(serverNonce)|\(certSHA256.lowercased())")
    }

    public static func computeServerProof(
        pairingToken: String,
        clientNonce: String,
        serverNonce: String,
        certSHA256: String
    ) -> String {
        serverProof(pairingToken: pairingToken, clientNonce: clientNonce, serverNonce: serverNonce, certSHA256: certSHA256)
    }

    public static func hexEncode<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        var out = ""
        out.reserveCapacity(64)
        for byte in bytes {
            out.append(hexChars[Int(byte >> 4)])
            out.append(hexChars[Int(byte & 0x0F)])
        }
        return out
    }

    public static func isValidCertSHA256Hex(_ hex: String) -> Bool {
        guard hex.count == 64 else { return false }
        return hex.unicodeScalars.allSatisfy { scalar in
            (scalar >= "0" && scalar <= "9")
                || (scalar >= "a" && scalar <= "f")
                || (scalar >= "A" && scalar <= "F")
        }
    }

    public static func randomNonceHex(byteCount: Int = 16) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed with OSStatus \(status)")
        return hexEncode(bytes)
    }

    public static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8)
        let bb = Array(b.utf8)
        guard ab.count == bb.count, !ab.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<ab.count {
            diff |= ab[i] ^ bb[i]
        }
        return diff == 0
    }

    private static let hexChars: [Character] = Array("0123456789abcdef")
}

public typealias QUICWire = QUICFraming
public typealias QUICStreamRole = QUICFraming.StreamRole
public typealias QUICFrameKind = QUICFraming.FrameKind

public struct QUICChallengeMessage: Codable, Sendable, Equatable {
    public let type: String
    public let nonce: String
    public let certSHA256: String

    public init(type: String = "quicChallenge", nonce: String, certSHA256: String) {
        self.type = type
        self.nonce = nonce
        self.certSHA256 = certSHA256
    }
}

public struct QUICAuthMessage: Codable, Sendable, Equatable {
    public let type: String
    public let clientNonce: String
    public let proof: String
    public let transportHint: String

    public init(clientNonce: String, proof: String, transportHint: String) {
        self.type = "quicAuth"
        self.clientNonce = clientNonce
        self.proof = proof
        self.transportHint = transportHint
    }
}

public struct QUICAuthOkMessage: Codable, Sendable, Equatable {
    public let type: String
    public let serverProof: String

    public init(type: String = "quicAuthOk", serverProof: String) {
        self.type = type
        self.serverProof = serverProof
    }
}

public struct QUICAuthErrorMessage: Codable, Sendable, Equatable {
    public let type: String
    public let code: Int
    public let reason: String

    public init(type: String = "quicAuthError", code: Int, reason: String) {
        self.type = type
        self.code = code
        self.reason = reason
    }
}

public struct QUICCloseMessage: Codable, Sendable, Equatable {
    public let type: String
    public let code: UInt16
    public let reason: String

    public init(type: String = "quicClose", code: UInt16, reason: String) {
        self.type = type
        self.code = code
        self.reason = reason
    }
}
