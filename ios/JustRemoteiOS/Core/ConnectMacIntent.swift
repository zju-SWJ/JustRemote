import AppIntents
import Foundation

// MARK: - Native Apple AppIntent (Siri / Shortcuts / Lock Screen / Action Button)

public extension Notification.Name {
    static let justRemoteConnectPrimaryMac = Notification.Name("com.sunwujie.justremote.connectPrimaryMac")
}

/// Invoked explicitly by the user via Siri, Shortcuts, Control Center, Lock Screen, or Action Button.
/// Never triggers on normal manual app launch.
public struct ConnectMacIntent: AppIntent {
    public static let title: LocalizedStringResource = "Connect to My Computer"
    public static let description = IntentDescription("Open JustRemote and connect to the last computer you used.")
    public static let openAppWhenRun: Bool = true

    @MainActor
    private static var hasPendingConnectRequest: Bool = false

    @MainActor
    public static func consumePendingConnectRequest() -> Bool {
        guard hasPendingConnectRequest else { return false }
        hasPendingConnectRequest = false
        return true
    }

    @MainActor
    public static func clearPendingConnectRequest() {
        hasPendingConnectRequest = false
    }

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        Self.hasPendingConnectRequest = true
        NotificationCenter.default.post(name: .justRemoteConnectPrimaryMac, object: nil)
        return .result()
    }
}

public struct JustRemoteAppShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ConnectMacIntent(),
            phrases: [
                "Connect to my computer with \(.applicationName)",
                "Open \(.applicationName) and connect to my computer"
            ],
            shortTitle: "Connect to My Computer",
            systemImageName: "desktopcomputer"
        )
    }
}
