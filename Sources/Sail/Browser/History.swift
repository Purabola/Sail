import Foundation

/// Visited pages for one profile, in `history-<profile id>.json`. One entry per URL (with a visit
/// count), capped at 5,000 entries and 90 days. Used by the command bar.
@MainActor
final class History {
    struct Entry: Codable {
        var url: URL
        var title: String
        var visits: Int
        var lastVisit: Date
    }

    private static let maxEntries = 5000
    private static let maxAge: TimeInterval = 90 * 86400

    private var entries: [String: Entry] = [:]
    private let fileURL: URL
    private var pendingSave: Task<Void, Never>?
    private let enabled: Bool

    init(fileURL: URL, enabled: Bool = true) {
        self.fileURL = fileURL
        self.enabled = enabled
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if enabled, let data = try? Data(contentsOf: fileURL) {
            guard let list = try? decoder.decode([Entry].self, from: data) else {
                Store.setAside(fileURL)  // the next save would otherwise erase it
                return
            }
            let cutoff = Date.now.addingTimeInterval(-Self.maxAge)
            for entry in list where entry.lastVisit > cutoff {
                entries[entry.url.absoluteString] = entry
            }
        }
    }

    func record(_ url: URL, title: String) {
        guard enabled, url.scheme == "https" || url.scheme == "http" else { return }
        completionCache = [:]
        let key = url.absoluteString
        var entry = entries[key] ?? Entry(url: url, title: title, visits: 0, lastVisit: .now)
        entry.visits += 1
        entry.lastVisit = .now
        if !title.isEmpty { entry.title = title }
        entries[key] = entry
        scheduleSave()
    }

    /// Best matches for the command bar: more visits and more recent rank higher.
    func search(_ query: String, limit: Int) -> [Entry] {
        let q = query.lowercased()
        let now = Date.now
        return entries.values
            .filter { $0.title.lowercased().contains(q) || $0.url.absoluteString.lowercased().contains(q) }
            .sorted { score($0, now) > score($1, now) }
            .prefix(limit)
            .map { $0 }
    }

    private func score(_ entry: Entry, _ now: Date) -> Double {
        let days = now.timeIntervalSince(entry.lastVisit) / 86400
        return Double(entry.visits) / (1 + days)
    }

    /// Visits for the History window, newest first.
    func recent(matching query: String, limit: Int = 500) -> [Entry] {
        let q = query.lowercased()
        return entries.values
            .filter { q.isEmpty || $0.title.lowercased().contains(q) || $0.url.absoluteString.lowercased().contains(q) }
            .sorted { $0.lastVisit > $1.lastVisit }
            .prefix(limit)
            .map { $0 }
    }

    func remove(_ url: URL) {
        entries[url.absoluteString] = nil
        completionCache = [:]
        scheduleSave()
    }

    /// The best visited site starting with what's typed ("yout" → "youtube.com"), for ⌘T.
    func completion(for prefix: String) -> String? {
        let p = prefix.lowercased()
        // Asked on every keystroke and redraw of ⌘T: remember answers until history changes.
        if let cached = completionCache[p] { return cached }
        let answer = computeCompletion(p)
        completionCache[p] = answer
        return answer
    }

    private var completionCache: [String: String?] = [:]

    private func computeCompletion(_ p: String) -> String? {
        guard p.count >= 2 else { return nil }
        var best: (host: String, score: Double)?
        let now = Date.now
        for entry in entries.values {
            guard var host = entry.url.host()?.lowercased() else { continue }
            if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
            guard host.hasPrefix(p) else { continue }
            let score = score(entry, now)
            if best == nil || score > best!.score { best = (host, score) }
        }
        return best?.host
    }

    /// "youtube.com" → "www.youtube.com" when that's the address you've actually been visiting, so
    /// a typed domain goes straight there instead of through the site's redirect (as other
    /// browsers' address bars do). YouTube's redirect from youtube.com sometimes stalled the page
    /// or loaded it signed out.
    func preferredHost(for host: String) -> String {
        let host = host.lowercased()
        guard !host.hasPrefix("www.") else { return host }
        var plain = 0, www = 0
        for entry in entries.values {
            switch entry.url.host()?.lowercased() {
            case host: plain += entry.visits
            case "www." + host: www += entry.visits
            default: break
            }
        }
        return www > plain ? "www." + host : host
    }

    func clear() {
        entries.removeAll()
        completionCache = [:]
        saveNow()
    }

    /// History writes are batched: at most one a minute, and only after a change (the whole list
    /// is rewritten each time; PLAN.md §71). Quit writes at once.
    private func scheduleSave() {
        guard pendingSave == nil else { return }
        pendingSave = Task {
            try? await Task.sleep(for: .seconds(60))
            saveNow()
        }
    }

    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        guard enabled else { return }
        // The file keeps the newest 5,000; so does memory (a little over, to sort only now and then).
        if entries.count > Self.maxEntries + 500 {
            let keep = entries.values.sorted { $0.lastVisit > $1.lastVisit }.prefix(Self.maxEntries)
            entries = Dictionary(keep.map { ($0.url.absoluteString, $0) }, uniquingKeysWith: { a, _ in a })
            completionCache = [:]
        }
        // Sorting and encoding up to 5,000 entries happens off the main thread (it showed up as
        // a hitch while typing or loading); writes stay in order.
        let values = Array(entries.values)
        let url = fileURL
        let maxEntries = Self.maxEntries
        Self.writer.async {
            var list = values.sorted { $0.lastVisit > $1.lastVisit }
            if list.count > maxEntries { list = Array(list.prefix(maxEntries)) }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try? encoder.encode(list).write(to: url, options: .atomic)
        }
    }

    private static let writer = DispatchQueue(label: "sail.history.writer")

    /// Waits for pending history writes (on quit).
    static func flush() { writer.sync {} }
}
