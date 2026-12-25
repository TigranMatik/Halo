import AppKit
import CryptoKit
import Security

// MARK: - Saved login (Keychain only)

/// The Spotify client ID and sign-in live in the macOS Keychain, never in a file or UserDefaults.
enum SpotifyStore {
    enum Item: String { case clientID = "client-id", refreshToken = "refresh-token" }
    private static func base(_ item: Item) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "tiko.halo.spotify",
         kSecAttrAccount as String: item.rawValue]
    }

    static func load(_ item: Item) -> String? {
        var query = base(item)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, let s = String(data: data, encoding: .utf8), !s.isEmpty else { return nil }
        return s
    }

    static func save(_ value: String?, as item: Item) {
        SecItemDelete(base(item) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base(item)
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Web API (playlists and songs, read only)

struct SpotifyShelf: Identifiable, Equatable {
    let id: String
    let name: String
    let uri: String?
    let art: URL?
    let count: Int?
    static let likedID = "liked"
    var isLiked: Bool { id == SpotifyShelf.likedID }
}

struct SpotifyTrack: Identifiable, Equatable {
    let id: String      // unique per row: a playlist can hold the same song twice
    let uri: String
    let title: String
    let artist: String
    let art: URL?       // small, for the list
    let cover: URL?     // big, for Now Playing
    let length: Double
}

enum SpotifyError: Error { case signedOut, notShared, limited, offline, server }

@MainActor
final class SpotifyAPI {
    static let redirect = "halo-spotify://callback"
    private static let scopes = "playlist-read-private playlist-read-collaborative user-library-read"
    private var access: (token: String, expires: Date)?
    private var refreshing: Task<String, Error>?
    private var waiting: (state: String, done: CheckedContinuation<URL?, Never>)?

    var isConnected: Bool {
        SpotifyStore.load(.clientID) != nil && SpotifyStore.load(.refreshToken) != nil
    }

    func disconnect() {
        access = nil
        SpotifyStore.save(nil, as: .refreshToken)
    }

    /// Opens Spotify's own sign-in page (PKCE: no secret involved) and keeps the resulting login.
    /// Returns false if you said no, or started over.
    func connect(clientID: String) async throws -> Bool {
        let verifier = Self.random(), state = Self.random()
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        var parts = URLComponents(string: "https://accounts.spotify.com/authorize")!
        parts.queryItems = [.init(name: "client_id", value: clientID),
                            .init(name: "response_type", value: "code"),
                            .init(name: "redirect_uri", value: Self.redirect),
                            .init(name: "state", value: state),
                            .init(name: "scope", value: Self.scopes),
                            .init(name: "code_challenge_method", value: "S256"),
                            .init(name: "code_challenge", value: challenge)]
        let url = parts.url!
        // Signs in with a normal tab in your browser, where you're likely already logged in to Spotify.
        // Spotify then sends the browser to halo-spotify://, which macOS hands to Halo (see `finish`).
        waiting?.done.resume(returning: nil) // trying again replaces the earlier attempt
        waiting = nil
        guard NSWorkspace.shared.open(url) else { throw SpotifyError.server }
        let callback: URL? = await withCheckedContinuation { waiting = (state, $0) }
        guard let callback else { return false }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == state else { throw SpotifyError.server }
        if value("error") == "access_denied" { return false }
        guard let code = value("code") else { throw SpotifyError.server }
        _ = try await token(["grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirect,
                             "client_id": clientID, "code_verifier": verifier])
        SpotifyStore.save(clientID, as: .clientID)
        return true
    }

    /// The browser came back from Spotify's sign-in page.
    func finish(_ url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        // Only the attempt Halo started counts; anything else opening this address is ignored.
        guard let waiting, items.first(where: { $0.name == "state" })?.value == waiting.state else { return }
        self.waiting = nil
        waiting.done.resume(returning: url)
    }

    func get<T: Decodable>(_ type: T.Type, _ path: String, _ query: [String: String] = [:]) async throws -> T {
        var parts = URLComponents(string: "https://api.spotify.com/v1" + path)!
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        for attempt in 0..<2 {
            var request = URLRequest(url: parts.url!, timeoutInterval: 15)
            request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
            let (data, status) = try await send(request)
            switch status {
            case 200:
                guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw SpotifyError.server }
                return value
            case 401 where attempt == 0: access = nil // expired early: get a fresh one and try again
            case 401: throw SpotifyError.signedOut
            case 403, 404: throw SpotifyError.notShared
            case 429: throw SpotifyError.limited
            default: throw SpotifyError.server
            }
        }
        throw SpotifyError.server
    }

    private func accessToken() async throws -> String {
        if let access, access.expires > .now { return access.token }
        // One refresh at a time: Spotify may retire the old refresh token as soon as it's used.
        if let refreshing { return try await refreshing.value }
        guard let id = SpotifyStore.load(.clientID), let refresh = SpotifyStore.load(.refreshToken) else {
            throw SpotifyError.signedOut
        }
        let task = Task {
            try await token(["grant_type": "refresh_token", "refresh_token": refresh, "client_id": id])
        }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private struct TokenReply: Decodable {
        let access_token: String
        let refresh_token: String?
        let expires_in: Double
    }
    private struct TokenProblem: Decodable { let error: String }

    private func token(_ form: [String: String]) async throws -> String {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        request.httpBody = Data(form.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")"
        }.joined(separator: "&").utf8)
        let (data, status) = try await send(request)
        guard status == 200, let reply = try? JSONDecoder().decode(TokenReply.self, from: data) else {
            if (try? JSONDecoder().decode(TokenProblem.self, from: data))?.error == "invalid_grant" {
                disconnect() // the login ran out (about every 6 months) or was removed
                throw SpotifyError.signedOut
            }
            throw status == 429 ? SpotifyError.limited : SpotifyError.server
        }
        if let refresh = reply.refresh_token { SpotifyStore.save(refresh, as: .refreshToken) }
        access = (reply.access_token, Date.now.addingTimeInterval(reply.expires_in - 60))
        return reply.access_token
    }

    private func send(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw SpotifyError.offline
        }
    }

    private static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Just the parts of Spotify's replies Halo reads.
private enum Reply {
    struct Page<T: Decodable>: Decodable { let items: [T?]; let next: String?; let total: Int? }
    struct Picture: Decodable { let url: String }
    struct Count: Decodable { let total: Int? }
    struct Me: Decodable { let id: String }
    struct Playlist: Decodable {
        let id: String, name: String, uri: String
        let images: [Picture]?
        let items: Count?
    }
    struct Artist: Decodable { let name: String? }
    struct Album: Decodable { let images: [Picture]? }
    struct Track: Decodable {
        let uri: String, name: String
        let artists: [Artist]?
        let album: Album?
        let duration_ms: Double?
    }
    /// Playlists call the song `item`; Liked Songs calls it `track`.
    struct Entry: Decodable {
        let item: Track?
        let track: Track?
    }
}

// MARK: - The Spotify app on this Mac

/// Plays, pauses and reads what's on through the Spotify app itself. Each script runs in its own
/// short process, so a slow reply from Spotify never freezes Halo.
enum SpotifyApp {
    static let bundleID = "com.spotify.client"
    enum Problem: Error { case notAllowed, failed }

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Values go in as arguments, never pasted into the script.
    @discardableResult
    static func run(_ body: String, _ arguments: [String] = []) async throws -> String {
        let source = "on run argv\ntell application id \"\(bundleID)\"\n\(body)\nend tell\nend run"
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process(), out = Pipe(), err = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", source] + arguments
                process.standardOutput = out
                process.standardError = err
                do { try process.run() } catch { done.resume(throwing: Problem.failed); return }
                let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                let problem = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    done.resume(returning: text.trimmingCharacters(in: .newlines))
                } else {
                    done.resume(throwing: problem.contains("-1743") ? Problem.notAllowed : Problem.failed)
                }
            }
        }
    }

    /// macOS's "Halo wants to control Spotify" question (only appears the first time).
    static func askPermission() async {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
                _ = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true)
                done.resume()
            }
        }
    }

    /// Starts Spotify quietly in the background and waits until it can take commands.
    @MainActor
    static func launch() async -> Bool {
        if isRunning { return true }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        guard let app = try? await NSWorkspace.shared.openApplication(at: url, configuration: config) else { return false }
        for _ in 0..<40 where !app.isFinishedLaunching { try? await Task.sleep(for: .milliseconds(250)) }
        try? await Task.sleep(for: .seconds(2)) // it accepts commands a moment after its window is ready
        return isRunning
    }
}

// MARK: - The mini player

@MainActor
final class SpotifyPlayer: ObservableObject {
    struct Now: Equatable {
        var uri: String
        var title: String
        var artist: String
        var art: URL?
        var length: Double
        var position: Double
        var read: Date
        var playing: Bool

        func elapsed(at date: Date) -> Double {
            min(length, max(0, position + (playing ? date.timeIntervalSince(read) : 0)))
        }

        /// Changes when a different song comes on.
        var songKey: String { title + "\n" + artist }

        func matches(_ track: SpotifyTrack) -> Bool {
            // Spotify sometimes plays its own regional copy of a song, under another address.
            uri == track.uri || (title == track.title && !artist.isEmpty && track.artist.hasPrefix(artist))
        }
    }

    @Published private(set) var now: Now?
    /// Spotify has been asked at least once, so an empty `now` really means nothing is playing.
    @Published private(set) var checked = false
    /// When the playlists, or the songs of the chosen one, last came on screen (they rise in together).
    private(set) var shelvesArrived = Date.distantPast
    private(set) var songsArrived = Date.distantPast
    @Published private(set) var shuffling = false
    @Published private(set) var starting = false
    @Published private(set) var notAllowed = false
    @Published private(set) var connected = false
    @Published private(set) var shelves: [SpotifyShelf] = []
    @Published private(set) var shelfID = SpotifyShelf.likedID
    @Published private(set) var tracks: [SpotifyTrack] = []
    @Published private(set) var hasMore = false
    @Published private(set) var libraryProblem: String?
    @Published private(set) var songsProblem: String?

    /// Halo stays open behind macOS's permission question and while Spotify starts.
    var onAsking: ((Bool) -> Void)?
    var onSongs: (() -> Void)?
    /// Spotify is out of the way again: Halo takes the keyboard back.
    var onQuiet: (() -> Void)?
    private var hushing = 0

    let api = SpotifyAPI()
    private struct Songs { var tracks: [SpotifyTrack] = []; var offset = 0; var more = true; var total: Int? }
    private var cache: [String: Songs] = [:]
    private var userID: String?
    private var poll: Task<Void, Never>?
    private var library: Task<Void, Never>?
    private var songLoad: Task<Void, Never>?
    private var shufflePick: Task<Void, Never>?
    private var recentStarts: [String] = []

    var shelf: SpotifyShelf? { shelves.first { $0.id == shelfID } }

    init() {
        // Spotify announces every play, pause and song change, with the song in the message. Halo is rarely
        // the active app, and macOS holds messages back from inactive apps unless asked to deliver at once.
        // Listening all the time means the right song is already there when the player opens.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(playbackChanged(_:)),
            name: Notification.Name("com.spotify.client.PlaybackStateChanged"), object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    // MARK: Open and close

    func open() {
        poll?.cancel()
        connected = api.isConnected
        poll = Task { [weak self] in
            await self?.allow()
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(2)) // a safety net: song changes arrive by themselves
            }
        }
        loadLibrary()
    }

    func close() {
        poll?.cancel()
        poll = nil
    }

    private var asked = false
    private func allow() async {
        guard !asked, SpotifyApp.isRunning else { return }
        asked = true
        onAsking?(true)
        await SpotifyApp.askPermission()
        onAsking?(false)
    }

    // MARK: What's playing

    /// What a click should lead to. Until Spotify catches up, answers that still describe the moment
    /// before the click are ignored, so nothing flips back and forth.
    private struct Expected {
        var leaving: String?
        var playing: Bool?
        var shuffling: Bool?
        var until = Date.now.addingTimeInterval(3)
    }
    private var expected: Expected?
    private var reads = 0      // questions sent to Spotify
    private var applied = 0    // newest one shown; older answers arriving late are dropped
    private var commands = 0   // clicks still on their way to Spotify

    private func expect(_ change: (inout Expected) -> Void) {
        var e = expected.flatMap { $0.until > .now ? $0 : nil } ?? Expected()
        change(&e)
        e.until = .now.addingTimeInterval(3)
        expected = e
        applied = reads
    }

    private func apply(_ reading: Now?, shuffling mixed: Bool? = nil) {
        let waiting = expected.flatMap { $0.until > .now ? $0 : nil }
        if waiting == nil { expected = nil }
        if !checked { checked = true }
        guard var new = reading else {
            if waiting == nil, now != nil { now = nil }
            return
        }
        if let leaving = waiting?.leaving, new.uri == leaving { return }
        if let playing = waiting?.playing { new.playing = playing }
        if let old = now, old.uri == new.uri || (waiting?.leaving != nil && old.title == new.title) {
            // Same song: keep the full artist list and the cover that's already up.
            if old.artist.hasPrefix(new.artist) { new.artist = old.artist }
            new.art = old.art ?? new.art
        }
        if new.art == nil { new.art = tracks.first { $0.uri == new.uri }?.cover }
        // Nothing really changed: leave the running progress line alone.
        if let old = now, old.uri == new.uri, old.title == new.title, old.artist == new.artist, old.art == new.art,
           old.playing == new.playing, abs(old.length - new.length) < 1,
           abs(old.elapsed(at: .now) - new.elapsed(at: .now)) < 0.8 {
        } else {
            now = new
        }
        if let mixed, waiting?.shuffling == nil, shuffling != mixed { shuffling = mixed }
    }

    /// Spotify's own announcement: shown the moment it arrives. The cover follows from `refresh`.
    @objc private func playbackChanged(_ note: Notification) {
        let info = note.userInfo ?? [:]
        func number(_ key: String) -> Double { (info[key] as? NSNumber)?.doubleValue ?? 0 }
        applied = reads
        if info["Player State"] as? String == "Stopped" {
            apply(nil)
        } else if let uri = info["Track ID"] as? String, let title = info["Name"] as? String {
            apply(Now(uri: uri, title: title, artist: info["Artist"] as? String ?? "", art: nil,
                      length: number("Duration") / 1000, position: number("Playback Position"), read: .now,
                      playing: info["Player State"] as? String == "Playing"))
        }
        // With the player closed, only ask once you've allowed it, so no question appears out of nowhere.
        if poll != nil || asked { Task { await refresh() } }
    }

    private func refresh() async {
        guard SpotifyApp.isRunning else {
            if !starting { expected = nil; apply(nil) }
            return
        }
        // Each value is fetched on its own first: Spotify can't turn them into text all in one go.
        let script = """
        if player state is stopped then return "stopped"
        set nowState to "paused"
        if player state is playing then set nowState to "playing"
        set t to current track
        set artLink to ""
        try
        set artLink to artwork url of t
        end try
        set songID to id of t
        set songName to name of t
        set songArtist to artist of t
        set songLength to duration of t
        set songSpot to player position
        set mixed to shuffling
        set AppleScript's text item delimiters to linefeed
        return {nowState, songID, songName, songArtist, artLink, songLength, songSpot, mixed} as text
        """
        reads += 1
        let mine = reads
        do {
            let lines = try await SpotifyApp.run(script).components(separatedBy: "\n")
            if notAllowed { notAllowed = false }
            guard mine > applied, commands == 0 else { return }
            applied = mine
            guard lines.count == 8 else { apply(nil); return }
            func number(_ s: String) -> Double { Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
            apply(Now(uri: lines[1], title: lines[2], artist: lines[3], art: URL(string: lines[4]),
                      length: number(lines[5]) / 1000, position: number(lines[6]), read: .now,
                      playing: lines[0] == "playing"),
                  shuffling: lines[7] == "true")
        } catch SpotifyApp.Problem.notAllowed {
            notAllowed = true
            now = nil
        } catch { // Spotify was busy or quitting; the next check picks it up
            if !checked { checked = true }
        }
    }

    private func command(_ body: String, _ arguments: [String] = []) {
        commands += 1
        Task {
            await send(body, arguments)
            commands -= 1
            await refresh()
        }
    }

    private func send(_ body: String, _ arguments: [String]) async {
        if !SpotifyApp.isRunning {
            onAsking?(true)
            starting = true
            let ready = await SpotifyApp.launch()
            starting = false
            onAsking?(false)
            guard ready else { return }
        }
        await allow()
        if expected != nil { expected?.until = .now.addingTimeInterval(3) } // starting up may have taken a while
        let quiet = body.contains("play track") ? keepInBackground() : nil
        do { try await SpotifyApp.run(body, arguments) }
        catch SpotifyApp.Problem.notAllowed { notAllowed = true }
        catch { expected = nil } // it didn't happen: show what Spotify says instead
        quiet?.finish()
    }

    /// Spotify jumps to the front whenever it's told to play a certain song. This tucks it straight back
    /// away, which also hands the screen back to the app you were in.
    private func keepInBackground() -> AsyncStream<Void>.Continuation? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: SpotifyApp.bundleID).first,
              !app.isActive else { return nil } // you're using Spotify itself: leave it there
        let (sent, done) = AsyncStream<Void>.makeStream()
        hushing += 1
        onAsking?(true) // Halo stays open through the moment Spotify takes over
        var deadline = Date.now.addingTimeInterval(20)
        Task {
            for await _ in sent {}
            deadline = .now.addingTimeInterval(1)
        }
        Task {
            while Date.now < deadline, !app.isActive { try? await Task.sleep(for: .milliseconds(8)) }
            let cameForward = app.isActive // if it never did, its window stays exactly as you left it
            for _ in 0..<60 where cameForward && (app.isActive || !app.isHidden) {
                app.hide()
                try? await Task.sleep(for: .milliseconds(16))
            }
            hushing -= 1
            if hushing == 0 {
                onAsking?(false)
                onQuiet?()
            }
        }
        return done
    }

    func playPause() {
        let play = !(now?.playing ?? false)
        if var n = now { // answer the click right away; Spotify confirms a moment later
            n.position = n.elapsed(at: .now)
            n.read = .now
            n.playing = play
            now = n
            expect { $0.playing = play }
        }
        command(play ? "play" : "pause")
    }
    func next() { shufflePick?.cancel(); command("next track") }
    func previous() { shufflePick?.cancel(); command("previous track") }

    func toggleShuffle() {
        shuffling.toggle()
        let on = shuffling
        expect { $0.shuffling = on }
        command("set shuffling to (item 1 of argv is \"true\")", [String(on)])
    }

    func seek(to fraction: Double) {
        guard var n = now else { return }
        n.position = n.length * min(max(fraction, 0), 1)
        n.read = .now
        now = n
        applied = reads
        command("set player position to (item 1 of argv as integer)", [String(Int(n.position))])
    }

    private var context: String? {
        if shelf?.isLiked == true { return userID.map { "spotify:user:\($0):collection" } }
        return shelf?.uri
    }

    /// Puts a song you picked on Now Playing before Spotify has even started it.
    private func showNow(_ track: SpotifyTrack) {
        let old = now
        expect {
            $0.leaving = old.flatMap { $0.matches(track) ? nil : $0.uri }
            $0.playing = true
        }
        now = Now(uri: track.uri, title: track.title, artist: track.artist, art: track.cover ?? track.art,
                  length: track.length, position: 0, read: .now, playing: true)
    }

    /// Plays a song and carries on through the playlist it's in.
    func play(_ track: SpotifyTrack) {
        shufflePick?.cancel()
        showNow(track)
        if let context {
            command("play track (item 1 of argv) in context (item 2 of argv)", [track.uri, context])
        } else {
            command("play track (item 1 of argv)", [track.uri])
        }
    }

    /// Shuffle button: starts at a random song from the whole playlist (not just the part Halo has loaded),
    /// then Spotify's shuffle carries on through the rest.
    func shufflePlay() {
        guard let shelf, let context else { return }
        shuffling = true
        expect { $0.shuffling = true }
        shufflePick?.cancel()
        shufflePick = Task {
            let start = await randomSong(in: shelf)
            guard !Task.isCancelled else { return }
            expect { $0.shuffling = true }
            // Spotify can drop shuffle when it changes playlist, so it's checked again once playing.
            let keep = "\ndelay 0.4\nif shuffling is false then set shuffling to true"
            if let start {
                recentStarts = Array((recentStarts + [start.uri]).suffix(20))
                showNow(start)
                command("set shuffling to true\nplay track (item 1 of argv) in context (item 2 of argv)" + keep,
                        [start.uri, context])
            } else {
                command("set shuffling to true\nplay track (item 1 of argv)" + keep, [context])
            }
        }
    }

    private func randomSong(in shelf: SpotifyShelf) async -> SpotifyTrack? {
        let songs = cache[shelf.id]
        let avoid = Set(recentStarts + [now?.uri].compactMap { $0 })
        func pick() -> SpotifyTrack? {
            let playable = (songs?.tracks ?? []).filter { $0.uri.hasPrefix("spotify:track:") }
            return playable.filter { !avoid.contains($0.uri) }.randomElement() ?? playable.randomElement()
        }
        guard songs?.more != false, let total = songs?.total ?? shelf.count, total > 0 else { return pick() }
        for _ in 0..<3 {
            let i = Int.random(in: 0..<total)
            guard let page = try? await api.get(Reply.Page<Reply.Entry>.self, Self.songsPath(shelf),
                                                ["limit": "1", "offset": String(i)]) else { break }
            if let entry = page.items.first, let track = Self.track(entry, id: "\(shelf.id)-\(i)"),
               track.uri.hasPrefix("spotify:track:"), !avoid.contains(track.uri) { return track }
        }
        return pick()
    }

    // MARK: Playlists and songs

    func connectionChanged() {
        connected = api.isConnected
        library?.cancel()
        library = nil
        songLoad?.cancel()
        songLoad = nil
        shelves = []
        cache = [:]
        tracks = []
        hasMore = false
        userID = nil
        shelfID = SpotifyShelf.likedID
        loadLibrary()
    }

    func loadLibrary() {
        guard connected, library == nil else { return }
        libraryProblem = nil
        library = Task {
            defer { if !Task.isCancelled { library = nil } }
            do {
                let me = try await api.get(Reply.Me.self, "/me")
                var found = [SpotifyShelf(id: SpotifyShelf.likedID, name: "Liked Songs", uri: nil, art: nil, count: nil)]
                var offset = 0
                while offset < 500 {
                    let page = try await api.get(Reply.Page<Reply.Playlist>.self, "/me/playlists",
                                                 ["limit": "50", "offset": String(offset)])
                    found += page.items.compactMap { $0 }.map { p in
                        SpotifyShelf(id: p.id, name: p.name.isEmpty ? "Untitled playlist" : p.name, uri: p.uri,
                                     art: Self.picture(p.images, small: false), count: p.items?.total)
                    }
                    offset += 50
                    if page.next == nil { break }
                }
                try Task.checkCancellation()
                userID = me.id
                var seen = Set<String>()
                let fresh = found.filter { seen.insert($0.id).inserted }
                if shelves.isEmpty { shelvesArrived = .now }
                if shelves == fresh, !tracks.isEmpty { return } // nothing new: leave the list as it is
                shelves = fresh
                select(shelves.contains { $0.id == shelfID } ? shelfID : SpotifyShelf.likedID)
            } catch is CancellationError {
            } catch {
                libraryProblem = explain(error)
            }
        }
    }

    func select(_ id: String) {
        songLoad?.cancel()
        songLoad = nil
        shelfID = id
        songsProblem = nil
        if cache[id] != nil { songsArrived = .now }
        show(cache[id] ?? Songs())
        if tracks.isEmpty { loadMore() }
    }

    /// Tab / Shift-Tab: next or previous playlist.
    func step(_ by: Int) {
        guard let i = shelves.firstIndex(where: { $0.id == shelfID }) else { return }
        select(shelves[(i + by + shelves.count) % shelves.count].id)
    }

    private func show(_ songs: Songs) {
        tracks = songs.tracks
        hasMore = songs.more
        onSongs?()
    }

    func retry() {
        if shelves.isEmpty { loadLibrary() } else { songsProblem = nil; loadMore() }
    }

    func loadMore() {
        guard let shelf, songLoad == nil, songsProblem == nil else { return }
        var songs = cache[shelf.id] ?? Songs()
        guard songs.more else { return }
        songLoad = Task {
            defer { if !Task.isCancelled { songLoad = nil } }
            do {
                // Tabbing quickly past playlists shouldn't ask Spotify for each one.
                try await Task.sleep(for: .milliseconds(150))
                let limit = 50
                let page = try await api.get(Reply.Page<Reply.Entry>.self, Self.songsPath(shelf),
                                             ["limit": String(limit), "offset": String(songs.offset)])
                try Task.checkCancellation()
                for (i, entry) in page.items.enumerated() {
                    if let track = Self.track(entry, id: "\(shelf.id)-\(songs.offset + i)") { songs.tracks.append(track) }
                }
                songs.offset += limit
                songs.more = page.next != nil
                songs.total = page.total
                if songs.offset == limit { songsArrived = .now }
                cache[shelf.id] = songs
                show(songs)
            } catch is CancellationError {
            } catch {
                hasMore = false
                songsProblem = explain(error)
            }
        }
    }

    private func explain(_ error: Error) -> String {
        switch error as? SpotifyError {
        case .signedOut:
            connected = false
            return "Your Spotify sign-in ran out. Connect again to see your playlists."
        case .notShared: return "Spotify only lists songs for playlists you made. You can still shuffle this one."
        case .limited: return "Spotify asked Halo to slow down. Try again in a little while."
        case .offline: return "Couldn\u{2019}t reach Spotify. Check your internet connection."
        default: return "Spotify didn\u{2019}t send your music back. Try again."
        }
    }

    private static func songsPath(_ shelf: SpotifyShelf) -> String {
        shelf.isLiked ? "/me/tracks" : "/playlists/\(shelf.id)/items"
    }

    private static func track(_ entry: Reply.Entry?, id: String) -> SpotifyTrack? {
        guard let t = entry?.item ?? entry?.track else { return nil }
        return SpotifyTrack(id: id, uri: t.uri, title: t.name,
                            artist: (t.artists ?? []).compactMap(\.name).joined(separator: ", "),
                            art: picture(t.album?.images, small: true), cover: picture(t.album?.images, small: false),
                            length: (t.duration_ms ?? 0) / 1000)
    }

    /// Spotify lists pictures biggest first.
    private static func picture(_ images: [Reply.Picture]?, small: Bool) -> URL? {
        guard let images, !images.isEmpty else { return nil }
        return URL(string: small ? images[images.count - 1].url : images[min(1, images.count - 1)].url)
    }
}
