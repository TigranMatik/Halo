import AppKit
import CoreLocation
import WeatherKit

/// What Halo shows under the bar instead of apps when it can answer the question itself.
enum Answer: Equatable {
    case math(expression: String, main: String, alt: String?, copy: String?, problem: String?)
    case conversion(UnitConverter.Result)
    case weather(WeatherReport)
    case time(TimeReport)
    case spending
    case problem(title: String, detail: String)

    static func == (a: Answer, b: Answer) -> Bool { a.id == b.id }

    var id: String {
        switch self {
        case .math(let e, let m, _, _, let p): return "math|\(e)|\(m)|\(p ?? "")"
        case .conversion(let r): return "conv|\(r.from)|\(r.to)"
        case .weather(let w): return "weather|\(w.place)|\(w.fetched.timeIntervalSince1970)"
        case .time(let t): return "time|\(t.place)"
        case .spending: return "spending"
        case .problem(let t, let d): return "problem|\(t)|\(d)"
        }
    }

    /// Which kind of card: the card stays put (and updates in place) while you keep typing the same kind.
    var kind: String { String(id.prefix { $0 != "|" }) }

    /// Text copied with Return / ⌘C, if any.
    var copyText: String? {
        switch self {
        case .math(_, _, _, let copy, _): return copy
        case .conversion(let r): return r.plain
        default: return nil
        }
    }
}

/// Questions that need the internet or your location: they get the loading border while Halo works.
enum Intent: Equatable {
    case weather(place: String?)
    case time(place: String)

    static func detect(_ raw: String) -> Intent? {
        let q = raw.lowercased()
            .replacingOccurrences(of: "?", with: "")
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let words = q.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return nil }

        if words.contains(where: { $0 == "weather" || $0 == "forecast" }) {
            let filler: Set<String> = ["what's", "whats", "what", "is", "the", "weather", "forecast", "in",
                                       "for", "at", "like", "today", "now", "right", "current", "how's", "hows",
                                       "how", "it", "outside", "tonight", "this", "week", "me", "show", "my"]
            let place = words.filter { !filler.contains($0) }.joined(separator: " ")
            return .weather(place: place.isEmpty ? nil : place)
        }

        // "time in tokyo", "what time is it in london", "tokyo time"
        if let r = q.range(of: #"(^|\s)time (is it )?in (.+)$"#, options: .regularExpression) {
            let tail = q[r]
            if let inRange = tail.range(of: " in ", options: .backwards) ?? tail.range(of: "in ") {
                let place = tail[inRange.upperBound...].trimmingCharacters(in: .whitespaces)
                if !place.isEmpty { return .time(place: place) }
            }
        }
        if words.count >= 2, words.last == "time", !["what", "the", "what's", "whats", "current"].contains(words[0]) {
            return .time(place: words.dropLast().joined(separator: " "))
        }
        return nil
    }
}

// MARK: - Weather

struct WeatherReport {
    struct Hour {
        let date: Date
        let symbol: String
        let temperature: Measurement<UnitTemperature>
    }

    let place: String
    let symbol: String
    let condition: String
    let temperature: Measurement<UnitTemperature>
    let feelsLike: Measurement<UnitTemperature>
    let high: Measurement<UnitTemperature>?
    let low: Measurement<UnitTemperature>?
    let hours: [Hour]
    let timeZone: TimeZone
    let attributionMark: URL?
    let attributionLink: URL?
    let fetched: Date
}

struct TimeReport {
    let place: String
    let timeZone: TimeZone
}

enum AnswerError: Error {
    case locationDenied, locationUnavailable, placeNotFound(String)
}

@MainActor
enum AnswerService {
    private static var weatherCache: (key: String, report: WeatherReport)?

    static func resolve(_ intent: Intent) async -> Answer {
        do {
            switch intent {
            case .weather(let place):
                return .weather(try await weather(place))
            case .time(let place):
                let (name, location) = try await geocode(place)
                let zone = location.timeZone ?? .current
                return .time(TimeReport(place: name, timeZone: zone))
            }
        } catch AnswerError.locationDenied {
            return .problem(title: "Halo can\u{2019}t see your location",
                            detail: "Turn on Location Services for Halo in System Settings \u{203A} Privacy & Security, or type a place, like \u{201C}weather in Paris\u{201D}.")
        } catch AnswerError.locationUnavailable {
            return .problem(title: "Couldn\u{2019}t find your location",
                            detail: "Try again in a moment, or type a place, like \u{201C}weather in Paris\u{201D}.")
        } catch AnswerError.placeNotFound(let p) {
            return .problem(title: "Couldn\u{2019}t find \u{201C}\(p)\u{201D}", detail: "Check the spelling or try a nearby city.")
        } catch {
            let text = String(describing: error).lowercased()
            if text.contains("auth") || text.contains("jwt") || text.contains("entitle") || text.contains("401") {
                return .problem(title: "Weather isn\u{2019}t switched on yet",
                                detail: "WeatherKit needs to be enabled for Halo in your Apple Developer account (App ID \u{203A} App Services \u{203A} WeatherKit). It can take about 30 minutes to start working.")
            }
            return .problem(title: "Couldn\u{2019}t get that right now", detail: "Check your internet connection and try again.")
        }
    }

    private static func weather(_ place: String?) async throws -> WeatherReport {
        let key = place ?? "here"
        if let c = weatherCache, c.key == key, Date.now.timeIntervalSince(c.report.fetched) < 600 { return c.report }

        let name: String
        let location: CLLocation
        var zone = TimeZone.current
        if let place {
            let (n, placemark) = try await geocode(place)
            guard let loc = placemark.location else { throw AnswerError.placeNotFound(place) }
            name = n; location = loc
            zone = placemark.timeZone ?? .current
        } else {
            location = try await Locator.shared.current()
            name = (try? await placeName(for: location)) ?? "Your location"
        }

        let service = WeatherService.shared
        let (current, daily, hourly) = try await service.weather(for: location, including: .current, .daily, .hourly)
        let attribution = try? await service.attribution
        let today = daily.forecast.first
        let upcoming = hourly.forecast.filter { $0.date > Date.now.addingTimeInterval(-1800) }.prefix(6)

        let report = WeatherReport(
            place: name,
            symbol: current.symbolName,
            condition: current.condition.description,
            temperature: current.temperature,
            feelsLike: current.apparentTemperature,
            high: today?.highTemperature,
            low: today?.lowTemperature,
            hours: upcoming.map { .init(date: $0.date, symbol: $0.symbolName, temperature: $0.temperature) },
            timeZone: zone,
            attributionMark: attribution?.combinedMarkDarkURL,
            attributionLink: attribution?.legalPageURL,
            fetched: .now)
        weatherCache = (key, report)
        return report
    }

    private static func placeName(for location: CLLocation) async throws -> String {
        let marks = try await CLGeocoder().reverseGeocodeLocation(location)
        guard let m = marks.first else { return "Your location" }
        return m.locality ?? m.subAdministrativeArea ?? m.administrativeArea ?? m.name ?? "Your location"
    }

    private static func geocode(_ place: String) async throws -> (String, CLPlacemark) {
        let marks = (try? await CLGeocoder().geocodeAddressString(place)) ?? []
        guard let m = marks.first else { throw AnswerError.placeNotFound(place) }
        let city = m.locality ?? m.name ?? place.capitalized
        let region = m.country ?? m.administrativeArea
        let name = [city, region].compactMap { $0 }.filter { !$0.isEmpty }
        return (Array(NSOrderedSet(array: name)).compactMap { $0 as? String }.joined(separator: ", "), m)
    }
}

/// One-shot "where am I" for the weather. Asks permission the first time.
@MainActor
final class Locator: NSObject, CLLocationManagerDelegate {
    static let shared = Locator()
    private let manager = CLLocationManager()
    private var waiting: [CheckedContinuation<CLLocation, Error>] = []
    /// While macOS shows the permission prompt, Halo stays open behind it.
    var onAsking: ((Bool) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    /// Ask for permission up front (used once at launch) so the weather never has to ask later.
    func requestPermission() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    func current() async throws -> CLLocation {
        if let loc = manager.location, -loc.timestamp.timeIntervalSinceNow < 900 { return loc }
        return try await withCheckedThrowingContinuation { c in
            waiting.append(c)
            guard waiting.count == 1 else { return }
            switch manager.authorizationStatus {
            case .notDetermined:
                onAsking?(true)
                manager.requestWhenInUseAuthorization()
            case .denied, .restricted:
                finish(.failure(AnswerError.locationDenied))
            default:
                manager.requestLocation()
            }
        }
    }

    private func finish(_ result: Result<CLLocation, Error>) {
        let all = waiting
        waiting = []
        all.forEach { $0.resume(with: result) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated {
            guard !waiting.isEmpty, status != .notDetermined else { return }
            onAsking?(false)
            if status == .denied || status == .restricted {
                finish(.failure(AnswerError.locationDenied))
            } else {
                self.manager.requestLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let loc = locations.last
        MainActor.assumeIsolated {
            if let loc { finish(.success(loc)) } else { finish(.failure(AnswerError.locationUnavailable)) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let denied = (error as? CLError)?.code == .denied
        MainActor.assumeIsolated {
            finish(.failure(denied ? AnswerError.locationDenied : AnswerError.locationUnavailable))
        }
    }
}
