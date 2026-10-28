import Foundation

/// Screen Time: how long you really use Sail (per site and Space) and other apps, per day.
/// Only active time counts: see ScreenTimeTracker for what "active" means. Days run 4 a.m. to
/// 4 a.m., so a late night counts toward the evening it started. Saved in `screentime.json`.
struct ScreenTimeLog: Codable, Equatable {
    var days: [ScreenTimeDay] = []
    /// The running focus's tally, so a relaunch mid-focus carries on with it.
    var focus: FocusTally?
    /// Last known name of each Space (by ID), for Spaces deleted since.
    var spaceNames: [String: String] = [:]

    /// Totals are kept for good; which sites, for this many days.
    static let siteDays = 90

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        days = ((try? c.decodeIfPresent([Lenient<ScreenTimeDay>].self, forKey: .days)) ?? []).compactMap(\.value)
        focus = try? c.decodeIfPresent(FocusTally.self, forKey: .focus)
        spaceNames = (try? c.decodeIfPresent([String: String].self, forKey: .spaceNames)) ?? [:]
    }

    func day(_ key: String) -> ScreenTimeDay? { days.first { $0.day == key } }

    /// Adds active time from `start` to `end` to the day(s) it falls in (split at 4 a.m.).
    mutating func add(from start: Date, to end: Date, _ context: ScreenTimeContext, calendar: Calendar = .current) {
        var from = start
        while from < end {
            let boundary = Self.dayStart(of: from, calendar: calendar)
            let next = calendar.date(byAdding: .day, value: 1, to: boundary) ?? end
            let until = min(end, next)
            let key = Self.dayKey(from, calendar: calendar)
            let index = days.firstIndex { $0.day == key } ?? {
                days.append(ScreenTimeDay(day: key))
                days.sort { $0.day < $1.day }
                return days.firstIndex { $0.day == key }!
            }()
            days[index].add(until.timeIntervalSince(from), context)
            from = until
        }
    }

    /// Drops which-sites detail from days older than `siteDays` (their totals stay).
    mutating func trim(now: Date, calendar: Calendar = .current) {
        guard let cutoff = calendar.date(byAdding: .day, value: -Self.siteDays, to: Self.dayStart(of: now, calendar: calendar)) else { return }
        let cutoffKey = Self.dayKey(cutoff, calendar: calendar)
        for index in days.indices where days[index].day < cutoffKey && days[index].sites != nil {
            days[index].sites = nil
        }
    }

    /// When the Screen Time day holding `date` began: 4 a.m. that day, or the day before.
    static func dayStart(of date: Date, calendar: Calendar = .current) -> Date {
        let four = calendar.date(bySettingHour: 4, minute: 0, second: 0, of: date) ?? date
        if date >= four { return four }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: date) ?? date
        return calendar.date(bySettingHour: 4, minute: 0, second: 0, of: yesterday) ?? date
    }

    /// "2026-10-28" for the Screen Time day holding `date`.
    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: dayStart(of: date, calendar: calendar))
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The date (noon, to stay clear of DST edges) a day key stands for.
    static func date(forKey key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
}

/// What you were using: a site in a Space (nil site: Sail's own pages and windows), or another app.
enum ScreenTimeContext: Equatable {
    case sail(site: String?, space: UUID?)
    case otherApps
}

struct ScreenTimeDay: Codable, Equatable, Identifiable {
    var day: String
    var sail: TimeInterval = 0
    var otherApps: TimeInterval = 0
    /// Site → seconds. Nil once the day is older than `ScreenTimeLog.siteDays`.
    var sites: [String: TimeInterval]? = [:]
    /// Space ID → seconds.
    var spaces: [String: TimeInterval] = [:]

    var id: String { day }
    var total: TimeInterval { sail + otherApps }

    init(day: String) { self.day = day }

    mutating func add(_ seconds: TimeInterval, _ context: ScreenTimeContext) {
        guard seconds > 0 else { return }
        switch context {
        case .otherApps:
            otherApps += seconds
        case .sail(let site, let space):
            sail += seconds
            if let site { sites?[site, default: 0] += seconds }
            if let space { spaces[space.uuidString, default: 0] += seconds }
        }
    }
}

/// A running focus's own count of active time: Sail (by site) and other apps.
struct FocusTally: Codable, Equatable {
    var focusID: UUID
    var sail: TimeInterval = 0
    var otherApps: TimeInterval = 0
    var sites: [String: TimeInterval] = [:]

    init(focusID: UUID) { self.focusID = focusID }

    mutating func add(_ seconds: TimeInterval, _ context: ScreenTimeContext) {
        guard seconds > 0 else { return }
        switch context {
        case .otherApps: otherApps += seconds
        case .sail(let site, _):
            sail += seconds
            if let site { sites[site, default: 0] += seconds }
        }
    }

    /// What the end-of-focus card shows (and the focus log keeps): the top sites, time on the
    /// focus's resting sites (during breaks, since they're covered otherwise), and time away: the
    /// focus's length less its active time.
    @MainActor func summary(resting blocklist: [String], length: TimeInterval) -> FocusScreenTime {
        let top = sites.sorted { $0.value > $1.value }.prefix(5).map { FocusScreenTime.Site(site: $0.key, seconds: $0.value) }
        let resting = sites.filter { FocusSession.blocks(URL(string: "https://\($0.key)"), list: blocklist) }.values.reduce(0, +)
        return FocusScreenTime(sail: sail, otherApps: otherApps, away: max(0, length - sail - otherApps),
                               resting: resting, topSites: Array(top))
    }
}

/// A finished focus's Screen Time, kept with it in the focus log.
struct FocusScreenTime: Codable, Equatable {
    struct Site: Codable, Equatable {
        var site: String
        var seconds: TimeInterval
    }
    var sail: TimeInterval
    var otherApps: TimeInterval
    var away: TimeInterval
    var resting: TimeInterval
    var topSites: [Site]
}
