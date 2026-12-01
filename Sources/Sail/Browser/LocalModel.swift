import Foundation
import Observation

/// The small language model that names tabs when the cheap rules find nothing (TabNaming.swift,
/// PLAN.md 59) and summarizes pages for the shift-hover preview (PLAN.md 60, 61). A deliberate,
/// local-only exception to "no AI": nothing leaves the Mac.
///
/// Two engines can run it, both on 127.0.0.1 and both started by something other than Sail:
/// - the owner's always-on Rapid-MLX gateway on :8000 (OpenAI's API shape, PLAN.md 62), which
///   starts the model on the first request and stops it after 15 minutes unused;
/// - Ollama on :11434 (any Mac can install it), which loads the model on the first request and
///   drops it after 5 minutes unused (`keep_alive`).
/// Settings › Engine picks one, or Automatic: the gateway if it has the model, else Ollama. With
/// neither, tab names use the rules only and previews show the page's own facts.
@MainActor @Observable
final class LocalModel {
    static let shared = LocalModel()

    /// Which program runs the model. The setting `localModelEngine` is "auto" or one of these.
    enum Engine: String, CaseIterable {
        case gateway, ollama
        var label: String { self == .gateway ? "Rapid-MLX gateway" : "Ollama" }
    }

    /// The model used unless Settings picks another (PLAN.md 61, 62): the gateway's name for it.
    nonisolated static let defaultModel = "nemotron-3.5-bolt-e4b"
    /// The same model under Ollama's name (registry.ollama.ai library/nemotron-3.5-bolt).
    nonisolated static let ollamaModel = "nemotron-3.5-bolt:e4b-nvfp4"
    /// The gateway also serves much larger models; these are the ones small enough for Sail.
    nonisolated static let usableModels: Set<String> = [defaultModel, "qwen3.5-4b-4bit"]
    nonisolated static let server = URL(string: "http://127.0.0.1:8000")!
    nonisolated static let ollamaServer = URL(string: "http://127.0.0.1:11434")!

    struct Model: Hashable, Identifiable {
        let name: String
        let label: String
        var id: String { name }
    }

    enum State: Equatable {
        case unknown, ready, notRunning, missing(String)
    }

    enum OllamaPresence: Equatable { case running, installedNotRunning, missing }

    enum PullState: Equatable {
        case idle, pulling(fraction: Double, status: String), done, failed(String), cancelled
    }

    /// Ready: an engine has the model. Not running: no engine answered. Missing: an engine
    /// answered without the model.
    private(set) var state = State.unknown
    /// The engine the last check settled on (nil: none has the model).
    private(set) var activeEngine: Engine?
    /// The model name the active engine is asked for.
    private(set) var activeModel: String?
    /// The gateway's models small enough for Sail.
    private(set) var installed: [Model] = []
    /// Ollama's models that write text.
    private(set) var ollamaModels: [Model] = []
    /// Whether each engine answered at the last check (nil: not checked yet).
    private(set) var gatewayRunning: Bool?
    private(set) var ollamaRunning: Bool?
    /// The last `detectOllama()` answer (nil: not asked yet).
    private(set) var ollamaPresence: OllamaPresence?
    /// Settings' Download button (Ollama's /api/pull).
    private(set) var pull = PullState.idle
    /// Requests sent this session (Settings shows them; the self-test checks them).
    private(set) var calls = 0

    /// Self-test only: a stand-in server instead of the gateway (gateway-shaped).
    /// `SAIL_TAB_NAMER_ENDPOINT` sets it too. Must be on this Mac.
    var testEndpoint: URL? = ProcessInfo.processInfo.environment["SAIL_TAB_NAMER_ENDPOINT"].flatMap(URL.init(string:))
    /// Where the engines listen. `SAIL_GATEWAY_URL` / `SAIL_OLLAMA_URL` move them (loopback only).
    var gatewayURL: URL = LocalModel.loopbackOverride("SAIL_GATEWAY_URL") ?? LocalModel.server
    var ollamaURL: URL = LocalModel.loopbackOverride("SAIL_OLLAMA_URL") ?? LocalModel.ollamaServer
    /// How long a title may take. A model the engine has to start takes about 6 s; once it's
    /// running, well under a second.
    var timeout: TimeInterval = 15
    /// How long a preview waits between pieces of its streamed answer (the first may include
    /// that start).
    var previewTimeout: TimeInterval = 15

    @ObservationIgnored private var cache: [String: String?] = [:]
    /// The last engine check, reused for a while so each tab title isn't two extra requests.
    @ObservationIgnored private var resolved: (setting: String, preferred: String, at: Date)?
    @ObservationIgnored private var pullTask: Task<Void, Never>?
    @ObservationIgnored private var pullSession: URLSession?
    @ObservationIgnored private var pullGeneration = 0
    nonisolated static let resolveFor: TimeInterval = 30

    private init() {}

    nonisolated private static func loopbackOverride(_ key: String) -> URL? {
        ProcessInfo.processInfo.environment[key].flatMap(URL.init(string:)).flatMap { isLocal($0) ? $0 : nil }
    }

    // MARK: Which model

    /// The one chosen in Settings if it's available, else the default. (A saved choice from before,
    /// a .gguf file or an Ollama name, never matches.)
    nonisolated static func pick(_ names: [String], preferred: String) -> String? {
        if names.contains(preferred) { return preferred }
        return names.contains(defaultModel) ? defaultModel : nil
    }

    /// Ollama's counterpart: the chosen model if Ollama has it, else Ollama's name for the default.
    nonisolated static func pickOllama(_ names: [String], preferred: String) -> String? {
        if !preferred.isEmpty, names.contains(preferred) { return preferred }
        return names.contains(ollamaModel) ? ollamaModel : nil
    }

    /// What the gateway offers that's small enough for Sail.
    private func refreshGateway() async {
        var request = URLRequest(url: gatewayURL.appendingPathComponent("v1/models"))
        request.timeoutInterval = 2
        let session = Self.session(timeout: 2)
        defer { session.finishTasksAndInvalidate() }
        guard Self.isLocal(gatewayURL),
              let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]] else {
            if Task.isCancelled { return }  // the caller left: not an answer from the gateway
            installed = []
            gatewayRunning = false
            return
        }
        installed = list.compactMap { item in
            guard let name = item["id"] as? String, Self.usableModels.contains(name) else { return nil }
            return Model(name: name, label: item["name"] as? String ?? name)
        }.sorted { ($0.name == Self.defaultModel ? 0 : 1, $0.name) < ($1.name == Self.defaultModel ? 0 : 1, $1.name) }
        gatewayRunning = true
    }

    /// What Ollama has that can write text (not speech or embedding models).
    private func refreshOllama() async {
        var request = URLRequest(url: ollamaURL.appendingPathComponent("api/tags"))
        request.timeoutInterval = 2
        let session = Self.session(timeout: 2)
        defer { session.finishTasksAndInvalidate() }
        guard Self.isLocal(ollamaURL),
              let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["models"] as? [[String: Any]] else {
            if Task.isCancelled { return }  // the caller left: not an answer from Ollama
            ollamaModels = []
            ollamaRunning = false
            return
        }
        ollamaModels = list.compactMap { item in
            guard let name = item["name"] as? String,
                  (item["capabilities"] as? [String])?.contains("completion") ?? true else { return nil }
            return Model(name: name, label: name)
        }.sorted { ($0.name == Self.ollamaModel ? 0 : 1, $0.name) < ($1.name == Self.ollamaModel ? 0 : 1, $1.name) }
        ollamaRunning = true
    }

    /// Checks the engines the setting allows and settles on one. Automatic: the gateway if it
    /// lists a usable model, else Ollama if it has the model. Updates `activeEngine` and `state`.
    @discardableResult
    func resolveEngine(setting: String, preferred: String = "") async -> Engine? {
        if testEndpoint != nil {
            activeEngine = .gateway
            activeModel = preferred.isEmpty ? Self.defaultModel : preferred
            state = .ready
            return .gateway
        }
        let choice = Engine(rawValue: setting)
        var engine: Engine?
        var model: String?
        if choice != .ollama {
            await refreshGateway()
            if let name = Self.pick(installed.map(\.name), preferred: preferred) { (engine, model) = (.gateway, name) }
        }
        if engine == nil, choice != .gateway {
            await refreshOllama()
            if let name = Self.pickOllama(ollamaModels.map(\.name), preferred: preferred) { (engine, model) = (.ollama, name) }
        }
        // A cancelled caller (a preview left, a step closed) learned nothing: keep the last check
        // rather than remembering "no engine" for everyone for the next 30 s.
        if Task.isCancelled { return nil }
        activeEngine = engine
        activeModel = model
        if engine != nil {
            state = .ready
        } else if (choice != .ollama && gatewayRunning == true) || (choice != .gateway && ollamaRunning == true) {
            state = .missing(choice == .gateway || (choice == nil && gatewayRunning == true && ollamaRunning != true)
                             ? Self.defaultModel : Self.ollamaModel)
        } else {
            state = .notRunning
        }
        resolved = (setting, preferred, .now)
        return engine
    }

    /// Settings' check: always asks the engines again.
    func refresh(setting: String = "auto", preferred: String = "") async {
        await resolveEngine(setting: setting, preferred: preferred)
    }

    /// The engine and model to ask, from the last check if it's recent, else a new one.
    private func engineAndModel(setting: String, preferred: String) async -> (Engine, String)? {
        if testEndpoint != nil { return (.gateway, preferred.isEmpty ? Self.defaultModel : preferred) }
        if let last = resolved, last.setting == setting, last.preferred == preferred,
           Date.now.timeIntervalSince(last.at) < Self.resolveFor {
            return activeEngine.flatMap { engine in activeModel.map { (engine, $0) } }
        }
        guard let engine = await resolveEngine(setting: setting, preferred: preferred), let model = activeModel else { return nil }
        return (engine, model)
    }

    /// Whether the last check found an engine with the model (a test server counts).
    var hasEngine: Bool { testEndpoint != nil || activeEngine != nil }

    /// A request that got no answer: check the engines again next time.
    private func forgetEngine() { resolved = nil }

    /// Is Ollama on this Mac, and running?
    func detectOllama() async -> OllamaPresence {
        var request = URLRequest(url: ollamaURL.appendingPathComponent("api/version"))
        request.timeoutInterval = 2
        let session = Self.session(timeout: 2)
        defer { session.finishTasksAndInvalidate() }
        if Self.isLocal(ollamaURL), let (_, response) = try? await session.data(for: request),
           (response as? HTTPURLResponse)?.statusCode == 200 {
            ollamaRunning = true
            ollamaPresence = .running
            return .running
        }
        if Task.isCancelled { return ollamaPresence ?? .missing }
        ollamaRunning = false
        ollamaPresence = Self.ollamaAppURL != nil || Self.ollamaCommandInstalled ? .installedNotRunning : .missing
        return ollamaPresence ?? .missing
    }

    /// Ollama's app, if it's installed.
    nonisolated static var ollamaAppURL: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [URL(fileURLWithPath: "/Applications/Ollama.app"), home.appendingPathComponent("Applications/Ollama.app")]
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Ollama installed with Homebrew (no app; `ollama serve` or `brew services` runs it).
    nonisolated private static var ollamaCommandInstalled: Bool {
        ["/opt/homebrew/bin/ollama", "/usr/local/bin/ollama"].contains { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// What Settings shows.
    func summary(preferred: String) -> String {
        if testEndpoint != nil { return "A test server" }
        switch state {
        case .unknown: return "Checking…"
        case .notRunning: return "No local model found"
        case .missing(let name): return "\(name) isn't available"
        case .ready:
            guard let engine = activeEngine, let name = activeModel else { return "No local model found" }
            let label = (engine == .gateway ? installed : ollamaModels).first { $0.name == name }?.label ?? name
            return "\(engine == .gateway ? "Rapid-MLX" : "Ollama"): \(label) ready"
        }
    }

    // MARK: Downloading the model (Ollama)

    /// Settings' Download button: Ollama fetches the model. Progress is in `pull`; `cancelPull()`
    /// stops it.
    func pullOllamaModel(_ name: String = LocalModel.ollamaModel) async {
        if case .pulling = pull { return }
        // The nvfp4 model runs on Ollama's MLX engine, which only Apple silicon has.
        guard Self.isAppleSilicon else { pull = .failed("This model needs a Mac with Apple silicon"); return }
        pullGeneration += 1
        let generation = pullGeneration
        pull = .pulling(fraction: 0, status: "Starting")
        let task = Task { await self.runPull(name, generation) }
        pullTask = task
        await task.value
        guard generation == pullGeneration else { return }  // a newer download owns the state now
        pullTask = nil
        pullSession = nil
        if pull == .done {
            forgetEngine()
            ollamaRunning = nil
        }
    }

    /// Apple silicon, even when Sail itself runs under Rosetta.
    nonisolated static var isAppleSilicon: Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }

    func cancelPull() {
        guard case .pulling = pull else { return }
        pull = .cancelled
        pullTask?.cancel()
        pullSession?.invalidateAndCancel()
    }

    private func runPull(_ name: String, _ generation: Int) async {
        // Only the newest download writes `pull` (a cancelled one may still be unwinding).
        func set(_ state: PullState) { if generation == pullGeneration { pull = state } }
        guard Self.isLocal(ollamaURL) else { set(.failed("Ollama must run on this Mac")); return }
        var request = URLRequest(url: ollamaURL.appendingPathComponent("api/pull"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": name, "stream": true])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 120  // between pieces: a stalled download fails
        configuration.timeoutIntervalForResource = 24 * 3600
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        if generation == pullGeneration { pullSession = session }
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            for try await line in bytes.lines {
                if pull == .cancelled || Task.isCancelled { set(.cancelled); return }
                guard let event = Self.pullEvent(line) else { continue }
                switch event {
                case .error(let message): set(.failed(message)); return
                case .success:
                    // Downloaded isn't the same as runs (an older Ollama can fetch files it can't
                    // load): one tiny request before calling it ready.
                    set(.pulling(fraction: 1, status: "Checking that it runs"))
                    let runs = await tryModel(name)
                    if pull == .cancelled || Task.isCancelled { set(.cancelled); return }
                    set(runs ? .done : .failed("Ollama downloaded the model but couldn't run it. A newer Ollama may help."))
                    return
                case .progress(let fraction, let status): set(.pulling(fraction: fraction ?? pullFraction, status: status))
                }
            }
            if pull == .cancelled || Task.isCancelled { set(.cancelled); return }
            set(.failed(code == 200 ? "The download stopped before it finished" : "Ollama answered \(code)"))
        } catch {
            if pull == .cancelled || Task.isCancelled { set(.cancelled); return }
            set(.failed("Lost the connection to Ollama"))
        }
    }

    /// One token from a freshly downloaded model (loading it can take a while the first time).
    private func tryModel(_ name: String) async -> Bool {
        var request = request(engine: .ollama, model: name, system: "Reply with one word.", user: "Hi", maxTokens: 1,
                              temperature: 0, stream: false)
        request.timeoutInterval = 180
        guard let target = request.url, Self.isLocal(target) else { return false }
        let session = Self.session(timeout: 180)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return json["message"] is [String: Any]
    }

    private var pullFraction: Double {
        if case .pulling(let fraction, _) = pull { return fraction }
        return 0
    }

    enum PullEvent: Equatable { case progress(Double?, String), success, error(String) }

    /// One line of Ollama's pull stream: `{"status":"pulling …","completed":…,"total":…}`, the final
    /// `{"status":"success"}`, or `{"error":"…"}`.
    nonisolated static func pullEvent(_ line: String) -> PullEvent? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
        if let error = json["error"] as? String { return .error(error) }
        let status = json["status"] as? String ?? ""
        if status == "success" { return .success }
        if let done = (json["completed"] as? NSNumber)?.doubleValue, let total = (json["total"] as? NSNumber)?.doubleValue, total > 0 {
            return .progress(min(max(done / total, 0), 1), "Downloading")
        }
        return .progress(nil, status.isEmpty ? "Working" : status.prefix(1).uppercased() + status.dropFirst())
    }

    // MARK: Asking

    private func request(engine: Engine, model: String, system: String, user: String, maxTokens: Int, temperature: Double,
                         stream: Bool) -> URLRequest {
        let messages = [["role": "system", "content": system], ["role": "user", "content": user]]
        let body: [String: Any]
        let url: URL
        switch engine {
        case .gateway:
            body = [
                "model": model, "stream": stream, "max_tokens": maxTokens, "temperature": temperature,
                "chat_template_kwargs": ["enable_thinking": false], "messages": messages,
            ]
            url = (testEndpoint ?? gatewayURL).appendingPathComponent("v1/chat/completions")
        case .ollama:
            body = [
                "model": model, "stream": stream, "think": false, "keep_alive": "5m", "messages": messages,
                "options": ["num_predict": maxTokens, "temperature": temperature, "num_ctx": 4096],
            ]
            url = ollamaURL.appendingPathComponent("api/chat")
        }
        var request = URLRequest(url: url)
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
    /// useless answer). Asked once per address per session. `engine`: the `localModelEngine` setting.
    func title(forText text: String, site: String, url: String, modelFile: String, engine setting: String = "auto") async -> String? {
        if let cached = cache[url] { return cached }
        cache[url] = .some(nil)  // once per address, even if this one fails
        guard let (engine, model) = await engineAndModel(setting: setting, preferred: modelFile) else { return nil }
        let request = request(engine: engine, model: model, system: Self.systemPrompt, user: "Site: \(site)\n\n\(String(text.prefix(1500)))",
                              maxTokens: 24, temperature: 0.1, stream: false)
        guard let target = request.url, Self.isLocal(target) else { return nil }
        let session = Self.session(timeout: timeout)
        defer { session.finishTasksAndInvalidate() }
        calls += 1
        let started = Date.now
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = Self.replyText(json, engine: engine) else {
            navigationLog.log("tab naming: no answer from the local model after \(String(format: "%.1f", Date.now.timeIntervalSince(started)), privacy: .public) s")
            forgetEngine()
            return nil
        }
        let title = TabNaming.cleanModelReply(content)
        navigationLog.log("tab naming: local model answered in \(String(format: "%.1f", Date.now.timeIntervalSince(started)), privacy: .public) s")
        cache[url] = title
        return title
    }

    /// The whole answer of a non-streamed reply.
    nonisolated private static func replyText(_ json: [String: Any], engine: Engine) -> String? {
        switch engine {
        case .gateway:
            let choice = (json["choices"] as? [[String: Any]])?.first
            return (choice?["message"] as? [String: Any])?["content"] as? String
        case .ollama:
            return (json["message"] as? [String: Any])?["content"] as? String
        }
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
                        engine setting: String = "auto", onText: @MainActor (String) -> Bool) async -> String? {
        guard let (engine, model) = await engineAndModel(setting: setting, preferred: modelFile), !Task.isCancelled else { return nil }
        // The card already shows the page's own facts: the bullets shouldn't repeat them. No
        // "Site:" line: given the site's name, small models invent claims about the site.
        let user = "Page: \(title)\n"
            + (facts.isEmpty ? "" : "Already shown above your bullets (don't repeat):\n\(facts)\n")
            + "\nPage text:\n\(String(text.prefix(2500)))"
        let request = request(engine: engine, model: model, system: product ? Self.previewPrompt : Self.pagePreviewPrompt, user: user,
                              maxTokens: 170, temperature: 0.2, stream: true)
        guard let target = request.url, Self.isLocal(target) else { return nil }
        let session = Self.session(timeout: previewTimeout)
        defer { session.invalidateAndCancel() }
        calls += 1
        guard let (bytes, response) = try? await session.bytes(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            if !Task.isCancelled { forgetEngine() }
            return nil
        }
        var reply = ""
        do {
            for try await line in bytes.lines {
                if Task.isCancelled { return nil }
                guard let event = engine == .gateway ? Self.streamEvent(line) : Self.ollamaStreamEvent(line) else { continue }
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

    /// One line of Ollama's stream (NDJSON): `{"message":{"content":"…"},"done":false}`. Only the
    /// answer's own text counts, never its `thinking`.
    nonisolated static func ollamaStreamEvent(_ line: String) -> (text: String, done: Bool)? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
        let text = (json["message"] as? [String: Any])?["content"] as? String ?? ""
        return (text, json["done"] as? Bool == true)
    }

    /// Loopback only: nothing is ever asked of anything off this Mac.
    nonisolated static func isLocal(_ url: URL) -> Bool {
        ["127.0.0.1", "localhost", "::1", "[::1]"].contains(url.host()?.lowercased() ?? "") && url.scheme == "http"
    }

    /// Self-test only: forget the answers so far.
    func resetForTest() {
        cache = [:]
        calls = 0
        resolved = nil
    }
}
