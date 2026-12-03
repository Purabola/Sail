import Foundation

/// One focus: what you're working on, how long, when the breaks are, and which sites rest
/// meanwhile. Everything on screen (countdown, phase, timeline) is worked out from these dates,
/// so nothing ticks in the saved state and a quit or relaunch picks up exactly where it was.
struct FocusSession: Codable, Equatable {
    var id = UUID()
    /// What it's shown as: the typed focus, or else the picked tasks (`label`).
    var task: String
    /// An SF Symbol, like the Space icons (Sail has no emoji in its chrome).
    var icon: String
    var start: Date
    /// Total focus time wanted, breaks not included.
    var focusMinutes: Int
    /// Minutes of focus between planned breaks; nil = no breaks.
    var breakEvery: Int?
    /// Planned break length.
    var breakMinutes: Int
    /// Sites resting during focus blocks ("youtube.com"), copied at the start so editing Settings
    /// mid-focus can't unblock anything.
    var blocklist: [String]
    /// Unplanned breaks taken (after the challenge): the focus clock stops during them.
    var pauses: [FocusPause] = []
    /// Planned breaks you came back from early ("Back to focus"), by break number (0 = first).
    var breaksEndedEarly: [Int: Date] = [:]
    var endedAt: Date?
    var endedEarly = false
    /// Other apps during this focus (PLAN.md section 70): the bank, passes and gate log. Nil when
    /// the gate was off at the start.
    var gate: FocusGate?

    init(task: String, icon: String, start: Date, focusMinutes: Int, breakEvery: Int?, breakMinutes: Int,
        self.task = task
        self.tasks = tasks
        self.icon = icon
        self.start = start
        self.focusMinutes = focusMinutes
        self.breakEvery = breakEvery
        self.breakMinutes = breakMinutes
        self.blocklist = blocklist
    }

    // A saved session with an odd or missing field still loads (with that part at its default),
    // so a focus survives Sail updates.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        task = (try? c.decodeIfPresent(String.self, forKey: .task)) ?? ""
        icon = FocusStyle.symbol((try? c.decodeIfPresent(String.self, forKey: .icon)) ?? nil)
        start = try c.decode(Date.self, forKey: .start)
        focusMinutes = try c.decode(Int.self, forKey: .focusMinutes)
        breakEvery = (try? c.decodeIfPresent(Int.self, forKey: .breakEvery)) ?? nil
        breakMinutes = (try? c.decodeIfPresent(Int.self, forKey: .breakMinutes)) ?? 5
        blocklist = (try? c.decodeIfPresent([String].self, forKey: .blocklist)) ?? []
        pauses = (try? c.decodeIfPresent([FocusPause].self, forKey: .pauses)) ?? []
        breaksEndedEarly = (try? c.decodeIfPresent([Int: Date].self, forKey: .breaksEndedEarly)) ?? [:]
        endedAt = (try? c.decodeIfPresent(Date.self, forKey: .endedAt)) ?? nil
        endedEarly = (try? c.decodeIfPresent(Bool.self, forKey: .endedEarly)) ?? false
        gate = (try? c.decodeIfPresent(FocusGate.self, forKey: .gate)) ?? nil
    }

    /// Focus minutes per block: `breakEvery`-sized chunks, the remainder a shorter last block
    /// (60 every 25 → 25, 25, 10). No breaks: one block.
    var blocks: [Int] {
        guard let every = breakEvery, every > 0, every < focusMinutes else { return [max(focusMinutes, 1)] }
        var left = focusMinutes
        var result: [Int] = []
        while left > 0 {
            result.append(min(every, left))
            left -= every
        }
        return result
    }

    /// The whole session laid out on the clock: focus blocks, planned breaks between them (never
    /// after the last), and unplanned breaks, which push everything after them later.
    func segments() -> [FocusSegment] {
        let pauses = pauses.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        let blocks = blocks
        var result: [FocusSegment] = []
        var time = start
        for (index, minutes) in blocks.enumerated() {
            var remaining = TimeInterval(minutes * 60)
            while remaining > 0.5 {
                // An unplanned break that starts before this stretch of focus would end.
                if let pause = pauses.first(where: { $0.end > time && $0.start < time + remaining }) {
                    let pauseStart = max(pause.start, time)
                    if pauseStart > time {
                        result.append(FocusSegment(kind: .focus, block: index, start: time, end: pauseStart))
                        remaining -= pauseStart.timeIntervalSince(time)
                    }
                    result.append(FocusSegment(kind: .unplannedBreak, block: index, start: pauseStart, end: pause.end))
                    time = pause.end
                } else {
                    result.append(FocusSegment(kind: .focus, block: index, start: time, end: time + remaining))
                    time += remaining
                    remaining = 0
                }
            }
            if index < blocks.count - 1 {
                var end = time + TimeInterval(breakMinutes * 60)
                if let early = breaksEndedEarly[index], early < end { end = max(early, time) }
                result.append(FocusSegment(kind: .plannedBreak, block: index, start: time, end: end))
                time = end
            }
        }
        return result
    }

    /// Where the session is at `now`.
    func phase(at now: Date) -> FocusPhase {
        if endedAt != nil { return .finished }
        let segments = segments()
        let count = blocks.count
        guard let first = segments.first, now >= first.start else {
            return .focus(block: 1, of: count, until: segments.first?.end ?? start)
        }
        guard let current = segments.first(where: { now >= $0.start && now < $0.end }) else { return .finished }
        switch current.kind {
        case .focus: return .focus(block: current.block + 1, of: count, until: current.end)
        case .plannedBreak: return .plannedBreak(until: current.end)
        case .unplannedBreak: return .unplannedBreak(until: current.end)
        }
    }

    /// Focus time done by `now` (breaks don't count).
    func focusDone(at now: Date) -> TimeInterval {
        let last = endedAt.map { min($0, now) } ?? now
        return segments().filter { $0.kind == .focus }.reduce(0) { total, segment in
            total + max(0, min(segment.end, last).timeIntervalSince(segment.start))
        }
    }

    /// When it ends: the planned end, breaks and unplanned breaks included (or when it was ended).
    func end() -> Date {
        endedAt ?? segments().last?.end ?? start
    }

    /// The next time blocked sites open again: the next planned break, or the end.
    func sitesOpen(after now: Date) -> (date: Date, isBreak: Bool) {
        if let next = segments().first(where: { $0.kind != .focus && $0.start >= now }) {
            return (next.start, true)
        }
        return (end(), false)
    }

    /// Whether `url`'s site is on the list. "youtube.com" covers m.youtube.com too; "www." is
    /// ignored. Hosts only (a list entry can't be a path), so pushState can never reach a blocked
    /// page and only real navigations need checking.
    /// A fully qualified host ("youtube.com.", which sites serve too) counts as the same site.
    @MainActor static func blocks(_ url: URL?, list: [String]) -> Bool {
        guard let scheme = url?.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let site = ContentBlocker.siteKey(url) else { return false }
        func trimmed(_ host: String) -> String {
            var host = host.lowercased()
            while host.hasSuffix(".") { host.removeLast() }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        let key = trimmed(site)
        guard !key.isEmpty else { return false }
        return list.contains { listed in
            let entry = trimmed(listed)
            return ([entry] + (siteAliases[entry] ?? [])).contains { entry in
                !entry.isEmpty && (key == entry || key.hasSuffix("." + entry))
            }
        }
    }

    /// Other domains that serve the same site: listing the site rests these too.
    static let siteAliases: [String: [String]] = ["youtube.com": ["youtube-nocookie.com"]]

    /// "https://www.YouTube.com/watch" or "youtube.com/" → "youtube.com". Nil for something that
    /// isn't a site.
    static func normalizedSite(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let range = text.range(of: "://") { text = String(text[range.upperBound...]) }
        text = String(text.prefix { $0 != "/" && $0 != "?" && $0 != "#" && $0 != ":" })
        if text.hasPrefix("www.") { text.removeFirst(4) }
        guard text.contains("."), !text.hasPrefix("."), !text.hasSuffix("."),
              text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else { return nil }
        return text
    }

    /// The typed focus if there is one, else the picked tasks: "Essay", "Essay and Lab report",
    /// "Essay and 2 more"; with neither, "Focus".
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        switch tasks.count {
        case 0: return "Focus"
        case 1: return tasks[0].title
        case 2: return "\(tasks[0].title) and \(tasks[1].title)"
        default: return "\(tasks[0].title) and \(tasks.count - 1) more"
        }
    }

    /// Whether the picked tasks are worth listing under the focus's name (not when the name is
    /// just the one task).
    var listsTasks: Bool { tasks.count > 1 || (tasks.count == 1 && task != tasks[0].title) }

    static let defaultBlocklist = ["youtube.com", "youtu.be", "reddit.com", "instagram.com", "tiktok.com",
                                   "x.com", "twitter.com", "facebook.com", "netflix.com", "twitch.tv"]
}

/// An unplanned break: the focus clock stops from `start` to `end`.
struct FocusPause: Codable, Equatable {
    var start: Date
    var end: Date
}

/// One stretch of the timeline. `block` is the focus block it belongs to (a break: the block before it).
struct FocusSegment: Equatable {
    enum Kind { case focus, plannedBreak, unplannedBreak }
    let kind: Kind
    let block: Int
    let start: Date
    let end: Date
}

enum FocusPhase: Equatable {
    case focus(block: Int, of: Int, until: Date)
    case plannedBreak(until: Date)
    case unplannedBreak(until: Date)
    case finished

    var isFocus: Bool { if case .focus = self { true } else { false } }
    var isBreak: Bool {
        switch self {
        case .plannedBreak, .unplannedBreak: true
        default: false
        }
    }
    var until: Date? {
        switch self {
        case .focus(_, _, let until), .plannedBreak(let until), .unplannedBreak(let until): until
        case .finished: nil
        }
    }
}

/// What you'd set up for a new focus (the setup sheet edits one; Settings keeps the last one).
struct FocusDraft: Equatable {
    var task = ""
    var icon = FocusStyle.icons[0]
    var minutes = 50
    /// 0 = no breaks.
    var breakEvery = 25
    var breakMinutes = 5
    /// The sites resting this time (the defaults, minus any you switched off, plus one-offs).
    var blocklist: [String] = FocusSession.defaultBlocklist
    /// Sites from Settings plus the one-offs added here, for the toggle chips.
    var offeredSites: [String] = FocusSession.defaultBlocklist
    /// Last time's focus, filled in for you: ticking a task clears it if it's still unedited.
    var prefilledTask = ""
    // Sheet state (this toolchain has no `@State`).
    var showsSites = false
    var customMinutes = false
    var newSite = ""

    func session(start: Date) -> FocusSession {
        FocusSession(task: FocusSession.label(typed: task, tasks: tasks), icon: icon, start: start,
                     focusMinutes: min(max(minutes, 5), 240),
                     breakEvery: breakEvery > 0 ? breakEvery : nil, breakMinutes: breakMinutes,
                     blocklist: blocklist, tasks: tasks)
    }
}

/// Finished focuses, for "Today: 1 h 40 m focused". Only the last 200 are kept.
enum FocusLog {
    struct Entry: Codable, Equatable, Identifiable {
        var id = UUID()
        var task: String
        var icon: String
        var start: Date
        var end: Date
        var focusedSeconds: TimeInterval
        var unplannedBreaks: Int
        var endedEarly: Bool
        /// Where the time went (Screen Time), when it was counted.
        var screenTime: FocusScreenTime?
        /// Other apps during it (§70): "6 m from the bank · 2 asks, 1 yes · 1 appeal".
        var gateSummary: String?

        init(task: String, icon: String, start: Date, end: Date, focusedSeconds: TimeInterval,
            (self.task, self.icon, self.start, self.end) = (task, icon, start, end)
            (self.focusedSeconds, self.unplannedBreaks, self.endedEarly) = (focusedSeconds, unplannedBreaks, endedEarly)
            self.screenTime = screenTime
            self.tasks = tasks
        }

        // Entries from an early build (an emoji, no icon) still count toward today.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
            task = try c.decode(String.self, forKey: .task)
            icon = FocusStyle.symbol((try? c.decodeIfPresent(String.self, forKey: .icon)) ?? nil)
            start = try c.decode(Date.self, forKey: .start)
            end = try c.decode(Date.self, forKey: .end)
            focusedSeconds = try c.decode(TimeInterval.self, forKey: .focusedSeconds)
            unplannedBreaks = (try? c.decodeIfPresent(Int.self, forKey: .unplannedBreaks)) ?? 0
            endedEarly = (try? c.decodeIfPresent(Bool.self, forKey: .endedEarly)) ?? false
            screenTime = try? c.decodeIfPresent(FocusScreenTime.self, forKey: .screenTime)
            gateSummary = (try? c.decodeIfPresent(String.self, forKey: .gateSummary)) ?? nil
        }
    }

    static let limit = 200

    static func entry(for session: FocusSession, at now: Date) -> Entry {
        Entry(task: session.task, icon: session.icon, start: session.start, end: min(session.end(), now),
              focusedSeconds: session.focusDone(at: now), unplannedBreaks: session.pauses.count,
              endedEarly: session.endedEarly, tasks: session.tasks)
    }

    /// Focus time from entries that started today (plus a running session's, by the same rule, so a
    /// focus crossing midnight doesn't count today while it runs and drop out when it ends).
    static func focusedToday(_ entries: [Entry], running: FocusSession?, now: Date,
                             calendar: Calendar = .current) -> TimeInterval {
        let done = entries.filter { calendar.isDate($0.start, inSameDayAs: now) }.reduce(0) { $0 + $1.focusedSeconds }
        guard let running, calendar.isDate(running.start, inSameDayAs: now) else { return done }
        return done + running.focusDone(at: now)
    }

    /// "1 h 40 m", "25 m", "0 m".
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes >= 60 { return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) m" }
        return "\(minutes) m"
    }
}
