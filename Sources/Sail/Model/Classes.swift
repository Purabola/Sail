import Foundation

// Classes: groups of sites that show in the sidebar, below Pinned, while that class meets (see
// Browser+Classes.swift and UI/ClassSection.swift). This file is plain values: what's saved, and
// the schedule maths, so it can be tested with any clock and calendar.

/// When a class meets: on some days, from `start` to `end` (minutes after midnight, end up to
/// 24:00). Weekly schedules use `weekdays` (Calendar weekdays, 1 = Sunday … 7 = Saturday); rotating
/// ones use `rotationDays` (0 = A, 1 = B, …). Both are kept, so switching between the two kinds of
/// schedule never loses either.
struct ClassMeeting: Codable, Hashable {
    var weekdays: Set<Int> = []
    var rotationDays: Set<Int> = []
    var start: Int
    var end: Int

    init(weekdays: Set<Int> = [], rotationDays: Set<Int> = [], start: Int, end: Int) {
        self.weekdays = weekdays
        self.rotationDays = rotationDays
        self.start = start
        self.end = end
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        weekdays = Set(((try? c.decodeIfPresent([Int].self, forKey: .weekdays)) ?? nil ?? []).filter { (1...7).contains($0) })
        rotationDays = Set(((try? c.decodeIfPresent([Int].self, forKey: .rotationDays)) ?? nil ?? [])
            .filter { (0..<ClassSchedule.maxRotation).contains($0) })
        start = min(max((try? c.decodeIfPresent(Int.self, forKey: .start)) ?? nil ?? 8 * 60, 0), 24 * 60 - 1)
        // An end before the start stays as saved: the editor flags it and the schedule skips it.
        end = min(max((try? c.decodeIfPresent(Int.self, forKey: .end)) ?? nil ?? start + 50, 1), 24 * 60)
    }

    /// The days this meeting is on, for the schedule's kind.
    func days(for kind: ClassSchedule.Kind) -> Set<Int> { kind == .weekly ? weekdays : rotationDays }

    mutating func setDays(_ days: Set<Int>, for kind: ClassSchedule.Kind) {
        if kind == .weekly { weekdays = days } else { rotationDays = days }
    }
}

/// A class as saved: its look, when it meets, and its sites (tabs kept for good, like pinned tabs).
struct ClassRecord: Codable {
    var id: UUID
    var name: String
    var icon: String
    var colorHex: String
    /// The bell-schedule period it is (`ClassSchedule.periods`): it meets whenever that period
    /// does, as well as at its own `meetings`. Nil: only its own times.
    var periodID: UUID?
    var meetings: [ClassMeeting]
    var sites: [TabRecord]

    init(id: UUID = UUID(), name: String, icon: String, colorHex: String, periodID: UUID? = nil, meetings: [ClassMeeting],
         sites: [TabRecord]) {
        self.id = id
        self.name = name
        self.icon = icon
        self.colorHex = colorHex
        self.periodID = periodID
        self.meetings = meetings
        self.sites = sites
    }

    // One bad meeting or site drops only that one. A class without an id throws, and `Lenient`
    // drops just that class.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil ?? "Class"
        icon = (try? c.decodeIfPresent(String.self, forKey: .icon)) ?? nil ?? "book"
        colorHex = (try? c.decodeIfPresent(String.self, forKey: .colorHex)) ?? nil ?? "#5856D6"
        periodID = (try? c.decodeIfPresent(UUID.self, forKey: .periodID)) ?? nil
        meetings = ((try? c.decodeIfPresent([Lenient<ClassMeeting>].self, forKey: .meetings)) ?? nil)?.compactMap(\.value) ?? []
        sites = ((try? c.decodeIfPresent([Lenient<TabRecord>].self, forKey: .sites)) ?? nil)?.compactMap(\.value) ?? []
    }
}

/// One block of the school's bell schedule: a period ("1"…"7") or a break (Brunch, Lunch,
/// Tutorial), with the times it meets on each kind of day. A class set to a period meets whenever
/// the period does, so a new bell schedule is one edit, not one per class.
struct BellPeriod: Codable, Hashable, Identifiable {
    var id: UUID
    var name: String
    /// A break no class takes shows by name between classes ("Lunch · until 2:10 PM").
    var isBreak: Bool
    var meetings: [ClassMeeting]

    init(id: UUID = UUID(), name: String, isBreak: Bool = false, meetings: [ClassMeeting]) {
        self.id = id
        self.name = name
        self.isBreak = isBreak
        self.meetings = meetings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil ?? "Period"
        isBreak = (try? c.decodeIfPresent(Bool.self, forKey: .isBreak)) ?? nil ?? false
        meetings = ((try? c.decodeIfPresent([Lenient<ClassMeeting>].self, forKey: .meetings)) ?? nil)?.compactMap(\.value) ?? []
    }

    /// "Period 3" for a numbered period, else its name ("Tutorial").
    var title: String { Int(name) != nil ? "Period \(name)" : name }

    /// The owner's bell schedule (Monday; Tuesday/Thursday; Wednesday/Friday), what a new Space
    /// starts with. Fixed ids, so classes can name a period before anything is saved.
    static let school: [BellPeriod] = {
        func t(_ hour: Int, _ minute: Int) -> Int { hour * 60 + minute }
        let mon: Set<Int> = [2], tueThu: Set<Int> = [3, 5], wedFri: Set<Int> = [4, 6]
        func on(_ days: Set<Int>, _ start: Int, _ end: Int) -> ClassMeeting { ClassMeeting(weekdays: days, start: start, end: end) }
        func period(_ n: Int, _ name: String, isBreak: Bool = false, _ meetings: [ClassMeeting]) -> BellPeriod {
            BellPeriod(id: UUID(uuidString: String(format: "B0000000-0000-4000-8000-%012d", n))!, name: name, isBreak: isBreak,
                       meetings: meetings)
        }
        return [
            period(1, "1", [on(mon, t(8, 30), t(9, 15)), on(tueThu, t(8, 30), t(10, 0))]),
            period(2, "2", [on(mon, t(9, 20), t(10, 5)), on(tueThu, t(10, 5), t(11, 35))]),
            period(3, "3", [on(mon, t(10, 40), t(11, 25)), on(tueThu, t(12, 0), t(13, 30))]),
            period(4, "4", [on(mon, t(11, 50), t(12, 35)), on(wedFri, t(8, 30), t(10, 5))]),
            period(5, "5", [on(mon, t(12, 40), t(13, 25)), on(wedFri, t(11, 15), t(12, 45))]),
            period(6, "6", [on(mon, t(14, 15), t(15, 0)), on(wedFri, t(13, 35), t(15, 5))]),
            period(7, "7", [on(mon, t(15, 5), t(15, 50)), on(tueThu, t(14, 20), t(15, 50))]),
            period(8, "Tutorial", isBreak: true, [on(mon, t(10, 10), t(10, 35)), on(wedFri, t(10, 10), t(10, 50))]),
            period(9, "Brunch", isBreak: true, [on(mon, t(11, 25), t(11, 40)), on(tueThu, t(11, 35), t(11, 50)),
                                                on(wedFri, t(10, 50), t(11, 5))]),
            period(10, "Lunch", isBreak: true, [on(mon, t(13, 25), t(14, 10)), on(tueThu, t(13, 30), t(14, 15)),
                                                on(wedFri, t(12, 45), t(13, 30))]),
        ]
    }()
}

/// How the days go: the same every week, or a rotation of school days (A/B, up to 6 letters), plus
/// days off and the lead time.
struct ClassSchedule: Codable, Equatable {
    enum Kind: String, Codable, LenientEnum {
        case weekly, rotating
        static let fallback = Kind.weekly
    }

    var kind = Kind.weekly
    /// Rotating: how many days in the rotation (2 = A/B days).
    var rotationLength = 2
    /// Rotating: `anchorDay` ("2026-11-03") was rotation day `anchorIndex`. Counting goes by school
    /// days from there: Monday to Friday, except days off. Nil until you say which day today is.
    var anchorDay: String?
    var anchorIndex = 0
    /// Minutes before a class starts that its sites show up (so they're there as you walk in). It
    /// only fills free time: a class you're still in keeps its sites until it ends.
    var leadMinutes = 5
    /// Days with no school (a holiday, a break): no classes, and a rotation doesn't count them.
    var daysOff: Set<String> = []
    /// Days off the usual times (a minimum day, finals): nothing switches by itself; you pick the class.
    var offScheduleDays: Set<String> = []
    /// Off: the section stays out of the sidebar (summer); class sites are still in ⌘T.
    var paused = false
    /// The bell schedule: periods classes can be set to, and breaks. Starts as the school's.
    var periods = BellPeriod.school

    static let leadChoices = [0, 2, 5, 10]
    static let maxRotation = 6
    /// A class you just left stays up through a passing period this short, until the next one shows.
    static let passingMinutes = 15

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ClassSchedule()
        kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? nil ?? defaults.kind
        rotationLength = min(max((try? c.decodeIfPresent(Int.self, forKey: .rotationLength)) ?? nil ?? 2, 2), Self.maxRotation)
        anchorDay = ((try? c.decodeIfPresent(String.self, forKey: .anchorDay)) ?? nil).flatMap { Self.parseDay($0) == nil ? nil : $0 }
        anchorIndex = min(max((try? c.decodeIfPresent(Int.self, forKey: .anchorIndex)) ?? nil ?? 0, 0), rotationLength - 1)
        leadMinutes = min(max((try? c.decodeIfPresent(Int.self, forKey: .leadMinutes)) ?? nil ?? defaults.leadMinutes, 0), 30)
        daysOff = Set(((try? c.decodeIfPresent([String].self, forKey: .daysOff)) ?? nil ?? []).filter { Self.parseDay($0) != nil })
        offScheduleDays = Set(((try? c.decodeIfPresent([String].self, forKey: .offScheduleDays)) ?? nil ?? [])
            .filter { Self.parseDay($0) != nil })
        paused = (try? c.decodeIfPresent(Bool.self, forKey: .paused)) ?? nil ?? false
        // Saved before bell schedules: the school's. Saved empty (all removed): stays empty.
        if c.contains(.periods) {
            periods = ((try? c.decode([Lenient<BellPeriod>].self, forKey: .periods)) ?? []).compactMap(\.value)
        }
    }

    // MARK: Bell schedule

    func period(_ id: UUID?) -> BellPeriod? { id.flatMap { id in periods.first { $0.id == id } } }

    /// When a class meets: its period's times, then its own.
    func meetings(period id: UUID?, own: [ClassMeeting]) -> [ClassMeeting] {
        (period(id)?.meetings ?? []) + own
    }

    /// Breaks to name between classes: only once some class uses the bell schedule, and only
    /// breaks no class has taken (a class can meet in Tutorial).
    func breakTimes(used: [UUID?]) -> [(name: String, meetings: [ClassMeeting])] {
        let taken = Set(used.compactMap { $0 })
        guard periods.contains(where: { taken.contains($0.id) }) else { return [] }
        return periods.filter { $0.isBreak && !taken.contains($0.id) }.map { ($0.name, $0.meetings) }
    }

    // MARK: Days

    /// "2026-11-03" for the calendar day `date` falls on (midnight to midnight, in `calendar`'s zone).
    static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func parseDay(_ key: String) -> DateComponents? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        // Noon: every day has one, whatever a time-zone change does to midnight.
        return DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)
    }

    /// The start of the day a key names.
    static func day(_ key: String, calendar: Calendar) -> Date? {
        parseDay(key).flatMap { calendar.date(from: $0) }.map(calendar.startOfDay(for:))
    }

    static func isWeekend(_ day: Date, calendar: Calendar) -> Bool {
        let weekday = calendar.component(.weekday, from: day)
        return weekday == 1 || weekday == 7
    }

    func isDayOff(_ day: Date, calendar: Calendar) -> Bool {
        daysOff.contains(Self.dayKey(day, calendar: calendar))
    }

    func isOffSchedule(_ day: Date, calendar: Calendar) -> Bool {
        offScheduleDays.contains(Self.dayKey(day, calendar: calendar))
    }

    /// A day classes can meet: weekly, any day not off; rotating, Monday to Friday not off.
    func isSchoolDay(_ day: Date, calendar: Calendar) -> Bool {
        if isDayOff(day, calendar: calendar) { return false }
        return kind == .weekly || !Self.isWeekend(day, calendar: calendar)
    }

    /// Rotating: which rotation day `day` is (0 = A), or nil on a weekend, a day off, or before
    /// you've said which day it is.
    func rotationIndex(on day: Date, calendar: Calendar) -> Int? {
        guard kind == .rotating, !Self.isWeekend(day, calendar: calendar), !isDayOff(day, calendar: calendar),
              let anchor = anchorDay.flatMap({ Self.day($0, calendar: calendar) }) else { return nil }
        let start = calendar.startOfDay(for: day)
        // School days after the earlier of the two, up to and including the later one.
        let (from, to) = anchor <= start ? (anchor, start) : (start, anchor)
        let count = schoolDays(after: from, through: to, calendar: calendar)
        let signed = anchor <= start ? count : -count
        let n = max(rotationLength, 2)
        return ((anchorIndex + signed) % n + n) % n
    }

    /// Weekdays in (from, to] that aren't days off. Whole weeks are counted, not walked, so an
    /// anchor set long ago costs nothing.
    private func schoolDays(after from: Date, through to: Date, calendar: Calendar) -> Int {
        let span = max(calendar.dateComponents([.day], from: from, to: to).day ?? 0, 0)
        var count = span / 7 * 5
        var cursor = calendar.date(byAdding: .day, value: span / 7 * 7, to: from) ?? from
        for _ in 0..<(span % 7) {
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor) ?? cursor
            if !Self.isWeekend(cursor, calendar: calendar) { count += 1 }
        }
        let fromKey = Self.dayKey(from, calendar: calendar), toKey = Self.dayKey(to, calendar: calendar)
        let off = daysOff.filter { key in
            guard key > fromKey, key <= toKey, let date = Self.day(key, calendar: calendar) else { return false }
            return !Self.isWeekend(date, calendar: calendar)
        }
        return count - off.count
    }

    /// The code meetings are matched against: the weekday, or the rotation day. Nil: no school.
    func dayCode(on day: Date, calendar: Calendar) -> Int? {
        guard isSchoolDay(day, calendar: calendar) else { return nil }
        switch kind {
        case .weekly: return calendar.component(.weekday, from: day)
        case .rotating: return rotationIndex(on: day, calendar: calendar)
        }
    }

    /// "Today is B" (or, on a weekend, "the next school day is B"): anchors the rotation there.
    mutating func setRotation(_ index: Int, on day: Date, calendar: Calendar) {
        // Never a weekend: "Saturday is A" means the next school day is.
        var day = day
        if Self.isWeekend(day, calendar: calendar) { day = nextSchoolDay(from: day, calendar: calendar) }
        let key = Self.dayKey(day, calendar: calendar)
        anchorDay = key
        anchorIndex = min(max(index, 0), rotationLength - 1)
        daysOff.remove(key)
    }

    /// `from` if it's a weekday that isn't off, else the next one (for "Today is…" on a weekend).
    func nextSchoolDay(from day: Date, calendar: Calendar) -> Date {
        var cursor = calendar.startOfDay(for: day)
        for _ in 0..<370 {
            if !Self.isWeekend(cursor, calendar: calendar) && !isDayOff(cursor, calendar: calendar) { return cursor }
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor).map(calendar.startOfDay(for:)) ?? cursor
        }
        return calendar.startOfDay(for: day)
    }

    static func rotationName(_ index: Int) -> String {
        String(UnicodeScalar(UInt8(65 + min(max(index, 0), 25))))
    }

    // MARK: What's on

    /// One class meeting on one day.
    struct Occurrence: Equatable {
        var classID: UUID
        var start: Date
        var end: Date
        /// When its sites show: up to `leadMinutes` before it starts, never before a class that's
        /// still going ends.
        var showFrom: Date
        /// When they go: the end, or (with a short passing period) when the next class shows.
        var hideAt: Date
    }

    /// The schedule at one moment.
    struct Now: Equatable {
        /// The class to show: one meeting now, else one you just left (passing period), else one
        /// about to start. Nil on an off-schedule day.
        var current: Occurrence?
        /// The next meeting that starts after now (not the current one).
        var next: Occurrence?
        /// The next moment this answer can change, at most the next midnight.
        var nextChange: Date?
        /// Today is a day off the usual times: nothing is chosen by itself.
        var offSchedule = false
        /// A break in the bell schedule going on now ("Lunch"), and when it ends.
        var breakName: String?
        var breakEnd: Date?
    }

    typealias ClassTimes = [(id: UUID, meetings: [ClassMeeting])]

    /// Every meeting on `day`, by start time (classes are id + meetings, in the order they're listed).
    func occurrences(on day: Date, classes: ClassTimes, calendar: Calendar) -> [Occurrence] {
        guard let code = dayCode(on: day, calendar: calendar) else { return [] }
        let midnight = calendar.startOfDay(for: day)
        let parts = calendar.dateComponents([.year, .month, .day], from: midnight)
        func at(_ minutes: Int) -> Date? {
            if minutes >= 24 * 60 { return calendar.date(byAdding: .day, value: 1, to: midnight).map(calendar.startOfDay(for:)) }
            var time = parts
            time.hour = minutes / 60
            time.minute = minutes % 60
            return calendar.date(from: time)
        }
        var list: [Occurrence] = []
        for item in classes {
            for meeting in item.meetings where meeting.end > meeting.start && meeting.days(for: kind).contains(code) {
                guard let start = at(meeting.start), let end = at(meeting.end), end > start else { continue }
                list.append(Occurrence(classID: item.id, start: start, end: end,
                                       showFrom: start.addingTimeInterval(-Double(leadMinutes) * 60), hideAt: end))
            }
        }
        list.sort { $0.start < $1.start }  // stable: same start keeps list order
        // The lead never cuts into a class that's still going: it starts once that one ends.
        for i in list.indices {
            for j in list.indices where list[j].start < list[i].start && list[j].end > list[i].showFrom {
                list[i].showFrom = min(max(list[i].showFrom, list[j].end), list[i].start)
            }
        }
        // A short passing period keeps the class you left until the next one shows.
        for i in list.indices {
            guard let next = list.indices.filter({ list[$0].start >= list[i].end }).map({ list[$0] })
                .min(by: { $0.showFrom < $1.showFrom }) else { continue }
            if next.showFrom > list[i].end, next.start.timeIntervalSince(list[i].end) <= Double(Self.passingMinutes) * 60 {
                list[i].hideAt = next.showFrom
            }
        }
        return list
    }

    func now(at date: Date, classes: ClassTimes, breaks: [(name: String, meetings: [ClassMeeting])] = [],
             calendar: Calendar = .current) -> Now {
        let today = calendar.startOfDay(for: date)
        var all: [Occurrence] = []
        for offset in 0...14 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            all += occurrences(on: day, classes: classes, calendar: calendar)
        }
        let midnight = calendar.date(byAdding: .day, value: 1, to: today).map(calendar.startOfDay(for:))
        let offSchedule = isOffSchedule(today, calendar: calendar) && !isDayOff(today, calendar: calendar)
        // A class meeting now wins (the latest to start, if two overlap); then one you just left;
        // then one about to start (the soonest).
        let running = all.filter { $0.start <= date && date < $0.end }.max { $0.start < $1.start }
        let passing = all.filter { $0.end <= date && date < $0.hideAt }.max { $0.end < $1.end }
        let leading = all.filter { $0.showFrom <= date && date < $0.start }.min { $0.start < $1.start }
        let current = offSchedule ? nil : running ?? passing ?? leading
        let next = all.filter { $0.start > date && $0 != current }.min { $0.start < $1.start }
        // Off schedule, only starts matter (so "next" stays right); nothing is shown by itself.
        // Breaks only name the time between classes; they never show or hide anything.
        let breakIDs = breaks.map { _ in UUID() }
        let todaysBreaks = offSchedule ? [] : occurrences(on: today, classes: zip(breakIDs, breaks).map { ($0, $1.meetings) }, calendar: calendar)
        let inBreak = todaysBreaks.filter { $0.start <= date && date < $0.end }.max { $0.start < $1.start }
        let boundary = (offSchedule ? all.map(\.start) : all.flatMap { [$0.showFrom, $0.start, $0.end, $0.hideAt] }
                        + todaysBreaks.flatMap { [$0.start, $0.end] })
            .filter { $0 > date }.min()
        let nextChange = [boundary, midnight].compactMap { $0 }.min()
        return Now(current: current, next: next, nextChange: nextChange, offSchedule: offSchedule,
                   breakName: inBreak.flatMap { hit in breakIDs.firstIndex(of: hit.classID).map { breaks[$0].name } },
                   breakEnd: inBreak?.end)
    }

    /// Today's classes in the order they meet (each once), for an off-schedule day's picker.
    func order(on day: Date, classes: ClassTimes, calendar: Calendar) -> [UUID] {
        var seen = Set<UUID>()
        var schedule = self
        schedule.offScheduleDays = []
        return schedule.occurrences(on: day, classes: classes, calendar: calendar).compactMap { seen.insert($0.classID).inserted ? $0.classID : nil }
    }
}

/// A Space's classes as saved in state.json (`SpaceRecord.classes`). Reading never fails: anything
/// unreadable falls back to defaults, so a bad class can't make Sail lose every tab.
struct ClassesRecord: Codable {
    var schedule = ClassSchedule()
    var classes: [ClassRecord] = []

    init(schedule: ClassSchedule = ClassSchedule(), classes: [ClassRecord] = []) {
        self.schedule = schedule
        self.classes = classes
    }

    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        schedule = (try? c.decodeIfPresent(ClassSchedule.self, forKey: .schedule)) ?? nil ?? ClassSchedule()
        classes = ((try? c.decodeIfPresent([Lenient<ClassRecord>].self, forKey: .classes)) ?? nil)?.compactMap(\.value) ?? []
    }
}

/// Times typed in the class editor: "8:25", "825", "8.25", "2:30p", "14:30", "noon". Without am/pm,
/// 1–6 o'clock is the afternoon and 7–11 the morning (school hours); 12 is noon.
enum ClassTime {
    static func display(_ minutes: Int) -> String {
        let m = min(max(minutes, 0), 24 * 60)
        var parts = DateComponents()
        parts.hour = m / 60 % 24
        parts.minute = m % 60
        guard let date = Calendar.current.date(from: parts) else { return "\(m / 60):\(String(format: "%02d", m % 60))" }
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// An end time as typed, after `start`: "11:50 to 12:40" is fine as is; "6:50 to 7:40" (6:50 PM
    /// to 7:40 AM) means 7:40 PM. Typed am/pm is taken as written.
    static func end(_ text: String, after start: Int) -> Int? {
        guard let minutes = parse(text) else { return nil }
        var end = minutes == 0 ? 24 * 60 : minutes
        let saysWhich = text.lowercased().contains { $0 == "a" || $0 == "p" }
        if !saysWhich, end <= start, end + 12 * 60 > start, end + 12 * 60 <= 24 * 60 { end += 12 * 60 }
        return end
    }

    static func parse(_ value: String) -> Int? {
        var text = value.lowercased().trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "\u{202F}", with: "").replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ".", with: ":")
        if text == "noon" { return 12 * 60 }
        var meridiem: Character?
        for suffix in ["am", "pm", "a", "p"] where text.hasSuffix(suffix) {
            meridiem = suffix.first
            text.removeLast(suffix.count)
            break
        }
        let hour: Int, minute: Int
        if let colon = text.firstIndex(of: ":") {
            let after = text[text.index(after: colon)...]
            guard let h = Int(text[..<colon]), after.count == 2, let m = Int(after) else { return nil }
            (hour, minute) = (h, m)
        } else {
            guard !text.isEmpty, text.count <= 4, text.allSatisfy(\.isNumber), let number = Int(text) else { return nil }
            (hour, minute) = text.count <= 2 ? (number, 0) : (number / 100, number % 100)
        }
        guard (0...59).contains(minute) else { return nil }
        var h = hour
        switch meridiem {
        case "a":
            guard (1...12).contains(h) else { return nil }
            if h == 12 { h = 0 }
        case "p":
            guard (1...12).contains(h) else { return nil }
            if h != 12 { h += 12 }
        default:
            guard (0...23).contains(h) else { return nil }
            if (1...6).contains(h) { h += 12 }  // "2:30" in a school day is the afternoon
        }
        return h * 60 + minute
    }
}
