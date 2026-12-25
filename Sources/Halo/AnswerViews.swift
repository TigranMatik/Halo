import SwiftUI

// MARK: - Loading border

/// The "working on it" border: a soft beam of light that runs around the edge of the bar, with a
/// faint resting outline (like the reference button). Its colour drifts slowly while it spins.
struct BorderBeam<S: InsettableShape>: View {
    let shape: S
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let angle = Angle.degrees(reduceMotion ? 300 : (t * 230).truncatingRemainder(dividingBy: 360))
            let tint = Color(hue: (t * 0.07).truncatingRemainder(dividingBy: 1), saturation: 0.45, brightness: 1)
            let beam = AngularGradient(
                stops: [.init(color: .clear, location: 0),
                        .init(color: .clear, location: 0.58),
                        .init(color: tint.opacity(0.9), location: 0.9),
                        .init(color: .white, location: 0.985),
                        .init(color: .clear, location: 1)],
                center: .center, angle: angle)
            ZStack {
                shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                shape.strokeBorder(beam, lineWidth: 7).blur(radius: 7).opacity(0.65) // glow
                shape.strokeBorder(beam, lineWidth: 1.5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityLabel("Loading")
    }
}

// MARK: - Answer card

/// Halo's own answer, shown under the bar in the same glass as the suggestions.
struct AnswerCard: View {
    let answer: Answer

    var body: some View {
        Group {
            switch answer {
            case .math(let expression, let main, let alt, _, let problem):
                if let problem {
                    BigAnswer(caption: expression, value: problem, detail: nil, hint: nil, small: true)
                } else {
                    BigAnswer(caption: expression + " =", value: main, detail: alt.map { "\u{2248} \($0)" },
                              hint: "Press Return to copy")
                }
            case .conversion(let r):
                BigAnswer(caption: r.from + " =", value: r.to, detail: nil, hint: "Press Return to copy")
            case .weather(let w):
                WeatherCard(report: w)
            case .time(let t):
                TimeCard(report: t)
            case .spending:
                SpendingCard()
            case .problem(let title, let detail):
                ProblemCard(title: title, detail: detail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BigAnswer: View {
    let caption: String
    let value: String
    let detail: String?
    let hint: String?
    var small = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(caption)
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
            Text(value)
                .font(.system(size: small ? 22 : 34, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .contentTransition(.numericText())
            if let detail {
                Text(detail)
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let hint {
                Text(hint)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }
}

private struct WeatherCard: View {
    let report: WeatherReport

    private func temp(_ m: Measurement<UnitTemperature>) -> String {
        m.formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    private func hourLabel(_ date: Date, first: Bool) -> String {
        if first { return "Now" }
        let f = DateFormatter()
        f.timeZone = report.timeZone
        f.setLocalizedDateFormatFromTemplate("j")
        return f.string(from: date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: report.symbol)
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: 38))
                    .frame(width: 48)
                Text(temp(report.temperature))
                    .font(.system(size: 42, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white)
                    .fixedSize()
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(report.place)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(report.condition)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.65))
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                    if let high = report.high, let low = report.low {
                        Text("H:\(temp(high))  L:\(temp(low))")
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.65))
                    }
                }
            }

            if !report.hours.isEmpty {
                Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
                HStack(spacing: 0) {
                    ForEach(Array(report.hours.enumerated()), id: \.offset) { i, hour in
                        VStack(spacing: 6) {
                            Text(hourLabel(hour.date, first: i == 0))
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .foregroundStyle(Color.white.opacity(0.6))
                            Image(systemName: hour.symbol)
                                .symbolRenderingMode(.multicolor)
                                .font(.system(size: 17))
                                .frame(height: 22)
                            Text(temp(hour.temperature))
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color.white.opacity(0.92))
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }

            // Apple requires its Weather mark and a link to the data sources wherever WeatherKit data appears.
            HStack(spacing: 8) {
                if let mark = report.attributionMark {
                    AsyncImage(url: mark) { image in
                        image.resizable().scaledToFit()
                    } placeholder: {
                        Text("\u{F8FF} Weather")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.6))
                    }
                    .frame(height: 12)
                }
                Spacer(minLength: 0)
                if let link = report.attributionLink {
                    Link("Data sources", destination: link)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.5))
                }
            }
        }
        .padding(18)
    }
}

private struct TimeCard: View {
    let report: TimeReport

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            let now = timeline.date
            VStack(alignment: .leading, spacing: 4) {
                Text(report.place)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
                Text(time(now))
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white)
                Text(relative(now))
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
    }

    private func time(_ now: Date) -> String {
        let f = DateFormatter()
        f.timeZone = report.timeZone
        f.timeStyle = .short
        return f.string(from: now)
    }

    private func relative(_ now: Date) -> String {
        var there = Calendar.current
        there.timeZone = report.timeZone
        let here = Calendar.current
        let dayThere = there.dateComponents([.year, .month, .day], from: now)
        let dayHere = here.dateComponents([.year, .month, .day], from: now)
        let day: String
        if dayThere == dayHere { day = "Today" }
        else if let a = there.date(from: dayThere), let b = here.date(from: dayHere) {
            day = a > b ? "Tomorrow" : "Yesterday"
        } else { day = "Today" }

        let diff = report.timeZone.secondsFromGMT(for: now) - TimeZone.current.secondsFromGMT(for: now)
        guard diff != 0 else { return "\(day) \u{00B7} Same time as you" }
        let hours = Double(abs(diff)) / 3600
        let amount = hours == hours.rounded() ? "\(Int(hours))" : String(format: "%.1f", hours)
        let unit = hours == 1 ? "hour" : "hours"
        return "\(day) \u{00B7} \(amount) \(unit) \(diff > 0 ? "ahead" : "behind")"
    }
}

private struct ProblemCard: View {
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.6))
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
    }
}
