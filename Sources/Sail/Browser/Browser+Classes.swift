import SwiftUI
import AppKit

/// A class in a Space: a name, an icon and colour, when it meets, and its sites. The sites are
/// ordinary tabs kept for good (like pinned tabs: they start asleep, ✕ unloads them, and they come
/// back to their saved page), so a class's sites are the same tabs every time it comes round.
@MainActor @Observable
final class SchoolClass: Identifiable {
    let id: UUID
    var name: String
    var icon: String
    var colorHex: String
    /// The bell-schedule period it meets in (nil: only its own `meetings`).
    var periodID: UUID?
    /// Its own times (with a period: extra ones, like a lab after school).
    var meetings: [ClassMeeting]
    var tabs: [Tab]

    init(id: UUID = UUID(), name: String, icon: String, colorHex: String, periodID: UUID? = nil, meetings: [ClassMeeting] = [],
         tabs: [Tab] = []) {
        self.id = id
        self.name = name
        self.icon = SpaceSymbol.from(icon)
        self.colorHex = colorHex
        self.periodID = periodID
        self.meetings = meetings
        self.tabs = tabs
    }

    var color: Color { Color(hex: colorHex) }
}

/// "Show another class" (a sub, studying early). It lasts while the schedule would show what it
/// showed when you picked it (`autoClassID`), and only on that day. Off-schedule days: all day.
struct ClassOverride: Equatable {
    var classID: UUID
    var autoClassID: UUID?
    var day: String
    /// Picked while the schedule's class was only in its lead: ends when that class starts.
    var autoStart: Date?
}

/// The classes clock: what each Space shows now, and the one timer to the next change. Also the
/// class editor's state (this toolchain has no `@State`).
@MainActor @Observable
final class ClassCenter {
    /// What each Space's schedule says right now (Space id → answer).
    var now: [UUID: ClassSchedule.Now] = [:]
    /// The class editor sheet, while it's open.
    var editing: ClassEditing?
    /// "Now" for classes. The self-test moves it.
    @ObservationIgnored var clock: () -> Date = { Date.now }
    /// The self-test's calendar (a fixed time zone); otherwise the Mac's, as it is now.
    @ObservationIgnored var calendarOverride: Calendar?
    var calendar: Calendar { calendarOverride ?? .autoupdatingCurrent }
    @ObservationIgnored var timer: Timer?
    @ObservationIgnored var observing = false
}

/// The class editor's state: which Space, which page (nil = the week), and its text fields.
@MainActor @Observable
final class ClassEditing {
    /// `selection` for the Bell Schedule page.
    static let bellPage = UUID(uuidString: "B0000000-0000-4000-8000-0000000000FF")!
    let spaceID: UUID
    var selection: UUID? {
        // Another page: the site field and its message don't follow.
        didSet { if selection != oldValue { siteText = ""; siteProblem = nil } }
    }
    var siteText = ""
    var siteProblem: String?
    /// What's typed in each time field ("<meeting key>-start"), kept as typed until it reads as a time.
    var timeDrafts: [String: String] = [:]
    /// Days off being added on the week page.
    var offFrom = Date.now
    var offTo = Date.now
    var addingDaysOff = false

    init(spaceID: UUID, selection: UUID? = nil) {
        self.spaceID = spaceID
        self.selection = selection
    }
}

extension Space {
    /// Every class's sites, in class order.
    var classTabs: [Tab] { classes.flatMap(\.tabs) }

    func schoolClass(of tab: Tab) -> SchoolClass? {
        classes.first { $0.tabs.contains { $0 === tab } }
    }

    var shownClass: SchoolClass? { classes.first { $0.id == shownClassID } }

    /// Class sites on screen now that belong to a class the sidebar isn't showing (you were on it
    /// when the bell went, or picked it in ⌘T). They keep a row, with their class's badge.
    var strayClassTabs: [Tab] {
        guard let selected = selectedTab else { return [] }
        let visible = split(containing: selected).map { tabs(in: $0) } ?? [selected]
        // A split already drawn where one of its other panes has a row stays there.
        let fixed = pinnedTabs + (classSchedule.paused ? [] : shownClass?.tabs ?? []) + today
        if visible.count > 1, visible.contains(where: { pane in fixed.contains { $0 === pane } }) { return [] }
        return visible.filter { tab in schoolClass(of: tab).map { $0.id != shownClassID } ?? false }
    }

    /// The classes in the Classes drawer: every class but the one showing above it.
    var drawerClasses: [SchoolClass] {
        classSchedule.paused ? [] : classes.filter { $0.id != shownClassID }
    }

    /// Switching to another tab packs the drawer up (you've moved on). Opening a site from the
    /// drawer keeps it open (`openFromClassDrawer`), so you can open several.
    func packUpClassDrawer() {
        guard classDrawerOpen || !openClassFolders.isEmpty else { return }
        classDrawerOpen = false
        openClassFolders = []
    }

    /// The rows of the class section, top to bottom.
    var classRows: [Tab] { (shownClass?.tabs ?? []) + strayClassTabs }

    /// Tabs in sidebar order for ⌘1–9 and next/previous tab: Pinned, the class section, Today.
    /// (A class not on screen keeps its tabs out of the way.)
    var orderedTabs: [Tab] { pinnedTabs + classRows + today }

    var classTimes: ClassSchedule.ClassTimes { classes.map { ($0.id, meetings(of: $0)) } }

    /// When a class meets: its period's times and its own.
    func meetings(of item: SchoolClass) -> [ClassMeeting] {
        classSchedule.meetings(period: item.periodID, own: item.meetings)
    }

    /// Breaks to name between classes (Lunch, Advisory), once classes use the bell schedule.
    var breakTimes: [(name: String, meetings: [ClassMeeting])] { classSchedule.breakTimes(used: classes.map(\.periodID)) }
}

extension Browser {
    // MARK: Saving

    /// What `snapshot()` saves for a Space; nil (no key) when it has never had classes.
    func classesRecord(for space: Space) -> ClassesRecord? {
        guard !space.classes.isEmpty || space.classSchedule != ClassSchedule() else { return nil }
        return ClassesRecord(schedule: space.classSchedule, classes: space.classes.map { item in
            ClassRecord(id: item.id, name: item.name, icon: item.icon, colorHex: item.colorHex, periodID: item.periodID,
                        meetings: item.meetings, sites: item.tabs.map { $0.record(history: false) })
        })
    }

    /// From `restore`, before splits are checked: rebuilds a Space's classes. Their tabs start
    /// asleep, like every restored tab. A tab id seen twice (a hand-edited file) is kept once.
    func restoreClasses(_ record: ClassesRecord?, in space: Space) {
        guard let record else { return }
        space.classSchedule = record.schedule
        var seenClasses = Set<UUID>()
        var seenTabs = Set(space.pinnedTabs.map(\.id) + space.today.map(\.id))
        space.classes = record.classes.compactMap { saved in
            guard seenClasses.insert(saved.id).inserted else { return nil }
            return SchoolClass(id: saved.id, name: saved.name, icon: saved.icon, colorHex: saved.colorHex,
                               periodID: saved.periodID, meetings: saved.meetings, tabs: saved.sites.compactMap { site in
                                   guard seenTabs.insert(site.id).inserted else { return nil }
                                   var site = site
                                   if site.pinnedURL == nil { site.pinnedURL = site.url }
                                   return makeTab(record: site, in: space)
                               })
        }
    }

    // MARK: The clock

    /// At launch: watch for anything that moves the clock (waking, clock and time-zone changes, a
    /// new day, coming back to Sail), and work out what to show. One timer, to the next change.
    func startClasses() {
        let center = classCenter
        if !center.observing {
            center.observing = true
            let workspace = NSWorkspace.shared.notificationCenter
            let names: [(NotificationCenter, Notification.Name)] = [
                (workspace, NSWorkspace.didWakeNotification),
                (workspace, NSWorkspace.screensDidWakeNotification),
                (.default, .NSSystemClockDidChange),
                (.default, .NSSystemTimeZoneDidChange),
                (.default, .NSCalendarDayChanged),
                (.default, NSApplication.didBecomeActiveNotification),
            ]
            for (notifications, name) in names {
                notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refreshClasses() }
                }
            }
        }
        refreshClasses()
    }

    /// Works out the class each Space shows now, ends an override that no longer applies, and sets
    /// the timer for the next change. Cheap: a few dates per class.
    func refreshClasses() {
        let center = classCenter
        let date = center.clock()
        let calendar = center.calendar
        let todayKey = ClassSchedule.dayKey(date, calendar: calendar)
        var soonest: Date?
        var answers: [UUID: ClassSchedule.Now] = [:]
        for space in spaces {
            guard !space.classes.isEmpty, !space.classSchedule.paused else {
                if space.shownClassID != nil { space.shownClassID = nil }
                space.classOverride = nil
                continue
            }
            let answer = space.classSchedule.now(at: date, classes: space.classTimes, breaks: space.breakTimes, calendar: calendar)
            answers[space.id] = answer
            if let override = space.classOverride,
               override.day != todayKey || !space.classes.contains(where: { $0.id == override.classID })
                || (!answer.offSchedule && override.autoClassID != answer.current?.classID)
                || (!answer.offSchedule && override.autoStart.map { date >= $0 } ?? false) {
                space.classOverride = nil
            }
            let shown = space.classOverride?.classID ?? answer.current?.classID
            if space.shownClassID != shown { space.shownClassID = shown }
            for change in [answer.nextChange, space.classOverride?.autoStart].compactMap({ $0 }) where change > date {
                soonest = min(soonest ?? change, change)
            }
        }
        if center.now != answers { center.now = answers }
        center.timer?.invalidate()
        center.timer = nil
        guard let soonest else { return }
        // A moment after the change, so "now" is past it. Timers don't run while the Mac sleeps;
        // waking refreshes (startClasses).
        let fire = Date.now.addingTimeInterval(max(soonest.timeIntervalSince(date), 0) + 0.5)
        let timer = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshClasses() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        center.timer = timer
    }

    /// What `space`'s schedule says now (as of the last refresh).
    func classNow(in space: Space) -> ClassSchedule.Now? { classCenter.now[space.id] }

    // MARK: Showing a class by hand

    /// Shows `item` (nil: back to the schedule) until the schedule moves on, or the day ends.
    func showClass(_ item: SchoolClass?, in space: Space? = nil) {
        let space = space ?? self.space
        if let item {
            let date = classCenter.clock()
            let current = space.classSchedule.now(at: date, classes: space.classTimes, calendar: classCenter.calendar).current
            let auto = current?.classID
            space.classOverride = auto == item.id ? nil
                : ClassOverride(classID: item.id, autoClassID: auto, day: ClassSchedule.dayKey(date, calendar: classCenter.calendar),
                                autoStart: current.flatMap { date < $0.start ? $0.start : nil })
        } else {
            space.classOverride = nil
        }
        refreshClasses()
    }

    /// Off-schedule days: the class after the one shown, in today's usual order.
    func showNextClassInOrder(in space: Space? = nil) {
        let space = space ?? self.space
        let order = space.classSchedule.order(on: classToday, classes: space.classTimes, calendar: classCenter.calendar)
        guard !order.isEmpty else { return }
        let index = space.shownClassID.flatMap { order.firstIndex(of: $0) }.map { ($0 + 1) % order.count } ?? 0
        showClass(space.classes.first { $0.id == order[index] }, in: space)
    }

    /// The day the class clock is on.
    var classToday: Date { classCenter.calendar.startOfDay(for: classCenter.clock()) }

    /// The school day "No School" and "Today is" act on: today, or once today's classes are over
    /// (or it's the weekend), the next school day.
    func classTargetDay(in space: Space) -> Date {
        let calendar = classCenter.calendar
        let today = classToday
        let date = classCenter.clock()
        // Whether classes meet on a day, whatever is already marked off.
        var usual = space.classSchedule
        usual.daysOff = []
        // Today, while its usual classes aren't over (a day off too, so it can be undone).
        if usual.occurrences(on: today, classes: space.classTimes, calendar: calendar).contains(where: { $0.hideAt > date }) {
            return today
        }
        for offset in 1...14 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today).map(calendar.startOfDay(for:)) else { continue }
            if !usual.occurrences(on: day, classes: space.classTimes, calendar: calendar).isEmpty { return day }
        }
        // No class times yet (a new rotation): the next weekday.
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today).map(calendar.startOfDay(for:)) ?? today
        return space.classSchedule.kind == .rotating && ClassSchedule.isWeekend(today, calendar: calendar) == false
            && space.classSchedule.anchorDay == nil ? today : space.classSchedule.nextSchoolDay(from: tomorrow, calendar: calendar)
    }

    /// "Today", "Tomorrow", a weekday within the week ("Thursday", or "Thu" short), or further off
    /// a date ("Mon, Nov 30"), for a day near the class clock's today.
    func classDayName(_ day: Date, short: Bool = false) -> String {
        let calendar = classCenter.calendar
        let days = calendar.dateComponents([.day], from: classToday, to: calendar.startOfDay(for: day)).day ?? 0
        if days == 0 { return "Today" }
        if days == 1 { return "Tomorrow" }
        var style = Date.FormatStyle.dateTime
        style.timeZone = calendar.timeZone
        if (2..<7).contains(days) { return day.formatted(style.weekday(short ? .abbreviated : .wide)) }
        return day.formatted(style.weekday(.abbreviated).month(.abbreviated).day())
    }

    func isDayOff(_ day: Date, in space: Space) -> Bool {
        space.classSchedule.isDayOff(day, calendar: classCenter.calendar)
    }

    /// "No School Today/Tomorrow" (a holiday, a field trip): no classes that day, and a rotation
    /// doesn't count it.
    func setDayOff(_ off: Bool, on day: Date, in space: Space) {
        let key = ClassSchedule.dayKey(day, calendar: classCenter.calendar)
        if off { space.classSchedule.daysOff.insert(key) } else { space.classSchedule.daysOff.remove(key) }
        trimDaysOff(in: space)
        if key == ClassSchedule.dayKey(classToday, calendar: classCenter.calendar) { space.classOverride = nil }
        refreshClasses()
        markDirty()
    }

    /// A break: every day from `from` to `to` off.
    func addDaysOff(from: Date, to: Date, in space: Space) {
        let calendar = classCenter.calendar
        var cursor = calendar.startOfDay(for: min(from, to))
        let last = calendar.startOfDay(for: max(from, to))
        var added = 0
        while cursor <= last, added < 400 {
            space.classSchedule.daysOff.insert(ClassSchedule.dayKey(cursor, calendar: calendar))
            added += 1
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor).map(calendar.startOfDay(for:)) else { break }
            cursor = next
        }
        trimDaysOff(in: space)
        refreshClasses()
        markDirty()
    }

    /// Days off long past only matter to a rotation counting from before them.
    private func trimDaysOff(in space: Space) {
        let keep = 500
        if space.classSchedule.daysOff.count > keep {
            space.classSchedule.daysOff = Set(space.classSchedule.daysOff.sorted().suffix(keep))
        }
        let today = ClassSchedule.dayKey(classToday, calendar: classCenter.calendar)
        space.classSchedule.offScheduleDays = space.classSchedule.offScheduleDays.filter { $0 >= today }
    }

    /// "Off Schedule Today" (a minimum day, finals): nothing switches by itself; you pick the class.
    func setOffSchedule(_ off: Bool, in space: Space) {
        let key = ClassSchedule.dayKey(classToday, calendar: classCenter.calendar)
        if off { space.classSchedule.offScheduleDays.insert(key) } else { space.classSchedule.offScheduleDays.remove(key) }
        trimDaysOff(in: space)
        if !off { space.classOverride = nil }
        refreshClasses()
        markDirty()
    }

    /// Off schedule today (and not a day off, which wins).
    func isOffSchedule(in space: Space) -> Bool {
        space.classSchedule.isOffSchedule(classToday, calendar: classCenter.calendar)
            && !space.classSchedule.isDayOff(classToday, calendar: classCenter.calendar)
    }

    /// Rotating schedules: "Today is B" (on a weekend or after school, the next school day).
    func setRotation(_ index: Int, on day: Date, in space: Space) {
        space.classSchedule.setRotation(index, on: day, calendar: classCenter.calendar)
        refreshClasses()
        markDirty()
    }

    func rotationIndex(on day: Date, in space: Space) -> Int? {
        space.classSchedule.rotationIndex(on: day, calendar: classCenter.calendar)
    }

    /// When `item` next meets, for "Added to Chemistry · Tue 10:05".
    func nextMeeting(of item: SchoolClass, in space: Space) -> Date? {
        let date = classCenter.clock()
        let calendar = classCenter.calendar
        for offset in 0...14 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: date)) else { continue }
            if let hit = space.classSchedule.occurrences(on: day, classes: [(item.id, space.meetings(of: item))], calendar: calendar)
                .first(where: { $0.end > date }) { return hit.start }
        }
        return nil
    }

    /// "10:05 AM", "tomorrow 8:25 AM", "Thu 10:05 AM", "Mon, Nov 30 8:25 AM".
    func classTimeText(_ date: Date) -> String {
        let time = classClockText(date)
        let day = classDayName(date, short: true)
        return day == "Today" ? time : "\(day == "Tomorrow" ? "tomorrow" : day) \(time)"
    }

    /// Just the time, in the class clock's time zone.
    func classClockText(_ date: Date) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = classCenter.calendar.timeZone
        return date.formatted(style)
    }

    /// Today's classes in their usual order (an off-schedule day's picker and Next Class).
    func classOrderToday(in space: Space) -> [SchoolClass] {
        space.classSchedule.order(on: classToday, classes: space.classTimes, calendar: classCenter.calendar)
            .compactMap { id in space.classes.first { $0.id == id } }
    }

    /// The Space a tab lives in (a split can show another Space's tab).
    func homeSpace(of tab: Tab) -> Space? { spaces.first { $0.allTabs.contains { $0 === tab } } }

    /// The selected tab, if it's this Space's own page that isn't a class site yet (Add to Class).
    var tabForAddingToClass: Tab? {
        guard let tab = selectedTab, space.allTabs.contains(where: { $0 === tab }), space.schoolClass(of: tab) == nil,
              tab.url != nil else { return nil }
        return tab
    }

    // MARK: Editing classes

    /// Opens the class editor for this Space, or (if it has none and another Space does) that one.
    func openClassEditor(in space: Space? = nil, selecting item: SchoolClass? = nil) {
        commandBar = nil
        let space = space ?? self.space
        classCenter.editing = ClassEditing(spaceID: space.id, selection: item?.id)
    }

    func closeClassEditor() {
        classCenter.editing = nil
        refreshClasses()
        markDirty()
        focusPage()
    }

    /// Any change in the editor: save it and show its effect at once.
    func classesChanged() {
        refreshClasses()
        markDirty()
    }

    static let classColors = ["#5856D6", "#30B0C7", "#34C759", "#FF9500", "#FF2D55", "#AF52DE", "#A2845E", "#007AFF", "#E0A800", "#8E8E93"]
    static let classIcons = [
        "book", "function", "flask", "atom", "globe.americas", "building.columns", "character.book.closed",
        "character.bubble", "text.quote", "x.squareroot", "sum", "leaf", "testtube.2", "books.vertical", "pencil",
        "doc.text", "music.note", "paintbrush", "camera", "figure.run", "cpu", "chevron.left.forwardslash.chevron.right",
        "wrench.and.screwdriver", "gearshape.2", "chart.bar", "dollarsign.circle", "heart", "brain.head.profile",
        "theatermasks", "graduationcap",
    ]

    /// A new class, with the next unused colour and icon. `nextPeriod`: it takes the first
    /// bell-schedule period no class has yet, and that period's name ("Period 3"), to rename.
    @discardableResult
    func addClass(in space: Space, name: String = "", nextPeriod: Bool = false) -> SchoolClass {
        let used = Set(space.classes.map(\.colorHex))
        let color = Self.classColors.first { !used.contains($0) } ?? Self.classColors[space.classes.count % Self.classColors.count]
        let usedIcons = Set(space.classes.map(\.icon))
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = (1...).first { n in !space.classes.contains { $0.name == "Class \(n)" } } ?? 1
        let period = nextPeriod ? freePeriod(in: space) : nil
        var fallback = "Class \(number)"
        if let period, !space.classes.contains(where: { $0.name == period.title }) { fallback = period.title }
        let item = SchoolClass(name: trimmed.isEmpty ? fallback : trimmed,
                               icon: Self.classIcons.first { !usedIcons.contains($0) } ?? "book", colorHex: color,
                               periodID: period?.id,
                               meetings: period == nil ? [ClassMeeting(start: 8 * 60 + 30, end: 9 * 60 + 20)] : [])
        space.classes.append(item)
        if space.classSchedule.kind == .rotating, space.classSchedule.anchorDay == nil { anchorRotationIfNeeded(in: space) }
        classesChanged()
        return item
    }

    /// The first class period (not a break) no class is in, for a new class.
    func freePeriod(in space: Space) -> BellPeriod? {
        let taken = Set(space.classes.compactMap(\.periodID))
        return space.classSchedule.periods.first { !$0.isBreak && !taken.contains($0.id) && !$0.meetings.isEmpty }
    }

    /// Sets the period a class meets in. Leaving a period keeps its times as the class's own (so
    /// nothing is lost and they can be changed); taking one drops own times it already has or not set to any day.
    func setPeriod(_ period: BellPeriod?, of item: SchoolClass, in space: Space) {
        guard item.periodID != period?.id else { return }
        if let old = space.classSchedule.period(item.periodID), period == nil {
            item.meetings = old.meetings + item.meetings
        }
        if let period {
            // Own times the period already has (copied when it was set to None) aren't kept twice.
            let kind = space.classSchedule.kind
            item.meetings.removeAll { $0.days(for: kind).isEmpty || period.meetings.contains($0) }
        }
        item.periodID = period?.id
        classesChanged()
    }

    /// Removes a period from the bell schedule. A class in it keeps its times as its own.
    func deletePeriod(_ period: BellPeriod, in space: Space) {
        for item in space.classes where item.periodID == period.id {
            item.meetings = period.meetings + item.meetings
            item.periodID = nil
        }
        space.classSchedule.periods.removeAll { $0.id == period.id }
        classesChanged()
    }

    /// A new period or break on the bell schedule: the next free name, Monday to Friday (or every
    /// rotation day), 5 minutes after the last one and as long as it, to change from there.
    @discardableResult
    func addPeriod(isBreak: Bool, in space: Space) -> BellPeriod {
        let schedule = space.classSchedule
        let names = Set(schedule.periods.map(\.name))
        let name = isBreak ? ((1...).lazy.map { $0 == 1 ? "Break" : "Break \($0)" }.first { !names.contains($0) } ?? "Break")
            : String((1...).first { !names.contains(String($0)) } ?? 1)
        let last = schedule.periods.last?.meetings.first { $0.end > $0.start }
        let length = last.map { $0.end - $0.start } ?? 45
        var start = last.map { $0.end + 5 } ?? 8 * 60 + 30
        if start + length > 24 * 60 { start = 8 * 60 + 30 }
        let period = BellPeriod(name: name, isBreak: isBreak,
                                meetings: [ClassMeeting(weekdays: [2, 3, 4, 5, 6], rotationDays: Set(0..<schedule.rotationLength),
                                                        start: start, end: start + length)])
        space.classSchedule.periods.append(period)
        classesChanged()
        return period
    }

    /// Switching to a rotation starts it with today (or the next school day) as day A, until you say otherwise.
    func anchorRotationIfNeeded(in space: Space) {
        guard space.classSchedule.kind == .rotating, space.classSchedule.anchorDay == nil else { return }
        let day = space.classSchedule.nextSchoolDay(from: classToday, calendar: classCenter.calendar)
        space.classSchedule.setRotation(0, on: day, calendar: classCenter.calendar)
    }

    /// Deletes a class and its sites (one on screen moves to Today first, so no page vanishes).
    func deleteClass(_ item: SchoolClass, in space: Space) {
        for tab in item.tabs { deleteClassSite(tab) }
        space.classes.removeAll { $0 === item }
        if space.classOverride?.classID == item.id { space.classOverride = nil }
        classesChanged()
    }

    /// Removes a site from its class for good. On screen, it moves to Today instead (like Unpin).
    func deleteClassSite(_ tab: Tab) {
        guard let space = spaces.first(where: { $0.classTabs.contains { $0 === tab } }) else { return }
        if visibleTabs.contains(where: { $0 === tab }) || space.selectedTabID == tab.id {
            removeFromClass(tab)
            return
        }
        tab.sleep()
        detachFromSplits(tab)
        space.remove(tab)
        if hoveredTabID == tab.id { hoveredTabID = nil }
        extensions.controller.didCloseTab(tab)
        markDirty()
    }

    /// The site already in this class at the same address (scheme, `www.`, a fragment and a trailing
    /// slash aside), so adding it twice reuses it.
    func classSite(matching url: URL, in item: SchoolClass) -> Tab? {
        let wanted = Self.siteKey(url)
        return item.tabs.first { Self.siteKey($0.pinnedURL ?? $0.url) == wanted }
    }

    /// Adds a typed address (or a copy of an open tab's page) to a class as a sleeping site.
    /// Returns why it couldn't, or nil.
    @discardableResult
    func addClassSite(_ text: String, title: String? = nil, to item: SchoolClass, in space: Space) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "Type a site's address." }
        guard let url = Self.address(from: text), url.scheme == "https" || url.scheme == "http" || url.isFileURL else {
            return "Type a site's address, like district.schoology.com."
        }
        if classSite(matching: url, in: item) != nil { return "That site is already in \(item.name)." }
        let tab = makeTab(url: url, in: space)
        tab.pinnedURL = url
        if let title, !title.isEmpty { tab.title = title }
        item.tabs.append(tab)
        extensions.controller.didOpenTab(tab)
        markDirty()
        return nil
    }

    /// "Add to <class>" for a tab you have open (or dragged onto the class): the tab itself moves
    /// into the class, like dragging it into Pinned. A site the class already has isn't added twice.
    func addTab(_ tab: Tab, to item: SchoolClass, at index: Int? = nil) {
        guard let space = spaces.first(where: { $0.allTabs.contains { $0 === tab } }),
              space.classes.contains(where: { $0 === item }) else { return }
        if let url = tab.pinnedURL ?? tab.url, let existing = classSite(matching: url, in: item), existing !== tab {
            showToast("\(item.name) already has this site", symbol: item.icon)
            return
        }
        let wasSelected = space.selectedTabID == tab.id
        var position = index ?? item.tabs.count
        if let current = item.tabs.firstIndex(where: { $0 === tab }), current < position { position -= 1 }
        space.remove(tab, keepSplit: true)
        if tab.pinnedURL == nil { tab.pinnedURL = tab.url }
        item.tabs.insert(tab, at: min(max(position, 0), item.tabs.count))
        if wasSelected { space.selectedTabID = tab.id }
        if index == nil || space.shownClassID != item.id {
            // If the class isn't on screen, say when it is (the tab keeps a row while you're on it).
            let when = space.shownClassID == item.id ? nil : nextMeeting(of: item, in: space).map(classTimeText)
            showToast(when.map { "Added to \(item.name) · \($0)" } ?? "Added to \(item.name)", symbol: item.icon)
        }
        markDirty()
    }

    /// A site in the Classes drawer, clicked: a new tab in Today at the page the site was last on,
    /// and the class keeps its site. If that site was in a split, the new tab takes its place
    /// there (the split comes along) and the site goes back to sleep. A tab already open on that
    /// page is reused instead of opening another.
    @discardableResult
    func openFromClassDrawer(_ site: Tab) -> Tab? {
        guard let space = spaces.first(where: { $0.classTabs.contains { $0 === site } }),
              let url = site.url ?? site.pinnedURL else { return nil }
        let drawer = (space.classDrawerOpen, space.openClassFolders)
        defer {
            space.classDrawerOpen = drawer.0
            space.openClassFolders = drawer.1
        }
        let splits = spaces.flatMap(\.splits).filter { $0.tabIDs.contains(site.id) }
        if splits.isEmpty, let open = (space.pinnedTabs + space.today).first(where: { Self.siteKey($0.url) == Self.siteKey(url) }) {
            if space !== self.space { switchSpace(to: space) }
            select(open)
            return open
        }
        if space !== self.space { switchSpace(to: space) }
        let tab = makeTab(url: url, in: space)
        if site.customTitle != nil { tab.customTitle = site.customTitle }
        tab.title = site.title
        space.today.append(tab)
        extensions.controller.didOpenTab(tab)
        // The split keeps its place, with the new tab where the site was.
        for split in splits { split.tabIDs = split.tabIDs.map { $0 == site.id ? tab.id : $0 } }
        for owner in spaces where owner.selectedTabID == site.id { owner.selectedTabID = tab.id }
        activate(tab)
        if site.isAwake { site.sleep() }
        markDirty()
        return tab
    }

    /// An address without the parts that don't change the page (scheme, `www.`, a fragment, a
    /// trailing slash), to tell whether two tabs are on the same page.
    static func siteKey(_ url: URL?) -> String? {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = nil
        parts.fragment = nil
        if let host = parts.host?.lowercased() { parts.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        parts.path = path
        return parts.string
    }

    /// Takes a site out of its class; the tab moves to the top of Today (like Unpin).
    func removeFromClass(_ tab: Tab) {
        guard let space = spaces.first(where: { $0.classTabs.contains { $0 === tab } }),
              space.remove(tab, keepSplit: true) else { return }
        tab.pinnedURL = nil
        tab.lastActive = .now  // a site asleep for days isn't archived the moment it lands in Today
        space.today.insert(tab, at: 0)
        markDirty()
    }

    // MARK: ⌘T

    /// Class commands for the command bar ("classes", "show chemistry", "add tab to chemistry"…).
    func classActions() -> [CommandResult] {
        // Ids from the class, not its title: two classes can share a name.
        func action(_ title: String, _ symbol: String, id: String? = nil, _ run: @escaping () -> Void) -> CommandResult {
            CommandResult(id: "class-\(id ?? title)", icon: .symbol(symbol), title: title, detail: "Classes") { [unowned self] in
                commandBar = nil
                run()
            }
        }
        let space = self.space
        var list = [action(space.classes.isEmpty ? "Set Up Classes…" : "Edit Classes…", "calendar") { [unowned self] in
            openClassEditor(in: space)
        }]
        if space.classes.isEmpty, let other = spaces.first(where: { !$0.classes.isEmpty }) {
            list.append(action("Edit Classes in \(other.name)…", "calendar", id: "edit-\(other.id)") { [unowned self] in
                openClassEditor(in: other)
            })
        }
        guard !space.classes.isEmpty else { return list }
        if space.classSchedule.paused {
            list.append(action("Show Classes in Sidebar", "calendar") { [unowned self] in
                space.classSchedule.paused = false
                classesChanged()
            })
            return list
        }
        for item in space.classes where item.id != space.shownClassID {
            list.append(action("Show \(item.name)", item.icon, id: "show-\(item.id)") { [unowned self] in showClass(item) })
        }
        if space.classOverride != nil, !isOffSchedule(in: space) {
            list.append(action("Back to Class Schedule", "clock.arrow.circlepath") { [unowned self] in showClass(nil) })
        }
        if isOffSchedule(in: space), !classOrderToday(in: space).isEmpty {
            list.append(action("Next Class", "forward") { [unowned self] in showNextClassInOrder() })
        }
        if let tab = tabForAddingToClass {
            for item in space.classes {
                list.append(action("Add Tab to \(item.name)", "plus.rectangle.on.folder", id: "add-\(item.id)") { [unowned self] in
                    addTab(tab, to: item)
                })
            }
        }
        let day = classTargetDay(in: space)
        let name = classDayName(day)
        let off = isDayOff(day, in: space)
        list.append(action(off ? "School \(name)" : "No School \(name)", off ? "calendar" : "calendar.badge.minus") { [unowned self] in
            setDayOff(!off, on: day, in: space)
        })
        let offSchedule = isOffSchedule(in: space)
        list.append(action(offSchedule ? "Back to Usual Times Today" : "Off Schedule Today", "clock.badge.questionmark") { [unowned self] in
            setOffSchedule(!offSchedule, in: space)
        })
        return list
    }
}
