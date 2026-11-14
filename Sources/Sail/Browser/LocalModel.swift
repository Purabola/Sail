import Foundation
import Darwin
import Observation

/// The small language model that names a tab when the cheap rules find nothing (TabNaming.swift,
/// PLAN.md 59). A deliberate, local-only exception to "no AI": nothing leaves the Mac.
///
/// No model is bundled or downloaded. Sail uses a Qwen GGUF already on this Mac (OpenWhispr keeps
/// Qwen3.5 0.8B/2B/4B in ~/.cache/openwhispr/models) and llama.cpp's `llama-server` (Homebrew's,
/// or the one inside OpenWhispr.app), started only when a tab needs naming, on 127.0.0.1, and
/// stopped after 5 minutes unused (or when Sail quits or crashes: a small shell watchdog ends it).
/// Each call waits at most ~3 s for the answer and gives up quietly; it never touches page loads.
@MainActor @Observable
final class LocalModel {
    static let shared = LocalModel()

    struct Model: Hashable, Identifiable {
        let file: URL
        /// "Qwen3.5 2B"
        let name: String
        /// Parameters, in billions (from the file name).
        let billions: Double
        var id: String { file.lastPathComponent }
        /// Who downloaded it ("OpenWhispr's copy").
        var origin: String { file.path.contains("/openwhispr/") ? "OpenWhispr's copy" : file.deletingLastPathComponent().path }
    }

    enum State: Equatable {
        case stopped, starting, running, failed(String)
    }

    private(set) var state = State.stopped
    /// The model the running server has loaded.
    private(set) var loaded: Model?
    /// Requests sent and answers used, this session (Settings shows them; the self-test checks them).
    private(set) var calls = 0

    /// Self-test only: a stand-in server (OpenAI chat format) instead of starting llama-server.
    /// `SAIL_TAB_NAMER_ENDPOINT` sets it too. Must be on this Mac.
    var testEndpoint: URL? = ProcessInfo.processInfo.environment["SAIL_TAB_NAMER_ENDPOINT"].flatMap(URL.init(string:))
    /// How long to wait for an answer.
    var timeout: TimeInterval = 3
    /// How long a preview waits between pieces of its streamed answer.
    var previewTimeout: TimeInterval = 6
    /// Close the server after this long unused.
    var idleLimit: TimeInterval = 300

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var port: UInt16 = 0
    @ObservationIgnored private var starting: Task<URL?, Never>?
    @ObservationIgnored private var idleTimer: Timer?
    @ObservationIgnored private var cache: [String: String?] = [:]

    private init() {
        NotificationCenter.default.addObserver(forName: NSNotification.Name("NSApplicationWillTerminateNotification"),
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { LocalModel.shared.stop() }
        }
    }

    // MARK: Finding a model

    /// Folders models are looked for in.
    nonisolated static let modelFolders: [URL] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [".cache/openwhispr/models", ".cache/llama.cpp", "Library/Caches/llama.cpp"].map { home.appendingPathComponent($0) }
    }()

    /// llama.cpp's server, in the order tried.
    nonisolated static let serverPaths = ["/opt/homebrew/bin/llama-server", "/usr/local/bin/llama-server",
                                          "/Applications/OpenWhispr.app/Contents/Resources/bin/llama-server-darwin-arm64"]

    nonisolated static func serverBinary() -> URL? {
        serverPaths.first { FileManager.default.isExecutableFile(atPath: $0) }.map(URL.init(fileURLWithPath:))
    }

    /// The Qwen models on this Mac, smallest first.
    nonisolated static func installedModels() -> [Model] {
        var found: [Model] = []
        for folder in modelFolders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension.lowercased() == "gguf" && file.lastPathComponent.lowercased().contains("qwen")
                && !file.lastPathComponent.lowercased().contains("mmproj") {
                found.append(model(file))
            }
        }
        return found.sorted { $0.billions < $1.billions }
    }

    /// "Qwen_Qwen3.5-2B-Q4_K_M.gguf" → Qwen3.5 2B.
    nonisolated static func model(_ file: URL) -> Model {
        let base = file.deletingPathExtension().lastPathComponent
        let size = base.range(of: #"(\d+(\.\d+)?)[Bb](?![a-zA-Z])"#, options: .regularExpression).map { String(base[$0]) } ?? ""
        let billions = Double(size.dropLast()) ?? 99
        let family = base.range(of: #"[Qq]wen\d[\d.]*"#, options: .regularExpression).map { String(base[$0]) } ?? "Qwen"
        return Model(file: file, name: "\(family) \(size.uppercased())".trimmingCharacters(in: .whitespaces), billions: billions)
    }

    /// The model to use: the one chosen in Settings, else the smallest of at least 1.5B (2B
    /// answers in 1–2.5 s with good names; 0.8B names worse, 4B takes 3–6 s), else the smallest.
    nonisolated static func pick(_ models: [Model], preferred: String) -> Model? {
        models.first { $0.id == preferred } ?? models.first { $0.billions >= 1.5 } ?? models.first
    }

    /// What Settings shows: the model and how it runs, or why there's none.
    func summary(preferred: String) -> String {
        if testEndpoint != nil { return "A test server" }
        guard let model = Self.pick(Self.installedModels(), preferred: preferred) else {
            return "No Qwen model found on this Mac"
        }
        guard Self.serverBinary() != nil else { return "\(model.name) found, but llama.cpp isn't installed" }
        return "\(model.name) (\(model.origin)), run with llama.cpp on this Mac"
    }

    // MARK: Asking for a title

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
        guard let endpoint = await endpoint(modelFile: modelFile), Self.isLocal(endpoint) else { return nil }
        let body: [String: Any] = [
            "messages": [["role": "system", "content": Self.systemPrompt],
                         ["role": "user", "content": "Site: \(site)\n\n\(String(text.prefix(1500)))"]],
            "max_tokens": 24, "temperature": 0.1, "stream": false,
            "chat_template_kwargs": ["enable_thinking": false],  // Qwen3.5: answer, don't think first
        ]
        var request = URLRequest(url: endpoint.appendingPathComponent("v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout + 0.5
        configuration.connectionProxyDictionary = [:]  // never through a proxy
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        calls += 1
        resetIdleTimer()
        let started = Date.now
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = (json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            navigationLog.log("tab naming: no answer from the local model after \(String(format: "%.1f", Date.now.timeIntervalSince(started)), privacy: .public) s")
            resetIdleTimer()
            return nil
        }
        resetIdleTimer()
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
        important specs, except what's listed as already shown.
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

    /// Streams 3–5 bullets about a page (`onText` gets the whole reply so far as it grows). nil if
    /// there's no model, the server didn't come up, or no answer came in time; stops when the task
    /// is cancelled (the mouse left the link). The server is started if needed (3–10 s once).
    func previewBullets(text: String, facts: String, title: String, site: String, product: Bool = true, modelFile: String,
                        onText: @MainActor (String) -> Bool) async -> String? {
        guard let endpoint = await endpoint(modelFile: modelFile), Self.isLocal(endpoint), !Task.isCancelled else { return nil }
        // The card already shows the page's own facts (name, price, discount, stock): the bullets
        // shouldn't spend their lines repeating them.
        // No "Site:" line: given the site's name, the 2B model invented claims about the site
        // ("offers a free online lab") instead of sticking to the text (measured 2026-11-13).
        let user = "Page: \(title)\n"
            + (facts.isEmpty ? "" : "Already shown above your bullets (don't repeat):\n\(facts)\n")
            + "\nPage text:\n\(String(text.prefix(2500)))"
        let body: [String: Any] = [
            "messages": [["role": "system", "content": product ? Self.previewPrompt : Self.pagePreviewPrompt], ["role": "user", "content": user]],
            "max_tokens": 170, "temperature": 0.2, "stream": true,
            "chat_template_kwargs": ["enable_thinking": false],
        ]
        var request = URLRequest(url: endpoint.appendingPathComponent("v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = previewTimeout
        configuration.timeoutIntervalForResource = previewTimeout + 4
        configuration.connectionProxyDictionary = [:]  // never through a proxy
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        calls += 1
        resetIdleTimer()
        defer { resetIdleTimer() }
        guard let (bytes, response) = try? await session.bytes(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        var reply = ""
        do {
            for try await line in bytes.lines {
                if Task.isCancelled { return nil }
                if line.hasPrefix("data:") {
                    let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if payload == "[DONE]" { break }
                    guard let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
                          let choice = (json["choices"] as? [[String: Any]])?.first else { continue }
                    let piece = (choice["delta"] as? [String: Any])?["content"] as? String
                        ?? (choice["message"] as? [String: Any])?["content"] as? String ?? ""
                    if piece.isEmpty { continue }
                    reply += piece
                    if !onText(reply) { break }  // enough bullets: stop reading (and generating)
                } else if line.hasPrefix("{"), let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                          let content = ((json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"] as? String {
                    reply = content  // a server that ignored "stream"
                    _ = onText(reply)
                }
            }
        } catch {
            if reply.isEmpty { return nil }
        }
        return reply.isEmpty ? nil : reply
    }

    /// Loopback only: names are never asked of anything off this Mac.
    nonisolated static func isLocal(_ url: URL) -> Bool {
        ["127.0.0.1", "localhost", "::1", "[::1]"].contains(url.host()?.lowercased() ?? "") && url.scheme == "http"
    }

    // MARK: The server

    /// The running server's address, starting it (and waiting until its model has loaded, ~10 s
    /// the first time) if needed. nil if there's no model or llama.cpp, or it didn't come up.
    func endpoint(modelFile: String) async -> URL? {
        if let testEndpoint { return testEndpoint }
        let wanted = Self.pick(Self.installedModels(), preferred: modelFile)
        if let process, process.isRunning, state == .running, loaded == wanted {
            return URL(string: "http://127.0.0.1:\(port)")
        }
        if let starting { return await starting.value }
        guard let wanted, let binary = Self.serverBinary() else {
            state = .failed(Self.serverBinary() == nil ? "llama.cpp isn't installed" : "no Qwen model found")
            return nil
        }
        stop()
        let task = Task { @MainActor () -> URL? in await self.start(binary: binary, model: wanted) }
        starting = task
        let url = await task.value
        starting = nil
        return url
    }

    private func start(binary: URL, model: Model) async -> URL? {
        guard let port = Self.freePort() else { state = .failed("no free port"); return nil }
        state = .starting
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The watchdog: runs the server, and ends it when Sail goes away (even after a crash) or
        // when Sail stops this shell.
        let script = """
            "$1" --model "$2" --host 127.0.0.1 --port "$3" --ctx-size 2048 --parallel 1 --jinja \
              --n-gpu-layers 99 --no-webui --log-disable >/dev/null 2>&1 &
            s=$!
            trap 'kill $s 2>/dev/null; exit 0' TERM INT HUP
            while kill -0 "$4" 2>/dev/null && kill -0 $s 2>/dev/null; do sleep 1; done
            kill $s 2>/dev/null
            """
        process.arguments = ["-c", script, "sail-tab-namer", binary.path, model.file.path, String(port), String(getpid())]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            state = .failed("couldn't start llama.cpp")
            return nil
        }
        self.process = process
        self.port = port
        let url = URL(string: "http://127.0.0.1:\(port)")!
        // Wait for the model to load (up to 45 s); the page has long finished meanwhile.
        for _ in 0..<180 {
            try? await Task.sleep(for: .milliseconds(250))
            guard process.isRunning, self.process === process else { break }
            var request = URLRequest(url: url.appendingPathComponent("health"))
            request.timeoutInterval = 1
            if let (_, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                state = .running
                loaded = model
                navigationLog.log("tab naming: started llama.cpp with \(model.name, privacy: .public)")
                resetIdleTimer()
                return url
            }
        }
        stop()
        state = .failed("llama.cpp didn't start")
        return nil
    }

    func stop() {
        idleTimer?.invalidate()
        idleTimer = nil
        starting?.cancel()
        if let process, process.isRunning { process.terminate() }
        process = nil
        loaded = nil
        if state == .running || state == .starting { state = .stopped }
    }

    private func resetIdleTimer() {
        idleTimer?.invalidate()
        guard process != nil else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: idleLimit, repeats: false) { _ in
            MainActor.assumeIsolated { LocalModel.shared.stop() }
        }
    }

    /// Self-test only: forget the answers so far.
    func resetForTest() {
        cache = [:]
        calls = 0
    }

    /// A port on 127.0.0.1 nothing is using.
    nonisolated static func freePort() -> UInt16? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        guard bound == 0 else { return nil }
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &size) }
        }
        guard named == 0 else { return nil }
        return UInt16(bigEndian: address.sin_port)
    }
}
