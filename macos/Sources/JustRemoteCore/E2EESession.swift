import CryptoKit
import Foundation
import Security
import os

public enum E2EEInnerOpcode: UInt8, Sendable, Equatable {
    case textJSON = 0x01
    case binaryJR = 0x02
}

public enum E2EERole: Sendable, Equatable {
    case server
    case client
}

public enum E2EEError: Error, Sendable, Equatable {
    case invalidBase64
    case invalidKeyLength
    case invalidNonceLength
    case proofMismatch
    case envelopeTooShort
    case invalidInnerOpcode(UInt8)
    case replayDetected(received: UInt64, last: UInt64)
    case sequenceExhausted
    case decryptionFailed
}

public struct AuthChallengeMessage: Codable, Sendable, Equatable {
    public let type: String
    public let protocolVersion: Int
    public let e2eeVersion: String
    public let nonce: String
    public let serverPubKey: String

    public init(nonce: String, serverPubKey: String) {
        self.type = "authChallenge"
        self.protocolVersion = JustRemoteProtocol.version
        self.e2eeVersion = "1.3"
        self.nonce = nonce
        self.serverPubKey = serverPubKey
    }
}

public struct AuthResponseMessage: Codable, Sendable, Equatable {
    public let type: String
    public let clientNonce: String
    public let clientPubKey: String
    public let proof: String

    public init(clientNonce: String, clientPubKey: String, proof: String) {
        self.type = "authResponse"
        self.clientNonce = clientNonce
        self.clientPubKey = clientPubKey
        self.proof = proof
    }
}

public struct AuthOkMessage: Codable, Sendable, Equatable {
    public let type: String
    public let cipher: String
    public let serverProof: String

    public init(serverProof: String) {
        self.type = "authOk"
        self.cipher = "aes-256-gcm"
        self.serverProof = serverProof
    }
}

/// Zero-Cert `CryptoKit` E2EE session (Protocol v1.3):
/// Curve25519 ephemeral ECDH + HKDF-SHA256 (mixing pairing token) + mutual HMAC-SHA256 proof -> AES-256-GCM with strict monotonic replay protection.
public final class E2EESession: @unchecked Sendable {
    private static let c2sInfo = Data("JustRemote-v1.3-C2S".utf8)
    private static let s2cInfo = Data("JustRemote-v1.3-S2C".utf8)
    private static let c2sNoncePrefix: [UInt8] = [0x43, 0x32, 0x53, 0x00] // "C2S\0"
    private static let s2cNoncePrefix: [UInt8] = [0x53, 0x32, 0x43, 0x00] // "S2C\0"

    private struct SeqState {
        var sendSeq: UInt64 = 0
        var lastRecvSeq: UInt64 = 0
    }

    public let role: E2EERole
    private let sendKey: SymmetricKey
    private let recvKey: SymmetricKey
    private let sendNoncePrefix: [UInt8]
    private let recvNoncePrefix: [UInt8]
    private let seqLock = OSAllocatedUnfairLock(initialState: SeqState())

    private init(role: E2EERole, c2sKey: SymmetricKey, s2cKey: SymmetricKey) {
        self.role = role
        switch role {
        case .server:
            self.sendKey = s2cKey
            self.recvKey = c2sKey
            self.sendNoncePrefix = Self.s2cNoncePrefix
            self.recvNoncePrefix = Self.c2sNoncePrefix
        case .client:
            self.sendKey = c2sKey
            self.recvKey = s2cKey
            self.sendNoncePrefix = Self.c2sNoncePrefix
            self.recvNoncePrefix = Self.s2cNoncePrefix
        }
    }

    // MARK: - Handshake (Server & Client Sides)

    public struct ServerHandshake: Sendable {
        public let serverNonce: Data
        private let privateKey: Curve25519.KeyAgreement.PrivateKey
        public let challengeMessage: AuthChallengeMessage

        public init() {
            let priv = Curve25519.KeyAgreement.PrivateKey()
            let nonce = E2EESession.randomBytes(count: 32)
            self.privateKey = priv
            self.serverNonce = nonce
            self.challengeMessage = AuthChallengeMessage(
                nonce: nonce.base64EncodedString(),
                serverPubKey: priv.publicKey.rawRepresentation.base64EncodedString()
            )
        }

        /// Verifies client's `authResponse` HMAC proof in constant time and returns `(session, authOk)`.
        public func complete(
            response: AuthResponseMessage,
            pairingToken: String
        ) throws -> (session: E2EESession, authOk: AuthOkMessage) {
            guard let clientNonce = Data(base64Encoded: response.clientNonce),
                  let clientPubRaw = Data(base64Encoded: response.clientPubKey),
                  let clientProof = Data(base64Encoded: response.proof) else {
                throw E2EEError.invalidBase64
            }
            guard clientNonce.count == 32 else { throw E2EEError.invalidNonceLength }
            guard clientPubRaw.count == 32 else { throw E2EEError.invalidKeyLength }

            let clientPubKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: clientPubRaw)
            let sharedSecret = try privateKey.sharedSecretFromKeyAgreement(with: clientPubKey)

            let derived = E2EESession.deriveKeys(
                sharedSecret: sharedSecret,
                pairingToken: pairingToken,
                serverNonce: serverNonce,
                clientNonce: clientNonce,
                serverPubRaw: privateKey.publicKey.rawRepresentation,
                clientPubRaw: clientPubRaw
            )

            guard E2EESession.constantTimeEqual(clientProof, derived.clientProof) else {
                throw E2EEError.proofMismatch
            }

            let session = E2EESession(role: .server, c2sKey: derived.c2sKey, s2cKey: derived.s2cKey)
            let ok = AuthOkMessage(serverProof: derived.serverProof.base64EncodedString())
            return (session, ok)
        }
    }

    public struct ClientHandshakeResult: Sendable {
        public let responseMessage: AuthResponseMessage
        public let expectedServerProof: Data
        public let session: E2EESession

        public func verifyServerOk(_ ok: AuthOkMessage) throws {
            guard let proofData = Data(base64Encoded: ok.serverProof) else {
                throw E2EEError.invalidBase64
            }
            guard E2EESession.constantTimeEqual(proofData, expectedServerProof) else {
                throw E2EEError.proofMismatch
            }
        }
    }

    /// Client-side handshake helper (used in integration tests and mirrors iOS `E2EESession`).
    public static func beginClientHandshake(
        challenge: AuthChallengeMessage,
        pairingToken: String
    ) throws -> ClientHandshakeResult {
        guard let serverNonce = Data(base64Encoded: challenge.nonce),
              let serverPubRaw = Data(base64Encoded: challenge.serverPubKey) else {
            throw E2EEError.invalidBase64
        }
        guard serverNonce.count == 32 else { throw E2EEError.invalidNonceLength }
        guard serverPubRaw.count == 32 else { throw E2EEError.invalidKeyLength }

        let serverPubKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: serverPubRaw)
        let clientPriv = Curve25519.KeyAgreement.PrivateKey()
        let clientNonce = randomBytes(count: 32)
        let sharedSecret = try clientPriv.sharedSecretFromKeyAgreement(with: serverPubKey)

        let derived = deriveKeys(
            sharedSecret: sharedSecret,
            pairingToken: pairingToken,
            serverNonce: serverNonce,
            clientNonce: clientNonce,
            serverPubRaw: serverPubRaw,
            clientPubRaw: clientPriv.publicKey.rawRepresentation
        )

        let response = AuthResponseMessage(
            clientNonce: clientNonce.base64EncodedString(),
            clientPubKey: clientPriv.publicKey.rawRepresentation.base64EncodedString(),
            proof: derived.clientProof.base64EncodedString()
        )
        let session = E2EESession(role: .client, c2sKey: derived.c2sKey, s2cKey: derived.s2cKey)
        return ClientHandshakeResult(
            responseMessage: response,
            expectedServerProof: derived.serverProof,
            session: session
        )
    }

    // MARK: - AES-256-GCM Framing (Post-Auth)

    /// Seals an inner payload (`0x01` JSON text or `0x02` JR binary frame) into the v1.3 encrypted binary envelope.
    public func seal(opcode: E2EEInnerOpcode, plaintext: Data) throws -> Data {
        let seq: UInt64 = try seqLock.withLock { state in
            guard state.sendSeq < UInt64.max else {
                throw E2EEError.sequenceExhausted
            }
            state.sendSeq += 1
            return state.sendSeq
        }

        var aad = Data()
        aad.reserveCapacity(9)
        aad.append(opcode.rawValue)
        var seqBE = seq.bigEndian
        withUnsafeBytes(of: &seqBE) { aad.append(contentsOf: $0) }

        let nonce = try makeNonce(prefix: sendNoncePrefix, seq: seq)
        let sealed = try AES.GCM.seal(plaintext, using: sendKey, nonce: nonce, authenticating: aad)

        var envelope = Data()
        envelope.reserveCapacity(9 + sealed.ciphertext.count + 16)
        envelope.append(aad)
        envelope.append(sealed.ciphertext)
        envelope.append(sealed.tag)
        return envelope
    }

    /// Opens and authenticates a v1.3 encrypted binary envelope, enforcing strict monotonic `seq` anti-replay.
    public func open(envelope: Data) throws -> (opcode: E2EEInnerOpcode, plaintext: Data) {
        guard envelope.count >= 25 else {
            throw E2EEError.envelopeTooShort
        }

        let rawOpcode = envelope[envelope.startIndex]
        guard let opcode = E2EEInnerOpcode(rawValue: rawOpcode) else {
            throw E2EEError.invalidInnerOpcode(rawOpcode)
        }

        let seq = readUInt64BE(envelope, offset: 1)
        let currentLast = seqLock.withLock { $0.lastRecvSeq }
        guard seq > currentLast else {
            throw E2EEError.replayDetected(received: seq, last: currentLast)
        }

        let start = envelope.startIndex
        let aad = envelope[start..<(start + 9)]
        let tagStart = envelope.endIndex - 16
        let ciphertext = envelope[(start + 9)..<tagStart]
        let tag = envelope[tagStart..<envelope.endIndex]

        let nonce = try makeNonce(prefix: recvNoncePrefix, seq: seq)
        let plaintext: Data
        do {
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
            plaintext = try AES.GCM.open(box, using: recvKey, authenticating: aad)
        } catch {
            throw E2EEError.decryptionFailed
        }

        // Advance anti-replay watermark only AFTER cryptographic authentication succeeds.
        let accepted = seqLock.withLock { state -> Bool in
            guard seq > state.lastRecvSeq else { return false }
            state.lastRecvSeq = seq
            return true
        }
        guard accepted else {
            throw E2EEError.replayDetected(received: seq, last: seq)
        }

        return (opcode, plaintext)
    }

    // MARK: - Key Derivation & Helpers

    private struct DerivedMaterial {
        let c2sKey: SymmetricKey
        let s2cKey: SymmetricKey
        let clientProof: Data
        let serverProof: Data
    }

    private static func deriveKeys(
        sharedSecret: SharedSecret,
        pairingToken: String,
        serverNonce: Data,
        clientNonce: Data,
        serverPubRaw: Data,
        clientPubRaw: Data
    ) -> DerivedMaterial {
        let sharedBytes = sharedSecret.withUnsafeBytes { Data($0) }
        var ikmData = Data()
        ikmData.reserveCapacity(sharedBytes.count + pairingToken.utf8.count)
        ikmData.append(sharedBytes)
        ikmData.append(Data(pairingToken.utf8))
        let ikm = SymmetricKey(data: ikmData)

        var salt = Data()
        salt.reserveCapacity(64)
        salt.append(serverNonce)
        salt.append(clientNonce)

        let c2sKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: c2sInfo, outputByteCount: 32)
        let s2cKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: s2cInfo, outputByteCount: 32)

        var transcript = Data()
        transcript.reserveCapacity(128)
        transcript.append(serverNonce)
        transcript.append(clientNonce)
        transcript.append(serverPubRaw)
        transcript.append(clientPubRaw)

        let clientProof = Data(HMAC<SHA256>.authenticationCode(for: transcript, using: c2sKey))
        let serverProof = Data(HMAC<SHA256>.authenticationCode(for: transcript, using: s2cKey))

        return DerivedMaterial(c2sKey: c2sKey, s2cKey: s2cKey, clientProof: clientProof, serverProof: serverProof)
    }

    private func makeNonce(prefix: [UInt8], seq: UInt64) throws -> AES.GCM.Nonce {
        var bytes = Data()
        bytes.reserveCapacity(12)
        bytes.append(contentsOf: prefix)
        var seqBE = seq.bigEndian
        withUnsafeBytes(of: &seqBE) { bytes.append(contentsOf: $0) }
        return try AES.GCM.Nonce(data: bytes)
    }

    private func readUInt64BE(_ data: Data, offset: Int) -> UInt64 {
        let base = data.startIndex + offset
        var value: UInt64 = 0
        for i in 0..<8 {
            value = (value << 8) | UInt64(data[base + i])
        }
        return value
    }

    public static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed with OSStatus \(status)")
        return Data(bytes)
    }

    public static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= a ^ b
        }
        return diff == 0
    }
}

/// Per-IP sliding-window authentication failure rate limiter (`maxFailures` per `windowSeconds`).
public final class AuthRateLimiter: @unchecked Sendable {
    public let maxFailures: Int
    public let windowSeconds: TimeInterval

    private let lock = OSAllocatedUnfairLock(initialState: [String: [Date]]())

    public init(maxFailures: Int = 10, windowSeconds: TimeInterval = 60.0) {
        self.maxFailures = max(1, maxFailures)
        self.windowSeconds = max(1.0, windowSeconds)
    }

    public func isBlocked(ip: String, now: Date = Date()) -> Bool {
        let key = NetworkDiscovery.normalizeIPAddress(ip)
        return lock.withLock { table in
            let cutoff = now.addingTimeInterval(-windowSeconds)
            let active = (table[key] ?? []).filter { $0 > cutoff }
            table[key] = active.isEmpty ? nil : active
            return active.count >= maxFailures
        }
    }

    /// Records a failed authentication attempt and returns `true` if the IP has now reached/exceeded the rate limit.
    @discardableResult
    public func recordFailure(ip: String, now: Date = Date()) -> Bool {
        let key = NetworkDiscovery.normalizeIPAddress(ip)
        return lock.withLock { table in
            let cutoff = now.addingTimeInterval(-windowSeconds)
            // Bound table growth against spoofed/sweeping IP scanners by pruning expired entries periodically.
            if table.count >= 256 {
                table = table.compactMapValues { stamps in
                    let fresh = stamps.filter { $0 > cutoff }
                    return fresh.isEmpty ? nil : fresh
                }
                if table.count >= 1024, table[key] == nil, let oldestKey = table.keys.first {
                    table.removeValue(forKey: oldestKey)
                }
            }
            var active = (table[key] ?? []).filter { $0 > cutoff }
            active.append(now)
            table[key] = active
            return active.count >= maxFailures
        }
    }

    public func reset(ip: String) {
        let key = NetworkDiscovery.normalizeIPAddress(ip)
        lock.withLock { _ = $0.removeValue(forKey: key) }
    }
}
