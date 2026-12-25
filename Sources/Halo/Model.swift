import AppKit
import SwiftUI

@MainActor
final class HaloModel: ObservableObject {
    @Published var isOpen = false
    @Published var query = "" { didSet { if query != oldValue { lastActivity = .now }; updateResults() } }
    @Published private(set) var results: [AppItem] = []
    @Published var selection: Int?
    /// Height of the menu bar (and notch) on the screen Halo opens on.
    @Published var topInset: CGFloat = 24
    /// Height of the Dock (or other bottom reserve) on that screen.
    @Published var bottomInset: CGFloat = 0
    /// Where you dragged the bar, as an offset from its spot under the menu bar. Remembered.
    @Published var position: CGSize = HaloModel.loadPosition() {
        didSet { UserDefaults.standard.set([position.width, position.height], forKey: "barPosition") }
    }

    private static func loadPosition() -> CGSize {
        let a = UserDefaults.standard.array(forKey: "barPosition") as? [Double] ?? []
        return a.count == 2 ? CGSize(width: a[0], height: a[1]) : .zero
    }
    /// Bumped on every open so focus and entrances restart.
    @Published var openCount = 0
    /// Opened from the Dock: pour the Apps panel out as soon as the Apps button lands.
    var opensInApps = false
    /// Bumped to put the caret back in the search field (e.g. clicking anywhere on the pill).
    @Published var focusTick = 0
    /// Apps button: browse every installed app instead of suggestions.
    @Published var browsing = false { didSet { if browsing != oldValue { updateResults() } } }
    /// Clipboard button: browse what you copied recently instead of suggestions.
    @Published var clipboardOpen = false { didSet { if clipboardOpen != oldValue { updateResults() } } }
    let clipboard = ClipboardHistory()

    // MARK: Spotify mini player

    /// Showing the Spotify card: the bar filters its songs instead of searching.
    @Published var spotifyOpen = false {
        didSet {
            guard spotifyOpen != oldValue else { return }
            if spotifyOpen { spotify.open() } else { spotify.close() }
            updateResults()
        }
    }
    let spotify = SpotifyPlayer()
    static let spotifyShortcutID = "halo.spotify-player"

    /// Songs in the chosen playlist matching what's typed in the bar.
    var spotifySongs: [SpotifyTrack] {
        let q = AppIndex.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !q.isEmpty else { return spotify.tracks }
        return spotify.tracks.filter { AppIndex.fold($0.title + " " + $0.artist).contains(q) }
    }

    func openSpotify() {
        withAnimation(Motion.quick) { spotifyOpen = true }
        query = ""
        selection = nil // Return means play/pause until you pick a song
        focusTick += 1
    }

    func connectSpotify() {
        onLaunch?()
        SpotifyWindowController.shared.show(player: spotify)
    }

    /// Typing "Spotify" puts its mini player right under the app itself.
    private func addSpotifyShortcut(_ typed: String) {
        let q = AppIndex.fold(typed)
        guard !browsing, q.count >= 3, "spotify player".hasPrefix(q) else { return }
        guard let app = apps.items.first(where: { $0.id == SpotifyApp.bundleID }) else { return }
        let i = results.firstIndex(of: app).map { $0 + 1 } ?? 0
        results.insert(AppItem(id: Self.spotifyShortcutID, name: "Spotify Player", url: app.url,
                               lower: "spotify player", words: ["spotify", "player"], initials: "sp"), at: i)
    }

    /// Clipboard items matching what's typed in the bar.
    var clipItems: [ClipboardHistory.Item] { clipboard.matching(query) }

    var selectedClip: ClipboardHistory.Item? {
        guard clipboardOpen, let i = selection else { return nil }
        let items = clipItems
        return items.indices.contains(i) ? items[i] : nil
    }

    /// Return on a clipboard item: put it back on the clipboard, close Halo, and paste it
    /// into the app you were using.
    func paste(_ item: ClipboardHistory.Item) {
        clipboard.write(item)
        onLaunch?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { Paster.commandV() }
    }
    var onLaunch: (() -> Void)?

    let apps = AppIndex()
    let usage = Usage()

    init() {
        usage.startObserving()
        clipboard.start()
        startChatExpiry()
        spotify.onAsking = { [weak self] asking in self?.keepOpen = asking }
        spotify.onSongs = { [weak self] in if self?.spotifyOpen == true { self?.updateResults() } }
        Locator.shared.onAsking = { [weak self] asking in self?.keepOpen = asking }
        Screen.onAsking = { [weak self] asking in self?.keepOpen = asking }
        apps.refresh { [weak self] in self?.updateResults() }
    }

    // MARK: Chats end after 5 minutes of no activity

    /// Last time you typed, asked, opened Halo, or Claude was working.
    private var lastActivity = Date.now
    static let chatIdleLimit: TimeInterval = 5 * 60
    private var expiryTimer: Timer?

    private func startChatExpiry() {
        let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.expireIdleChat() }
        }
        RunLoop.main.add(t, forMode: .common)
        expiryTimer = t
    }

    /// A chat nobody has touched for 5 minutes is closed and deleted, open or in the background;
    /// anything Claude drew on screen goes with it.
    private func expireIdleChat() {
        if claude?.isWorking == true { lastActivity = .now; return } // still answering = still active
        guard Date.now.timeIntervalSince(lastActivity) >= Self.chatIdleLimit else { return }
        if inChat {
            endChat()
        }
        savedChat = nil
    }

    func prepareForOpen() {
        expireIdleChat() // a chat that ran out while Halo was closed doesn't come back
        lastActivity = .now
        apps.refresh { [weak self] in self?.updateResults() }
    }

    // MARK: Answers (math, conversions, weather, time)

    /// What Halo answers itself, shown under the bar instead of apps.
    @Published private(set) var answer: Answer?
    /// True while Halo fetches an answer (weather, time somewhere): the bar shows its moving border.
    @Published private(set) var thinking = false
    /// While macOS asks for location permission, Halo stays open behind the prompt.
    var keepOpen = false
    private var answerTask: Task<Void, Never>?
    private var activeIntent: Intent?

    /// Returns true when the query is a question Halo answers (apps are hidden then).
    private func updateAnswer(_ q: String) -> Bool {
        guard !browsing, !q.isEmpty else { clearAnswer(); return false }

        if Spending.matches(q) {
            clearAnswer()
            answer = .spending
            return true
        }
        if let m = MathEngine.evaluate(q) {
            clearAnswer()
            if let v = m.value {
                let f = MathEngine.format(v)
                answer = .math(expression: m.expression, main: f.main, alt: f.alt, copy: MathEngine.plain(v), problem: nil)
            } else {
                answer = .math(expression: m.expression, main: "", alt: nil, copy: nil, problem: m.problem)
            }
            return true
        }
        if let c = UnitConverter.convert(q) {
            clearAnswer()
            answer = .conversion(c)
            return true
        }
        if let intent = Intent.detect(q) {
            guard intent != activeIntent else { return true } // same question, still typing: keep going
            clearAnswer()
            activeIntent = intent
            answerTask = Task { [weak self] in
                // Wait until you pause typing, so we don't look up "weather in p", "weather in pa"…
                try? await Task.sleep(for: .milliseconds(450))
                guard let self, !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) { self.thinking = true }
                let started = Date.now
                let result = await AnswerService.resolve(intent)
                // Keep the border up long enough to read as "working on it".
                let shown = Date.now.timeIntervalSince(started)
                if shown < 0.9 { try? await Task.sleep(for: .milliseconds(Int((0.9 - shown) * 1000))) }
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    self.answer = result
                    self.thinking = false
                }
            }
            return true
        }
        clearAnswer()
        return false
    }

    private func clearAnswer() {
        answerTask?.cancel()
        answerTask = nil
        activeIntent = nil
        if answer != nil { answer = nil }
        if thinking { withAnimation(.easeOut(duration: 0.15)) { thinking = false } }
    }

    /// Return key: open the highlighted app, or act on the answer.
    @discardableResult
    func submit() -> Bool {
        if spotifyOpen {
            let songs = spotifySongs
            if let i = selection, songs.indices.contains(i) { spotify.play(songs[i]) }
            else if query.isEmpty { spotify.playPause() }
            return true
        }
        if clipboardOpen {
            if let item = selectedClip { paste(item) }
            return true
        }
        if inChat {
            // In a conversation, Return sends your follow-up.
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { askClaude() }
            return true
        }
        if launchSelected() { return true }
        guard let answer else { return false }
        if let text = answer.copyText {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            onLaunch?()
            return true
        }
        let appID: String?
        switch answer {
        case .weather: appID = "com.apple.weather"
        case .time: appID = "com.apple.clock"
        default: appID = nil
        }
        if let appID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            onLaunch?()
            return true
        }
        return false
    }

    /// How many of `results` are the Apps panel's Recent strip (those apps appear again under their letter).
    private(set) var recentCount = 0

    /// Identifies a grid cell; an app in the Recent strip is a different cell from the one further down.
    func cellID(_ i: Int) -> String { (i < recentCount ? "recent-" : "") + results[i].id }

    /// Recent strip, then A–Z, then services and old apps at the very end.
    private func allApps() -> [AppItem] {
        let sorted = apps.items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let recent = usage.recents(from: apps.items, limit: AppGrid.columns)
        recentCount = recent.count
        return recent + sorted.filter { !$0.isService } + sorted.filter(\.isService)
    }

    private func updateResults() {
        recentCount = 0
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if clipboardOpen {
            answerTask?.cancel()
            activeIntent = nil
            if answer != nil { answer = nil }
            results = []
            selection = clipItems.isEmpty ? nil : 0
            return
        }
        if spotifyOpen {
            clearAnswer()
            results = []
            let count = spotifySongs.count
            if trimmed.isEmpty {
                // Nothing typed: keep your place in the list if it's still there.
                if let i = selection, i >= count { selection = nil }
            } else {
                selection = count == 0 ? nil : min(selection ?? 0, count - 1)
            }
            return
        }
        // In a conversation the bar is for follow-ups: no app results or instant answers.
        if inChat && !browsing {
            answerTask?.cancel()
            activeIntent = nil
            if answer != nil { answer = nil }
            results = []
            selection = nil
            return
        }
        if updateAnswer(trimmed) {
            results = []
            selection = nil
            return
        }
        if trimmed.isEmpty {
            results = browsing
                ? allApps()
                : usage.suggestions(from: apps.items)
            selection = nil
        } else {
            results = apps.search(query, usage: usage, limit: browsing ? 60 : 5)
            addSpotifyShortcut(trimmed)
            selection = results.isEmpty ? (offerClaude ? 0 : nil) : 0
        }
    }

    var textStyle: TextStyle { Input.glass }

    var selected: AppItem? {
        guard let i = selection, results.indices.contains(i) else { return nil }
        return results[i]
    }

    /// The app shown next to your text while typing.
    var inlineApp: AppItem? { selected }

    /// Rest of the app's name, shown faintly after what you typed (only for a prefix match).
    var completion: String {
        guard !query.isEmpty, let app = inlineApp, !Input.wraps(query, textStyle),
              AppIndex.fold(app.name).hasPrefix(AppIndex.fold(query)),
              app.name.count > query.count else { return "" }
        let rest = String(app.name.dropFirst(query.count))
        // Only when the whole name fits on the line; otherwise the list below shows it in full.
        guard Input.natural(query + rest, textStyle) <= textStyle.maxWidth - 4 else { return "" }
        return rest
    }

    /// Rows you can move through: the apps, plus "Ask Claude" at the end while it's offered.
    var rowCount: Int { spotifyOpen ? spotifySongs.count : clipboardOpen ? clipItems.count : results.count + (offerClaude ? 1 : 0) }

    /// Tab / Shift-Tab: step through the suggested apps (and Ask Claude), wrapping around.
    func cycle(_ step: Int) {
        if spotifyOpen { selection = nil; spotify.step(step); return } // Tab walks the playlists
        let count = rowCount
        guard count > 0 else { return }
        let next = (selection ?? (step > 0 ? -1 : 0)) + step
        selection = (next % count + count) % count
    }

    func move(_ step: Int) {
        let count = browsing && !clipboardOpen ? results.count : rowCount
        guard count > 0 else { return }
        guard let current = selection else { selection = 0; return } // first press lands on the first row
        selection = min(max(current + step, 0), count - 1)
    }

    @discardableResult
    func launchSelected() -> Bool {
        if offerClaude, selection == results.count { askClaude(); return true }
        guard let app = selected else { return false }
        launch(app)
        return true
    }

    // MARK: Claude

    /// The conversation on screen: each question you asked and Claude's reply. Empty = normal search.
    @Published private(set) var chat: [ClaudeSession] = []
    /// The latest turn (the one being asked or just answered).
    var claude: ClaudeSession? { chat.last }
    /// In a conversation, the bar sends follow-ups instead of searching.
    var inChat: Bool { !chat.isEmpty }
    /// What Claude has seen so far (API messages), for follow-ups.
    private var claudeHistory: [[String: Any]] = []
    private var claudeTask: Task<Void, Never>?
    /// Set by the panel when it opens: which display to screenshot and which app was in front.
    var displayID: CGDirectDisplayID?
    var frontAppName: String?
    var onNeedKey: (() -> Void)?

    /// A conversation that was open when Halo closed; offered back for a few seconds next time.
    struct SavedChat {
        let turns: [ClaudeSession]
        let history: [[String: Any]]
    }
    @Published private(set) var savedChat: SavedChat?

    /// Offer "Ask Claude" whenever there's text Halo can't answer itself.
    var offerClaude: Bool {
        !browsing && !clipboardOpen && !spotifyOpen && !inChat && answer == nil && activeIntent == nil
            && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Sends what's in the bar to Claude: starts a conversation, or follows up on the current one.
    func askClaude() {
        let question = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { focusTick += 1; return }
        // "stop", "cancel", "clear"…: end it all right here, no question sent (costs nothing).
        if isStopCommand(question) {
            query = ""
            endChat()
            return
        }
        if claude?.isWorking == true { return } // one at a time
        clipboardOpen = false
        spotifyOpen = false
        claudeTask?.cancel()
        clearAnswer()
        savedChat = nil // a new conversation replaces the one offered from last time
        if chat.isEmpty { Spending.shared.startSession() }
        let session = ClaudeSession(question: question)
        lastActivity = .now
        ScreenAgent.shared.begin(session)
        withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.24)) {
            chat.append(session)
            results = []
            selection = nil
        }
        query = "" // the bar is ready for a follow-up
        guard let key = KeyStore.load() else {
            session.failure = .noKey
            session.status = .failed
            return
        }
        withAnimation(.easeOut(duration: 0.2)) { thinking = true }
        let history = claudeHistory
        let context = claudeContext()
        let display = displayID
        claudeTask = Task { [weak self] in
            let updated = await ClaudeClient.ask(session, key: key, history: history, context: context, displayID: display)
            guard let self, !Task.isCancelled else { return }
            self.claudeHistory = updated
            withAnimation(.easeOut(duration: 0.2)) { self.thinking = false }
        }
    }

    /// Small, useful context for Claude: when and where you are, and what app you were in.
    private func claudeContext() -> String {
        let f = DateFormatter()
        f.dateStyle = .full
        f.timeStyle = .short
        var parts = ["Now: \(f.string(from: .now)) (\(TimeZone.current.identifier))"]
        if let app = frontAppName { parts.append("Front app: \(app)") }
        return "<context>" + parts.joined(separator: ". ") + "</context>"
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Ask a failed question again.
    func retry(_ turn: ClaudeSession) {
        guard !(claude?.isWorking ?? false) else { return }
        chat.removeAll { $0 === turn }
        query = turn.question
        askClaude()
    }

    /// Leave the conversation and go back to searching (the conversation is discarded).
    func endChat() {
        ScreenAgent.shared.clearAll()
        claudeTask?.cancel()
        claudeTask = nil
        withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.24)) { chat = [] }
        claudeHistory = []
        if thinking { thinking = false }
        updateResults()
        focusTick += 1
    }

    private static let stopPhrases: Set<String> = [
        "stop", "stop it", "stop now", "please stop", "ok stop", "okay stop", "stop that", "stop please",
        "cancel", "cancel it", "cancel that", "nevermind", "never mind", "nvm", "clear", "clear it",
        "clear all", "clear screen", "clear the screen", "enough", "that's enough", "thats enough",
        "halt", "quit", "go back", "end", "end chat", "stop drawing", "stop annotating", "stop clicking",
    ]

    /// You told Claude to stop: only while a chat is open or something of Claude's is on screen,
    /// so a normal search for "clear" still works.
    private func isStopCommand(_ text: String) -> Bool {
        let agent = ScreenAgent.shared
        let busy = claude?.isWorking == true || !agent.marks.isEmpty || agent.inUse
        guard inChat || busy else { return false }
        let t = text.lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines).subtracting(CharacterSet(charactersIn: "'")))
        if Self.stopPhrases.contains(t) { return true }
        // While Claude is mid-task, any short "stop …" counts too ("stop, that's wrong").
        let words = t.split(whereSeparator: { $0 == " " || $0 == "," })
        return busy && words.count <= 5 && (words.first == "stop" || words.first == "cancel")
    }

    /// Esc while Claude is drawing or acting on screen: stop right there (the chat stays).
    func stopClaude() {
        claudeTask?.cancel()
        claudeTask = nil
        claude?.markStopped()
        if thinking { thinking = false }
    }

    /// Halo closed: stop any question in flight, and keep the finished part of the conversation
    /// so it can be offered back next time.
    func endClaude() {
        claudeTask?.cancel()
        claudeTask = nil
        let finished = chat.filter { $0.status == .done }
        if !finished.isEmpty {
            savedChat = SavedChat(turns: finished, history: claudeHistory)
        }
        chat = []
        claudeHistory = []
        if thinking { thinking = false }
    }

    /// History button: bring back the conversation from last time.
    func restoreChat() {
        guard let saved = savedChat else { return }
        savedChat = nil
        lastActivity = .now
        browsing = false
        clipboardOpen = false
        spotifyOpen = false
        withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.28)) {
            chat = saved.turns
            results = []
            selection = nil
        }
        claudeHistory = saved.history
        query = ""
        focusTick += 1
    }

    /// Ignored for a while: the offer goes away and the old conversation is deleted.
    func discardSavedChat() {
        savedChat = nil
    }

    func reveal(_ app: AppItem) {
        NSWorkspace.shared.activateFileViewerSelecting([app.url])
        onLaunch?()
    }

    /// Apple's built-in apps live in the read-only system volume and can't be removed.
    func canUninstall(_ app: AppItem) -> Bool {
        app.id != Self.spotifyShortcutID && !app.url.resolvingSymlinksInPath().path.hasPrefix("/System/")
    }

    /// Asks first, then moves the app to the Trash (recoverable). Apps owned by the system ask
    /// Finder to do it, which shows the usual admin password prompt.
    func uninstall(_ app: AppItem) {
        guard canUninstall(app) else { return }
        onLaunch?() // close Halo so the confirmation is front and centre
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Move \u{201C}\(app.name)\u{201D} to the Trash?"
        alert.informativeText = "You can put it back from the Trash if you change your mind. Its settings and files in your Library stay where they are."
        alert.icon = apps.icon(for: app)
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Move to Trash")
        alert.buttons.last?.hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn else { return }

        NSWorkspace.shared.recycle([app.url]) { [weak self] _, error in
            DispatchQueue.main.async {
                if error != nil { self?.trashWithFinder(app) }
                self?.apps.refresh { self?.updateResults() }
            }
        }
    }

    private func trashWithFinder(_ app: AppItem) {
        let path = app.url.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: "tell application \"Finder\" to delete (POSIX file \"\(path)\")")?.executeAndReturnError(&error)
        if error != nil {
            let fail = NSAlert()
            fail.messageText = "Couldn\u{2019}t move \u{201C}\(app.name)\u{201D} to the Trash."
            fail.informativeText = "macOS didn\u{2019}t allow it. You can drag it to the Trash from Finder instead."
            fail.runModal()
        }
        apps.refresh { [weak self] in self?.updateResults() }
    }

    func launch(_ app: AppItem) {
        if app.id == Self.spotifyShortcutID { openSpotify(); return }
        usage.record(app.id, force: true)
        NSWorkspace.shared.openApplication(at: app.url, configuration: NSWorkspace.OpenConfiguration())
        onLaunch?()
    }
}

/// Typeface and wrap width for each design.
struct TextStyle {
    let size: CGFloat
    let medium: Bool
    let rounded: Bool
    let maxWidth: CGFloat

    var font: Font { .system(size: size, weight: medium ? .medium : .regular, design: rounded ? .rounded : .default) }

    var nsFont: NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: medium ? .medium : .regular)
        guard rounded, let d = base.fontDescriptor.withDesign(.rounded) else { return base }
        return NSFont(descriptor: d, size: size) ?? base
    }
}

enum Input {
    /// Glass pill: SF Pro Rounded medium, like Dotlight's Liquid Glass bar.
    static let glass = TextStyle(size: 19, medium: true, rounded: true, maxWidth: 356)
    static let slack: CGFloat = 10
    static let placeholder = "Search"

    static func natural(_ text: String, _ style: TextStyle, placeholderIfEmpty: Bool = true) -> CGFloat {
        let s = text.isEmpty && placeholderIfEmpty ? placeholder : text
        guard !s.isEmpty else { return 0 }
        let rect = (s as NSString).boundingRect(
            with: NSSize(width: style.maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: style.nsFont])
        return ceil(rect.width)
    }

    /// True once the text is long enough to wrap onto more lines.
    static func wraps(_ text: String, _ style: TextStyle) -> Bool {
        natural(text, style) >= style.maxWidth - 1 || text.contains("\n")
    }

    /// Width the field needs: hugs short text, wraps long text at maxWidth.
    static func width(for text: String, _ style: TextStyle) -> CGFloat {
        min(style.maxWidth, natural(text, style)) + slack // slack so the field never wraps earlier than measured
    }
}
