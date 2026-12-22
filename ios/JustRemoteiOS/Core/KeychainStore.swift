import Foundation
import LocalAuthentication
import Security

/// Minimal, 100% public Apple `Security.framework` Keychain helper for storing Mac pairing tokens
/// and optional per-host Face ID / Touch ID gated Mac unlock passwords.
public protocol TokenKeychain: Sendable {
    func save(token: String, account: String) throws
    func load(account: String) -> String?
    func delete(account: String)

    func saveBiometricPassword(_ password: String, forHostID hostID: UUID) throws
    func hasBiometricPassword(forHostID hostID: UUID) -> Bool
    func loadBiometricPassword(forHostID hostID: UUID, reason: String) async throws -> String?
    func deleteBiometricPassword(forHostID hostID: UUID)
}

public enum BiometricKind: Equatable, Sendable {
    case faceID
    case touchID
    case passcode

    public var systemImage: String {
        switch self {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        case .passcode: return "lock.shield"
        }
    }

    public func unlockTitle(in language: AppLanguage? = nil) -> String {
        switch self {
        case .faceID: return L10n.tr("面容 ID 解锁 Mac", "Face ID Mac Unlock", language: language)
        case .touchID: return L10n.tr("触控 ID 解锁 Mac", "Touch ID Mac Unlock", language: language)
        case .passcode: return L10n.tr("快捷解锁 Mac", "Quick Mac Unlock", language: language)
        }
    }

    public func setupUnlockTitle(in language: AppLanguage? = nil) -> String {
        switch self {
        case .faceID: return L10n.tr("设置面容 ID 解锁", "Set Up Face ID Unlock", language: language)
        case .touchID: return L10n.tr("设置触控 ID 解锁", "Set Up Touch ID Unlock", language: language)
        case .passcode: return L10n.tr("设置快捷解锁", "Set Up Quick Unlock", language: language)
        }
    }

    public func keychainNotice(in language: AppLanguage? = nil) -> String {
        switch self {
        case .faceID:
            return L10n.tr("仅存于本机面容 ID 钥匙串，绝不经过剪贴板。", "Stored in Face ID Keychain on this device. Never touches clipboard.", language: language)
        case .touchID:
            return L10n.tr("仅存于本机触控 ID 钥匙串，绝不经过剪贴板。", "Stored in Touch ID Keychain on this device. Never touches clipboard.", language: language)
        case .passcode:
            return L10n.tr("仅存于本机安全钥匙串，绝不经过剪贴板。", "Stored securely in Keychain on this device. Never touches clipboard.", language: language)
        }
    }

    public func authReason(hostName: String, in language: AppLanguage? = nil) -> String {
        switch self {
        case .faceID:
            return L10n.tr("使用面容 ID 解锁 \(hostName)", "Use Face ID to unlock \(hostName)", language: language)
        case .touchID:
            return L10n.tr("使用触控 ID 解锁 \(hostName)", "Use Touch ID to unlock \(hostName)", language: language)
        case .passcode:
            return L10n.tr("验证身份以解锁 \(hostName)", "Authenticate to unlock \(hostName)", language: language)
        }
    }

    public func failureToast(in language: AppLanguage? = nil) -> String {
        switch self {
        case .faceID: return L10n.tr("面容 ID 验证未通过", "Face ID authentication failed", language: language)
        case .touchID: return L10n.tr("触控 ID 验证未通过", "Touch ID authentication failed", language: language)
        case .passcode: return L10n.tr("身份验证未通过", "Authentication failed", language: language)
        }
    }
}

public enum KeychainError: Error, Equatable, Sendable {
    case encodingFailed
    case authenticationCancelled
    case osStatus(OSStatus)
}

public final class KeychainStore: TokenKeychain, @unchecked Sendable {
    public let service: String
    private var biometricService: String { "\(service).biometric" }

    public init(service: String = "com.sunwujie.JustRemote.iOS.tokens") {
        self.service = service
    }

    /// Detects the active device's enrolled biometric capability (`Touch ID` on iPhone Duo / iPad Air,
    /// `Face ID` on Pro iPhones / iPad Pro, or `.passcode` fallback when biometrics are unavailable).
    public static func currentBiometricKind() -> BiometricKind {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return .passcode
        }
        switch context.biometryType {
        case .touchID:
            return .touchID
        case .faceID:
            return .faceID
        default:
            return .passcode
        }
    }

    public func save(token: String, account: String) throws {
        guard let data = token.data(using: .utf8) else {
            throw KeychainError.encodingFailed
        }

        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]

        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }

        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData] = data
            addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.osStatus(addStatus)
            }
            return
        }

        throw KeychainError.osStatus(updateStatus)
    }

    public func load(account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8) else {
            return nil
        }
        return token
    }

    public func delete(account: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Biometry-Gated Per-Host Mac Unlock Password

    private func biometricAccount(for hostID: UUID) -> String {
        "biopw.\(hostID.uuidString)"
    }

    public func saveBiometricPassword(_ password: String, forHostID hostID: UUID) throws {
        guard let data = password.data(using: .utf8), !data.isEmpty else {
            throw KeychainError.encodingFailed
        }

        deleteBiometricPassword(forHostID: hostID)

        var addQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: biometricService,
            kSecAttrAccount: biometricAccount(for: hostID),
            kSecValueData: data
        ]

        let authContext = LAContext()
        var bioError: NSError?
        if authContext.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &bioError),
           let access = SecAccessControlCreateWithFlags(
               nil,
               kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
               .biometryCurrentSet,
               nil
           ) {
            addQuery[kSecAttrAccessControl] = access
        } else {
            addQuery[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainError.osStatus(status)
        }
    }

    /// Checks whether a Face ID / Touch ID gated password exists for `hostID` WITHOUT triggering a biometric prompt.
    public func hasBiometricPassword(forHostID hostID: UUID) -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: biometricService,
            kSecAttrAccount: biometricAccount(for: hostID),
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecUseAuthenticationContext: context
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    public func loadBiometricPassword(forHostID hostID: UUID, reason: String) async throws -> String? {
        let svc = biometricService
        let acct = biometricAccount(for: hostID)
        return try await Task.detached(priority: .userInitiated) {
            let context = LAContext()
            context.localizedReason = reason
            let query: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: svc,
                kSecAttrAccount: acct,
                kSecReturnData: true,
                kSecMatchLimit: kSecMatchLimitOne,
                kSecUseAuthenticationContext: context
            ]

            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            if status == errSecItemNotFound {
                return nil
            }
            if status == errSecUserCanceled {
                throw KeychainError.authenticationCancelled
            }
            guard status == errSecSuccess,
                  let data = item as? Data,
                  let password = String(data: data, encoding: .utf8) else {
                throw KeychainError.osStatus(status)
            }
            return password
        }.value
    }

    public func deleteBiometricPassword(forHostID hostID: UUID) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: biometricService,
            kSecAttrAccount: biometricAccount(for: hostID)
        ]
        SecItemDelete(query as CFDictionary)
    }
}
