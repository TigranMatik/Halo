import SwiftUI

/// Mini Spotify in Halo's glass: what's playing and its controls, a row of playlist covers, then the
/// songs in the one you picked. Typing in the bar filters the songs, Return plays the highlighted one.
struct SpotifyCard: View {
    @ObservedObject var model: HaloModel
    @ObservedObject var player: SpotifyPlayer
    /// Tallest the card normally gets, so the bar can't be dragged too low for it.
    static let maxHeight: CGFloat = 610
    private static let songsHeight: CGFloat = 250
    @State private var songsContent: CGFloat = SpotifyCard.songsHeight

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            NowPlaying(player: player)
                .padding(16)
            line
            if !player.connected {
                notice(player.libraryProblem ?? "Connect Spotify to see your playlists and songs here.",
                       button: "Connect Spotify") { model.connectSpotify() }
            } else if player.shelves.isEmpty, let problem = player.libraryProblem {
                notice(problem, button: "Try Again") { player.retry() }
            } else {
                // The placeholder has the same shape as the real thing, so the card opens at full size
                // and the music rises into place instead of the glass jumping around.
                ZStack(alignment: .top) {
                    if player.shelves.isEmpty {
                        LibraryPlaceholder(songsHeight: SpotifyCard.songsHeight)
                            .transition(.opacity)
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            shelves
                            line
                            songsHeader
                            songs
                        }
                        .transition(.identity)
                    }
                }
            }
        }
        .animation(Motion.quick, value: player.shelves)
        .animation(Motion.quick, value: player.connected)
        .animation(Motion.quick, value: model.selection)
    }

    private var line: some View {
        Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1).padding(.horizontal, 16)
    }

    private func notice(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Text(text)
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            GlassCapsule(title: button, icon: nil, action: action)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
    }

    // MARK: Playlists

    private var shelves: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 4) {
                    ForEach(Array(player.shelves.enumerated()), id: \.element.id) { i, shelf in
                        ShelfCell(shelf: shelf, selected: shelf.id == player.shelfID) {
                            player.select(shelf.id)
                            model.focusTick += 1
                        }
                        .modifier(Arrive(index: i, since: player.shelvesArrived))
                        .id(shelf.id)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.never)
            .onChange(of: player.shelfID) { _, id in
                withAnimation(.smooth(duration: 0.3)) { proxy.scrollTo(id) }
            }
        }
    }

    // MARK: Songs

    private var songsHeader: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(player.shelf?.name ?? "")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.9))
                if let count = player.shelf?.count {
                    Text(count == 1 ? "1 song" : "\(count) songs")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.5))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            GlassCapsule(title: "Shuffle", icon: "shuffle") {
                player.shufflePlay()
                model.focusTick += 1
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private var songs: some View {
        let items = model.spotifySongs
        let waiting = player.tracks.isEmpty && player.hasMore && player.songsProblem == nil
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, track in
                        SongRow(track: track, selected: model.selection == i,
                                current: player.now?.matches(track) == true,
                                playing: player.now?.playing == true) {
                            player.play(track)
                            model.focusTick += 1
                        }
                        .modifier(Arrive(index: i, since: player.songsArrived))
                        .id(track.id)
                    }
                    if let problem = player.songsProblem {
                        note(problem)
                    } else if waiting {
                        Color.clear.frame(height: SpotifyCard.songsHeight - 14) // the placeholder is on top
                    } else if player.hasMore {
                        // On screen = you've reached the end (or a search needs more songs): fetch the next page.
                        Breathing { SongPlaceholder(index: 0, beat: $0) }
                            .task(id: player.tracks.count) { player.loadMore() }
                            .id("more-\(player.shelfID)")
                    } else if items.isEmpty {
                        note(model.query.isEmpty ? "No songs here yet" : "No songs match \u{201C}\(model.query)\u{201D}")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
                .padding(.top, 4)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { songsContent = $0 }
            }
            .scrollIndicators(.never)
            .frame(height: min(max(songsContent, 60), SpotifyCard.songsHeight))
            .onChange(of: model.selection) { _, i in
                guard let i, items.indices.contains(i) else { return }
                withAnimation(.smooth(duration: 0.25)) { proxy.scrollTo(items[i].id) }
            }
            .id(player.shelfID) // a new playlist starts at the top
            .overlay(alignment: .top) {
                if waiting { SongsPlaceholder().transition(.opacity) }
            }
            .clipped()
            .animation(.easeOut(duration: 0.2), value: waiting)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .foregroundStyle(Color.white.opacity(0.55))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .frame(maxWidth: .infinity)
    }
}

// MARK: - Now playing

private struct NowPlaying: View {
    @ObservedObject var player: SpotifyPlayer

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 16) {
                SongCover(now: player.now)
                VStack(alignment: .leading, spacing: 6) {
                    ZStack(alignment: .leading) {
                        if waiting {
                            Breathing { beat in
                                VStack(alignment: .leading, spacing: 8) {
                                    Bone(width: 170, height: 14, index: 0, beat: beat)
                                    Bone(width: 110, height: 11, index: 1, beat: beat)
                                }
                            }
                            .transition(.opacity)
                        } else {
                            words
                                .id(player.now?.songKey ?? title) // a new song's words rise in as the old ones lift away
                                .transition(.songChange)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    controls
                }
            }
            if player.notAllowed {
                GlassCapsule(title: "Open System Settings", icon: nil) {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                }
            } else {
                // Keeps its place with nothing playing, so the card doesn't change size between songs.
                Scrubber(now: player.now) { player.seek(to: $0) }
                    .opacity(player.now == nil ? 0.4 : 1)
                    .allowsHitTesting(player.now != nil)
            }
        }
        .animation(.smooth(duration: 0.4), value: player.now?.songKey)
        .animation(.smooth(duration: 0.3), value: waiting)
        .animation(.smooth(duration: 0.3), value: player.starting)
        .animation(.smooth(duration: 0.3), value: player.notAllowed)
    }

    private var waiting: Bool { !player.checked && player.now == nil && !player.notAllowed && !player.starting }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.95))
            if let detail {
                Text(detail)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.6))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var controls: some View {
        let playing = player.now?.playing == true
        return HStack(spacing: 2) {
            RoundControl(symbol: "backward.fill", label: "Previous song", size: 16) { player.previous() }
            RoundControl(symbol: playing ? "pause.fill" : "play.fill",
                         label: playing ? "Pause" : "Play", size: 17, main: true) { player.playPause() }
            RoundControl(symbol: "forward.fill", label: "Next song", size: 16) { player.next() }
            Spacer(minLength: 0)
            RoundControl(symbol: "shuffle", label: player.shuffling ? "Turn shuffle off" : "Turn shuffle on",
                         size: 14, lit: player.shuffling) { player.toggleShuffle() }
        }
        .padding(.leading, -8) // lines the first arrow up with the words
    }

    private var title: String {
        if player.notAllowed { return "Halo can\u{2019}t control Spotify yet" }
        if let now = player.now { return now.title }
        return player.starting ? "Starting Spotify\u{2026}" : "Nothing playing"
    }

    private var detail: String? {
        if player.notAllowed { return "Turn on Spotify under Halo in Automation." }
        guard let now = player.now else { return player.starting ? nil : "Press play or pick a song." }
        return now.artist.isEmpty ? nil : now.artist
    }
}

/// The big cover. The old one stays up until the next is ready, so there's never an empty flash,
/// and it settles back a little while paused.
private struct SongCover: View {
    let now: SpotifyPlayer.Now?
    private struct Key: Equatable { let song: String?; let art: URL? }
    private struct Shown { let song: String; let image: NSImage }
    @State private var shown: Shown?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let size: CGFloat = 96

    var body: some View {
        ZStack {
            Color.white.opacity(0.1).overlay {
                Image(systemName: "music.note")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.6))
            }
            if let shown {
                Image(nsImage: shown.image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .id(shown.song)
                    .transition(reduceMotion ? .opacity : .coverChange)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .scaleEffect(now?.playing == false && !reduceMotion ? 0.93 : 1)
        .animation(.spring(duration: 0.4, bounce: 0.25), value: now?.playing)
        .accessibilityHidden(true)
        .task(id: Key(song: now?.songKey, art: now?.art)) { await load() }
    }

    private func load() async {
        guard let now else { withAnimation(.smooth(duration: 0.3)) { shown = nil }; return }
        var image: NSImage?
        if let art = now.art {
            image = await ArtCache.load(art)
        } else {
            try? await Task.sleep(for: .seconds(1)) // its address usually follows right behind the title
        }
        guard !Task.isCancelled else { return }
        withAnimation(.smooth(duration: 0.4)) { shown = image.map { Shown(song: now.songKey, image: $0) } }
    }
}

/// Thin progress line you can click or drag to move through the song.
private struct Scrubber: View {
    let now: SpotifyPlayer.Now?
    let seek: (Double) -> Void
    @State private var dragged: Double?

    var body: some View {
        let length = now?.length ?? 0
        TimelineView(.animation(minimumInterval: 1 / 15, paused: now?.playing != true)) { _ in
            let fraction = dragged ?? (length > 0 ? elapsed / length : 0)
            HStack(spacing: 10) {
                time(fraction * length)
                GeometryReader { geo in
                    Capsule().fill(Color.white.opacity(0.18))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.85)).frame(width: geo.size.width * fraction)
                        }
                        .frame(height: 5)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { dragged = min(max($0.location.x / geo.size.width, 0), 1) }
                            .onEnded { _ in
                                if let dragged { seek(dragged) }
                                dragged = nil
                            })
                }
                .frame(height: 20)
                time(length)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Song position")
        .accessibilityValue(Self.clock(elapsed))
        .accessibilityAdjustableAction { direction in
            guard length > 0 else { return }
            seek((elapsed + (direction == .increment ? 10 : -10)) / length)
        }
    }

    private var elapsed: Double { now?.elapsed(at: .now) ?? 0 }

    private func time(_ seconds: Double) -> some View {
        Text(Self.clock(seconds))
            .font(.system(size: 12, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.55))
            .fixedSize()
    }

    private static func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Pieces

/// Covers already seen, kept in memory so they never blink when you scroll or switch playlist.
@MainActor
private enum ArtCache {
    private static let images: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 400
        return cache
    }()

    static func ready(_ url: URL?) -> NSImage? { url.flatMap { images.object(forKey: $0 as NSURL) } }

    static func load(_ url: URL) async -> NSImage? {
        if let image = ready(url) { return image }
        guard let (data, _) = try? await URLSession.shared.data(from: url), let image = NSImage(data: data) else { return nil }
        images.setObject(image, forKey: url as NSURL)
        return image
    }
}

private struct Cover: View {
    let url: URL?
    let symbol: String
    let size: CGFloat
    let radius: CGFloat
    @State private var loaded: NSImage?

    var body: some View {
        ZStack {
            Color.white.opacity(0.12).overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.34, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.7))
            }
            if let image = ArtCache.ready(url) ?? loaded {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url, ArtCache.ready(url) == nil else { return }
            let image = await ArtCache.load(url)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { loaded = image }
        }
    }
}

// MARK: - Motion

private struct BlurRise: ViewModifier {
    var y: CGFloat = 0
    var blur: CGFloat = 0
    var scale: CGFloat = 1
    var opacity: Double = 1
    func body(content: Content) -> some View {
        content.scaleEffect(scale).blur(radius: blur).offset(y: y).opacity(opacity)
    }
}

private extension AnyTransition {
    static var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var songChange: AnyTransition {
        still ? .opacity : .asymmetric(
            insertion: .modifier(active: BlurRise(y: 12, blur: 6, opacity: 0), identity: BlurRise()),
            removal: .modifier(active: BlurRise(y: -10, blur: 6, opacity: 0), identity: BlurRise()))
    }
    /// The new cover comes into focus on top; the old one waits underneath so nothing shows through.
    static var coverChange: AnyTransition {
        .asymmetric(insertion: .modifier(active: BlurRise(blur: 10, scale: 1.12, opacity: 0), identity: BlurRise()),
                    removal: .modifier(active: BlurRise(blur: 10, opacity: 0), identity: BlurRise()))
    }
}

/// Fresh music rises in one piece after another. Rows you scroll to later are simply there.
private struct Arrive: ViewModifier {
    let index: Int
    @State private var shown: Bool

    init(index: Int, since: Date) {
        self.index = index
        let fresh = index < 10 && Date.now.timeIntervalSince(since) < 0.4
        _shown = State(initialValue: !fresh || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func body(content: Content) -> some View {
        content
            .modifier(BlurRise(y: shown ? 0 : 12, blur: shown ? 0 : 5, opacity: shown ? 1 : 0))
            .onAppear {
                guard !shown else { return }
                withAnimation(.smooth(duration: 0.42).delay(Double(index) * 0.03)) { shown = true }
            }
    }
}

// MARK: - Placeholders while Spotify answers

/// A slow shared beat, so the placeholders brighten in a wave instead of each blinking on its own.
private struct Breathing<Content: View>: View {
    @ViewBuilder let content: (Double) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
            content(reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
    }
}

private struct Bone: View {
    var width: CGFloat?
    let height: CGFloat
    var radius: CGFloat?
    let index: Int
    let beat: Double

    var body: some View {
        RoundedRectangle(cornerRadius: radius ?? height / 2, style: .continuous)
            .fill(Color.white.opacity(0.1 + 0.05 * sin(beat * 4 - Double(index) * 0.55)))
            .frame(width: width, height: height)
    }
}

private struct SongPlaceholder: View {
    let index: Int
    let beat: Double
    private static let widths: [CGFloat] = [170, 120, 200, 145, 185, 130]

    var body: some View {
        let width = Self.widths[index % Self.widths.count]
        HStack(spacing: 10) {
            Bone(width: 34, height: 34, radius: 7, index: index, beat: beat)
            VStack(alignment: .leading, spacing: 7) {
                Bone(width: width, height: 11, index: index, beat: beat)
                Bone(width: width * 0.55, height: 9, index: index, beat: beat)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 46)
    }
}

private struct SongsPlaceholder: View {
    var body: some View {
        Breathing { beat in
            VStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { SongPlaceholder(index: $0, beat: beat) }
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
        }
        .allowsHitTesting(false)
    }
}

private struct LibraryPlaceholder: View {
    let songsHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Breathing { beat in
                HStack(alignment: .top, spacing: 4) {
                    ForEach(0..<5, id: \.self) { i in
                        VStack(spacing: 10) {
                            Bone(width: 68, height: 68, radius: 12, index: i, beat: beat)
                            Bone(width: i.isMultiple(of: 2) ? 58 : 44, height: 10, index: i, beat: beat)
                        }
                        .frame(width: 80)
                        .padding(8)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 135, alignment: .top)
            }
            .frame(width: GlassDesign.panelWidth, alignment: .leading)
            .clipped()
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1).padding(.horizontal, 16)
            Breathing { beat in
                HStack {
                    Bone(width: 120, height: 14, index: 1, beat: beat)
                    Spacer(minLength: 0)
                    Bone(width: 92, height: 34, index: 3, beat: beat)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 4)
            }
            SongsPlaceholder().frame(height: songsHeight, alignment: .top)
        }
    }
}

// MARK: - Controls

private struct RoundControl: View {
    let symbol: String
    let label: String
    let size: CGFloat
    var lit = false
    /// The one filled button: play and pause.
    var main = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .foregroundStyle(main ? Color.black.opacity(0.85) : Color.white.opacity(lit ? 1 : 0.8))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: main ? 40 : 34, height: main ? 40 : 34)
                .background(Circle().fill(Color.white.opacity(main ? 0.95 : lit ? 0.18 : 0)))
                .frame(width: main ? 48 : 42, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(label)
        .accessibilityLabel(label)
        .animation(Motion.quick, value: symbol)
        .animation(Motion.quick, value: lit)
    }
}

private struct GlassCapsule: View {
    let title: String
    let icon: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 12, weight: .bold)) }
                Text(title).font(.system(size: 14, weight: .semibold, design: .rounded)).fixedSize()
            }
            .foregroundStyle(Color.white.opacity(0.95))
            .padding(.horizontal, 14)
            .frame(minHeight: 34)
            .background(Capsule().fill(Color.white.opacity(0.16)))
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

private struct ShelfCell: View {
    let shelf: SpotifyShelf
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Cover(url: shelf.art, symbol: shelf.isLiked ? "heart.fill" : "music.note.list", size: 68, radius: 12)
                Text(shelf.name)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(selected ? 0.95 : 0.75))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: textWidth)
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.white.opacity(selected ? 0.16 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(shelf.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Wide enough that no word is ever split and long names settle in about three lines.
    private var textWidth: CGFloat {
        let font = TextStyle(size: 12, medium: true, rounded: true, maxWidth: 0).nsFont
        func width(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: font]).width) + 2 }
        let longestWord = shelf.name.split(separator: " ").map { width(String($0)) }.max() ?? 0
        return max(80, longestWord, min(170, width(shelf.name) / 2.5))
    }
}

private struct SongRow: View {
    let track: SpotifyTrack
    let selected: Bool
    let current: Bool
    let playing: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Cover(url: track.art, symbol: "music.note", size: 34, radius: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title)
                        .font(.system(size: 14, weight: current ? .bold : .medium, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.92))
                    if !track.artist.isEmpty {
                        Text(track.artist)
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.5))
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if current {
                    Image(systemName: "waveform")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(playing ? 0.9 : 0.5))
                        .symbolEffect(.variableColor.iterative, isActive: playing)
                        .transition(.opacity.combined(with: .scale(scale: 0.6)))
                        .accessibilityLabel("Current song")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(selected ? 0.16 : 0)))
            .contentShape(Rectangle())
            .animation(.smooth(duration: 0.3), value: current)
        }
        .buttonStyle(PressStyle())
    }
}

// MARK: - Connect window

/// One-time setup: paste the client ID from Spotify's developer site, then sign in on Spotify's page.
@MainActor
final class SpotifyWindowController {
    static let shared = SpotifyWindowController()
    private var window: NSWindow?

    func show(player: SpotifyPlayer) {
        let w = window ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
                                   backing: .buffered, defer: false)
        if window == nil {
            w.title = "Connect Spotify"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            window = w
        }
        if !w.isVisible {
            let host = NSHostingView(rootView: SpotifyConnectView(player: player, window: w))
            w.contentView = host
            w.setContentSize(host.fittingSize)
            w.center()
        }
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }
}

private struct SpotifyConnectView: View {
    let player: SpotifyPlayer
    let window: NSWindow
    @State private var clientID = SpotifyStore.load(.clientID) ?? ""
    @State private var connected = false
    @State private var busy = false
    @State private var attempt = 0
    @State private var copied = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect Spotify")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
            step("1. Open Spotify\u{2019}s developer site, sign in and choose Create app. Any name works; tick Web API.")
            Button("Open Developer Site") {
                NSWorkspace.shared.open(URL(string: "https://developer.spotify.com/dashboard")!)
            }
            step("2. Under Redirect URIs, add exactly this address, then save:")
            HStack(spacing: 10) {
                Text(SpotifyAPI.redirect)
                    .font(.system(size: 13, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize()
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(SpotifyAPI.redirect, forType: .string)
                    copied = true
                }
            }
            step("3. Copy the app\u{2019}s Client ID (not the secret) and paste it here:")
            TextField("Client ID", text: $clientID)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
            // Always takes its space, so the window never has to resize around a message.
            Text(problem ?? (busy ? "Finish signing in in your browser, and let it open Halo when it asks."
                                  : connected ? "Connected! Open Halo and type Spotify. Your sign-in is kept in this Mac\u{2019}s Keychain."
                                       : "Your sign-in will be kept in this Mac\u{2019}s Keychain."))
                .font(.system(size: 13))
                .foregroundStyle(problem == nil ? Color.secondary : Color.red)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
            HStack(spacing: 10) {
                Spacer()
                if connected {
                    Button("Disconnect") {
                        player.api.disconnect()
                        player.connectionChanged()
                        connected = false
                    }
                }
                Button(busy ? "Open Sign-In Again" : "Connect", action: connect)
                    .keyboardShortcut(.defaultAction)
                    .disabled(clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .controlSize(.large)
        .padding(24)
        .padding(.top, 12)
        .frame(width: 460)
        .onAppear { connected = player.api.isConnected }
    }

    private func step(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func connect() {
        busy = true
        problem = nil
        attempt += 1
        let mine = attempt
        Task {
            defer { if mine == attempt { busy = false } }
            do {
                let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard try await player.api.connect(clientID: id) else { return }
                connected = true
                player.connectionChanged()
                NSApp.activate() // back from the browser, so you see it worked
                window.makeKeyAndOrderFront(nil)
            } catch SpotifyError.offline {
                problem = "Couldn\u{2019}t reach Spotify. Check your internet connection."
            } catch {
                problem = "Spotify didn\u{2019}t accept that. Check the Client ID and the redirect address, then try again."
            }
        }
    }
}
