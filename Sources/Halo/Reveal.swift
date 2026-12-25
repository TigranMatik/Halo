import SwiftUI

// MARK: - Word-by-word fade

/// Tags a word with the moment it should start fading in.
struct WordReveal: TextAttribute {
    let start: Double
}

/// Draws each tagged word fading up from a soft blur with a tiny rise, so streamed text appears
/// word by word instead of in chunks.
struct RevealRenderer: TextRenderer {
    static let duration: Double = 0.42
    var now: Double

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        for line in layout {
            for run in line {
                guard let reveal = run[WordReveal.self] else { ctx.draw(run); continue }
                let p = min(max((now - reveal.start) / Self.duration, 0), 1)
                if p >= 1 { ctx.draw(run); continue }
                if p <= 0 { continue }
                let eased = 1 - pow(1 - p, 3)
                var c = ctx
                c.opacity = eased
                c.addFilter(.blur(radius: (1 - eased) * 2.5))
                c.translateBy(x: 0, y: (1 - eased) * 2)
                c.draw(run)
            }
        }
    }
}

/// Builds Text from inline Markdown, each word tagged with when it arrived.
/// `rawOffset` is where `source` starts inside the full streamed string `times` describes.
enum RevealText {
    static func make(_ source: String, rawOffset: Int, times: [Double]) -> Text {
        let attributed = (try? AttributedString(
            markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(source)
        var result = Text(verbatim: "")
        var cursor = source.startIndex
        let fallback = times.last ?? 0

        for run in attributed.runs {
            let runText = String(attributed[run.range].characters)
            for token in tokens(runText) {
                let word = token.trimmingCharacters(in: .whitespacesAndNewlines)
                var offset = rawOffset + source.distance(from: source.startIndex, to: cursor)
                if !word.isEmpty, let r = source.range(of: word, range: cursor..<source.endIndex) {
                    offset = rawOffset + source.distance(from: source.startIndex, to: r.lowerBound)
                    cursor = r.upperBound
                }
                var piece = AttributedString(token)
                piece.mergeAttributes(run.attributes)
                let start = offset < times.count ? times[offset] : fallback
                result = result + Text(piece).customAttribute(WordReveal(start: start))
            }
        }
        return result
    }

    /// Splits into words, each keeping the spaces after it.
    private static func tokens(_ s: String) -> [String] {
        var out: [String] = []
        var current = ""
        var inSpace = false
        for ch in s {
            if ch.isWhitespace {
                inSpace = true
                current.append(ch)
            } else {
                if inSpace && !current.isEmpty { out.append(current); current = "" }
                inSpace = false
                current.append(ch)
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}

/// Runs a clock only while some text is still fading in, then stops redrawing.
struct RevealClock<Content: View>: View {
    let until: Double
    @ViewBuilder let content: (Double, Bool) -> Content   // (now, settled)
    @State private var settled = true

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: settled)) { tl in
            let now = tl.date.timeIntervalSinceReferenceDate
            content(now, settled && now >= until)
        }
        .task(id: until) {
            let wait = until - Date.timeIntervalSinceReferenceDate
            guard wait > 0 else { settled = true; return }
            settled = false
            try? await Task.sleep(for: .milliseconds(Int(wait * 1000) + 30))
            if !Task.isCancelled { settled = true }
        }
    }
}

// MARK: - Shimmering status

/// "Thinking", "Writing"… with a soft highlight sweeping across while Claude works.
struct ShimmerText: View {
    let text: String
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var label: Text {
        Text(text).font(.system(size: 13, weight: .semibold, design: .rounded))
    }

    var body: some View {
        if active && !reduceMotion {
            TimelineView(.animation) { tl in
                let phase = (tl.date.timeIntervalSinceReferenceDate * 0.7).truncatingRemainder(dividingBy: 1)
                let x = -0.6 + phase * 2.2
                label
                    .foregroundStyle(Color.white.opacity(0.4))
                    .overlay {
                        label
                            .foregroundStyle(Color.white.opacity(0.95))
                            .mask {
                                LinearGradient(stops: [.init(color: .clear, location: 0),
                                                       .init(color: .black, location: 0.5),
                                                       .init(color: .clear, location: 1)],
                                               startPoint: UnitPoint(x: x - 0.35, y: 0.5),
                                               endPoint: UnitPoint(x: x + 0.35, y: 0.5))
                            }
                    }
            }
        } else {
            label.foregroundStyle(Color.white.opacity(active ? 0.7 : 0.6))
        }
    }
}

// MARK: - Markdown

/// Claude's reply: paragraphs, bullet and numbered lists, and code blocks, with inline
/// bold/italic/code/links. While streaming, each word fades in; once settled it's plain,
/// selectable text.
struct MarkdownView: View {
    let text: String
    var times: [Double] = []
    var revealUntil: Double = 0

    private struct Segment { let text: String; let offset: Int }
    private enum Block {
        case paragraph([Segment])
        case bullet(Segment, marker: String)
        case code(String)
    }

    var body: some View {
        RevealClock(until: revealUntil) { now, settled in
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    view(for: block, now: now, settled: settled)
                }
            }
        }
    }

    @ViewBuilder
    private func view(for block: Block, now: Double, settled: Bool) -> some View {
        switch block {
        case .paragraph(let lines):
            inline(lines, now: now, settled: settled)
        case .bullet(let seg, let marker):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .frame(minWidth: 12, alignment: .leading)
                inline([seg], now: now, settled: settled)
            }
        case .code(let s):
            Text(s)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.88))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.07)))
        }
    }

    private func inline(_ lines: [Segment], now: Double, settled: Bool) -> some View {
        var text = Text(verbatim: "")
        for (i, line) in lines.enumerated() {
            if i > 0 { text = text + Text(verbatim: "\n") }
            text = text + RevealText.make(line.text, rawOffset: line.offset, times: times)
        }
        return Group {
            if settled {
                text.textSelection(.enabled)
            } else {
                text.textRenderer(RevealRenderer(now: now))
            }
        }
        .font(.system(size: 15, weight: .regular, design: .rounded))
        .foregroundStyle(Color.white.opacity(0.9))
        .tint(Color.white)
        .lineSpacing(3)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var blocks: [Block] {
        var out: [Block] = []
        var paragraph: [Segment] = []
        var code: [String]?
        var offset = 0

        func flush() {
            if !paragraph.isEmpty { out.append(.paragraph(paragraph)); paragraph = [] }
        }

        for raw in text.components(separatedBy: "\n") {
            defer { offset += raw.count + 1 }
            let lead = raw.prefix { $0 == " " || $0 == "\t" }.count
            let line = String(raw.dropFirst(lead)).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil }
                else { flush(); code = [] }
                continue
            }
            if code != nil { code?.append(raw); continue }
            if line.isEmpty { flush(); continue }
            // Headings are shown as bold lines (the prompt asks for none, but just in case).
            if let r = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flush()
                let body = String(line[r.upperBound...])
                out.append(.paragraph([Segment(text: "**\(body)**", offset: offset + lead + line.distance(from: line.startIndex, to: r.upperBound))]))
                continue
            }
            if let r = line.range(of: #"^[-*•]\s+"#, options: .regularExpression) {
                flush()
                out.append(.bullet(Segment(text: String(line[r.upperBound...]),
                                           offset: offset + lead + line.distance(from: line.startIndex, to: r.upperBound)),
                                   marker: "\u{2022}"))
                continue
            }
            if let r = line.range(of: #"^\d+[.)]\s+"#, options: .regularExpression) {
                flush()
                let marker = line[..<r.upperBound].trimmingCharacters(in: .whitespaces)
                out.append(.bullet(Segment(text: String(line[r.upperBound...]),
                                           offset: offset + lead + line.distance(from: line.startIndex, to: r.upperBound)),
                                   marker: marker))
                continue
            }
            paragraph.append(Segment(text: line, offset: offset + lead))
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) } // still streaming
        flush()
        return out
    }
}
