import CryptoKit
import Foundation
import Security
import os

// MARK: - Protocol v1.3 Zero-Cert End-to-End Encryption (`Curve25519` + `HKDF<SHA256>` + `AES-256-GCM`)

public enum E2EEError: Error, Equatable, Sendable {
    case invalidChallenge
    case invalidKeyLength
    case invalidServerProof
    case invalidClientProof
    case envelopeTooShort
    case invalidInnerOpcode(UInt8)
    case replayDetected(received: UInt64, last: UInt64)
    case authenticationFailed
    case randomGenerationFailed
}

public enum E2EEInnerOpcode: UInt8, Sendable, Equatable {
    case jsonText = 0x01
    case binaryFrame = 0x02
}

public enum E2EERole: Sendable, Equatable {
    case client
    case server
}

/// Pure Apple `CryptoKit` Protocol v1.3 authenticated E2EE session.
///
/// - **Key Agreement & Mutual Auth**: Ephemeral `Curve25519` ECDH + `HKDF<SHA256>` mixing
///   `sharedSecretRaw32 || tokenUTF8` with salt `serverNonce32 || clientNonce32`, plus dual
///   `HMAC<SHA256>` transcript proofs (zero plaintext token on URL or wire, Perfect Forward Secrecy).
/// - **Transport Cipher**: Hardware-accelerated `AES-256-GCM` with directional 12-byte deterministic
///   nonces (`"C2S\0" || seq` / `"S2C\0" || seq`), 9-byte AAD (`innerOpcode || seq`), and strict
///   monotonic sequence replay protection.
public final class E2EESession: @unchecked Sendable {
    public static let c2sInfo = Data("JustRemote-v1.3-C2S".utf8)
    public static let s2cInfo = Data("JustRemote-v1.3-S2C".utf8)
    public static let c2sNoncePrefix: [UInt8] = [0x43, 0x32, 0x53, 0x00] // "C2S\0"
    public static let s2cNoncePrefix: [UInt8] = [0x53, 0x32, 0x43, 0x00] // "S2C\0"
    public static let minimumEnvelopeBytes: Int = 1 + 8 + 16 // opcode(1) + seq(8) + GCM tag(16)

    private struct Counters {
        var sendSeq: UInt64 = 0
        var lastRecvSeq: UInt64 = 0
    }

    public let role: E2EERole
    private let sendKey: SymmetricKey
    private let recvKey: SymmetricKey
    private let sendPrefix: [UInt8]
    private let recvPrefix: [UInt8]
    private let expectedRemoteProof: Data
    private let transcript: Data
    private let lock = OSAllocatedUnfairLock(initialState: Counters())

    public struct ClientHandshakeResult: Sendable {
        public let session: E2EESession
        public let responseMessage: ClientMessageEncoder.AuthResponseMessage
    }

    public struct ServerChallenge: Sendable {
        public let serverPrivateKey: Curve25519.KeyAgreement.PrivateKey
        public let serverNonce: Data
        public let challengeMessage: AuthChallengeMessage

        public static func create() throws -> ServerChallenge {
            let privateKey = Curve25519.KeyAgreement.PrivateKey()
            let nonce = try E2EESession.randomBytes(count: 32)
            let msg = AuthChallengeMessage(
                type: "authChallenge",
                protocolVersion: JustRemoteProtocol.version,
                e2eeVersion: "1.3",
                nonce: nonce.base64EncodedString(),
                serverPubKey: privateKey.publicKey.rawRepresentation.base64EncodedString()
            )
            return ServerChallenge(serverPrivateKey: privateKey, serverNonce: nonce, challengeMessage: msg)
        }
    }

    private init(
        role: E2EERole,
        c2sKey: SymmetricKey,
        s2cKey: SymmetricKey,
        expectedRemoteProof: Data,
        transcript: Data
    ) {
        self.role = role
        switch role {
        case .client:
            self.sendKey = c2sKey
            self.recvKey = s2cKey
            self.sendPrefix = Self.c2sNoncePrefix
            self.recvPrefix = Self.s2cNoncePrefix
        case .server:
            self.sendKey = s2cKey
            self.recvKey = c2sKey
            self.sendPrefix = Self.s2cNoncePrefix
            self.recvPrefix = Self.c2sNoncePrefix
        }
        self.expectedRemoteProof = expectedRemoteProof
        self.transcript = transcript
    }

    // MARK: - Client Handshake

    /// Processes `S2C authChallenge` and produces the `C2S authResponse` + initialized client `E2EESession`.
    public static func beginClientHandshake(
        challenge: AuthChallengeMessage,
        pairingToken: String
    ) throws -> ClientHandshakeResult {
        guard challenge.e2eeVersion == "1.3",
              let serverNonce = Data(base64Encoded: challenge.nonce), serverNonce.count == 32,
              let serverPubKeyData = Data(base64Encoded: challenge.serverPubKey), serverPubKeyData.count == 32 else {
            throw E2EEError.invalidChallenge
        }

        let serverPubKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: serverPubKeyData)
        let clientPrivateKey = Curve25519.KeyAgreement.PrivateKey()
        let clientPubKeyData = clientPrivateKey.publicKey.rawRepresentation
        let clientNonce = try randomBytes(count: 32)

        let sharedSecret = try clientPrivateKey.sharedSecretFromKeyAgreement(with: serverPubKey)
        let (c2sKey, s2cKey, transcript) = deriveDirectionalKeys(
            sharedSecret: sharedSecret,
            pairingToken: pairingToken,
            serverNonce: serverNonce,
            clientNonce: clientNonce,
            serverPubKey: serverPubKeyData,
            clientPubKey: clientPubKeyData
        )

        let clientProof = Data(HMAC<SHA256>.authenticationCode(for: transcript, using: c2sKey))
        let expectedServerProof = Data(HMAC<SHA256>.authenticationCode(for: transcript, using: s2cKey))

        let session = E2EESession(
            role: .client,
            c2sKey: c2sKey,
            s2cKey: s2cKey,
            expectedRemoteProof: expectedServerProof,
            transcript: transcript
        )

        let response = ClientMessageEncoder.AuthResponseMessage(
            clientNonce: clientNonce.base64EncodedString(),
            clientPubKey: clientPubKeyData.base64EncodedString(),
            proof: clientProof.base64EncodedString()
        )
        return ClientHandshakeResult(session: session, responseMessage: response)
    }

    /// Constant-time mutual authentication check against `S2C authOk.serverProof`.
    public func verifyServerProof(_ base64Proof: String) throws {
        guard role == .client,
              let proofData = Data(base64Encoded: base64Proof),
              proofData.count == 32,
              HMAC<SHA256>.isValidAuthenticationCode(proofData, authenticating: transcript, using: recvKey) else {
            throw E2EEError.invalidServerProof
        }
    }

    // MARK: - Server Handshake Helper (for symmetric loopback & unit testing)

    public static func completeServerHandshake(
        challenge: ServerChallenge,
        clientNonceB64: String,
        clientPubKeyB64: String,
        clientProofB64: String,
        pairingToken: String
    ) throws -> (session: E2EESession, authOk: AuthOkMessage) {
        guard let clientNonce = Data(base64Encoded: clientNonceB64), clientNonce.count == 32,
              let clientPubKeyData = Data(base64Encoded: clientPubKeyB64), clientPubKeyData.count == 32,
              let clientProof = Data(base64Encoded: clientProofB64), clientProof.count == 32 else {
            throw E2EEError.invalidClientProof
        }

        let clientPubKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: clientPubKeyData)
        let serverPubKeyData = challenge.serverPrivateKey.publicKey.rawRepresentation
        let sharedSecret = try challenge.serverPrivateKey.sharedSecretFromKeyAgreement(with: clientPubKey)

        let (c2sKey, s2cKey, transcript) = deriveDirectionalKeys(
            sharedSecret: sharedSecret,
            pairingToken: pairingToken,
            serverNonce: challenge.serverNonce,
            clientNonce: clientNonce,
            serverPubKey: serverPubKeyData,
            clientPubKey: clientPubKeyData
        )

        guard HMAC<SHA256>.isValidAuthenticationCode(clientProof, authenticating: transcript, using: c2sKey) else {
            throw E2EEError.invalidClientProof
        }

        let serverProof = Data(HMAC<SHA256>.authenticationCode(for: transcript, using: s2cKey))
        let session = E2EESession(
            role: .server,
            c2sKey: c2sKey,
            s2cKey: s2cKey,
            expectedRemoteProof: clientProof,
            transcript: transcript
        )
        let okMsg = AuthOkMessage(
            type: "authOk",
            cipher: "aes-256-gcm",
            serverProof: serverProof.base64EncodedString()
        )
        return (session, okMsg)
    }

    // MARK: - Hardware AES-256-GCM Seal & Open

    /// Seals plaintext bytes into the v1.3 WS binary envelope:
    /// `[1B innerOpcode][8B BE seq][ciphertext][16B GCM tag]`.
    public func seal(opcode: E2EEInnerOpcode, plaintext: Data) throws -> Data {
        let seq = lock.withLock { state -> UInt64 in
            state.sendSeq &+= 1
            return state.sendSeq
        }

        let header9 = Self.makeHeader(opcode: opcode, seq: seq)
        let nonce = try Self.makeNonce(prefix: sendPrefix, seq: seq)
        let sealed = try AES.GCM.seal(plaintext, using: sendKey, nonce: nonce, authenticating: header9)

        var envelope = Data(capacity: 9 + sealed.ciphertext.count + 16)
        envelope.append(header9)
        envelope.append(sealed.ciphertext)
        envelope.append(sealed.tag)
        return envelope
    }

    /// Verifies monotonic `seq`, authenticates AAD + 16B GCM tag, and decrypts the v1.3 WS binary envelope.
    public func open(envelope: Data) throws -> (opcode: E2EEInnerOpcode, plaintext: Data) {
        guard envelope.count >= Self.minimumEnvelopeBytes else {
            throw E2EEError.envelopeTooShort
        }

        let rawOpcode = envelope[envelope.startIndex]
        guard let opcode = E2EEInnerOpcode(rawValue: rawOpcode) else {
            throw E2EEError.invalidInnerOpcode(rawOpcode)
        }

        let seq: UInt64 = envelope.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            var value: UInt64 = 0
            for i in 1...8 {
                value = (value << 8) | UInt64(ptr[i])
            }
            return value
        }

        let lastSeq = lock.withLock { $0.lastRecvSeq }
        guard seq > lastSeq else {
            throw E2EEError.replayDetected(received: seq, last: lastSeq)
        }

        let header9 = envelope.prefix(9)
        let tagStart = envelope.endIndex - 16
        let ciphertext = envelope[envelope.index(envelope.startIndex, offsetBy: 9)..<tagStart]
        let tag = envelope[tagStart..<envelope.endIndex]

        let nonce = try Self.makeNonce(prefix: recvPrefix, seq: seq)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        let plaintext: Data
        do {
            plaintext = try AES.GCM.open(box, using: recvKey, authenticating: header9)
        } catch {
            throw E2EEError.authenticationFailed
        }

        // Advance replay watermark strictly after tag verification succeeds!
        try lock.withLock { state in
            guard seq > state.lastRecvSeq else {
                throw E2EEError.replayDetected(received: seq, last: state.lastRecvSeq)
            }
            state.lastRecvSeq = seq
        }

        return (opcode, plaintext)
    }

    // MARK: - Private Key Derivation & Wire Framing Helpers

    private static func deriveDirectionalKeys(
        sharedSecret: SharedSecret,
        pairingToken: String,
        serverNonce: Data,
        clientNonce: Data,
        serverPubKey: Data,
        clientPubKey: Data
    ) -> (c2sKey: SymmetricKey, s2cKey: SymmetricKey, transcript: Data) {
        let sharedRaw = sharedSecret.withUnsafeBytes { Data($0) }
        var ikmData = Data(capacity: sharedRaw.count + pairingToken.utf8.count)
        ikmData.append(sharedRaw)
        ikmData.append(contentsOf: pairingToken.utf8)
        let ikm = SymmetricKey(data: ikmData)

        var salt = Data(capacity: 64)
        salt.append(serverNonce)
        salt.append(clientNonce)

        let c2sKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: c2sInfo,
            outputByteCount: 32
        )
        let s2cKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: ikm,
            salt: salt,
            info: s2cInfo,
            outputByteCount: 32
        )

        var transcript = Data(capacity: 128)
        transcript.append(serverNonce)
        transcript.append(clientNonce)
        transcript.append(serverPubKey)
        transcript.append(clientPubKey)

        return (c2sKey, s2cKey, transcript)
    }

    private static func makeHeader(opcode: E2EEInnerOpcode, seq: UInt64) -> Data {
        var header = Data(capacity: 9)
        header.append(opcode.rawValue)
        var seqBE = seq.bigEndian
        withUnsafeBytes(of: &seqBE) { header.append(contentsOf: $0) }
        return header
    }

    private static func makeNonce(prefix: [UInt8], seq: UInt64) throws -> AES.GCM.Nonce {
        var bytes = Data(capacity: 12)
        bytes.append(contentsOf: prefix)
        var seqBE = seq.bigEndian
        withUnsafeBytes(of: &seqBE) { bytes.append(contentsOf: $0) }
        return try AES.GCM.Nonce(data: bytes)
    }

    public static func randomBytes(count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        guard status == errSecSuccess else {
            throw E2EEError.randomGenerationFailed
        }
        return data
    }
}
