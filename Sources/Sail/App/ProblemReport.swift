import AppKit
import OSLog

/// Help › Report a Problem… (PLAN.md §67): a mail draft to the address the release build carries
/// (`Edition.reportAddress`), with the Sail version and build, macOS, the Mac's model and chip,
/// and the end of Sail's own log: this run's unified log (subsystem com.example.sail) and the tail
/// of ~/Library/Logs/Sail/fullscreen.log. Every log line goes through `scrub` first: web addresses,
/// host names, email addresses, home folder names, anything shaped like a key, token or code are
/// removed. Never page content, passwords or history. The full text also goes on the clipboard,
/// since a mailto link can only carry so much.
@MainActor
enum ProblemReport {
    nonisolated static let maxLogLines = 300
    /// Roughly what every mail app (and Gmail in a browser) takes in a mailto link.
    static let maxMailtoLength = 24_000

    static var menuTitle: String {
        Edition.reportAddress == nil ? "Report a Problem (no address in this build)" : "Report a Problem…"
    }

    static func send(browser: Browser) {
        guard let address = Edition.reportAddress else { return }
        Task {
            let logURL = FullscreenDiagnostics.shared.logURL
            let lines = await Task.detached { collectLog(fullscreenLog: logURL, limit: maxLogLines) }.value
            let header = details()
            let subject = "Sail problem report (\(version))"
            let intro = "What happened, and what were you doing just before?\n\n\n\n"
            let full = intro + header + "\n\n--- Sail log (last \(lines.count) lines, addresses removed) ---\n" + lines.joined(separator: "\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(full, forType: .string)

            // As many of the newest log lines as fit in the link.
            var kept = lines
            var url = mailto(address, subject: subject, body: full)
            while let current = url, current.absoluteString.count > maxMailtoLength, !kept.isEmpty {
                kept.removeFirst(max(1, kept.count / 5))
                let body = intro + header + "\n\n--- Sail log (last \(kept.count) lines; the full report is on your clipboard) ---\n"
                    + kept.joined(separator: "\n")
                url = mailto(address, subject: subject, body: body)
            }
            if let url, NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
                NSWorkspace.shared.open(url)
                browser.showToast("Report copied too, in case your mail app cut it short", symbol: "envelope")
            } else {
                let alert = NSAlert()
                alert.messageText = "No mail app is set up"
                alert.informativeText = "The report is on your clipboard. Paste it into an email to \(address)."
                alert.runModal()
            }
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    /// Version, edition, macOS, model and chip. Nothing about the person or their pages.
    static func details() -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let translated = sysctlInt("sysctl.proc_translated") == 1 ? " (running under Rosetta)" : ""
        return """
        Sail \(version), \(Edition.current.rawValue) edition
        macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)
        Mac \(sysctlString("hw.model") ?? "unknown model"), \(sysctlString("machdep.cpu.brand_string") ?? "unknown chip")\(translated)
        Memory \(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) GB
        """
    }

    nonisolated static func collectLog(fullscreenLog: URL, limit: Int) -> [String] {
        var lines: [String] = []
        // This run's unified log, Sail's own subsystem only. Not the "fullscreen" category: those
        // lines are in fullscreen.log too (FullscreenDiagnostics.note writes both).
        if let store = try? OSLogStore(scope: .currentProcessIdentifier),
           let entries = try? store.getEntries(matching: NSPredicate(format: "subsystem == %@ AND category != %@", "com.example.sail", "fullscreen")) {
            let clock = DateFormatter()
            clock.dateFormat = "HH:mm:ss"
            for case let entry as OSLogEntryLog in entries {
                lines.append("\(clock.string(from: entry.date)) [\(entry.category)] \(entry.composedMessage)")
                if lines.count > limit * 2 { lines.removeFirst(limit) }
            }
        }
        lines = Array(lines.suffix(limit / 2))
        // The file log (earlier runs too, and this run's full-screen and app events).
        if let data = try? Data(contentsOf: fullscreenLog) {
            let tail = data.suffix(400_000)
            let text = String(decoding: tail, as: UTF8.self)
            let fileLines = text.split(separator: "\n", omittingEmptySubsequences: true).dropFirst().map(String.init)
            lines = ["--- fullscreen.log ---"] + Array(fileLines.suffix(limit - lines.count)) + ["--- this run's other log ---"] + lines
        }
        return lines.map(scrub)
    }

    // MARK: Scrubbing

    private nonisolated static let rules: [(NSRegularExpression, String)] = [
        // Email addresses.
        (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "<email>"),
        // Any URL with a scheme (query strings and all).
        (#"\b[A-Za-z][A-Za-z0-9+.-]*:(//|[^\s/]*\?)\S*"#, "<url>"),
        // Home folders: /Users/name → ~.
        (#"/Users/[^/\s]+"#, "~"),
        // key=value / key: value pairs for anything secret-shaped ("Authorization: Bearer x" too).
        (#"(?i)\b(token|secret|password|passwd|pwd|api[_-]?key|key|auth\w*|cookie|session\w*|sid|code|otp|client[_-]?id)\b\s*[=:]\s*(?:(?:bearer|basic|token)\s+)?("[^"]*"|\S+)"#, "$1=<removed>"),
        (#"(?i)\bbearer\s+\S+"#, "Bearer <removed>"),
        // Long runs of key-like characters (tokens, hashes, base64), and shorter ones mixing letters and digits.
        (#"[A-Za-z0-9_\-+/=]{24,}"#, "<removed>"),
        (#"\b(?=[A-Za-z0-9_\-]*[0-9])(?=[A-Za-z0-9_\-]*[A-Za-z])[A-Za-z0-9_\-]{16,}\b"#, "<removed>"),
        // A leftover query string.
        (#"\?[^\s]*="#, "?<removed>"),
        // Host names, any top-level domain (a page's site is history too), and IP addresses. File
        // names (report.pdf) go too; that's fine.
        (#"(?i)\b(?:[a-z0-9-]+\.)+(?:[a-z]{2,}|xn--[a-z0-9-]+)\b"#, "<host>"),
        (#"\b\d{1,3}(?:\.\d{1,3}){3}\b"#, "<ip>"),
        (#"(?i)\[?(?:[0-9a-f]{0,4}:){4,7}[0-9a-f]{0,4}\]?"#, "<ip>"),  // IPv6: 4+ colons, so times stay
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    nonisolated static func scrub(_ line: String) -> String {
        var text = String(line.prefix(400))
        for (rule, template) in rules {
            text = rule.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
        }
        return text
    }

    // MARK: Helpers

    private static func mailto(_ address: String, subject: String, body: String) -> URL? {
        // Every character but the unreserved ones encoded, so "&", "+", "=" and "#" stay text.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        return URL(string: "mailto:\(encode(address).replacingOccurrences(of: "%40", with: "@"))?subject=\(encode(subject))&body=\(encode(body))")
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    private static func sysctlInt(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : nil
    }
}
