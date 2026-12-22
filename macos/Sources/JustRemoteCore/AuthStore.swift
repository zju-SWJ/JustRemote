import Foundation
import Security
import os

public enum PairingURLMode: String, Sendable, CaseIterable, Equatable {
    case auto
    case lanOnly
}

/// Manages persistent cryptographic pairing tokens and pairing URL construction.
public final class AuthStore: @unchecked Sendable {
    private struct StoredAuth: Codable {
        let token: String
        let createdAt: Date
    }

    private struct State {
        var persistedToken: String
        var overrideToken: String?
    }

    private let lock: OSAllocatedUnfairLock<State>
    private let storageURL: URL?

    public init(storageURL: URL? = AuthStore.defaultStorageURL(), initialToken: String? = nil) {
        self.storageURL = storageURL
        let loaded: String
        if let initialToken, !initialToken.isEmpty {
            loaded = initialToken
        } else if let url = storageURL, let existing = AuthStore.loadToken(from: url) {
            loaded = existing
        } else {
            let fresh = AuthStore.generateSecureToken()
            loaded = fresh
            if let url = storageURL {
                AuthStore.saveToken(fresh, to: url)
            }
        }
        self.lock = OSAllocatedUnfairLock(initialState: State(persistedToken: loaded, overrideToken: nil))
    }

    /// Creates an in-memory AuthStore (useful for tests or ephemeral sessions).
    public static func ephemeral(token: String? = nil) -> AuthStore {
        AuthStore(storageURL: nil, initialToken: token ?? generateSecureToken())
    }

    public static func defaultStorageURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent("JustRemote", isDirectory: true)
            .appendingPathComponent("auth.json", isDirectory: false)
    }

    /// Active token (CLI override takes precedence over persisted token).
    public var currentToken: String {
        lock.withLock { state in
            state.overrideToken ?? state.persistedToken
        }
    }

    /// Temporarily overrides the active token (e.g. `--token` CLI flag) without overwriting persisted storage.
    public func setOverrideToken(_ token: String?) {
        let cleaned = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.withLock { state in
            state.overrideToken = (cleaned?.isEmpty == false) ? cleaned : nil
        }
    }

    /// Constant-time token verification.
    public func validate(token candidate: String?) -> Bool {
        guard let candidate, !candidate.isEmpty else { return false }
        let expected = currentToken
        return Self.constantTimeEquals(candidate, expected)
    }

    /// Generates a new cryptographically secure token and persists it.
    @discardableResult
    public func regenerate() -> String {
        let fresh = Self.generateSecureToken()
        let url = storageURL
        lock.withLock { state in
            state.overrideToken = nil
            state.persistedToken = fresh
        }
        if let url {
            Self.saveToken(fresh, to: url)
        }
        return fresh
    }

    /// Builds a native `justremote://pair` deep-link URL for QR code pairing with JustRemote iOS.
    ///
    /// Format: `justremote://pair?token=<TOKEN>&lan=http://<lanIP>:<port>&ts=http://<tsAddr>:<port>&bonjour=http://<host>.local:<port>&host=<hostName>`
    public func pairingURL(
        mode: PairingURLMode,
        port: UInt16,
        lanIP: String?,
        tailscaleAddress: String?,
        bonjourOrigin: String? = nil,
        macAddress: String? = nil,
        hostName: String
    ) -> URL? {
        let lanOrigin = lanIP.map { "http://\($0):\(port)" }
        let tsOrigin = tailscaleAddress.map { "http://\($0):\(port)" }
        let cleanedBonjour = bonjourOrigin?.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let cleanedMAC = macAddress?.trimmingCharacters(in: .whitespacesAndNewlines)

        if mode == .lanOnly && lanOrigin == nil {
            return nil
        }

        var components = URLComponents()
        components.scheme = "justremote"
        components.host = "pair"

        var items: [URLQueryItem] = [
            URLQueryItem(name: "token", value: currentToken)
        ]
        if let lanOrigin {
            items.append(URLQueryItem(name: "lan", value: lanOrigin))
        } else if mode == .auto && tsOrigin == nil {
            items.append(URLQueryItem(name: "lan", value: "http://127.0.0.1:\(port)"))
        }
        if mode == .auto, let tsOrigin {
            items.append(URLQueryItem(name: "ts", value: tsOrigin))
        }
        if let cleanedBonjour, !cleanedBonjour.isEmpty {
            items.append(URLQueryItem(name: "bonjour", value: cleanedBonjour))
        }
        if let cleanedMAC, !cleanedMAC.isEmpty {
            items.append(URLQueryItem(name: "mac", value: cleanedMAC))
        }
        if !hostName.isEmpty {
            items.append(URLQueryItem(name: "host", value: hostName))
        }
        components.queryItems = items
        return components.url
    }

    /// Generates a 24-byte (192-bit) URL-safe base64 token (32 chars, no padding).
    public static func generateSecureToken(byteCount: Int = 24) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed with OSStatus \(status)")
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    private static func loadToken(from url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(StoredAuth.self, from: data),
              !decoded.token.isEmpty else {
            return nil
        }
        return decoded.token
    }

    private static func saveToken(_ token: String, to url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let payload = StoredAuth(token: token, createdAt: Date())
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: url, options: [.atomic])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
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
