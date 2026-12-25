import AppKit

struct AppItem: Identifiable, Hashable, Sendable {
    let id: String      // bundle id (falls back to path)
    let name: String
    let url: URL
    let lower: String   // folded name for matching
    let words: [String]
    let initials: String
    /// Last opened, according to macOS.
    var lastUsed: Date? = nil
    /// Mac utilities and apps you've stopped using: listed at the very end of the Apps panel.
    var isService = false
}

/// Finds installed apps and matches them against what you type.
@MainActor
final class AppIndex {
    private(set) var items: [AppItem] = []
    private var icons: [String: NSImage] = [:]

    func refresh(then done: @escaping () -> Void) {
        Task.detached(priority: .userInitiated) {
            let found = AppIndex.scan()
            await MainActor.run {
                self.items = found
                done()
                // Load every icon now so lists scroll smoothly later.
                DispatchQueue.main.async { found.forEach { _ = self.icon(for: $0) } }
            }
        }
    }

    func icon(for app: AppItem) -> NSImage {
        if let cached = icons[app.id] { return cached }
        let image = NSWorkspace.shared.icon(forFile: app.url.path)
        icons[app.id] = image
        return image
    }

    func search(_ text: String, usage: Usage, limit: Int = 5) -> [AppItem] {
        let q = AppIndex.fold(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !q.isEmpty else { return [] }
        return items
            .compactMap { app in AppIndex.score(app, q).map { (app, $0 + usage.boost(app.id)) } }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    private static func score(_ app: AppItem, _ q: String) -> Double? {
        let n = app.lower
        if n == q { return 1000 }
        if n.hasPrefix(q) { return 900 - Double(n.count) }
        if app.words.contains(where: { $0.hasPrefix(q) }) { return 700 - Double(n.count) }
        if q.count >= 2, app.initials.hasPrefix(q) { return 600 }
        if n.contains(q) { return 400 }
        if isSubsequence(q, of: n) { return 150 }
        return nil
    }

    private static func isSubsequence(_ q: String, of s: String) -> Bool {
        var it = s.makeIterator()
        return q.allSatisfy { c in
            while let x = it.next() { if x == c { return true } }
            return false
        }
    }

    nonisolated static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    nonisolated private static func date(_ key: CFString, _ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, key) as? Date
    }

    /// Not opened for this long counts as an old app. Opening it again brings it back.
    nonisolated private static let oldAfter: TimeInterval = 90 * 24 * 3600

    nonisolated private static func isService(_ url: URL) -> Bool {
        let path = url.path
        if path.contains("/Utilities/") || path.hasPrefix("/System/Library/CoreServices/Applications/") { return true }
        // These two only trigger macOS screens; they aren't really apps.
        if ["/System/Applications/Apps.app", "/System/Applications/Mission Control.app"].contains(path) { return true }
        if path.hasSuffix("/Finder.app") { return false }
        // Never opened: judge by when it was installed, so new apps don't start out as old ones.
        guard let used = date(kMDItemLastUsedDate, url) ?? date(kMDItemDateAdded, url) else {
            return path.hasPrefix("/System/") // came with the Mac and never opened
        }
        return Date.now.timeIntervalSince(used) > oldAfter
    }

    nonisolated private static func scan() -> [AppItem] {
        let fm = FileManager.default
        let own = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        var out: [AppItem] = []

        func add(_ url: URL) {
            let id = Bundle(url: url)?.bundleIdentifier ?? url.path
            guard id != own, seen.insert(id).inserted else { return }
            var name = fm.displayName(atPath: url.path)
            if name.hasSuffix(".app") { name.removeLast(4) }
            let lower = fold(name)
            let words = lower.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            out.append(AppItem(id: id, name: name, url: url, lower: lower, words: words,
                               initials: String(words.compactMap(\.first)),
                               lastUsed: date(kMDItemLastUsedDate, url), isService: isService(url)))
        }

        add(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
        let roots = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications",
                     "/System/Library/CoreServices/Applications",
                     "/System/Cryptexes/App/System/Applications"] // Safari lives here since macOS 13
        for root in roots {
            guard let e = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil,
                                        options: [.skipsPackageDescendants, .skipsHiddenFiles]) else { continue }
            for case let url as URL in e {
                if e.level > 3 { e.skipDescendants(); continue }
                if url.pathExtension == "app" { add(url) }
            }
        }
        return out
    }
}

/// Learns which apps you use at which hours, on this Mac only, to suggest them at the right time.
@MainActor
final class Usage {
    private var hours: [String: [Int]]
    private var lastCounted: [String: Date] = [:]
    private let defaults = UserDefaults.standard
    private var lastOpened: [String: Date] // last time you switched to each app

    init() {
        hours = defaults.dictionary(forKey: "usageByHour") as? [String: [Int]] ?? [:]
        lastOpened = defaults.dictionary(forKey: "lastOpened") as? [String: Date] ?? [:]
    }

    /// Counts every app you switch to (at most once per 10 minutes per app).
    func startObserving() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.activationPolicy == .regular, let id = app.bundleIdentifier else { return }
            MainActor.assumeIsolated { self?.record(id) }
        }
    }

    func record(_ id: String, force: Bool = false) {
        lastOpened[id] = .now
        defaults.set(lastOpened, forKey: "lastOpened")
        if !force, let last = lastCounted[id], Date.now.timeIntervalSince(last) < 600 { return }
        lastCounted[id] = .now
        var slots = hours[id] ?? Array(repeating: 0, count: 24)
        slots[Calendar.current.component(.hour, from: .now)] += 1
        hours[id] = slots
        defaults.set(hours, forKey: "usageByHour")
    }

    /// Small ranking nudge for apps you use a lot.
    func boost(_ id: String) -> Double {
        let total = hours[id]?.reduce(0, +) ?? 0
        return min(80, log1p(Double(total)) * 18)
    }

    /// Top strip of the Apps panel: what you opened most recently, mixed with what you usually use
    /// around this hour.
    func recents(from items: [AppItem], limit: Int) -> [AppItem] {
        let now = Date.now, hour = Calendar.current.component(.hour, from: now)
        func score(_ app: AppItem) -> Double {
            var total = 0.0
            if let last = [lastOpened[app.id], app.lastUsed].compactMap({ $0 }).max() {
                total += 3 * exp(-max(0, now.timeIntervalSince(last)) / (6 * 3600)) // fades over the day
            }
            if let slots = hours[app.id] {
                let nearby = Double(slots[hour]) + 0.5 * Double(slots[(hour + 1) % 24] + slots[(hour + 23) % 24])
                total += min(2, log1p(nearby) * 0.6)
            }
            return total
        }
        return items.filter { !$0.isService }.map { ($0, score($0)) }.filter { $0.1 > 0.05 }
            .sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// Apps you usually use around this hour; topped up with apps that are open right now.
    func suggestions(from items: [AppItem]) -> [AppItem] {
        let now = Calendar.current.component(.hour, from: .now)
        let weights: [Double] = [1, 0.6, 0.25]
        func score(_ id: String) -> Double {
            guard let slots = hours[id] else { return 0 }
            return slots.enumerated().reduce(0) { sum, e in
                let d = min(abs(e.offset - now), 24 - abs(e.offset - now))
                return sum + Double(e.element) * (d < weights.count ? weights[d] : 0.03)
            }
        }
        var picks = items.map { ($0, score($0.id)) }.filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }.prefix(5).map(\.0)
        if picks.count < 5 {
            let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for running in NSWorkspace.shared.runningApplications where running.activationPolicy == .regular {
                guard picks.count < 5, let id = running.bundleIdentifier, let app = byID[id],
                      !picks.contains(app) else { continue }
                picks.append(app)
            }
        }
        return picks
    }
}
