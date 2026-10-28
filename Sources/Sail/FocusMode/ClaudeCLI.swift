import Foundation
import Darwin

enum ClaudeError: LocalizedError, Equatable {
    case notFound
    case timedOut
    /// Exit status (or -1 if it never started) and the end of what it printed to stderr.
    case failed(code: Int32, stderr: String)
    case empty
    /// The task waiting for it was cancelled (the challenge closed), so the CLI was stopped.
    case cancelled

    var errorDescription: String? {
        switch self {
        case .cancelled: "Claude was stopped."

        case .notFound: "Claude isn't installed on this Mac."
        case .timedOut: "Claude took too long to answer."
        case .failed(let code, let stderr): "Claude failed (\(code))" + (stderr.isEmpty ? "." : ": \(stderr)")
        case .empty: "Claude didn't say anything."
        }
    }
}

/// Runs the Claude Code CLI headlessly for the focus challenge (writing and grading the written
/// answer). One short prompt in, one reply out; Sail never depends on it: callers fall back to the
/// offline content on any error.
enum ClaudeCLI {
    /// Haiku is fast enough for a 30–45 s budget. `--tools` takes several values, so an empty one ends
    /// it and the prompt goes on stdin (a positional prompt would be swallowed). Never `--bare`: it
    /// turns off the OAuth login the CLI uses.
    static let arguments = ["-p", "--model", "haiku", "--no-session-persistence", "--tools", ""]

    // MARK: Finding it

    /// Where `claude` lives: `SAIL_CLAUDE_PATH` if set (and only that), else the newest copy bundled
    /// with the Claude desktop app, else the usual install locations. Executables only. Cached; a
    /// cached path that stops being executable (the desktop app updated) is looked up again.
    static func locate(env: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let key = (env["SAIL_CLAUDE_PATH"] ?? "") + "\n" + (env["HOME"] ?? "")
        if let cached = cache.url(for: key), isExecutable(cached) { return cached }
        let found = search(env)
        cache.set(found, for: key)
        return found
    }

    static func resetCache() { cache.clear() }

    private static func search(_ env: [String: String]) -> URL? {
        if let override = env["SAIL_CLAUDE_PATH"], !override.isEmpty {
            let url = URL(fileURLWithPath: (override as NSString).expandingTildeInPath).resolvingSymlinksInPath()
            return isExecutable(url) ? url : nil
        }
        let home = env["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        let fm = FileManager.default
        // <ver>/<hash>/claude.app/… (current layout) or <ver>/claude.app/…, newest version first.
        let bundled = URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/Claude/claude-code", isDirectory: true)
        let app = "claude.app/Contents/MacOS/claude"
        let versions = ((try? fm.contentsOfDirectory(atPath: bundled.path)) ?? [])
            .filter { !$0.hasPrefix(".") }
            .sorted { compareVersions($0, $1) == .orderedDescending }
        for version in versions {
            let folder = bundled.appendingPathComponent(version, isDirectory: true)
            let direct = folder.appendingPathComponent(app)
            if isExecutable(direct) { return direct }
            let hashed = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .map { $0.appendingPathComponent(app) }
                .filter(isExecutable)
                .sorted { modified($0) > modified($1) }
            if let newest = hashed.first { return newest }
        }
        let others = ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        for path in others {
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            if isExecutable(url) { return url }
        }
        return nil
    }

    /// "2.1.309" vs "2.1.38": numeric, part by part; missing parts count as 0.
    static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        func parts(_ s: String) -> [Int] { s.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 } }
        let (x, y) = (parts(a), parts(b))
        for i in 0..<max(x.count, y.count) {
            let (l, r) = (i < x.count ? x[i] : 0, i < y.count ? y[i] : 0)
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    private static func isExecutable(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: url.path)
    }

    private static func modified(_ url: URL) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
    }

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: URL] = [:]

        func url(for key: String) -> URL? { lock.withLock { entries[key] } }
        func set(_ url: URL?, for key: String) { lock.withLock { entries[key] = url } }
        func clear() { lock.withLock { entries.removeAll() } }
    }

    private static let cache = Cache()

    // MARK: Running it

    /// A neutral working folder, so the CLI never picks up a project's CLAUDE.md or settings.
    static var defaultDirectory: URL {
        let env = ProcessInfo.processInfo.environment
        let base = env["SAIL_STATE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Sail", isDirectory: true)
        return base.appendingPathComponent("Claude", isDirectory: true)
    }

    /// The CLI's environment: ours, minus the variables that would make it think it's running inside
    /// another Claude Code session, with HOME present and the standard tool folders on PATH.
    static func environment(from base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        env["CLAUDECODE"] = nil
        env["CLAUDE_CODE_ENTRYPOINT"] = nil
        if (env["HOME"] ?? "").isEmpty { env["HOME"] = NSHomeDirectory() }
        let extra = "/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin"
        env["PATH"] = env["PATH"].flatMap { $0.isEmpty ? nil : $0 + ":" + extra } ?? extra
        return env
    }

    /// Sends `prompt` on stdin and returns the trimmed reply. All the waiting happens on a
    /// background queue; on timeout, or when the calling task is cancelled, the CLI gets SIGTERM,
    /// then SIGKILL 2 s later.
    static func run(prompt: String, timeout: TimeInterval, in directory: URL? = nil,
                    executable: URL? = nil) async -> Result<String, ClaudeError> {
        let handle = RunHandle()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: runBlocking(prompt: prompt, timeout: timeout, directory: directory,
                                                               executable: executable, handle: handle))
                }
            }
        } onCancel: {
            handle.cancel()
        }
    }

    /// Lets a cancelled task stop the process it started (it may not have started yet).
    private final class RunHandle: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var _cancelled = false
        var cancelled: Bool { lock.withLock { _cancelled } }

        /// False if it was cancelled before the process started: don't wait for it then.
        func attach(_ process: Process) -> Bool {
            lock.withLock {
                self.process = process
                return !_cancelled
            }
        }

        func cancel() {
            let process = lock.withLock { () -> Process? in
                _cancelled = true
                return self.process
            }
            guard let process, process.isRunning else { return }
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
    }

    /// Collects one pipe's output; `finish` fires once, at end of file.
    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var done = false

        func append(_ chunk: Data) { lock.withLock { data.append(chunk) } }
        func finish(_ group: DispatchGroup) {
            let first = lock.withLock { () -> Bool in
                defer { done = true }
                return !done
            }
            if first { group.leave() }
        }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }

    private static func runBlocking(prompt: String, timeout: TimeInterval, directory: URL?, executable: URL?,
                                    handle: RunHandle) -> Result<String, ClaudeError> {
        guard !handle.cancelled else { return .failure(.cancelled) }
        guard let url = executable ?? locate() else { return .failure(.notFound) }
        let folder = directory ?? defaultDirectory
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = url
        process.arguments = arguments
        process.environment = environment()
        process.currentDirectoryURL = folder
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        let reads = DispatchGroup()
        let out = Collector(), err = Collector()
        for (pipe, collector) in [(output, out), (errors, err)] {
            reads.enter()
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty { collector.finish(reads) } else { collector.append(chunk) }
            }
        }
        func stopReading() {
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
        }

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            stopReading()
            return .failure(.failed(code: -1, stderr: error.localizedDescription))
        }
        if !handle.attach(process) { handle.cancel() }  // cancelled while it was starting

        // Write the prompt separately so a big prompt can't deadlock against a full output pipe.
        // If the CLI exits without reading it, the write fails quietly instead of raising SIGPIPE.
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global(qos: .userInitiated).async {
            try? writer.write(contentsOf: Data(prompt.utf8))
            try? writer.close()
        }

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 2)
            }
        }
        // Output normally ends with the process; don't hang if a stray child keeps a pipe open.
        _ = reads.wait(timeout: .now() + (timedOut ? 0.5 : 2))
        stopReading()

        if handle.cancelled { return .failure(.cancelled) }
        if timedOut { return .failure(.timedOut) }
        let status = process.terminationStatus
        if status != 0 {
            let tail = String(err.text.trimmingCharacters(in: .whitespacesAndNewlines).suffix(400))
            return .failure(.failed(code: status, stderr: tail))
        }
        let reply = out.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return reply.isEmpty ? .failure(.empty) : .success(reply)
    }
}
