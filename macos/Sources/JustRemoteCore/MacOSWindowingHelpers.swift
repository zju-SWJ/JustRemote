import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

/// Shared macOS windowing, display geometry, `NSScreen`, `CGWindowList`, and Accessibility helpers
/// reused across `CaptureManager`, `WindowFocusManager`, `InputFocusProbe`, `AppSwitcher`, and `RemoteEngine`.
public enum MacOSWindowing {
    /// System UI chrome & overlay bundle IDs excluded from regular user window catalogs and topmost-app probes.
    public static let systemChromeBundleIDs: Set<String> = [
        "com.apple.WindowServer",
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.systemuiserver",
        "com.apple.loginwindow"
    ]

    @MainActor
    public static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(num.uint32Value)
    }

    @MainActor
    public static func matchedNSScreen(for displayID: CGDirectDisplayID) -> NSScreen? {
        let primaryID = CGDisplayPrimaryDisplay(displayID)
        return NSScreen.screens.first { screen in
            guard let raw = self.displayID(for: screen) else { return false }
            return raw == displayID || (primaryID != 0 && raw == primaryID)
        } ?? ((displayID == CGMainDisplayID() || primaryID == CGMainDisplayID()) ? (NSScreen.screens.first ?? NSScreen.main) : nil)
    }

    @MainActor
    public static func screenLocalizedNamesByDisplayID() -> [CGDirectDisplayID: String] {
        var map: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let id = displayID(for: screen) {
                map[id] = screen.localizedName
            }
        }
        return map
    }

    public static func displayMetrics(
        for displayID: CGDirectDisplayID,
        fallbackPixelWidth: Int? = nil,
        fallbackPixelHeight: Int? = nil
    ) -> (bounds: CGRect, logicalW: Int, logicalH: Int, pixelW: Int, pixelH: Int, scale: Double) {
        let bounds = CGDisplayBounds(displayID)
        let mode = CGDisplayCopyDisplayMode(displayID)
        let logicalW = max(1, Int(bounds.width.rounded()))
        let logicalH = max(1, Int(bounds.height.rounded()))
        let pixelW = max(logicalW, mode?.pixelWidth ?? fallbackPixelWidth ?? logicalW)
        let pixelH = max(logicalH, mode?.pixelHeight ?? fallbackPixelHeight ?? logicalH)
        let scale = max(1.0, (Double(pixelW) / Double(logicalW) * 10.0).rounded() / 10.0)
        return (bounds, logicalW, logicalH, pixelW, pixelH, scale)
    }

    public static func parseWindowBounds(_ info: [String: Any]) -> CGRect? {
        guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary else {
            return nil
        }
        var rect = CGRect.zero
        guard CGRectMakeWithDictionaryRepresentation(boundsDict, &rect),
              rect.width > 0, rect.height > 0 else {
            return nil
        }
        return rect
    }

    public static func queryWindowBounds(windowID: CGWindowID) -> CGRect? {
        guard let infoList = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let first = infoList.first else {
            return nil
        }
        return parseWindowBounds(first)
    }

    public static func onScreenWindowList() -> [[String: Any]] {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    }

    // MARK: - Accessibility (`AXUIElement`) Helpers

    private typealias AXUIElementGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    private static let axUIElementGetWindowSymbol: AXUIElementGetWindowFn? = {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let sym = dlsym(handle, "_AXUIElementGetWindow") else {
            return nil
        }
        return unsafeBitCast(sym, to: AXUIElementGetWindowFn.self)
    }()

    public static func windowID(for axWindow: AXUIElement) -> CGWindowID? {
        guard let fn = axUIElementGetWindowSymbol else { return nil }
        var wid: CGWindowID = 0
        guard fn(axWindow, &wid) == .success, wid != 0 else { return nil }
        return wid
    }

    public static func copyAXWindows(for pid: pid_t) -> [AXUIElement] {
        let appElem = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let axWindows = windowsRef as? [AXUIElement] else {
            return []
        }
        return axWindows
    }

    public static func copyAXString(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? String
    }

    public static func copyAXBool(_ element: AXUIElement, _ attribute: CFString) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    public static func readAXFrame(_ element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef,
              let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(posVal, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeDowncast(sizeVal, to: AXValue.self), .cgSize, &size),
              size.width > 0, size.height > 0 else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }
}
