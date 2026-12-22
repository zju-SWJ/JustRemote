import AppKit
import Combine
import Darwin
import Foundation
import JustRemoteCore
import SwiftUI

// MARK: - CLI Launch Options

struct LaunchOptions: Sendable {
    var headless: Bool = false
    var mockMode: Bool = false
    var port: UInt16 = JustRemoteProtocol.defaultPort
    var tokenOverride: String? = nil
    var printToken: Bool = false
    var snapshotMenubarPath: String? = nil
    var snapshotDarkMode: Bool = false
    var snapshotLanguage: String? = nil
    var showHelp: Bool = false

    static func parse(_ arguments: [String]) -> LaunchOptions {
        var opts = LaunchOptions()
        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--headless":
                opts.headless = true
            case "--mock":
                opts.mockMode = true
            case "--port":
                if index + 1 < arguments.count, let parsed = UInt16(arguments[index + 1]) {
                    opts.port = parsed
                    index += 1
                }
            case "--token":
                if index + 1 < arguments.count {
                    opts.tokenOverride = arguments[index + 1]
                    index += 1
                }
            case "--print-token":
                opts.printToken = true
            case "--snapshot-menubar":
                if index + 1 < arguments.count {
                    opts.snapshotMenubarPath = arguments[index + 1]
                    index += 1
                }
            case "--dark":
                opts.snapshotDarkMode = true
            case "--lang":
                if index + 1 < arguments.count {
                    opts.snapshotLanguage = arguments[index + 1]
                    index += 1
                }
            case "-h", "--help":
                opts.showHelp = true
            default:
                break
            }
            index += 1
        }
        return opts
    }

    static let usageText = """
    JustRemote (轻远控) — Pure Native macOS Menu Bar Host & CLI

    Usage:
      JustRemote [options]

    Options:
      --headless                 Run server in foreground without Menu Bar GUI
      --mock                     Use synthetic Retina IOSurface capture (no Screen Recording needed)
      --port <port>              TCP port to bind (default: \(JustRemoteProtocol.defaultPort))
      --token <token>            Override pairing token for this session
      --print-token              Print raw pairing token & pairing URIs to stdout in --headless mode
      --snapshot-menubar <path>  Render MenuBarView to a 2x Retina PNG for visual verification
      --dark                     Use Dark Aqua appearance with --snapshot-menubar
      --lang <zh-Hans|en>        Override UI language for --snapshot-menubar (does not modify defaults)
      -h, --help                 Show this help message
    """
}

// MARK: - Process Entry Point

@main
enum JustRemoteEntryPoint {
    static func main() {
        let options = LaunchOptions.parse(CommandLine.arguments)
        if options.showHelp {
            print(LaunchOptions.usageText)
            return
        }

        if let snapshotPath = options.snapshotMenubarPath {
            runMenuBarSnapshot(outputPath: snapshotPath, options: options)
        } else if options.headless {
            runHeadless(options: options)
        } else {
            MainActor.assumeIsolated {
                runMenuBarApp(options: options)
            }
        }
    }

    @MainActor
    private static func runMenuBarApp(options: LaunchOptions) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = JustRemoteStatusBarController(options: options)
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
        Darwin.exit(0)
    }

    private static func runMenuBarSnapshot(outputPath: String, options: LaunchOptions) -> Never {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)

            let forcedLang = options.snapshotLanguage.flatMap(AppLanguage.init(rawValue:))

            Task { @MainActor in
                let engine = RemoteEngine(
                    port: options.port,
                    mockMode: true,
                    tokenOverride: options.tokenOverride ?? "snapshot-token-preview"
                )
                do {
                    try await engine.start()
                } catch {
                    fputs("Snapshot warning: engine.start() failed (\(error.localizedDescription)); rendering static state.\n", stderr)
                }
                await engine.refreshNetwork()
                await engine.refreshTargets()

                let appearanceName: NSAppearance.Name = options.snapshotDarkMode ? .darkAqua : .aqua
                let appearance = NSAppearance(named: appearanceName)
                app.appearance = appearance

                let updater = UpdaterController(allowBackgroundStart: false)
                let container = MenuBarSnapshotHostView(
                    engine: engine,
                    updater: updater,
                    isDark: options.snapshotDarkMode,
                    languageOverride: forcedLang
                )
                let hostingView = NSHostingView(rootView: container)
                hostingView.appearance = appearance
                hostingView.layoutSubtreeIfNeeded()
                let fittingSize = hostingView.fittingSize
                let bounds = CGRect(origin: .zero, size: fittingSize)
                hostingView.frame = bounds

                let window = NSWindow(
                    contentRect: bounds,
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                window.appearance = appearance
                window.isOpaque = false
                window.backgroundColor = .clear
                window.contentView = hostingView
                window.displayIfNeeded()
                hostingView.layoutSubtreeIfNeeded()

                try? await Task.sleep(for: .milliseconds(150))
                hostingView.layoutSubtreeIfNeeded()
                let finalSize = hostingView.fittingSize
                let finalBounds = CGRect(origin: .zero, size: finalSize)
                window.setContentSize(finalSize)
                hostingView.frame = finalBounds
                window.displayIfNeeded()

                let scale: CGFloat = 2.0
                let pxW = max(1, Int((finalBounds.width * scale).rounded()))
                let pxH = max(1, Int((finalBounds.height * scale).rounded()))

                guard let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: pxW,
                    pixelsHigh: pxH,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ) else {
                    fputs("Failed to allocate bitmap rep\n", stderr)
                    await engine.stop()
                    Darwin.exit(1)
                }
                rep.size = finalBounds.size
                hostingView.cacheDisplay(in: finalBounds, to: rep)

                guard let pngData = rep.representation(using: .png, properties: [:]) else {
                    fputs("Failed to encode PNG\n", stderr)
                    await engine.stop()
                    Darwin.exit(1)
                }

                let outputURL = URL(fileURLWithPath: outputPath)
                try? FileManager.default.createDirectory(
                    at: outputURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                do {
                    try pngData.write(to: outputURL)
                    print("MenuBarView snapshot written to \(outputURL.path) (\(pxW)x\(pxH)px, \(options.snapshotDarkMode ? "dark" : "light"))")
                    fflush(stdout)
                } catch {
                    fputs("Failed to write snapshot: \(error.localizedDescription)\n", stderr)
                    await engine.stop()
                    Darwin.exit(1)
                }

                await engine.stop()
                Darwin.exit(0)
            }

            RunLoop.main.run()
        }
        Darwin.exit(0)
    }

    private static func runHeadless(options: LaunchOptions) -> Never {
        // Defer SIGINT/SIGTERM handling strictly to this graceful shutdown path so `ProcessFailSafe`
        // never races on a background queue with `await engine.stop()`.
        ProcessFailSafe.deferSignalsToCaller()
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)

        let sigIntSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        let sigTermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)

        let state = HeadlessHolder()

        let handleShutdown: () -> Void = {
            Task { @MainActor in
                guard !state.isShuttingDown else { return }
                state.isShuttingDown = true
                if let engine = state.engine {
                    await engine.stop()
                }
                ProcessFailSafe.restoreAll()
                fflush(stdout)
                fflush(stderr)
                Darwin.exit(0)
            }
        }

        sigIntSource.setEventHandler(handler: handleShutdown)
        sigTermSource.setEventHandler(handler: handleShutdown)
        sigIntSource.resume()
        sigTermSource.resume()

        Task { @MainActor in
            let engine = RemoteEngine(
                port: options.port,
                mockMode: options.mockMode,
                tokenOverride: options.tokenOverride
            )
            state.engine = engine

            do {
                try await engine.start()
                let localWS = "ws://127.0.0.1:\(engine.port)/ws?v=1.3"
                print("JustRemote headless native server ready")
                print("  Port:     \(engine.port)")
                print("  Mock:     \(engine.isMockMode)")
                print("  LocalWS:  \(localWS)")
                if options.printToken {
                    print("  Token:    \(engine.pairingToken)")
                    if let lanURL = engine.pairingURL(mode: .lanOnly) {
                        print("  LANPair:  \(lanURL.absoluteString)")
                    }
                    if let autoURL = engine.pairingURL(mode: .auto) {
                        print("  AutoPair: \(autoURL.absoluteString)")
                    }
                } else {
                    print("  Token:    <redacted> (pass --print-token to display)")
                }
                fflush(stdout)
            } catch {
                fputs("JustRemote headless failed to start: \(error.localizedDescription)\n", stderr)
                fflush(stderr)
                Darwin.exit(1)
            }
        }

        withExtendedLifetime((sigIntSource, sigTermSource, state)) {
            RunLoop.main.run()
        }
        Darwin.exit(0)
    }
}

/// Simulates the native macOS 27 popover surface strictly for `--snapshot-menubar` previews.
private struct MenuBarSnapshotHostView: View {
    @ObservedObject var engine: RemoteEngine
    @ObservedObject var updater: UpdaterController
    let isDark: Bool
    let languageOverride: AppLanguage?

    var body: some View {
        MenuBarView(engine: engine, updater: updater, languageOverride: languageOverride)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(isDark ? 0.18 : 0.12), lineWidth: 0.5)
            )
            .padding(12)
            .background(isDark ? Color(white: 0.08) : Color(white: 0.90))
            .environment(\.colorScheme, isDark ? .dark : .light)
    }
}

@MainActor
private final class HeadlessHolder {
    var engine: RemoteEngine?
    var isShuttingDown: Bool = false
}

// MARK: - Native AppKit NSStatusItem + NSPopover Controller
// Using NSPopover with NSHostingController.sizingOptions = .preferredContentSize guarantees exact
// zero-margin content hugging on macOS 27 (no cached SwiftUI MenuBarExtra top/bottom dead bands).

@MainActor
final class JustRemoteStatusBarController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let engine: RemoteEngine
    private let updater: UpdaterController
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var hostingController: NSHostingController<MenuBarView>?
    private var cancellables: Set<AnyCancellable> = []

    init(options: LaunchOptions) {
        self.engine = RemoteEngine(
            port: options.port,
            mockMode: options.mockMode,
            tokenOverride: options.tokenOverride
        )
        self.updater = UpdaterController(allowBackgroundStart: true)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        configurePopover()
        configureStatusItem()
        observeEngineState()

        Task { @MainActor in
            guard !engine.isRunning else { return }
            do {
                try await engine.start()
            } catch {
                // Surfaced cleanly via `engine.lastError`
            }
        }
    }

    private var isTerminating = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateNow }
        isTerminating = true

        Task { @MainActor [weak self] in
            // Guarantee Virtual Display un-mirror, Privacy Curtain teardown & Mac audio unmute before exit.
            await self?.engine.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        // Fail-safe guard so app never hangs on macOS logout/shutdown.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func configurePopover() {
        let controller = NSHostingController(rootView: MenuBarView(engine: engine, updater: updater))
        controller.sizingOptions = .preferredContentSize
        hostingController = controller

        popover.contentViewController = controller
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
        }
        statusItem = item
        updateStatusItemAppearance()
    }

    private func observeEngineState() {
        engine.$isRunning
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItemAppearance() }
            .store(in: &cancellables)

        engine.$connectedClients
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItemAppearance() }
            .store(in: &cancellables)

        engine.$permissions
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItemAppearance() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusItemAppearance() }
            .store(in: &cancellables)
    }

    private static func loadBrandMenuBarTemplate() -> NSImage? {
        if let image = Bundle.main.image(forResource: "MenuBarIcon") {
            let copy = image.copy() as? NSImage ?? image
            copy.size = NSSize(width: 18, height: 18)
            copy.isTemplate = true
            return copy
        }
        return nil
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }

        let lang = AppLanguage.current
        let accessibilityValue: String
        let iconAlpha: CGFloat
        let showPermissionWarning: Bool

        if !engine.isRunning {
            accessibilityValue = lang.statusSummary(isRunning: false, isPaused: engine.isPaused, clientCount: 0)
            iconAlpha = 0.42
            showPermissionWarning = false
        } else if !engine.isMockMode && !engine.permissions.allGranted {
            accessibilityValue = lang.t("需要系统权限", "Permissions Required")
            iconAlpha = 1.0
            showPermissionWarning = true
        } else {
            accessibilityValue = lang.statusSummary(
                isRunning: true,
                isPaused: false,
                clientCount: engine.connectedClients.count
            )
            iconAlpha = 1.0
            showPermissionWarning = false
        }

        if let brandIcon = Self.loadBrandMenuBarTemplate() {
            button.image = brandIcon
        } else {
            let fallbackSymbol = engine.isRunning ? "cursorarrow.rays" : "pause.circle"
            let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .regular)
            let image = NSImage(systemSymbolName: fallbackSymbol, accessibilityDescription: lang.brandName)?
                .withSymbolConfiguration(config)
            image?.isTemplate = true
            button.image = image
        }

        button.alphaValue = iconAlpha
        if showPermissionWarning,
           let warnSymbol = NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [.systemOrange]))
            )
        {
            let attachment = NSTextAttachment()
            attachment.image = warnSymbol
            attachment.bounds = CGRect(x: 1, y: -1.5, width: 11, height: 11)
            let attr = NSMutableAttributedString(string: " ")
            attr.append(NSAttributedString(attachment: attachment))
            button.attributedTitle = attr
        } else {
            // Pure separated two-wing icon only — never clutter the Menu Bar with a client count.
            button.title = ""
        }
        button.setAccessibilityLabel(lang.brandName)
        button.setAccessibilityValue(accessibilityValue)
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
            return
        }

        if let hostingView = hostingController?.view {
            hostingView.layoutSubtreeIfNeeded()
            let size = hostingView.fittingSize
            if size.width > 0 && size.height > 0 {
                popover.contentSize = size
            }
        }

        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverWillShow(_ notification: Notification) {
        engine.refreshPermissions()
        engine.refreshMicDriverStatus()
        Task { @MainActor in
            await engine.refreshNetwork()
            await engine.refreshTargets()
        }
    }
}
