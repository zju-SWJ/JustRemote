import SwiftUI
import UIKit

// MARK: - Root Pointer-Lock Coordinator (Real UIKit Root VC Pointer Lock for Bluetooth Mice)

@MainActor
final class PointerLockCoordinator {
    static let shared = PointerLockCoordinator()

    private weak var rootViewController: UIViewController?

    var prefersPointerLocked: Bool = false {
        didSet {
            guard oldValue != prefersPointerLocked else { return }
            rootViewController?.setNeedsUpdateOfPrefersPointerLocked()
        }
    }

    var deferAllSystemEdgeGestures: Bool = false {
        didSet {
            guard oldValue != deferAllSystemEdgeGestures else { return }
            rootViewController?.setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        }
    }

    func attach(rootViewController: UIViewController) {
        self.rootViewController = rootViewController
        rootViewController.setNeedsUpdateOfPrefersPointerLocked()
        rootViewController.setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
    }
}

final class PointerLockHostingController<Content: View>: UIHostingController<Content> {
    override var prefersPointerLocked: Bool {
        PointerLockCoordinator.shared.prefersPointerLocked
    }

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        PointerLockCoordinator.shared.deferAllSystemEdgeGestures ? .all : []
    }
}

// MARK: - Shared App Container & UIKit Scene Lifecycle

@MainActor
final class JustRemoteAppContainer {
    let hostStore: HostStore
    let client: RemoteClient
    let bonjourBrowser = BonjourBrowser()

    init() {
        let store = HostStore()
        self.hostStore = store
        self.client = RemoteClient(hostStore: store)
    }
}

@main
final class JustRemoteAppDelegate: UIResponder, UIApplicationDelegate {
    @MainActor static let sharedContainer = JustRemoteAppContainer()

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        config.delegateClass = JustRemoteSceneDelegate.self
        return config
    }
}

@MainActor
final class JustRemoteSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let container = JustRemoteAppDelegate.sharedContainer
        let rootView = RootContentView(
            client: container.client,
            hostStore: container.hostStore,
            bonjourBrowser: container.bonjourBrowser
        )
        let hostingController = PointerLockHostingController(rootView: rootView)
        PointerLockCoordinator.shared.attach(rootViewController: hostingController)

        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = hostingController
        self.window = window
        window.makeKeyAndVisible()

        for context in connectionOptions.urlContexts {
            _ = container.client.connect(pairingURLString: context.url.absoluteString)
        }
        container.client.handleAutoLaunchIfNeeded()
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        let client = JustRemoteAppDelegate.sharedContainer.client
        for context in URLContexts {
            _ = client.connect(pairingURLString: context.url.absoluteString)
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        let container = JustRemoteAppDelegate.sharedContainer
        container.client.handleScenePhase(isActive: true)
        container.client.handleAutoLaunchIfNeeded()
        if !container.client.connectionState.isActiveOrConnecting {
            container.bonjourBrowser.start()
        }
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        let container = JustRemoteAppDelegate.sharedContainer
        container.client.handleScenePhase(isActive: false)
        container.bonjourBrowser.stop()
    }
}

// MARK: - Root SwiftUI View

private struct RootContentView: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject var hostStore: HostStore
    @ObservedObject var bonjourBrowser: BonjourBrowser

    var body: some View {
        Group {
            if client.connectionState.isActiveOrConnecting {
                SessionView(client: client, hostStore: hostStore)
                    .transition(.opacity)
            } else {
                DiscoveryView(
                    client: client,
                    hostStore: hostStore,
                    browser: bonjourBrowser
                )
                .transition(.opacity)
            }
        }
        .animation(.easeInOut, value: client.connectionState.isActiveOrConnecting)
    }
}
