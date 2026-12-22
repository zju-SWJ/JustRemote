import AppKit
import ApplicationServices

/// The order belongs to this Mac, independent of the capture target and the connected phone.
/// Includes running regular apps (sorted by recent activation) followed by unopened macOS Dock
/// pinned apps (assigned stable negative IDs so any app on the Dock can also be launched directly
/// from the Edge Capsule, including while in Single-Window Focus Mode).
@MainActor
final class AppSwitcher: NSObject {
    var onChange: (() -> Void)?
    private let mock: Bool
    private let workspaceNotificationCenter: NotificationCenter?
    private var recent: [pid_t] = []
    private var dockIDByPath: [String: Int32] = [:]
    private var dockURLByID: [Int32: URL] = [:]
    private var nextDockID: Int32 = -1

    init(mock: Bool) {
        self.mock = mock
        self.workspaceNotificationCenter = mock ? nil : NSWorkspace.shared.notificationCenter
        super.init()
        if mock {
            recent = MockCaptureProvider.mockWindows.map { pid_t($0.id) }
            return
        }
        let workspace = NSWorkspace.shared
        if let active = workspace.frontmostApplication { remember(active.processIdentifier) }
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            workspace.notificationCenter.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
    }

    deinit {
        workspaceNotificationCenter?.removeObserver(self)
    }

    @objc private func changed(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if notification.name == NSWorkspace.didTerminateApplicationNotification {
            recent.removeAll { $0 == app.processIdentifier }
        } else if notification.name == NSWorkspace.didActivateApplicationNotification {
            remember(app.processIdentifier)
        }
        onChange?()
    }

    private func remember(_ pid: pid_t) {
        recent.removeAll { $0 == pid }
        recent.insert(pid, at: 0)
    }

    func list(knownIcons: Set<pid_t>) -> [SwitchableApp] {
        if mock {
            return recent.dropFirst().compactMap { pid in
                guard let window = MockCaptureProvider.mockWindows.first(where: { $0.id == pid }) else { return nil }
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: window.bundleId)
                let icon = knownIcons.contains(pid) ? nil : url.flatMap { Self.png(NSWorkspace.shared.icon(forFile: $0.path)) }
                return SwitchableApp(id: pid, name: window.appName, icon: icon)
            }
        }

        let workspace = NSWorkspace.shared
        let active = workspace.frontmostApplication?.processIdentifier
        let ownBundleID = Bundle.main.bundleIdentifier
        let running = workspace.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
        var runningBundleIDs = Set<String>()
        var runningPaths = Set<String>()
        for app in running {
            if let bid = app.bundleIdentifier { runningBundleIDs.insert(bid) }
            if let path = app.bundleURL?.standardizedFileURL.path { runningPaths.insert(path) }
        }

        let runningItems = running.compactMap { app -> SwitchableApp? in
            let pid = app.processIdentifier
            guard pid != active, let name = app.localizedName else { return nil }
            let icon = knownIcons.contains(pid) ? nil : app.icon.flatMap(Self.png)
            return SwitchableApp(id: pid, name: name, icon: icon)
        }.sorted {
            let lhs = recent.firstIndex(of: $0.id) ?? .max
            let rhs = recent.firstIndex(of: $1.id) ?? .max
            return lhs == rhs ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : lhs < rhs
        }

        // Append unopened Dock-pinned apps so users can launch apps directly from the Edge Capsule
        // even when macOS's Dock is hidden (e.g. in Single-Window Focus Mode).
        var seenDockPaths = Set<String>()
        var dockItems: [SwitchableApp] = []
        for url in Self.readDockPinnedAppURLs() {
            let path = url.standardizedFileURL.path
            guard seenDockPaths.insert(path).inserted else { continue }
            guard !runningPaths.contains(path) else { continue }
            if let bid = Bundle(url: url)?.bundleIdentifier {
                if bid == ownBundleID || runningBundleIDs.contains(bid) { continue }
            }
            let synthID = stableDockID(for: url, standardizedPath: path)
            let displayName = Self.displayName(forAppAt: url)
            let icon = knownIcons.contains(synthID) ? nil : Self.png(workspace.icon(forFile: path))
            dockItems.append(SwitchableApp(id: synthID, name: displayName, icon: icon))
        }

        return runningItems + dockItems
    }

    func activate(_ id: Int32, onLaunched: (@MainActor @Sendable (pid_t) -> Void)? = nil) -> Bool {
        if mock {
            guard recent.contains(id) else { return false }
            remember(id)
            onChange?()
            return true
        }
        if id < 0 {
            guard let url = dockURLByID[id], FileManager.default.fileExists(atPath: url.path) else {
                return false
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config) { app, _ in
                guard let pid = app?.processIdentifier, pid > 0 else { return }
                Task { @MainActor in
                    onLaunched?(pid)
                }
            }
            return true
        }
        guard let app = NSRunningApplication(processIdentifier: id), app.activationPolicy == .regular else { return false }
        if app.isHidden {
            app.unhide()
        }
        if AXIsProcessTrusted() {
            Self.unminimizeFirstWindowIfNoneVisible(pid: id)
        }
        let activated = app.activate(options: [.activateAllWindows])
        // Deliver Dock-identical `kAEReopenApplication` so apps running with closed main windows
        // (e.g. WeChat, Finder, Safari, Mail, Notes) immediately reopen their window to the foreground.
        if let bundleURL = app.bundleURL {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { reopenedApp, _ in
                let pid = reopenedApp?.processIdentifier ?? id
                guard pid > 0 else { return }
                Task { @MainActor in
                    onLaunched?(pid)
                }
            }
            return true
        }
        return activated
    }

    private static func unminimizeFirstWindowIfNoneVisible(pid: pid_t) {
        let axWindows = MacOSWindowing.copyAXWindows(for: pid)
        guard !axWindows.isEmpty else {
            return
        }
        var firstMinimized: AXUIElement?
        for win in axWindows {
            let isMinimized = (MacOSWindowing.copyAXBool(win, kAXMinimizedAttribute as CFString) == true)
            if !isMinimized {
                return
            }
            if firstMinimized == nil {
                firstMinimized = win
            }
        }
        if let firstMinimized {
            AXUIElementSetAttributeValue(firstMinimized, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementPerformAction(firstMinimized, kAXRaiseAction as CFString)
        }
    }

    private func stableDockID(for url: URL, standardizedPath: String) -> Int32 {
        if let existing = dockIDByPath[standardizedPath] {
            dockURLByID[existing] = url
            return existing
        }
        let assigned = nextDockID
        nextDockID -= 1
        dockIDByPath[standardizedPath] = assigned
        dockURLByID[assigned] = url
        return assigned
    }

    private static func readDockPinnedAppURLs() -> [URL] {
        let domain = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(domain)
        guard let entries = CFPreferencesCopyAppValue("persistent-apps" as CFString, domain) as? [[String: Any]] else {
            return []
        }
        let fm = FileManager.default
        return entries.compactMap { entry -> URL? in
            guard let tileData = entry["tile-data"] as? [String: Any],
                  let fileData = tileData["file-data"] as? [String: Any],
                  let urlString = fileData["_CFURLString"] as? String,
                  let url = URL(string: urlString),
                  url.isFileURL,
                  fm.fileExists(atPath: url.path) else {
                return nil
            }
            return url
        }
    }

    private static func displayName(forAppAt url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        if name.lowercased().hasSuffix(".app") {
            return String(name.dropLast(4))
        }
        return name
    }

    private static func png(_ icon: NSImage) -> Data? {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 80,
                                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        icon.draw(in: CGRect(x: 0, y: 0, width: 80, height: 80))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }
}
