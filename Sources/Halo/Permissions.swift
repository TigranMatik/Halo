import AppKit
import CoreLocation

/// Asks for everything Halo may need, once, right after it launches, so nothing interrupts later:
/// Location (weather where you are), Screen Recording (Claude looking at your screen) and
/// control of Finder (moving apps you choose to the Trash).
@MainActor
enum Permissions {
    private static let askedKey = "askedForPermissions1"

    static func requestAllOnce() {
        // Added later: pasting from clipboard history presses ⌘V for you (Accessibility).
        if !UserDefaults.standard.bool(forKey: "askedForPermissions2") {
            UserDefaults.standard.set(true, forKey: "askedForPermissions2")
            if !CGPreflightPostEventAccess() { CGRequestPostEventAccess() }
        }

        guard !UserDefaults.standard.bool(forKey: askedKey) else { return }
        UserDefaults.standard.set(true, forKey: askedKey)

        Locator.shared.requestPermission()

        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }

        // Automation permission for Finder (asked only if not decided yet).
        DispatchQueue.global(qos: .utility).async {
            let finder = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
            _ = AEDeterminePermissionToAutomateTarget(finder.aeDesc, typeWildCard, typeWildCard, true)
        }
    }
}
