import SwiftUI

// MARK: - Mark

/// Claude's starburst mark, drawn as a single flat colour (white here, no orange).
struct ClaudeMark: View {
    var color: Color = .white

    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let r = min(size.width, size.height) / 2
            // Uneven rays, like the hand-drawn mark.
            let lengths: [CGFloat] = [1.0, 0.82, 0.94, 0.78, 1.0, 0.86, 0.96, 0.8, 0.98, 0.84, 0.92, 0.79]
            let width = r * 0.2
            for (i, len) in lengths.enumerated() {
                let angle = CGFloat(i) / CGFloat(lengths.count) * 2 * .pi + 0.13
                var ray = Path(roundedRect: CGRect(x: -width / 2, y: -r * len, width: width, height: r * len),
                               cornerRadius: width / 2)
                ray = ray.applying(CGAffineTransform(rotationAngle: angle))
                    .applying(CGAffineTransform(translationX: c.x, y: c.y))
                ctx.fill(ray, with: .color(color))
            }
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - r * 0.24, y: c.y - r * 0.24, width: r * 0.48, height: r * 0.48)),
                     with: .color(color))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - "Ask Claude" row in the suggestions

struct AskClaudeRow: View {
    let question: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ClaudeMark()
                    .frame(width: 18, height: 18)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.white.opacity(0.1)))
                (Text("Ask Claude  ").foregroundStyle(Color.white.opacity(0.92))
                    + Text("\u{201C}\(question)\u{201D}").foregroundStyle(Color.white.opacity(0.5)))
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minHeight: 40)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white.opacity(selected ? 0.16 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Ask Claude: \(question)")
    }
}

// MARK: - Conversation card

/// The whole conversation under the bar. It first stretches open to its full height, then the
/// reply appears inside it, so nothing resizes while text streams in. Each new question scrolls up
/// to the top and its reply fills the space below, like a chat app.
struct ClaudeThread: View {
    @ObservedObject var model: HaloModel
    @State private var stretched = false
    @State private var lastTurnHeight: CGFloat = 0
    static let height: CGFloat = 430
    private static let headerHeight: CGFloat = 46
    private var viewport: CGFloat { ClaudeThread.height - ClaudeThread.headerHeight }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 18)
                .frame(height: ClaudeThread.headerHeight)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 24) {
                        ForEach(model.chat, id: \.started) { turn in
                            ClaudeTurn(session: turn,
                                       addKey: { model.onNeedKey?() },
                                       retry: { model.retry(turn) },
                                       copy: { model.copy(turn.answer) })
                                .id(turn.started)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                                    if turn === model.chat.last { lastTurnHeight = h }
                                }
                                .transition(.opacity.combined(with: .offset(y: 8)))
                        }
                        // Room below the newest turn so it can sit at the top while its reply grows.
                        Color.clear.frame(height: max(0, viewport - lastTurnHeight - 40))
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
                }
                .scrollIndicators(.never)
                .frame(height: viewport)
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0),
                                           .init(color: .black, location: 0.04),
                                           .init(color: .black, location: 0.95),
                                           .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .opacity(stretched ? 1 : 0)
                .onAppear {
                    if let last = model.chat.last { proxy.scrollTo(last.started, anchor: .top) }
                }
                .onChange(of: model.chat.count) {
                    guard let last = model.chat.last else { return }
                    withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.35)) {
                        proxy.scrollTo(last.started, anchor: .top)
                    }
                }
            }
        }
        .frame(height: stretched ? ClaudeThread.height : 64, alignment: .top)
        .clipped()
        .onAppear {
            withAnimation(.spring(duration: 0.45, bounce: 0.12)) { stretched = true }
        }
        .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.25), value: stretched)
    }

    private var header: some View {
        HStack(spacing: 8) {
            ClaudeMark().frame(width: 14, height: 14)
            Text("Claude")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.8))
            Spacer(minLength: 0)
            Button(action: model.endChat) {
                HStack(spacing: 5) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                    Text("End chat")
                }
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.6))
                .padding(.horizontal, 10)
                .frame(minHeight: 28)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
            .help("End this chat and go back to searching")
        }
    }
}

/// One exchange: your question as a bubble on the right, then Claude's status, thinking and answer.
struct ClaudeTurn: View {
    @ObservedObject var session: ClaudeSession
    let addKey: () -> Void
    let retry: () -> Void
    let copy: () -> Void
    @State private var showThoughts = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            question

            if session.isWorking || session.status == .failed {
                status
            }
            if session.status == .failed {
                failure
            } else {
                if !session.thoughts.isEmpty { thoughts }
                if !session.answer.isEmpty {
                    MarkdownView(text: session.answer, times: session.answerTimes,
                                 revealUntil: session.revealEnd)
                        .transition(.opacity)
                }
                if session.screenBlocked {
                    Text("Allow Screen Recording for Halo in System Settings \u{203A} Privacy & Security so Claude can see your screen.")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if session.status == .done { footer }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.3), value: session.status)
        .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.3), value: session.answer.isEmpty)
        .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.3), value: session.headline)
    }

    /// Your question, set apart like a sent message.
    private var question: some View {
        HStack {
            Spacer(minLength: 48)
            Text(session.question)
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.95))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(0.14)))
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            ShimmerText(text: session.headline, active: session.isWorking)
                .id(session.headline)
                .transition(.opacity.combined(with: .offset(y: 3)))
            if session.onOpus && session.isWorking {
                Text("Opus 5.6")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
    }

    /// While working: Claude's thinking, live. After: folded into "Thought for Ns".
    @ViewBuilder
    private var thoughts: some View {
        if session.answer.isEmpty && session.isWorking {
            // The thought Claude is on now, words fading in; each new thought replaces the last softly.
            let latest = latestThought
            RevealClock(until: session.revealEnd) { now, settled in
                let text = RevealText.make(latest.text, rawOffset: latest.offset, times: session.thoughtTimes)
                Group {
                    if settled { text } else { text.textRenderer(RevealRenderer(now: now)) }
                }
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.5))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(latest.offset)
            .transition(.asymmetric(insertion: .opacity,
                                    removal: .opacity.combined(with: .offset(y: -4))))
            .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.3), value: latest.offset)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.22)) { showThoughts.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(session.thoughtSeconds.map { "Thought for \($0)s" } ?? "Thinking")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .rotationEffect(.degrees(showThoughts ? 90 : 0))
                    }
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showThoughts {
                    Text(session.thoughts.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .transition(.opacity)
                }
            }
        }
    }

    /// The paragraph Claude is thinking about right now, and where it starts in the full text.
    private var latestThought: (text: String, offset: Int) {
        let all = session.thoughts
        var offset = 0
        var best: (String, Int) = ("", 0)
        for part in all.components(separatedBy: "\n\n") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let lead = part.prefix { $0.isWhitespace }.count
                best = (trimmed, offset + lead)
            }
            offset += part.count + 2
        }
        return best
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button {
                copy()
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
            Text(session.onOpus ? "Opus 5.6" : "Sonnet 5.6")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.35))
        }
    }

    private var failure: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(session.failure?.detail ?? "Try again in a moment.")
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            if session.failure == .noKey || session.failure == .badKey {
                CardButton(title: session.failure == .noKey ? "Add API Key" : "Update API Key", action: addKey)
            } else if session.failure != .refused, session.failure != .limit {
                CardButton(title: "Try Again", action: retry)
            }
        }
    }
}

private struct CardButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                .background(Capsule().fill(Color.white.opacity(0.16)))
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

