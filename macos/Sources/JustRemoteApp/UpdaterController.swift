import AppKit
import Combine
import Foundation
#if canImport(Sparkle)
import Sparkle
#endif

/// Thin `@MainActor` wrapper around Sparkle 2 (`SPUStandardUpdaterController`).
///
/// Automatically activates Sparkle background update checks ONLY when running from a
/// bundled `.app` with both `SUFeedURL` and `SUPublicEDKey` configured in `Info.plist`.
/// Local contributor/dev builds without a signing key remain completely silent (never
/// displaying Sparkle signature error alerts) and fall back cleanly to GitHub Releases.
@MainActor
final class UpdaterController: ObservableObject {
    static let releasesFallbackURL = URL(string: "https://github.com/zju-SWJ/JustRemote/releases/latest")!

    @Published private(set) var canCheckForUpdates: Bool = true
    let isSparkleConfigured: Bool

    #if canImport(Sparkle)
    private var sparkleController: SPUStandardUpdaterController?
    private var cancellable: AnyCancellable?
    #endif

    init(allowBackgroundStart: Bool = true) {
        let info = Bundle.main.infoDictionary
        let feedURL = (info?["SUFeedURL"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let publicEDKey = (info?["SUPublicEDKey"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isAppBundle = Bundle.main.bundleURL.pathExtension.lowercased() == "app"

        #if canImport(Sparkle)
        let configured = allowBackgroundStart
            && isAppBundle
            && !feedURL.isEmpty
            && URL(string: feedURL) != nil
            && !publicEDKey.isEmpty

        self.isSparkleConfigured = configured

        if configured {
            let controller = SPUStandardUpdaterController(
                startingUpdater: true,
                updaterDelegate: nil,
                userDriverDelegate: nil
            )
            self.sparkleController = controller
            self.canCheckForUpdates = controller.updater.canCheckForUpdates
            self.cancellable = controller.updater.publisher(for: \.canCheckForUpdates)
                .receive(on: RunLoop.main)
                .sink { [weak self] canCheck in
                    self?.canCheckForUpdates = canCheck
                }
        } else {
            self.canCheckForUpdates = true
        }
        #else
        self.isSparkleConfigured = false
        self.canCheckForUpdates = true
        #endif
    }

    func checkForUpdates() {
        #if canImport(Sparkle)
        if let sparkleController {
            NSApp.activate(ignoringOtherApps: true)
            sparkleController.checkForUpdates(nil)
            return
        }
        #endif
        NSWorkspace.shared.open(Self.releasesFallbackURL)
    }
}
