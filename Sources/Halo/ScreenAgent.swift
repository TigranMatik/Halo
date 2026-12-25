import AppKit
import Carbon
import SwiftUI

// MARK: - A screenshot Claude has seen

/// A screenshot and where it sits on screen, so Claude's pixel coordinates map back to real points.
struct Shot {
    let jpeg: Data
    let pixelSize: CGSize
    let displayID: CGDirectDisplayID
    /// The display in global points, top-left origin (Quartz).
    let bounds: CGRect

    var sx: CGFloat { bounds.width / max(pixelSize.width, 1) }
    var sy: CGFloat { bounds.height / max(pixelSize.height, 1) }

    /// Point inside the display (top-left origin), for drawing on the overlay.
    func local(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: min(max(CGFloat(x), 0), pixelSize.width) * sx, y: min(max(CGFloat(y), 0), pixelSize.height) * sy)
    }

    /// Global point, for posting real mouse events.
    func global(_ x: Double, _ y: Double) -> CGPoint {
        let p = local(x, y)
        return CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y)
    }
}

// MARK: - Claude on your screen

/// Lets Claude point things out on screen (circles, arrows, notes) and do simple things for you
/// (click, type, press keys, scroll) with its own visible cursor. Much lighter than full computer
/// use: Claude only looks at the screen when it decides to, and every action is one small tool call.
/// Esc stops everything at any time.
@MainActor
final class ScreenAgent: ObservableObject {
    static let shared = ScreenAgent()

    struct Mark: Identifiable {
        enum Kind: String { case circle, box, highlight, arrow, note }
        let id = UUID()
        let kind: Kind
        /// Region (or the arrow's tip / note's anchor as a zero-size rect), display-local points.
        let rect: CGRect
        let text: String?
        let whenClicked: Bool
    }

    /// How long marks stay on screen: normally, and when the task needs more time.
    static let markTime: Double = 10
    static let longMarkTime: Double = 20

    @Published private(set) var marks: [Mark] = []
    /// Claude's own cursor, in display-local points.
    @Published private(set) var cursor: CGPoint?
    @Published private(set) var clicks = 0
    /// The hand is pushed down on what it's clicking.
    @Published private(set) var pressing = false
    /// The question Claude is working on, shown as a caption while Halo's bar is out of the way.
    @Published private(set) var session: ClaudeSession?
    @Published var haloShown = true
    @Published private(set) var topInset: CGFloat = 34

    /// Latest screenshot Claude looked at.
    var lastShot: Shot?
    /// True once Claude starts drawing or acting during the current question.
    private(set) var inUse = false
    /// Hide Halo's bar without ending the conversation.
    var onBackground: (() -> Void)?
    /// Esc: stop whatever Claude is doing.
    var onStop: (() -> Void)?

    private var window: NSPanel?
    private var screenFrame: CGRect = .zero
    private var mouseMonitor: Any?
    private var keyMonitor: Any?
    private var waiter: CheckedContinuation<Bool, Never>?
    private var ignoreClicksUntil = Date.distantPast
    private var captionTask: Task<Void, Never>?

    // MARK: Lifecycle

    /// A new question: start clean.
    func begin(_ session: ClaudeSession) {
        stopWaiting(false)
        captionTask?.cancel()
        captionTask = nil
        marks = []
        cursor = nil
        inUse = false
        self.session = session
        refresh()
    }

    /// Claude finished its turn. The caption stays long enough to read, then fades.
    func turnEnded() {
        stopWaiting(false)
        guard inUse else { session = nil; refresh(); return }
        inUse = false
        withAnimation(.easeOut(duration: 0.3)) { cursor = nil }
        captionTask?.cancel()
        let words = session?.answer.split(separator: " ").count ?? 0
        let readTime = min(Self.longMarkTime, max(6, Double(words) * 0.35))
        captionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(readTime))
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { self.session = nil }
            self.captionTask = nil
            self.refresh()
        }
        refresh()
    }

    /// Esc, a closed chat, or a new conversation: remove everything from the screen.
    func clearAll() {
        stopWaiting(false)
        captionTask?.cancel()
        captionTask = nil
        withAnimation(.easeOut(duration: 0.18)) {
            marks = []
            cursor = nil
            session = nil
        }
        inUse = false
        refresh()
    }

    private func stopWaiting(_ clicked: Bool) {
        waiter?.resume(returning: clicked)
        waiter = nil
    }

    // MARK: Tools

    static let tools: [[String: Any]] = [
        ["name": "annotate",
         "description": "Draw on the user's screen to point something out or teach them. Coordinates are pixels in your latest look_at_screen screenshot. Keep it to a few marks. Marks always fade by themselves after 10 seconds, or 20 with longer. Halo's bar moves out of the way and your reply shows as a caption.",
         "input_schema": [
            "type": "object",
            "properties": [
                "marks": ["type": "array", "items": [
                    "type": "object",
                    "properties": [
                        "type": ["type": "string", "enum": ["circle", "box", "highlight", "arrow", "note"],
                                 "description": "circle/box/highlight: a region (x, y = top-left, width, height). arrow: points at x, y, with optional text at its tail. note: a short label at x, y."],
                        "x": ["type": "number"], "y": ["type": "number"],
                        "width": ["type": "number"], "height": ["type": "number"],
                        "text": ["type": "string", "description": "A few words, optional."],
                    ],
                    "required": ["type", "x", "y"],
                ]],
                "longer": ["type": "boolean", "description": "Keep the marks 20 seconds instead of 10. Only when the user needs the extra time, like several marks to read."],
                "wait_for_click": ["type": "boolean", "description": "For a step the user should do: wait until they click a marked spot (up to 20 seconds) before you continue. The mark disappears when they click it."],
            ],
            "required": ["marks"],
         ],
         "eager_input_streaming": true],
        ["name": "clear_annotations",
         "description": "Remove everything you drew on the screen.",
         "input_schema": ["type": "object", "properties": [String: Any](), "additionalProperties": false],
         "eager_input_streaming": true],
        ["name": "click",
         "description": "Click for the user: a hand appears on their screen and presses at x, y (pixels in your latest screenshot; aim for the middle of the button). Only when the user asked you to do something.",
         "input_schema": [
            "type": "object",
            "properties": ["x": ["type": "number"], "y": ["type": "number"],
                           "button": ["type": "string", "enum": ["left", "right", "double"]]],
            "required": ["x", "y"],
         ],
         "eager_input_streaming": true],
        ["name": "type_text",
         "description": "Type text into whatever is focused.",
         "input_schema": ["type": "object", "properties": ["text": ["type": "string"]], "required": ["text"]],
         "eager_input_streaming": true],
        ["name": "press_keys",
         "description": "Press a key or shortcut, like \"return\", \"tab\", \"escape\", \"cmd+t\", \"cmd+shift+4\".",
         "input_schema": ["type": "object", "properties": ["keys": ["type": "string"]], "required": ["keys"]],
         "eager_input_streaming": true],
        ["name": "scroll",
         "description": "Scroll at x, y (pixels in your latest screenshot).",
         "input_schema": [
            "type": "object",
            "properties": ["x": ["type": "number"], "y": ["type": "number"],
                           "direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
                           "amount": ["type": "integer", "description": "Lines, 1-20. Default 5."]],
            "required": ["x", "y", "direction"],
         ],
         "eager_input_streaming": true],
    ]

    static let toolNames: Set<String> = ["annotate", "clear_annotations", "click", "type_text", "press_keys", "scroll"]

    /// Runs one of the tools above. Returns the text for the tool result and whether it failed.
    func run(_ name: String, _ input: [String: Any], session: ClaudeSession) async -> (String, Bool) {
        if name == "clear_annotations" {
            withAnimation(.easeOut(duration: 0.18)) { marks = [] }
            refresh()
            return ("Cleared.", false)
        }
        if name == "press_keys" || name == "type_text" {
            return await act(name, input, shot: lastShot, session: session)
        }
        guard let shot = lastShot else {
            return ("Call look_at_screen first, so your coordinates match the screen.", true)
        }
        if name == "annotate" { return await annotate(input, shot: shot, session: session) }
        return await act(name, input, shot: shot, session: session)
    }

    // MARK: Drawing

    private func annotate(_ input: [String: Any], shot: Shot, session: ClaudeSession) async -> (String, Bool) {
        let raw = input["marks"] as? [[String: Any]] ?? []
        let whenClicked = input["wait_for_click"] as? Bool == true
        let seconds = whenClicked || input["longer"] as? Bool == true ? Self.longMarkTime : Self.markTime
        let new: [Mark] = raw.prefix(8).compactMap { m in
            guard let kind = Mark.Kind(rawValue: m["type"] as? String ?? ""),
                  let x = Self.number(m["x"]), let y = Self.number(m["y"]) else { return nil }
            let origin = shot.local(x, y)
            var size = CGSize.zero
            if kind == .circle || kind == .box || kind == .highlight {
                let w = Self.number(m["width"]) ?? 60, h = Self.number(m["height"]) ?? 60
                size = CGSize(width: max(CGFloat(w), 8) * shot.sx, height: max(CGFloat(h), 8) * shot.sy)
            }
            let text = (m["text"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            return Mark(kind: kind, rect: CGRect(origin: origin, size: size), text: text, whenClicked: whenClicked)
        }
        guard !new.isEmpty else { return ("No valid marks. Each needs type, x and y.", true) }

        await takeOver(shot: shot, session: session)
        withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.3)) { marks = new }
        refresh()

        let ids = Set(new.map(\.id))
        // Every mark goes away on its own, whatever Claude is doing.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, self.marks.contains(where: { ids.contains($0.id) }) else { return }
            withAnimation(.easeOut(duration: 0.6)) { self.marks.removeAll { ids.contains($0.id) } }
            if whenClicked { self.stopWaiting(false) }
            // Let the fade finish before the overlay window goes away.
            try? await Task.sleep(for: .milliseconds(650))
            self.refresh()
        }

        if whenClicked {
            session.setAction("Your turn \u{2014} click the highlighted spot")
            let clicked = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                waiter = c // answered by a click, Esc, or the marks fading
            }
            session.setAction("Showing you")
            return clicked
                ? ("The user clicked it. Look at the screen again if you need to see what changed.", false)
                : ("The user didn't click it, and the marks have faded. Don't draw the step again; say in one line what to click, and that they can ask you to show it again.", false)
        }
        return ("Shown on screen.", false)
    }

    /// Get Halo's bar out of the way and show the overlay on the screenshot's display.
    private func takeOver(shot: Shot?, session: ClaudeSession) async {
        self.session = session
        let first = !inUse
        inUse = true
        if let shot { place(on: shot.displayID) }
        installMonitors()
        if haloShown {
            onBackground?()
            try? await Task.sleep(for: .milliseconds(first ? 260 : 120))
        }
    }

    // MARK: Acting

    private func act(_ name: String, _ input: [String: Any], shot: Shot?, session: ClaudeSession) async -> (String, Bool) {
        guard CGPreflightPostEventAccess() else {
            CGRequestPostEventAccess()
            return ("Halo isn't allowed to control the Mac yet. Tell the user in one line to allow Halo under System Settings \u{203A} Privacy & Security \u{203A} Accessibility, and explain how to do it themselves meanwhile.", true)
        }
        await takeOver(shot: shot, session: session)
        let source = CGEventSource(stateID: .hidSystemState)

        switch name {
        case "click":
            guard let shot, let x = Self.number(input["x"]), let y = Self.number(input["y"]) else {
                return ("Missing x or y.", true)
            }
            let button = input["button"] as? String ?? "left"
            session.setAction("Clicking")
            await glide(to: shot.local(x, y))
            let target = shot.global(x, y)
            let home = CGEvent(source: nil)?.location
            // The hand pushes down, and the real click lands at the bottom of the press.
            withAnimation(.easeOut(duration: 0.13)) { pressing = true }
            try? await Task.sleep(for: .milliseconds(130))
            guard !Task.isCancelled else { // Esc during the press: no click
                pressing = false
                return ("Stopped.", true)
            }
            ignoreClicksUntil = .now + 1
            clicks += 1
            Self.click(at: target, button: button, source: source)
            try? await Task.sleep(for: .milliseconds(70))
            if let home { CGWarpMouseCursorPosition(home) } // your own pointer goes back where it was
            withAnimation(.spring(duration: 0.3, bounce: 0.35)) { pressing = false }
            try? await Task.sleep(for: .milliseconds(380))
            withAnimation(.easeOut(duration: 0.2)) { cursor = nil }
            return ("Clicked.", false)

        case "type_text":
            let text = input["text"] as? String ?? ""
            session.setAction("Typing")
            for chunk in Self.chunks(text, size: 16) {
                let units = Array(chunk.utf16)
                let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
                let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
                down?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                up?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                down?.post(tap: .cghidEventTap)
                up?.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(18))
            }
            try? await Task.sleep(for: .milliseconds(250))
            return ("Typed.", false)

        case "press_keys":
            let keys = input["keys"] as? String ?? ""
            guard let (code, flags) = Self.parseKeys(keys) else {
                return ("Unknown key \"\(keys)\". Use names like return, tab, escape, space, delete, up, cmd+t.", true)
            }
            session.setAction("Pressing \(keys)")
            let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
            down?.flags = flags
            up?.flags = flags
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(350))
            return ("Pressed \(keys).", false)

        case "scroll":
            guard let shot, let x = Self.number(input["x"]), let y = Self.number(input["y"]) else {
                return ("Missing x or y.", true)
            }
            session.setAction("Scrolling")
            await glide(to: shot.local(x, y))
            let amount = Int32(min(max(Self.number(input["amount"]) ?? 5, 1), 20))
            let dir = input["direction"] as? String ?? "down"
            let home = CGEvent(source: nil)?.location
            CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: shot.global(x, y),
                    mouseButton: .left)?.post(tap: .cghidEventTap)
            let dy: Int32 = dir == "up" ? amount : dir == "down" ? -amount : 0
            let dx: Int32 = dir == "left" ? amount : dir == "right" ? -amount : 0
            CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)?
                .post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(60))
            if let home { CGWarpMouseCursorPosition(home) }
            try? await Task.sleep(for: .milliseconds(300))
            withAnimation(.easeOut(duration: 0.2)) { cursor = nil }
            return ("Scrolled.", false)

        default:
            return ("Unknown tool.", true)
        }
    }

    /// Claude's hand appears just below the target, then reaches up to it.
    private func glide(to p: CGPoint) async {
        if cursor == nil {
            withAnimation(.spring(duration: 0.3, bounce: 0.3)) { cursor = CGPoint(x: p.x + 46, y: p.y + 64) }
            refresh()
            try? await Task.sleep(for: .milliseconds(280))
        }
        withAnimation(.timingCurve(0.65, 0, 0.35, 1, duration: 0.4)) { cursor = p }
        try? await Task.sleep(for: .milliseconds(420))
    }

    private static func click(at p: CGPoint, button: String, source: CGEventSource?) {
        let right = button == "right"
        let downType: CGEventType = right ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = right ? .rightMouseUp : .leftMouseUp
        let mb: CGMouseButton = right ? .right : .left
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: mb)?
            .post(tap: .cghidEventTap)
        let times = button == "double" ? 2 : 1
        for n in 1...times {
            let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: p, mouseButton: mb)
            let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: p, mouseButton: mb)
            down?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            up?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
        }
    }

    // MARK: Overlay window

    private func place(on displayID: CGDirectDisplayID) {
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == displayID
        }) ?? NSScreen.main else { return }
        screenFrame = screen.frame
        topInset = max(screen.frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top) + 12
        if window == nil {
            let w = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            w.level = .screenSaver
            w.backgroundColor = .clear
            w.isOpaque = false
            w.hasShadow = false
            w.ignoresMouseEvents = true // everything you click goes straight through
            w.hidesOnDeactivate = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            let host = NSHostingView(rootView: OverlayView(agent: self))
            host.sizingOptions = []
            w.contentView = host
            window = w
        }
        window?.setFrame(screen.frame, display: true)
    }

    /// Shows the overlay while there's anything to show, removes it when there isn't.
    private func refresh() {
        let showing = !marks.isEmpty || cursor != nil || (session != nil && (inUse || captionTask != nil))
        if showing {
            if window == nil, let id = lastShot?.displayID { place(on: id) }
            window?.orderFrontRegardless()
            installMonitors()
        } else {
            window?.orderOut(nil)
            removeMonitors()
        }
    }

    private func installMonitors() {
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
                MainActor.assumeIsolated { self?.userClicked(at: NSEvent.mouseLocation) }
            }
        }
        if keyMonitor == nil {
            keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard e.keyCode == 53 else { return }
                MainActor.assumeIsolated { self?.escape() }
            }
        }
    }

    private func removeMonitors() {
        if let m = mouseMonitor { NSEvent.removeMonitor(m); mouseMonitor = nil }
        if let k = keyMonitor { NSEvent.removeMonitor(k); keyMonitor = nil }
    }

    private func userClicked(at cocoa: CGPoint) {
        guard Date.now > ignoreClicksUntil else { return }
        let p = CGPoint(x: cocoa.x - screenFrame.minX, y: screenFrame.maxY - cocoa.y)
        let hit = marks.filter { $0.whenClicked && Self.hitArea($0).contains(p) }
        guard !hit.isEmpty else { return }
        let ids = Set(hit.map(\.id))
        withAnimation(.easeOut(duration: 0.2)) { marks.removeAll { ids.contains($0.id) } }
        stopWaiting(true)
        refresh()
    }

    private func escape() {
        guard window?.isVisible == true else { return }
        onStop?()
        clearAll()
    }

    private static func hitArea(_ m: Mark) -> CGRect {
        m.rect.size == .zero ? CGRect(x: m.rect.midX - 40, y: m.rect.midY - 40, width: 80, height: 80)
                             : m.rect.insetBy(dx: -16, dy: -16)
    }

    // MARK: Helpers

    static func number(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    private static func chunks(_ s: String, size: Int) -> [String] {
        var out: [String] = []
        var current = ""
        for ch in s {
            current.append(ch)
            if current.count >= size { out.append(current); current = "" }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    private static let keyCodes: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
        "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
        "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
        "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
        "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab, "space": kVK_Space,
        "delete": kVK_Delete, "backspace": kVK_Delete, "forwarddelete": kVK_ForwardDelete,
        "escape": kVK_Escape, "esc": kVK_Escape,
        "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
        "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash, "-": kVK_ANSI_Minus,
        "=": kVK_ANSI_Equal, ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, "[": kVK_ANSI_LeftBracket,
        "]": kVK_ANSI_RightBracket, "`": kVK_ANSI_Grave, "\\": kVK_ANSI_Backslash,
    ]

    static func parseKeys(_ s: String) -> (CGKeyCode, CGEventFlags)? {
        var flags = CGEventFlags()
        var key: Int?
        for part in s.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "cmd", "command", "⌘": flags.insert(.maskCommand)
            case "shift", "⇧": flags.insert(.maskShift)
            case "opt", "option", "alt", "⌥": flags.insert(.maskAlternate)
            case "ctrl", "control", "⌃": flags.insert(.maskControl)
            case "fn": flags.insert(.maskSecondaryFn)
            default: key = keyCodes[part]
            }
        }
        guard let key else { return nil }
        return (CGKeyCode(key), flags)
    }
}

// MARK: - What's drawn on screen

private let markColor = Color(red: 1, green: 0.42, blue: 0.33)

struct OverlayView: View {
    @ObservedObject var agent: ScreenAgent

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(agent.marks) { mark in
                MarkView(mark: mark)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            if let p = agent.cursor {
                ClaudeHand(clicks: agent.clicks, pressing: agent.pressing)
                    .position(x: p.x, y: p.y)
                    .transition(.opacity)
            }
            if let session = agent.session, !agent.haloShown {
                AgentCaption(session: session)
                    .frame(maxWidth: .infinity)
                    .padding(.top, agent.topInset)
                    .transition(.opacity.combined(with: .offset(y: -6)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.25), value: agent.session == nil)
    }
}

private struct MarkView: View {
    let mark: ScreenAgent.Mark
    @State private var drawn: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let r = mark.rect
        ZStack(alignment: .topLeading) {
            switch mark.kind {
            case .circle:
                Ellipse()
                    .trim(from: 0, to: drawn)
                    .stroke(markColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .frame(width: r.width + 28, height: r.height + 22)
                    .rotationEffect(.degrees(-8))
                    .shadow(color: .black.opacity(0.35), radius: 3)
                    .position(x: r.midX, y: r.midY)
            case .box:
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .trim(from: 0, to: drawn)
                    .stroke(markColor, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .frame(width: r.width + 12, height: r.height + 12)
                    .shadow(color: .black.opacity(0.35), radius: 3)
                    .position(x: r.midX, y: r.midY)
            case .highlight:
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(markColor.opacity(0.22 * drawn))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(markColor.opacity(0.9 * drawn), lineWidth: 2))
                    .frame(width: r.width + 8, height: r.height + 8)
                    .position(x: r.midX, y: r.midY)
            case .arrow:
                ArrowShape(tip: CGPoint(x: r.minX, y: r.minY), tail: tail)
                    .trim(from: 0, to: drawn)
                    .stroke(markColor, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    .shadow(color: .black.opacity(0.35), radius: 3)
            case .note:
                EmptyView()
            }
            if let text = mark.text {
                Label(text: text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 260, alignment: .leading)
                    .fixedSize()
                    .position(labelPoint)
                    .opacity(drawn)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if reduceMotion { drawn = 1 } else {
                withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.5)) { drawn = 1 }
            }
        }
    }

    /// Arrows come in from the upper left, flipped near the screen's left/top edges.
    private var tail: CGPoint {
        let tip = mark.rect.origin
        let dx: CGFloat = tip.x < 160 ? 90 : -90
        let dy: CGFloat = tip.y < 140 ? 80 : -80
        return CGPoint(x: tip.x + dx, y: tip.y + dy)
    }

    private var labelPoint: CGPoint {
        let r = mark.rect
        switch mark.kind {
        case .arrow:
            let t = tail
            return CGPoint(x: t.x + (t.x < r.minX ? -20 : 20), y: t.y + (t.y < r.minY ? -18 : 18))
        case .note:
            return CGPoint(x: r.minX, y: r.minY)
        default:
            return CGPoint(x: r.midX, y: r.maxY + 34)
        }
    }

    private struct Label: View {
        let text: String
        var body: some View {
            Text(text)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.black.opacity(0.78)))
                .overlay(Capsule().stroke(markColor.opacity(0.9), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
        }
    }
}

private struct ArrowShape: Shape {
    let tip: CGPoint
    let tail: CGPoint

    func path(in _: CGRect) -> Path {
        var p = Path()
        // A gentle curve from the tail, ending in a clean arrowhead at the tip.
        let mid = CGPoint(x: (tip.x + tail.x) / 2 + (tail.y - tip.y) * 0.18,
                          y: (tip.y + tail.y) / 2 - (tail.x - tip.x) * 0.18)
        p.move(to: tail)
        p.addQuadCurve(to: tip, control: mid)
        let angle = atan2(tip.y - mid.y, tip.x - mid.x)
        let len: CGFloat = 16
        p.move(to: CGPoint(x: tip.x - len * cos(angle - .pi / 6), y: tip.y - len * sin(angle - .pi / 6)))
        p.addLine(to: tip)
        p.addLine(to: CGPoint(x: tip.x - len * cos(angle + .pi / 6), y: tip.y - len * sin(angle + .pi / 6)))
        return p
    }
}

/// Claude's hand: its fingertip sits exactly on the spot, pushes down for a click, and a ripple spreads
/// out from under it.
struct ClaudeHand: View {
    let clicks: Int
    let pressing: Bool
    @State private var ripple: CGFloat = 1.6
    @State private var spawned = false
    /// Where the fingertip is inside the symbol, as a fraction of its size.
    static let tip = UnitPoint(x: 0.17, y: 0.04)
    static let size = CGSize(width: 46, height: 46)

    var body: some View {
        ZStack(alignment: .topLeading) {
            Circle()
                .stroke(markColor, lineWidth: 3)
                .frame(width: 44, height: 44)
                .scaleEffect(ripple)
                .opacity(max(0, Double(1.6 - ripple) * 1.4))
                .offset(x: -22, y: -22)
            Image(systemName: "hand.point.up.left.fill")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(Color.white)
                .frame(width: Self.size.width, height: Self.size.height)
                // Thin dark edge, so the white hand shows up on white pages too.
                .shadow(color: .black.opacity(0.8), radius: 0.7)
                .shadow(color: .black.opacity(0.8), radius: 0.7)
                .shadow(color: .black.opacity(pressing ? 0.2 : 0.35), radius: pressing ? 2 : 7, y: pressing ? 1 : 5)
                .scaleEffect(!spawned ? 0.4 : pressing ? 0.8 : 1, anchor: Self.tip)
                .offset(x: -Self.size.width * Self.tip.x, y: -Self.size.height * Self.tip.y)
        }
        .frame(width: 1, height: 1, alignment: .topLeading)
        .onChange(of: clicks) {
            ripple = 0.3
            withAnimation(.easeOut(duration: 0.5)) { ripple = 1.6 }
        }
        .onAppear { withAnimation(.spring(duration: 0.3, bounce: 0.35)) { spawned = true } }
        .accessibilityHidden(true)
    }
}

/// While Halo's bar is out of the way: what Claude is doing, and its reply, at the top of the screen.
private struct AgentCaption: View {
    @ObservedObject var session: ClaudeSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ClaudeMark(color: Color.white.opacity(0.85)).frame(width: 14, height: 14)
                ShimmerText(text: session.headline, active: session.isWorking)
                    .id(session.headline)
                    .transition(.opacity)
                Spacer(minLength: 12)
                Text(session.isWorking ? "esc to stop" : "\u{2318}Space opens the chat")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.45))
            }
            if !session.answer.isEmpty {
                MarkdownView(text: session.answer, times: session.answerTimes, revealUntil: session.revealEnd)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(width: 440, alignment: .leading)
        .background { GlassLayer(shape: RoundedRectangle(cornerRadius: 24, style: .continuous)) }
        .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.25), value: session.headline)
    }
}
