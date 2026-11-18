import Foundation
import Observation

/// The small language model that names tabs when the cheap rules find nothing (TabNaming.swift,
/// PLAN.md 59) and summarizes pages for the shift-hover preview (PLAN.md 60, 61). A deliberate,
/// local-only exception to "no AI": nothing leaves the Mac.
///
/// It runs in Ollama, on 127.0.0.1 (Apple's MLX underneath). Sail starts nothing of its own: Ollama
/// loads the model on the first request and drops it after 5 minutes unused (`keep_alive`).
@MainActor @Observable
final class LocalModel {
    static let shared = LocalModel()

    /// The model used unless Settings picks another (chosen by measurement, PLAN.md 61).
    nonisolated static let defaultModel = "nemotron-3.5-bolt:e4b-nvfp4"
    nonisolated static let server = URL(string: "http://127.0.0.1:11434")!

    struct Model: Hashable, Identifiable {
        let name: String
        let bytes: Int64
        var id: String { name }
        var size: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    }

    enum State: Equatable {
        case unknown, ready, notRunning, missing(String), downloading(String, Double), failed(String)
    }

    private(set) var state = State.unknown
    private(set) var installed: [Model] = []
    /// Requests sent this session (Settings shows them; the self-test checks them).
    private(set) var calls = 0

    /// Self-test only: a stand-in server instead of Ollama. `SAIL_TAB_NAMER_ENDPOINT` sets it too.
    /// Must be on this Mac.
    var testEndpoint: URL? = ProcessInfo.processInfo.environment["SAIL_TAB_NAMER_ENDPOINT"].flatMap(URL.init(string:))
    /// How long a title may take, a first load of the model included.
    var timeout: TimeInterval = 5
    /// How long a preview waits between pieces of its streamed answer.
    var previewTimeout: TimeInterval = 6

    @ObservationIgnored private var cache: [String: String?] = [:]

    private init() {}

    private var base: URL { testEndpoint ?? Self.server }

    // MARK: Which model

    /// The one chosen in Settings if it's installed, else the default. (A saved choice from the
    /// llama.cpp days is a .gguf file name, which never matches.)
    nonisolated static func pick(_ names: [String], preferred: String) -> String? {
        if names.contains(preferred) { return preferred }
        return names.contains(defaultModel) ? defaultModel : nil
    }

    /// What Ollama has that can write text (not speech or embedding models).
    func refresh() async {
        guard testEndpoint == nil else { state = .ready; return }
        var request = URLRequest(url: Self.server.appendingPathComponent("api/tags"))
        request.timeoutInterval = 2
        guard let (data, _) = try? await Self.session(timeout: 2).data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["models"] as? [[String: Any]] else {
            installed = []
            if case .downloading = state { return }
            state = .notRunning
            return
        }
        installed = list.compactMap { item in
            guard let name = item["name"] as? String,
                  (item["capabilities"] as? [String])?.contains("completion") ?? true else { return nil }
            return Model(name: name, bytes: (item["size"] as? NSNumber)?.int64Value ?? 0)
        }.sorted { $0.bytes < $1.bytes }
        if case .downloading = state { return }
        state = .ready
    }

    private func modelName(preferred: String) async -> String? {
        if testEndpoint != nil { return preferred.isEmpty ? Self.defaultModel : preferred }
        await refresh()
        guard state == .ready else { return nil }
        guard let name = Self.pick(installed.map(\.name), preferred: preferred) else {
            state = .missing(preferred.isEmpty || preferred.hasSuffix(".gguf") ? Self.defaultModel : preferred)
            return nil
        }
        return name
    }

    /// What Settings shows.
    func summary(preferred: String) -> String {
        if testEndpoint != nil { return "A test server" }
        switch state {
        case .notRunning: return "Ollama isn't running"
        case .missing(let name): return "\(name) isn't downloaded"
        case .downloading(let name, let part): return "Downloading \(name): \(Int(part * 100))%"
        case .failed(let why): return why
        default: return Self.pick(installed.map(\.name), preferred: preferred).map { "\($0), run by Ollama on this Mac" } ?? "\(Self.defaultModel) isn't downloaded"
        }
    }

    /// Settings' Download button: fetches the default model through Ollama.
    func download(_ name: String = LocalModel.defaultModel) async {
        state = .downloading(name, 0)
        var request = URLRequest(url: Self.server.appendingPathComponent("api/pull"))
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": name, "stream": true])
        do {
            let (bytes, _) = try await URLSession.shared.bytes(for: request)
            for try await line in bytes.lines {
                guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                if let error = json["error"] as? String { state = .failed(error); return }
                if let done = (json["completed"] as? NSNumber)?.doubleValue, let total = (json["total"] as? NSNumber)?.doubleValue, total > 0 {
                    state = .downloading(name, done / total)
                }
            }
            state = .unknown
            await refresh()
        } catch { state = .failed("Couldn't download \(name)") }
    }

    // MARK: Asking

    private func request(model: String, system: String, user: String, maxTokens: Int, temperature: Double, stream: Bool) -> URLRequest {
        let body: [String: Any] = [
            "model": model, "stream": stream, "think": false, "keep_alive": "5m",
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
            "options": ["num_predict": maxTokens, "temperature": temperature, "num_ctx": 4096],
        ]
        var request = URLRequest(url: base.appendingPathComponent("api/chat"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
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
              let content = (json["message"] as? [String: Any])?["content"] as? String else {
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
    /// connection, and Ollama stops generating.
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
                guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                if let piece = (json["message"] as? [String: Any])?["content"] as? String, !piece.isEmpty {
                    reply += piece
                    if !onText(reply) { break }  // enough: stop reading (and generating)
                }
                if json["done"] as? Bool == true { break }
            }
        } catch {
            if reply.isEmpty { return nil }
        }
        return reply.isEmpty ? nil : reply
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
