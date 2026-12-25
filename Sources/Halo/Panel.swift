import AppKit
import SwiftUI

/// Borderless floating panel across the top of the screen; takes typing without activating Halo.
final class HaloPanel: NSPanel {
    let model: HaloModel
    private var hiding = false
    private var keyMonitor: Any?

    init(model: HaloModel) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 600),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .popUpMenu // above the menu bar so things can slide in from the very top edge
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        model.onLaunch = { [weak self] in self?.hide() }
        model.spotify.onQuiet = { [weak self] in
            guard let self, self.isVisible, !self.hiding, !self.isKeyWindow else { return }
            self.makeKeyAndOrderFront(nil)
        }
        let host = NSHostingView(rootView: RootView(model: model, close: { [weak self] in self?.hide() }))
        host.sizingOptions = []
        contentView = host

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.isKeyWindow else { return e }
            switch e.keyCode {
            case 53: // esc (from the Spotify player: back to searching)
                if self.model.spotifyOpen { self.model.query = ""; self.model.spotifyOpen = false; return nil }
                self.hide(); return nil
            case 36, 76: // return / enter → open the highlighted app; ⌘Return asks Claude
                if e.modifierFlags.contains(.command) { self.model.askClaude() } else { self.model.submit() }
                return nil
            case 125: // down (a whole row in the Apps grid)
                self.model.move(self.model.browsing ? AppGrid.columns : 1); return nil
            case 126: // up
                self.model.move(self.model.browsing ? -AppGrid.columns : -1); return nil
            case 123, 124: // left / right walk the Apps grid when nothing is typed; otherwise they move the caret
                guard self.model.browsing, self.model.query.isEmpty else { return e }
                self.model.move(e.keyCode == 124 ? 1 : -1); return nil
            case 48: // tab / shift-tab → step through the suggested apps
                self.model.cycle(e.modifierFlags.contains(.shift) ? -1 : 1)
                return nil
            default:
                return e
            }
        }
    }

    override var canBecomeKey: Bool { true }

    override func resignKey() {
        super.resignKey()
        if model.keepOpen { return } // macOS is asking for location permission on top of Halo
        hide()
    }

    func toggle() { (isVisible && !hiding) ? hide() : show() }

    func show(inApps: Bool = false) {
        hiding = false
        model.opensInApps = inApps
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        else { return }
        let sf = screen.frame
        let height = sf.height
        setFrame(NSRect(x: sf.minX, y: sf.maxY - height, width: sf.width, height: height), display: true)
        model.topInset = max(sf.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top)
        model.displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        model.frontAppName = NSWorkspace.shared.frontmostApplication?.localizedName
        model.bottomInset = screen.visibleFrame.minY - sf.minY
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            model.isOpen = false
            model.query = ""
            model.browsing = false
            model.clipboardOpen = false
            model.spotifyOpen = false
        }
        model.prepareForOpen()
        model.openCount += 1
        ScreenAgent.shared.haloShown = true
        makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in self?.model.isOpen = true }
    }

    /// `keepClaude`: Claude is drawing or acting on screen, so the bar steps aside but the
    /// conversation keeps going (reopen Halo to see it).
    func hide(keepClaude: Bool = false) {
        guard isVisible, !hiding else { return }
        hiding = true
        model.isOpen = false
        model.spotify.close()
        ScreenAgent.shared.haloShown = false
        let agentBusy = ScreenAgent.shared.inUse && model.claude?.isWorking == true
        if !keepClaude && !agentBusy { model.endClaude() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, self.hiding else { return }
            self.hiding = false
            self.orderOut(nil)
        }
    }
}
