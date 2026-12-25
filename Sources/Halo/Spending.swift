import SwiftUI

// MARK: - What Claude costs

/// Keeps track of what Halo's questions to Claude cost, and refuses any that could pass the monthly limit.
/// Counts Halo only: other apps using the same API key aren't visible from here.
@MainActor
final class Spending: ObservableObject {
    static let shared = Spending()
    nonisolated static let limit: Double = 50

    struct Day: Codable { var cost = 0.0; var asks = 0 }
    private struct Book: Codable {
        var days: [String: Day] = [:]
        var session = Day()
        /// Likely cost of a request that's still running, so quitting halfway doesn't lose it.
        var pending = 0.0
    }
    @Published private var book = Book()

    private static let file = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Halo/spending.json")

    private init() {
        guard let data = try? Data(contentsOf: Self.file),
              let saved = try? JSONDecoder().decode(Book.self, from: data) else { return }
        book = saved
        if book.pending > 0 { add(book.pending) }
    }

    // MARK: Totals

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private var dayKey: String { Self.dayFormat.string(from: .now) }

    var today: Day { book.days[dayKey] ?? Day() }
    /// The latest conversation with Claude.
    var session: Day { book.session }
    var month: Day {
        let prefix = dayKey.prefix(7)
        return book.days.filter { $0.key.hasPrefix(prefix) }.values
            .reduce(into: Day()) { $0.cost += $1.cost; $0.asks += $1.asks }
    }
    var left: Double { max(0, Self.limit - month.cost) }

    nonisolated static func nextReset() -> String {
        let next = Calendar.current.dateInterval(of: .month, for: .now)?.end ?? .now
        return next.formatted(.dateTime.month(.wide).day())
    }

    // MARK: Counting

    func startSession() { book.session = Day(); save() }

    func countQuestion() {
        book.days[dayKey, default: Day()].asks += 1
        book.session.asks += 1
        save()
    }

    /// The longest reply this request may have so that even its worst case stays inside the limit.
    /// Throws when there isn't room for a useful one.
    func allowance(model: String, body: [String: Any], most: Int) throws -> Int {
        let price = Price.of(model)
        let size = Self.weigh(body)
        // Deliberately high: text rarely needs a token per two bytes.
        let worstInput = (Double(size.bytes) / 2 + Double(size.images) * 5000) * price.write
        let room = (Self.limit - month.cost - book.pending - worstInput) / price.output
        guard room >= 4000 else { throw ClaudeFailure.limit }
        return min(most, Int(room))
    }

    func begin(_ meter: Meter) { book.pending = meter.guess + 4000 * Price.of(meter.model).output; save() }

    func settle(_ meter: Meter) { add(meter.cost) }

    private func add(_ cost: Double) {
        book.pending = 0
        book.days[dayKey, default: Day()].cost += cost
        book.session.cost += cost
        save()
    }

    private func save() {
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(book).write(to: Self.file, options: .atomic)
    }

    /// Bytes of text and number of pictures in a request.
    nonisolated static func weigh(_ value: Any) -> (bytes: Int, images: Int) {
        if let s = value as? String { return (s.utf8.count + 4, 0) }
        if let list = value as? [Any] {
            return list.reduce((2, 0)) { let w = weigh($1); return ($0.0 + w.bytes, $0.1 + w.images) }
        }
        if let map = value as? [String: Any] {
            if map["type"] as? String == "image" { return (0, 1) }
            return map.reduce((2, 0)) { let w = weigh($1.value); return ($0.0 + $1.key.utf8.count + 4 + w.bytes, $0.1 + w.images) }
        }
        return (8, 0)
    }

    /// Words that open the spending card.
    static func matches(_ query: String) -> Bool {
        let q = AppIndex.fold(query).trimmingCharacters(in: CharacterSet(charactersIn: " ?.!"))
        return ["usage", "my usage", "api usage", "claude usage", "halo usage", "spending", "api spending", "api cost",
                "claude cost", "how much have i spent", "how much did i spend"].contains(q)
    }
}

/// Dollars per token, from Anthropic's price list (checked December 21, 2026).
struct Price {
    let input, write, read, output: Double // write and read = saving to and reading from the prompt cache

    private init(_ input: Double, _ write: Double, _ read: Double, _ output: Double) {
        (self.input, self.write, self.read, self.output) = (input / 1e6, write / 1e6, read / 1e6, output / 1e6)
    }

    static func of(_ model: String) -> Price {
        if model.hasPrefix("claude-sonnet-5-") { return Price(2, 2.5, 0.10, 10) }
        if model.hasPrefix("claude-sonnet-5") { return Price(2, 2.5, 0.20, 10) }
        if model.hasPrefix("claude-opus-5-") { return Price(4, 5, 0.20, 20) }
        if model.hasPrefix("claude-opus-") { return Price(5, 6.25, 0.50, 25) }
        return Price(10, 12.5, 1, 50) // a model Halo doesn't know: assume the dearest
    }
}

/// Follows one request and works out its cost from the token counts Claude reports.
struct Meter {
    let model: String
    let guess: Double           // rough cost of what was sent, if Claude never reports it
    private var usage: [String: Any] = [:]
    private var opened: Date?
    private var complete = false
    var letters = 0             // streamed so far, for replies that are cut short
    var rejected = false        // turned away with an error: costs nothing

    init(model: String, body: [String: Any]) {
        self.model = model
        let size = Spending.weigh(body)
        guess = (Double(size.bytes) / 4 + Double(size.images) * 1600) * Price.of(model).write
    }

    mutating func read(_ event: [String: Any]) {
        if event["type"] as? String == "message_start" {
            opened = .now
            usage = (event["message"] as? [String: Any])?["usage"] as? [String: Any] ?? [:]
        } else if let latest = event["usage"] as? [String: Any] { // running totals, not additions
            usage.merge(latest) { old, new in new is NSNull ? old : new }
            complete = true
        }
    }

    var cost: Double {
        if rejected { return 0 }
        guard let opened else { return guess }
        // When a fallback model steps in, every attempt is listed (and charged) separately.
        if let attempts = usage["iterations"] as? [[String: Any]], !attempts.isEmpty {
            return attempts.reduce(0) { $0 + Self.cost($1, Price.of($1["model"] as? String ?? model)) }
        }
        var total = usage
        if !complete { // stopped early: estimate from what arrived and how long Claude was at it
            let seen = max(Double(letters) / 3, Date.now.timeIntervalSince(opened) * 60)
            total["output_tokens"] = max(Self.number(usage["output_tokens"]), seen)
        }
        return Self.cost(total, Price.of(model))
    }

    private static func number(_ value: Any?) -> Double { (value as? NSNumber)?.doubleValue ?? 0 }

    private static func cost(_ u: [String: Any], _ p: Price) -> Double {
        number(u["input_tokens"]) * p.input + number(u["cache_creation_input_tokens"]) * p.write
            + number(u["cache_read_input_tokens"]) * p.read + number(u["output_tokens"]) * p.output
    }
}

// MARK: - The card

/// The card is a glass that fills up as the month's money is spent: full to the brim = limit reached.
struct SpendingCard: View {
    @ObservedObject private var spending = Spending.shared
    @State private var filled = false
    @State private var poured = Date.now
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let month = spending.month
        let level = min(1, month.cost / Spending.limit)
        VStack(alignment: .leading, spacing: 0) {
            Text("Claude this month")
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.65))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(Self.dollars(filled ? month.cost : 0))
                    .font(.system(size: 46, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white)
                    .contentTransition(.numericText(value: filled ? month.cost : 0))
                Text("of \(Self.whole(Spending.limit))")
                    .font(.system(size: 17, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.65))
            }
            .fixedSize()
            Text(note(level))
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 12) {
                stat("Today", spending.today.cost, questions(spending.today.asks))
                stat("This session", spending.session.cost, questions(spending.session.asks))
                stat("Left", spending.left, "until \(Spending.nextReset())")
            }
            .padding(.top, 24)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Only as tall as its text; the panel offers the whole screen height.
        .fixedSize(horizontal: false, vertical: true)
        .background { liquid(level) }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .onAppear {
            poured = .now
            withAnimation(reduceMotion ? nil : .spring(duration: 1.1, bounce: 0.18).delay(0.1)) { filled = true }
        }
        .animation(.smooth(duration: 0.5), value: month.cost)
        .accessibilityElement(children: .combine)
    }

    private func note(_ level: Double) -> String {
        if spending.left < 0.1 { return "Limit reached. Claude is back on \(Spending.nextReset())." }
        if level >= 0.8 { return "Getting close. Claude pauses at \(Self.whole(Spending.limit))." }
        return "Claude pauses at \(Self.whole(Spending.limit)), and it starts over on \(Spending.nextReset())."
    }

    private func questions(_ n: Int) -> String { n == 1 ? "1 question" : "\(n) questions" }

    private func stat(_ name: String, _ value: Double, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.65))
            Text(Self.dollars(value))
                .font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.white)
                .contentTransition(.numericText(value: value))
            Text(detail)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.65))
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Clear like water while there's plenty left; warms to coral for the last fifth.
    private func liquid(_ level: Double) -> some View {
        let color = level >= 0.8 ? Color(red: 0.93, green: 0.42, blue: 0.32) : .white
        let strength = level >= 0.8 ? 0.38 : 0.16
        return TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSince(poured)
            // Sloshes as it's poured, then settles to a slow swell.
            let swell = reduceMotion ? 0 : 2 + 7 * exp(-max(t, 0) * 1.3)
            ZStack {
                Wave(level: filled ? level : 0, swell: swell, phase: t * 1.5 + 1.8).fill(color.opacity(strength * 0.6))
                Wave(level: filled ? level : 0, swell: swell, phase: -t * 2.1).fill(color.opacity(strength))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Small amounts keep an extra digit, so a question that costs half a cent doesn't read as nothing.
    static func dollars(_ value: Double) -> String {
        value > 0 && value < 0.1 ? String(format: "$%.3f", value) : String(format: "$%.2f", value)
    }
    private static func whole(_ value: Double) -> String { String(format: "$%.0f", value) }
}

private struct Wave: Shape {
    var level: Double
    var swell: Double
    var phase: Double

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    func path(in rect: CGRect) -> Path {
        // Always a shallow pool at the bottom, so the glass never looks broken when little is spent.
        let top = rect.maxY - max(rect.height * level, 8)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        for x in stride(from: rect.minX, through: rect.maxX + 6, by: 6) {
            path.addLine(to: CGPoint(x: x, y: top + sin(x / rect.width * 2 * .pi * 1.3 + phase) * swell))
        }
        path.addLine(to: CGPoint(x: rect.maxX + 6, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
