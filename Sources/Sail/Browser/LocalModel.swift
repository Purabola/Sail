import Foundation
import Observation

/// The small language model that names tabs when the cheap rules find nothing (TabNaming.swift,
/// PLAN.md 59) and summarizes pages for the shift-hover preview (PLAN.md 60, 61). A deliberate,
/// local-only exception to "no AI": nothing leaves the Mac.
///
/// It runs in Rapid-MLX, behind the owner's always-on local gateway on 127.0.0.1:8000 (OpenAI's API
/// shape). Sail starts nothing of its own: the gateway starts the model on the first request and
/// stops it after 15 minutes unused.
@MainActor @Observable
final class LocalModel {
    static let shared = LocalModel()

    /// The model used unless Settings picks another (PLAN.md 61, 62).
    nonisolated static let defaultModel = "nemotron-3.5-bolt-e4b"
    /// The gateway also serves much larger models; these are the ones small enough for Sail.
    nonisolated static let usableModels: Set<String> = [defaultModel, "qwen3.5-4b-4bit"]
    nonisolated static let server = URL(string: "http://127.0.0.1:8000")!

    struct Model: Hashable, Identifiable {
        let name: String
        let label: String
        var id: String { name }
    }

    enum State: Equatable {
        case unknown, ready, notRunning, missing(String)
    }

    private(set) var state = State.unknown
    private(set) var installed: [Model] = []
    /// Requests sent this session (Settings shows them; the self-test checks them).
    private(set) var calls = 0

    /// Self-test only: a stand-in server instead of the gateway. `SAIL_TAB_NAMER_ENDPOINT` sets it too.
    /// Must be on this Mac.
    var testEndpoint: URL? = ProcessInfo.processInfo.environment["SAIL_TAB_NAMER_ENDPOINT"].flatMap(URL.init(string:))
    /// How long a title may take. A model the gateway has to start takes about 6 s; once it's
    /// running, well under a second.
    var timeout: TimeInterval = 15
    /// How long a preview waits between pieces of its streamed answer (the first may include
    /// that start).
    var previewTimeout: TimeInterval = 15

    @ObservationIgnored private var cache: [String: String?] = [:]

    private init() {}

    private var base: URL { testEndpoint ?? Self.server }

    // MARK: Which model

    /// The one chosen in Settings if it's available, else the default. (A saved choice from before,
    /// a .gguf file or an Ollama name, never matches.)
    nonisolated static func pick(_ names: [String], preferred: String) -> String? {
        if names.contains(preferred) { return preferred }
        return names.contains(defaultModel) ? defaultModel : nil
    }

    /// What the gateway offers that's small enough for Sail.
    func refresh() async {
        guard testEndpoint == nil else { state = .ready; return }
        var request = URLRequest(url: Self.server.appendingPathComponent("v1/models"))
        request.timeoutInterval = 2
        let session = Self.session(timeout: 2)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else {
            installed = []
            state = .notRunning
            return
        }
        installed = list.compactMap { item in
            guard let name = item["id"] as? String, Self.usableModels.contains(name) else { return nil }
            return Model(name: name, label: item["name"] as? String ?? name)
        }.sorted { ($0.name == Self.defaultModel ? 0 : 1, $0.name) < ($1.name == Self.defaultModel ? 0 : 1, $1.name) }
        state = .ready
    }

    private func modelName(preferred: String) async -> String? {
        if testEndpoint != nil { return preferred.isEmpty ? Self.defaultModel : preferred }
        await refresh()
        guard state == .ready else { return nil }
        guard let name = Self.pick(installed.map(\.name), preferred: preferred) else {
            state = .missing(Self.defaultModel)
            return nil
        }
        return name
    }

    /// What Settings shows.
    func summary(preferred: String) -> String {
        if testEndpoint != nil { return "A test server" }
        switch state {
        case .notRunning: return "The local model server isn't running"
        case .missing(let name): return "\(name) isn't available"
        default:
            guard let name = Self.pick(installed.map(\.name), preferred: preferred) else { return "\(Self.defaultModel) isn't available" }
            return "\(installed.first { $0.name == name }?.label ?? name), on this Mac"
        }
    }

    // MARK: Asking

    private func request(model: String, system: String, user: String, maxTokens: Int, temperature: Double, stream: Bool) -> URLRequest {
        let body: [String: Any] = [
            "model": model, "stream": stream, "max_tokens": maxTokens, "temperature": temperature,
            "chat_template_kwargs": ["enable_thinking": false],
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
        ]
        var request = URLRequest(url: base.appendingPathComponent("v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        request.httpBody = data
        request.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
        return request
    }

    private static func session(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout + 8
        configuration.connectionProxyDictionary = [:]  // never through a proxy
        return URLSession(configuration: configuration)
    }

    static let systemPrompt = """
        You title browser tabs. Read the start of a document and reply with only its title: 2 to 6 words \
        naming what the document is (its subject and kind, like 'Unit 4 Review Packet' or 'Industrial \
        Revolution DBQ'). No quotes, no trailing punctuation.
        """

    /// A 2–6 word title for a page from the start of its text, or nil (no model, too slow, a
    /// useless answer). Asked once per address per session.
    func title(forText text: String, site: String, url: String, modelFile: String) async -> String? {
        if let cached = cache[url] { return cached }
        cache[url] = .some(nil)  // once per address, even if this one fails
        guard Self.isLocal(base), let model = await modelName(preferred: modelFile) else { return nil }
        let request = request(model: model, system: Self.systemPrompt, user: "Site: \(site)\n\n\(String(text.prefix(1500)))",
                              maxTokens: 24, temperature: 0.1, stream: false)
        let session = Self.session(timeout: timeout)
        defer { session.finishTasksAndInvalidate() }
        calls += 1
        let started = Date.now
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (json["choices"] as? [[String: Any]])?.first,
              let content = (choice["message"] as? [String: Any])?["content"] as? String else {
            navigationLog.log("tab naming: no answer from the local model after \(String(format: "%.1f", Date.now.timeIntervalSince(started)), privacy: .public) s")
            return nil
        }
        let title = TabNaming.cleanModelReply(content)
        navigationLog.log("tab naming: local model answered in \(String(format: "%.1f", Date.now.timeIntervalSince(started)), privacy: .public) s")
        cache[url] = title
        return title
    }

    // MARK: Summaries for the shift-hover preview (PLAN.md 60)

    static let previewPrompt = """
        You preview web pages for a browser. Reply with 3 to 5 bullet points, one per line, each \
        starting with "- ". Each bullet is one plain fact under 15 words. Use only what the page text \
        says: never guess, never add anything it doesn't state. No intro, no closing line. For a \
        product, cover its full name, price, any discount or list price, availability, and its most \
        important specs, except what's listed as already shown. Skip part numbers, SKUs and model codes.
        """

    /// Every other page: what it is and its main point first, then a few key points. (The one
    /// shop-minded prompt made the 2B write "Price not listed" about AP News's front page.)
    static let pagePreviewPrompt = """
        You preview web pages for a browser. Reply in this shape and nothing else:
        Summary: one sentence under 25 words saying what this page is and its main point.
        - a key point under 15 words
        - a key point under 15 words
        (2 to 4 key points in all.)
        Use only what the page text says: never guess, never add anything it doesn't state.
        """

    /// Streams a page's preview (`onText` gets the whole reply so far; false stops it). nil if
    /// there's no model or no answer in time. Leaving the link cancels the task, which closes the
    /// connection.
    func previewBullets(text: String, facts: String, title: String, site: String, product: Bool = true, modelFile: String,
                        onText: @MainActor (String) -> Bool) async -> String? {
        guard Self.isLocal(base), let model = await modelName(preferred: modelFile), !Task.isCancelled else { return nil }
        // The card already shows the page's own facts: the bullets shouldn't repeat them. No
        // "Site:" line: given the site's name, small models invent claims about the site.
        let user = "Page: \(title)\n"
            + (facts.isEmpty ? "" : "Already shown above your bullets (don't repeat):\n\(facts)\n")
            + "\nPage text:\n\(String(text.prefix(2500)))"
        let request = request(model: model, system: product ? Self.previewPrompt : Self.pagePreviewPrompt, user: user,
                              maxTokens: 170, temperature: 0.2, stream: true)
        let session = Self.session(timeout: previewTimeout)
        defer { session.invalidateAndCancel() }
        calls += 1
        guard let (bytes, response) = try? await session.bytes(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        var reply = ""
        do {
            for try await line in bytes.lines {
                if Task.isCancelled { return nil }
                guard let event = Self.streamEvent(line) else { continue }
                if !event.text.isEmpty {
                    reply += event.text
                    if !onText(reply) { break }  // enough: stop reading (and generating)
                }
                if event.done { break }
            }
        } catch {
            if reply.isEmpty { return nil }
        }
        return reply.isEmpty ? nil : reply
    }

    /// One line of an OpenAI-style stream: `data: {…}` with the next piece of the answer, or
    /// `data: [DONE]`. Blank lines and `: keepalive` comments are nil. Only the answer's own text
    /// counts, never a separate reasoning field.
    nonisolated static func streamEvent(_ line: String) -> (text: String, done: Bool)? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return ("", true) }
        guard let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              let choice = (json["choices"] as? [[String: Any]])?.first else { return nil }
        let text = (choice["delta"] as? [String: Any])?["content"] as? String ?? ""
        return (text, choice["finish_reason"] is String)
    }

    /// Loopback only: nothing is ever asked of anything off this Mac.
    nonisolated static func isLocal(_ url: URL) -> Bool {
        ["127.0.0.1", "localhost", "::1", "[::1]"].contains(url.host()?.lowercased() ?? "") && url.scheme == "http"
    }

    /// Self-test only: forget the answers so far.
    func resetForTest() {
        cache = [:]
        calls = 0
    }
}
