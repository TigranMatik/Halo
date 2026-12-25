import AppKit
import Carbon
import ServiceManagement
import Sparkle

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = HaloModel()
    var panel: HaloPanel!
    var hotKey: HotKey?
    var statusItem: NSStatusItem!
    /// Looks for new versions once a day and offers them.
    let updater = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)

    func applicationDidFinishLaunching(_ notification: Notification) {
        FirstRun.stopIfNotInstalled()
        FirstRun.openAtLoginOnce()
        updater.startUpdater()
        panel = HaloPanel(model: model)
        // Ask for every permission now, once, so nothing pops up mid-task later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { Permissions.requestAllOnce() }
        ScreenAgent.shared.onBackground = { [weak self] in self?.panel.hide(keepClaude: true) }
        ScreenAgent.shared.onStop = { [weak self] in self?.model.stopClaude() }
        model.onNeedKey = { [weak self] in
            self?.panel.hide()
            KeyWindowController.shared.show()
        }

        // ⌘Space, once Spotlight has let go of it
        Spotlight.takeShortcut()
        hotKey = HotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey)) { [weak self] in
            self?.panel.toggle()
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "magnifyingglass",
                                           accessibilityDescription: "Halo")
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Open Halo  ⌘Space", action: #selector(openPanel), keyEquivalent: ""))
        menu.addItem(.separator())
        let hint = NSMenuItem(title: "Tab moves through the suggested apps", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        menu.addItem(NSMenuItem(title: "Claude API Key\u{2026}", action: #selector(openKey), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Connect Spotify\u{2026}", action: #selector(openSpotifySetup), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Move Bar Back to Top", action: #selector(resetPosition), keyEquivalent: ""))
        menu.addItem(.separator())
        let update = NSMenuItem(title: "Check for Updates\u{2026}",
                                action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
        menu.addItem(update)
        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(NSMenuItem(title: "Quit Halo", action: #selector(quit), keyEquivalent: "q"))
        menu.items.forEach { if $0.action != nil { $0.target = self } }
        update.target = updater
        statusItem.menu = menu

        // Hidden Edit menu so ⌘V / ⌘C / ⌘A work in the text field (menu-bar apps have no menu otherwise).
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        edit.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        edit.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    /// Halo's Dock icon stands in for the Apps button: clicking it opens Halo straight into the
    /// Apps panel, and clicking again puts it away.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if panel.isVisible { panel.hide() } else { panel.show(inApps: true) }
        return false
    }

    /// Spotify's sign-in page hands the browser back to Halo.
    func application(_ application: NSApplication, open urls: [URL]) {
        urls.filter { $0.scheme == "halo-spotify" }.forEach { model.spotify.api.finish($0) }
    }

    /// Quitting Halo brings Spotlight back.
    func applicationWillTerminate(_ notification: Notification) { Spotlight.giveBackShortcut() }

    @objc func openPanel() { panel.show() }
    @objc func openKey() { KeyWindowController.shared.show() }
    @objc func openSpotifySetup() { SpotifyWindowController.shared.show(player: model.spotify) }
    @objc func resetPosition() { model.position = .zero }
    @objc func toggleLogin(_ item: NSMenuItem) {
        let app = SMAppService.mainApp
        if app.status == .enabled { try? app.unregister() } else { try? app.register() }
        item.state = app.status == .enabled ? .on : .off
    }
    @objc func quit() { NSApp.terminate(nil) }
}

/// Halo used to be "local.halo"; bring its saved bar position and app-usage history across once.
func migrateOldSettings() {
    let defaults = UserDefaults.standard
    guard !defaults.bool(forKey: "migratedFromLocalHalo"),
          let old = UserDefaults(suiteName: "local.halo") else { return }
    for key in ["usageByHour", "barPosition"] where defaults.object(forKey: key) == nil {
        if let value = old.object(forKey: key) { defaults.set(value, forKey: key) }
    }
    defaults.set(true, forKey: "migratedFromLocalHalo")
}

MainActor.assumeIsolated {
    migrateOldSettings()
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
