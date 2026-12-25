import AppKit
import ServiceManagement

/// Hands ⌘Space to Halo: switches off Spotlight's own shortcut while Halo runs and gives it back
/// when Halo quits, so nobody is ever left with a dead ⌘Space.
@MainActor
enum Spotlight {
    private static let domain = "com.apple.symbolichotkeys" as CFString
    private static let listKey = "AppleSymbolicHotKeys" as CFString
    private static let showSearch = "64" // "Show Spotlight search" in System Settings › Keyboard Shortcuts
    private static let tookItKey = "tookSpotlightShortcut"
    private static let commandSpace = [32, 49, 1_048_576] // space character, space key, ⌘

    static func takeShortcut() {
        var list = CFPreferencesCopyAppValue(listKey, domain) as? [String: Any] ?? [:]
        let entry = list[showSearch] as? [String: Any] // missing = never changed, so on and ⌘Space
        if let entry {
            guard entry["enabled"] as? Bool ?? true else { return }
            let keys = (entry["value"] as? [String: Any])?["parameters"] as? [Int]
            guard keys == nil || keys == commandSpace else { return } // already moved to other keys
        }
        list[showSearch] = setting(enabled: false)
        write(list)
        UserDefaults.standard.set(true, forKey: tookItKey)
    }

    /// Only undoes what Halo did itself; a shortcut you switched off stays off.
    static func giveBackShortcut() {
        guard UserDefaults.standard.bool(forKey: tookItKey) else { return }
        var list = CFPreferencesCopyAppValue(listKey, domain) as? [String: Any] ?? [:]
        list[showSearch] = setting(enabled: true)
        write(list)
        UserDefaults.standard.set(false, forKey: tookItKey)
    }

    private static func setting(enabled: Bool) -> [String: Any] {
        ["enabled": enabled, "value": ["type": "standard", "parameters": commandSpace] as [String: Any]]
    }

    private static func write(_ list: [String: Any]) {
        CFPreferencesSetAppValue(listKey, list as CFDictionary, domain)
        CFPreferencesAppSynchronize(domain)
        // Makes macOS reread its shortcuts now instead of at the next login.
        let apply = Process()
        apply.executableURL = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
        apply.arguments = ["-u"]
        guard (try? apply.run()) != nil else { return }
        apply.waitUntilExit()
    }
}

/// Getting settled on a new Mac.
@MainActor
enum FirstRun {
    private static let doneKey = "setUpLoginItem"

    /// Opened straight from the download, Halo would vanish when the disk image is ejected.
    static func stopIfNotInstalled() {
        let path = Bundle.main.bundlePath
        guard path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") else { return }
        let alert = NSAlert()
        alert.messageText = "Move Halo to your Applications folder"
        alert.informativeText = "Drag Halo into Applications, then open it from there. It takes over \u{2318}Space on its own."
        alert.addButton(withTitle: "Quit")
        NSApp.activate()
        alert.runModal()
        exit(0)
    }

    /// Replacing Spotlight only works if Halo is there after a restart. Asked of macOS once, so
    /// turning it off later sticks.
    static func openAtLoginOnce() {
        guard !UserDefaults.standard.bool(forKey: doneKey) else { return }
        UserDefaults.standard.set(true, forKey: doneKey)
        try? SMAppService.mainApp.register()
    }
}
