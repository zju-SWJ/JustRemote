import AppKit
import Combine
import Darwin
import Foundation
import JustRemoteCore
import SwiftUI

struct LaunchOptions: Sendable {
    var headless = false
    var mockMode = false
    var port: UInt16 = JustRemoteProtocol.defaultPort
    var tokenOverride: String?
    var printToken = false
    var snapshotMenubarPath: String?
    var snapshotDarkMode = false
    var snapshotLanguage: String?
    var showHelp = false

    static func parse(_ arguments: [String]) -> LaunchOptions {
        var opts = LaunchOptions()
        var i = 1
        while i < arguments.count {
            switch arguments[i] {
            case "--headless": opts.headless = true
            case "--mock": opts.mockMode = true
            case "--port": if i + 1 < arguments.count, let p = UInt16(arguments[i + 1]) { opts.port = p; i += 1 }
            case "--token": if i + 1 < arguments.count { opts.tokenOverride = arguments[i + 1]; i += 1 }
            case "--print-token": opts.printToken = true
            case "--snapshot-menubar": if i + 1 < arguments.count { opts.snapshotMenubarPath = arguments[i + 1]; i += 1 }
            case "--dark": opts.snapshotDarkMode = true
            case "--lang": if i + 1 < arguments.count { opts.snapshotLanguage = arguments[i + 1]; i += 1 }
            case "-h", "--help": opts.showHelp = true
            default: break
            }
            i += 1
        }
        return opts
    }

    static let usageText = """
    JustRemote (轻远控) — Pure Native macOS Menu Bar Host & CLI

    Usage: JustRemote [options]
      --headless                 Run server in foreground without Menu Bar GUI
      --mock                     Use synthetic Retina IOSurface capture
      --port <port>              TCP port to bind (default: \(JustRemoteProtocol.defaultPort))
      --token <token>            Override pairing token for this session
      --print-token              Print raw pairing token & pairing URIs in --headless mode
      --snapshot-menubar <path>  Render MenuBarView to a 2x Retina PNG
      --dark                     Use Dark Aqua appearance with --snapshot-menubar
      --lang <zh-Hans|en>        Override UI language for --snapshot-menubar
      -h, --help                 Show this help message
    """
}

@main
enum JustRemoteEntryPoint {
    static func main() {
        let options = LaunchOptions.parse(CommandLine.arguments)
        if options.showHelp { print(LaunchOptions.usageText); return }
        if let path = options.snapshotMenubarPath { runMenuBarSnapshot(outputPath: path, options: options) }
        else if options.headless { runHeadless(options: options) }
        else { MainActor.assumeIsolated { runMenuBarApp(options: options) } }
    }

    @MainActor
    private static func runMenuBarApp(options: LaunchOptions) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = JustRemoteStatusBarController(options: options)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
        Darwin.exit(0)
    }

    private static func runMenuBarSnapshot(outputPath: String, options: LaunchOptions) -> Never {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            let forcedLang = options.snapshotLanguage.flatMap(AppLanguage.init(rawValue:))

            Task { @MainActor in
                let engine = RemoteEngine(port: options.port, mockMode: true, tokenOverride: options.tokenOverride ?? "snapshot-token-preview")
                try? await engine.start()
                await engine.refreshNetwork()
                await engine.refreshTargets()

                let appearance = NSAppearance(named: options.snapshotDarkMode ? .darkAqua : .aqua)
                app.appearance = appearance
                let hostingView = NSHostingView(rootView: MenuBarSnapshotHostView(
                    engine: engine, updater: UpdaterController(allowBackgroundStart: false),
                    isDark: options.snapshotDarkMode, languageOverride: forcedLang
                ))
                hostingView.appearance = appearance
                hostingView.layoutSubtreeIfNeeded()
                let bounds = CGRect(origin: .zero, size: hostingView.fittingSize)
                hostingView.frame = bounds

                let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = appearance; window.isOpaque = false; window.backgroundColor = .clear
                window.contentView = hostingView; window.displayIfNeeded()
                try? await Task.sleep(for: .milliseconds(150))
                hostingView.layoutSubtreeIfNeeded()
                let finalBounds = CGRect(origin: .zero, size: hostingView.fittingSize)
                window.setContentSize(finalBounds.size); hostingView.frame = finalBounds; window.displayIfNeeded()

                let pxW = max(1, Int((finalBounds.width * 2.0).rounded()))
                let pxH = max(1, Int((finalBounds.height * 2.0).rounded()))
                guard let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: pxW, pixelsHigh: pxH, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                ) else { await engine.stop(); Darwin.exit(1) }
                rep.size = finalBounds.size
                hostingView.cacheDisplay(in: finalBounds, to: rep)

                guard let pngData = rep.representation(using: .png, properties: [:]) else { await engine.stop(); Darwin.exit(1) }
                let outputURL = URL(fileURLWithPath: outputPath)
                try? FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                do {
                    try pngData.write(to: outputURL)
                    print("MenuBarView snapshot written to \(outputURL.path) (\(pxW)x\(pxH)px, \(options.snapshotDarkMode ? "dark" : "light"))")
                    fflush(stdout)
                } catch {
                    fputs("Failed to write snapshot: \(error.localizedDescription)\n", stderr)
                    await engine.stop(); Darwin.exit(1)
                }
                await engine.stop(); Darwin.exit(0)
            }
            RunLoop.main.run()
        }
        Darwin.exit(0)
    }

    private static func runHeadless(options: LaunchOptions) -> Never {
        ProcessFailSafe.deferSignalsToCaller()
        signal(SIGINT, SIG_IGN); signal(SIGTERM, SIG_IGN)
        let sigInt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        let sigTerm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        let state = HeadlessHolder()

        let shutdown: () -> Void = {
            Task { @MainActor in
                guard !state.isShuttingDown else { return }
                state.isShuttingDown = true
                await state.engine?.stop()
                ProcessFailSafe.restoreAll()
                fflush(stdout); fflush(stderr); Darwin.exit(0)
            }
        }
        sigInt.setEventHandler(handler: shutdown); sigTerm.setEventHandler(handler: shutdown)
        sigInt.resume(); sigTerm.resume()

        Task { @MainActor in
            let engine = RemoteEngine(port: options.port, mockMode: options.mockMode, tokenOverride: options.tokenOverride)
            state.engine = engine
            do {
                try await engine.start()
                print("JustRemote headless native server ready\n  Port:     \(engine.port)\n  Mock:     \(engine.isMockMode)\n  LocalWS:  ws://127.0.0.1:\(engine.port)/ws?v=1.3")
                if options.printToken {
                    print("  Token:    \(engine.pairingToken)")
                    if let lanURL = engine.pairingURL(mode: .lanOnly) { print("  LANPair:  \(lanURL.absoluteString)") }
                    if let autoURL = engine.pairingURL(mode: .auto) { print("  AutoPair: \(autoURL.absoluteString)") }
                } else {
                    print("  Token:    <redacted> (pass --print-token to display)")
                }
                fflush(stdout)
            } catch {
                fputs("JustRemote headless failed to start: \(error.localizedDescription)\n", stderr)
                fflush(stderr); Darwin.exit(1)
            }
        }
        withExtendedLifetime((sigInt, sigTerm, state)) { RunLoop.main.run() }
        Darwin.exit(0)
    }
}

private struct MenuBarSnapshotHostView: View {
    @ObservedObject var engine: RemoteEngine
    @ObservedObject var updater: UpdaterController
    let isDark: Bool
    let languageOverride: AppLanguage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        MenuBarView(engine: engine, updater: updater, languageOverride: languageOverride)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(isDark ? 0.18 : 0.12), lineWidth: 0.5))
            .padding(12)
            .background(isDark ? Color(white: 0.08) : Color(white: 0.90))
            .environment(\.colorScheme, isDark ? .dark : .light)
    }
}

@MainActor private final class HeadlessHolder { var engine: RemoteEngine?; var isShuttingDown = false }

@MainActor
final class JustRemoteStatusBarController: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let engine: RemoteEngine
    private let updater: UpdaterController
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var hostingController: NSHostingController<MenuBarView>?
    private var cancellables: Set<AnyCancellable> = []
    private var isTerminating = false

    init(options: LaunchOptions) {
        self.engine = RemoteEngine(port: options.port, mockMode: options.mockMode, tokenOverride: options.tokenOverride)
        self.updater = UpdaterController(allowBackgroundStart: true)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let controller = NSHostingController(rootView: MenuBarView(engine: engine, updater: updater))
        controller.sizingOptions = .preferredContentSize
        hostingController = controller
        popover.contentViewController = controller; popover.behavior = .transient; popover.animates = true; popover.delegate = self

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self; button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp]); button.imagePosition = .imageLeading
        }
        statusItem = item
        updateStatusItemAppearance()

        let refresh: () -> Void = { [weak self] in self?.updateStatusItemAppearance() }
        engine.$isRunning.receive(on: RunLoop.main).sink { _ in refresh() }.store(in: &cancellables)
        engine.$connectedClients.receive(on: RunLoop.main).sink { _ in refresh() }.store(in: &cancellables)
        engine.$permissions.receive(on: RunLoop.main).sink { _ in refresh() }.store(in: &cancellables)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main).sink { _ in refresh() }.store(in: &cancellables)

        Task { @MainActor in if !engine.isRunning { try? await engine.start() } }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating else { return .terminateNow }
        isTerminating = true
        Task { @MainActor [weak self] in await self?.engine.stop(); NSApp.reply(toApplicationShouldTerminate: true) }
        Task { @MainActor in try? await Task.sleep(for: .seconds(1.5)); NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    private func updateStatusItemAppearance() {
        guard let button = statusItem?.button else { return }
        let lang = AppLanguage.current
        let showWarning = engine.isRunning && !engine.isMockMode && !engine.permissions.allGranted
        let a11yValue = !engine.isRunning
            ? lang.statusSummary(isRunning: false, isPaused: engine.isPaused, clientCount: 0)
            : (showWarning ? lang.t("需要系统权限", "Permissions Required")
                           : lang.statusSummary(isRunning: true, isPaused: false, clientCount: engine.connectedClients.count))

        if let image = Bundle.main.image(forResource: "MenuBarIcon") {
            let copy = image.copy() as? NSImage ?? image
            copy.size = NSSize(width: 18, height: 18); copy.isTemplate = true; button.image = copy
        } else {
            let img = NSImage(systemSymbolName: engine.isRunning ? "cursorarrow.rays" : "pause.circle", accessibilityDescription: lang.brandName)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13.5, weight: .regular))
            img?.isTemplate = true; button.image = img
        }
        button.alphaValue = engine.isRunning ? 1.0 : 0.42

        if showWarning,
           let warn = NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: nil)?
               .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [.systemOrange]))) {
            let att = NSTextAttachment(); att.image = warn; att.bounds = CGRect(x: 1, y: -1.5, width: 11, height: 11)
            let attr = NSMutableAttributedString(string: " "); attr.append(NSAttributedString(attachment: att))
            button.attributedTitle = attr
        } else {
            button.title = ""
        }
        button.setAccessibilityLabel(lang.brandName)
        button.setAccessibilityValue(a11yValue)
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        if popover.isShown { popover.performClose(sender); return }
        if let hostingView = hostingController?.view {
            hostingView.layoutSubtreeIfNeeded()
            let size = hostingView.fittingSize
            if size.width > 0 && size.height > 0 { popover.contentSize = size }
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverWillShow(_ notification: Notification) {
        engine.refreshPermissions()
        engine.refreshMicDriverStatus()
        Task { @MainActor in await engine.refreshNetwork(); await engine.refreshTargets() }
    }
}
