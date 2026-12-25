import AppKit
import Foundation
import ScreenCaptureKit
import Security

// MARK: - API key (Keychain only)

/// The Claude API key lives in the macOS Keychain, never in a file or UserDefaults.
enum KeyStore {
    private static let service = "tiko.halo.anthropic"
    private static let account = "api-key"

    static func load() -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, let key = String(data: data, encoding: .utf8) else { return nil }
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return k.isEmpty ? nil : k
    }

    static func save(_ key: String) {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard !k.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(k.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - What went wrong, in plain words

enum ClaudeFailure: Error, Equatable {
    case noKey, badKey, noCredits, rateLimited, busy, offline, timeout, refused, limit, server(String)

    var title: String {
        switch self {
        case .noKey: return "Add your Claude API key"
        case .badKey: return "Your API key isn\u{2019}t working"
        case .noCredits: return "Out of API credits"
        case .rateLimited: return "Too many requests"
        case .busy: return "Claude is busy right now"
        case .offline: return "You\u{2019}re offline"
        case .timeout: return "Connection failed"
        case .refused: return "Claude can\u{2019}t help with that one"
        case .limit: return "Monthly limit reached"
        case .server: return "Connection failed"
        }
    }

    var detail: String {
        switch self {
        case .noKey: return "Halo asks Claude with your own API key. It\u{2019}s stored in your Mac\u{2019}s Keychain."
        case .badKey: return "It may have expired or been deleted. Paste a new key from the Claude Console."
        case .noCredits: return "Your API credit balance is too low. Add credits in the Claude Console under Billing, then try again."
        case .rateLimited: return "You\u{2019}ve hit your API rate limit. Wait a moment and try again."
        case .busy: return "Anthropic\u{2019}s servers are overloaded. Try again in a moment."
        case .offline: return "Check your internet connection and try again."
        case .timeout: return "Claude didn\u{2019}t respond within a minute, so Halo stopped waiting. Try again, or ask something shorter."
        case .refused: return "Try asking a different way."
        case .limit:
            return "Halo stops before Claude can cost more than $\(Int(Spending.limit)) in a month. Claude is back on \(Spending.nextReset())."
        case .server(let message): return message
        }
    }
}

// MARK: - One question to Claude

/// Live state of a question: what Claude is doing, its thinking summary, and the answer as it streams.
@MainActor
final class ClaudeSession: ObservableObject {
    enum Status: Equatable { case thinking, lookingAtScreen, rampingUp, writing, acting, done, failed }

    let question: String
    let started = Date.now
    @Published var status: Status = .thinking
    @Published var thoughts = ""
    @Published var answer = ""
    /// When each character of `answer` / `thoughts` should start fading in (seconds, reference date).
    /// Words in a burst get small staggered offsets, so text flows in word by word.
    private(set) var answerTimes: [Double] = []
    private(set) var thoughtTimes: [Double] = []
    private var lastAnswerReveal: Double = 0
    private var lastThoughtReveal: Double = 0

    func appendAnswer(_ t: String) {
        Self.stamp(t, into: &answerTimes, last: &lastAnswerReveal)
        answer += t
    }

    func appendThought(_ t: String) {
        Self.stamp(t, into: &thoughtTimes, last: &lastThoughtReveal)
        thoughts += t
    }

    /// Latest moment any text is still fading in.
    var revealEnd: Double { max(lastAnswerReveal, lastThoughtReveal) + RevealRenderer.duration }

    private static func stamp(_ t: String, into times: inout [Double], last: inout Double) {
        let now = Date.timeIntervalSinceReferenceDate
        var cursor = max(now, last)
        // Fall behind by more than ~half a second and the cascade speeds up to catch up.
        let spacing = cursor - now > 0.45 ? 0.012 : 0.032
        var previousWasSpace = times.isEmpty
        for ch in t {
            let isSpace = ch.isWhitespace
            if !isSpace && previousWasSpace { cursor += spacing }
            times.append(cursor)
            previousWasSpace = isSpace
        }
        last = cursor
    }
    @Published var onOpus = false
    /// What Claude is doing on screen ("Clicking", "Typing", "Your turn…").
    @Published private(set) var actionLabel = ""

    func setAction(_ label: String) {
        actionLabel = label
        status = .acting
    }

    /// Esc: stopped by you.
    func markStopped() {
        guard isWorking else { return }
        if answer.isEmpty { appendAnswer("Stopped.") }
        status = .done
    }
    @Published var failure: ClaudeFailure?
    @Published var screenBlocked = false
    @Published var thoughtSeconds: Int?

    init(question: String) {
        self.question = question
        // Let the chat window finish stretching (or scrolling) before any words fade in.
        let start = Date.timeIntervalSinceReferenceDate + 0.35
        lastAnswerReveal = start
        lastThoughtReveal = start
    }

    var isWorking: Bool { status != .done && status != .failed }

    var headline: String {
        switch status {
        case .thinking: return onOpus ? "Thinking harder" : "Thinking"
        case .lookingAtScreen: return "Looking at your screen"
        case .rampingUp: return "Ramping up"
        case .writing: return "Writing"
        case .acting: return actionLabel
        case .done: return onOpus ? "Claude Opus 5.6" : "Claude Sonnet 5.6"
        case .failed: return failure?.title ?? "Connection failed"
        }
    }
}

/// Talks to the Messages API over raw HTTP with streaming (Swift has no official Anthropic SDK).
/// Starts on Claude Sonnet 5.6; Sonnet can hand hard questions to Claude Opus 5.6 with the
/// `ramp_up` tool, and either model can look at the screen with `look_at_screen`.
@MainActor
enum ClaudeClient {
    static let sonnet = "claude-sonnet-5-6"
    static let opus = "claude-opus-5-6"
    /// How long to wait for each reply from Claude (time spent waiting for you doesn't count).
    static let deadline: Double = 60

    /// Kept short on purpose: every word here is paid for on every question.
    static let systemPrompt = """
    You are Claude, answering inside Halo, a Spotlight-style search bar on the user's Mac. Your reply \
    shows in a small panel under the bar.

    - Lead with the answer in plain, simple words. Most replies are 1–4 sentences.
    - Use a short list when the answer is naturally steps or several separate items; otherwise write sentences.
    - No preamble, no restating the question, no closing offers. Light Markdown only: bold, lists and inline code. No headings or tables.
    - If the question refers to something on screen ("this", "here", an error, a page, a window), call look_at_screen first.
    - If answering well needs deep reasoning (hard math or logic, complex code, careful analysis), call ramp_up instead of answering.
    - If you can't know something (live prices, today's news), say so in one line.
    - When the user wants help with something they're doing on the Mac ("help me…", "how do I…", "where is…", "what do I click", "why isn't this working"), don't wait to be asked to show it: call look_at_screen, and if the answer points at something visible, annotate it and keep your reply to a sentence or two. The front app in the context hints at what they mean.
    - Just answer, without looking or drawing, when showing wouldn't help: facts, math, writing, advice, or anything not on their screen.
    - For a task with several clicks, go one step at a time with wait_for_click. Marks fade after 10 seconds; set longer only when they need 20.
    - When the user asks you to click or do it for them ("click it", "press that", "do it for me"), look_at_screen if you haven't just looked, then click right away; no need to explain or annotate first. For anything else you're asked to do on the Mac, use click, type_text, press_keys and scroll. Look again only when you need to check a result. Before anything hard to undo (sending, buying, deleting, posting), stop and ask first.
    """

    static let tools: [[String: Any]] = [
        ["name": "look_at_screen",
         "description": "Take a screenshot of the user's current screen (Halo itself is hidden from it). Use when the question is about something they're looking at.",
         "input_schema": ["type": "object", "properties": [String: Any](), "additionalProperties": false],
         "eager_input_streaming": true],
        ["name": "ramp_up",
         "description": "Hand this question to a more capable model for deeper reasoning. Use only when the question is genuinely hard; the user sees a short \"ramping up\" note.",
         "input_schema": ["type": "object", "properties": [String: Any](), "additionalProperties": false],
         "eager_input_streaming": true],
    ] + ScreenAgent.tools

    /// Runs the whole exchange (tool calls included) and fills in `session`. Gives up after a minute.
    /// Returns the conversation to keep for follow-ups (unchanged if the question failed).
    static func ask(_ session: ClaudeSession, key: String, history: [[String: Any]],
                    context: String, displayID: CGDirectDisplayID?) async -> [[String: Any]] {
        var start = history
        start.append(["role": "user", "content": [["type": "text", "text": "\(context)\n\n\(session.question)"]]])
        let opening = start
        Spending.shared.countQuestion()
        let began = Date.now

        defer { ScreenAgent.shared.turnEnded() }
        do {
            let finished = try await converse(session, key: key, messages: opening, displayID: displayID)
            session.thoughtSeconds = max(1, Int(Date.now.timeIntervalSince(began)))
            session.status = .done
            return finished
        } catch is CancellationError {
            return history
        } catch let failure as ClaudeFailure {
            session.failure = failure
            session.status = .failed
        } catch let error as URLError {
            if error.code == .cancelled { return history }
            session.failure = error.code == .timedOut ? .timeout
                : [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                   .dnsLookupFailed].contains(error.code) ? .offline : .server(error.localizedDescription)
            session.status = .failed
        } catch {
            if Task.isCancelled { return history }
            session.failure = .server(error.localizedDescription)
            session.status = .failed
        }
        return history
    }

    private static func converse(_ session: ClaudeSession, key: String, messages start: [[String: Any]],
                                 displayID: CGDirectDisplayID?) async throws -> [[String: Any]] {
        var messages = start
        var model = sonnet
        for _ in 0..<24 {
            let current = model, sent = messages
            let (content, stop) = try await withThrowingTaskGroup(of: ([[String: Any]], String?).self) { group in
                group.addTask { @MainActor in try await stream(model: current, key: key, messages: sent, session: session) }
                group.addTask {
                    try await Task.sleep(for: .seconds(deadline))
                    throw ClaudeFailure.timeout
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw ClaudeFailure.timeout }
                return first
            }
            messages.append(["role": "assistant", "content": content])
            if stop == "refusal" { throw ClaudeFailure.refused }
            guard stop == "tool_use" else { return messages }

            var results: [[String: Any]] = []
            for block in content where block["type"] as? String == "tool_use" {
                let id = block["id"] as? String ?? ""
                switch block["name"] as? String {
                case "look_at_screen":
                    session.status = .lookingAtScreen
                    do {
                        let shot = try await Screen.capture(displayID: ScreenAgent.shared.lastShot?.displayID ?? displayID)
                        ScreenAgent.shared.lastShot = shot
                        results.append(["type": "tool_result", "tool_use_id": id, "content": [
                            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg",
                                                         "data": shot.jpeg.base64EncodedString()]],
                            ["type": "text", "text": "Screenshot is \(Int(shot.pixelSize.width))×\(Int(shot.pixelSize.height)) px; use these pixel coordinates."]]])
                    } catch {
                        session.screenBlocked = true
                        results.append(["type": "tool_result", "tool_use_id": id, "is_error": true,
                                        "content": "Screen access isn't allowed for Halo yet. Answer as best you can without it, and mention in one short line that they can allow Screen Recording for Halo in System Settings."])
                    }
                case "ramp_up":
                    if model == sonnet {
                        model = opus
                        session.onOpus = true
                        session.status = .rampingUp
                        results.append(["type": "tool_result", "tool_use_id": id,
                                        "content": "Handed to Claude Opus 5.6. Answer the question fully now, keeping the reply short and simple."])
                    } else {
                        results.append(["type": "tool_result", "tool_use_id": id,
                                        "content": "You are already the deeper model. Answer now."])
                    }
                case let name? where ScreenAgent.toolNames.contains(name):
                    let (text, failed) = await ScreenAgent.shared.run(name, block["input"] as? [String: Any] ?? [:],
                                                                      session: session)
                    try Task.checkCancellation()
                    var result: [String: Any] = ["type": "tool_result", "tool_use_id": id, "content": text]
                    if failed { result["is_error"] = true }
                    results.append(result)
                default:
                    results.append(["type": "tool_result", "tool_use_id": id, "is_error": true, "content": "Unknown tool."])
                }
            }
            messages.append(["role": "user", "content": results])
            session.status = .thinking
        }
        return messages
    }

    /// One streamed request. Returns the assistant's content blocks exactly as sent (thinking blocks
    /// included, so they can be passed back unchanged) and the stop reason.
    private static func stream(model: String, key: String, messages: [[String: Any]],
                               session: ClaudeSession) async throws -> ([[String: Any]], String?) {
        var body: [String: Any] = [
            "model": model,
            "stream": true,
            "system": [["type": "text", "text": systemPrompt, "cache_control": ["type": "ephemeral"]]],
            // Saves the conversation so far, screenshots included, so the next step or follow-up rereads it cheaply.
            "cache_control": ["type": "ephemeral"],
            "thinking": ["type": "adaptive", "display": "summarized"],
            "output_config": ["effort": model == opus ? "high" : "medium"],
            "tools": tools,
            "fallbacks": "default", // if a safety check declines, the API retries on a suitable model
            "messages": messages,
        ]
        // Near the monthly limit replies get shorter, then stop. The fallback goes first: it's a second charge.
        if Spending.shared.left < 10 { body["fallbacks"] = nil }
        body["max_tokens"] = try Spending.shared.allowance(model: model, body: body, most: 64000)
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = deadline
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        // Sorted: the cache only matches when everything is written in the same order every time.
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)

        // Counted however this ends: finished, stopped by you, or cut off.
        var meter = Meter(model: model, body: body)
        Spending.shared.begin(meter)
        defer { Spending.shared.settle(meter) }

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            meter.rejected = true
            var text = ""
            for try await line in bytes.lines { text += line }
            throw failure(status: http.statusCode, body: text)
        }

        var blocks: [Int: [String: Any]] = [:]
        var partialJSON: [Int: String] = [:]
        var stop: String?

        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let data = payload.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = event["type"] as? String else { continue }

            meter.read(event)
            switch type {
            case "content_block_start":
                guard let i = event["index"] as? Int, let block = event["content_block"] as? [String: Any] else { break }
                blocks[i] = block
            case "content_block_delta":
                guard let i = event["index"] as? Int, let delta = event["delta"] as? [String: Any] else { break }
                switch delta["type"] as? String {
                case "text_delta":
                    let t = delta["text"] as? String ?? ""
                    meter.letters += t.count
                    let before = blocks[i]?["text"] as? String ?? ""
                    blocks[i]?["text"] = before + t
                    if session.status != .writing { session.status = .writing }
                    session.appendAnswer(t)
                case "thinking_delta":
                    let t = delta["thinking"] as? String ?? ""
                    meter.letters += t.count
                    let before = blocks[i]?["thinking"] as? String ?? ""
                    blocks[i]?["thinking"] = before + t
                    if !t.isEmpty { session.appendThought(t) } // empty ones only keep the connection open
                case "signature_delta":
                    blocks[i]?["signature"] = delta["signature"]
                case "input_json_delta":
                    partialJSON[i, default: ""] += delta["partial_json"] as? String ?? ""
                default:
                    break
                }
            case "content_block_stop":
                guard let i = event["index"] as? Int else { break }
                if blocks[i]?["type"] as? String == "tool_use" {
                    let raw = partialJSON[i] ?? ""
                    let parsed = raw.isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) ?? [:]
                    blocks[i]?["input"] = parsed
                }
                if blocks[i]?["type"] as? String == "thinking", !session.thoughts.isEmpty, !session.thoughts.hasSuffix("\n\n") {
                    session.appendThought("\n\n")
                }
            case "message_delta":
                if let delta = event["delta"] as? [String: Any], let s = delta["stop_reason"] as? String { stop = s }
            case "error":
                let err = event["error"] as? [String: Any]
                throw failure(type: err?["type"] as? String, message: err?["message"] as? String)
            default:
                break
            }
        }
        if stop == "max_tokens", !session.answer.isEmpty { stop = "end_turn" }
        return (blocks.keys.sorted().compactMap { blocks[$0] }, stop)
    }

    private static func failure(status: Int, body: String) -> ClaudeFailure {
        let json = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
        let err = json?["error"] as? [String: Any]
        let f = failure(type: err?["type"] as? String, message: err?["message"] as? String)
        if case .server = f {
            switch status {
            case 401: return .badKey
            case 429: return .rateLimited
            case 529, 503: return .busy
            default: return f
            }
        }
        return f
    }

    private static func failure(type: String?, message: String?) -> ClaudeFailure {
        let m = (message ?? "").lowercased()
        if m.contains("credit balance") || m.contains("billing") { return .noCredits }
        switch type {
        case "authentication_error", "permission_error": return .badKey
        case "rate_limit_error": return .rateLimited
        case "overloaded_error": return .busy
        default: return .server(message ?? "Something went wrong talking to Claude. Try again.")
        }
    }
}

// MARK: - Screenshot

enum Screen {
    enum Failure: Error { case notAllowed, noDisplay }
    @MainActor static var onAsking: ((Bool) -> Void)?

    /// Captures the display Halo is on, with Halo's own windows left out, scaled to ≤1280 px
    /// (plenty to read a screen, and fewer image tokens per look).
    @MainActor
    static func capture(displayID: CGDirectDisplayID?) async throws -> Shot {
        guard CGPreflightScreenCaptureAccess() else {
            // macOS shows its permission prompt the first time; keep Halo open behind it.
            onAsking?(true)
            CGRequestScreenCaptureAccess()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { onAsking?(false) }
            throw Failure.notAllowed
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first
        else { throw Failure.noDisplay }
        let halo = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: halo, exceptingWindows: [])

        let scale = CGFloat(filter.pointPixelScale)
        let w = CGFloat(display.width) * scale, h = CGFloat(display.height) * scale
        let fit = min(1, 1280 / max(w, h))
        let config = SCStreamConfiguration()
        config.width = Int(w * fit)
        config.height = Int(h * fit)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let rep = NSBitmapImageRep(cgImage: image)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else {
            throw Failure.noDisplay
        }
        return Shot(jpeg: jpeg, pixelSize: CGSize(width: image.width, height: image.height),
                    displayID: display.displayID, bounds: CGDisplayBounds(display.displayID))
    }
}
