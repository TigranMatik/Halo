import SwiftUI

/// Reminds you before the Claude API key expires, if its date is known: a week before, 3 days before,
/// the day before, and on the day. Each reminder can be dismissed; the next one still appears.
enum KeyReminder {
    enum Stage: String {
        case week, threeDays, oneDay, due
    }

    private static let dismissedKey = "keyReminderDismissed"

    /// When the key expires (no reminders unless a date was saved).
    static var expiry: Date {
        get {
            UserDefaults.standard.object(forKey: "apiKeyExpiry") as? Date ?? .distantFuture
        }
        set { UserDefaults.standard.set(newValue, forKey: "apiKeyExpiry") }
    }

    /// Whole days from today until the expiry date (0 = today, negative = already expired).
    static func daysLeft(now: Date = .now) -> Int {
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: expiry)).day ?? .max
    }

    static func stage(now: Date = .now) -> Stage? {
        let d = daysLeft(now: now)
        switch d {
        case ...0: return .due
        case 1: return .oneDay
        case 2...3: return .threeDays
        case 4...7: return .week
        default: return nil
        }
    }

    /// The reminder to show right now, unless you dismissed this stage already.
    static func current(now: Date = .now) -> Stage? {
        guard let s = stage(now: now), UserDefaults.standard.string(forKey: dismissedKey) != s.rawValue else { return nil }
        return s
    }

    static func dismiss(_ stage: Stage) {
        UserDefaults.standard.set(stage.rawValue, forKey: dismissedKey)
    }

    static func title(now: Date = .now) -> String {
        let d = daysLeft(now: now)
        switch d {
        case ..<0: return "Your Claude API key has expired"
        case 0: return "Your Claude API key expires today"
        case 1: return "Your Claude API key expires tomorrow"
        default: return "Your Claude API key expires in \(d) days"
        }
    }

    static var dateText: String {
        expiry.formatted(.dateTime.month(.wide).day().year())
    }
}

/// Small glass notice under the bar with an Update button and a close button.
struct KeyReminderBanner: View {
    let stage: KeyReminder.Stage
    let update: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: stage == .due ? "key.slash" : "key")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.75))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.white.opacity(stage == .due || stage == .oneDay ? 0.16 : 0.1)))
            VStack(alignment: .leading, spacing: 3) {
                Text(KeyReminder.title())
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(KeyReminder.dateText) \u{00B7} Add a new key so Ask Claude keeps working.")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: update) {
                    Text("Update Key")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 28)
                        .background(Capsule().fill(Color.white.opacity(0.16)))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
                .padding(.top, 5)
            }
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .help("Dismiss")
            .accessibilityLabel("Dismiss reminder")
        }
        .padding(14)
    }
}
