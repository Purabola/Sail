import SwiftUI
import AppKit

// Classes' developer hooks (listed in Probes.swift's header):
//   SAIL_CLASSES_TEST=1      the classes checks alone (also part of SAIL_SELFTEST), with a fake clock
//                            and a fixed time zone; leaves a School Space saved for the next one
//   SAIL_CLASSES_RELAUNCH=1  after SAIL_CLASSES_TEST, on the same SAIL_STATE_DIR: the classes, their
//                            sites, a split with a class site and the selected class site came back
// Both only with SAIL_STATE_DIR set somewhere other than the real one.

extension Browser {
    /// Pacific time, Gregorian: the self-test's days don't depend on the Mac's settings.
    static var classTestCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    static func classTestDate(_ day: String, _ hour: Int, _ minute: Int = 0) -> Date {
        let calendar = classTestCalendar
        var parts = ClassSchedule.parseDay(day)!
        parts.hour = hour
        parts.minute = minute
        return calendar.date(from: parts)!
    }

    /// A made-up bell schedule for the checks and renders: blocks Monday/Wednesday and
    /// Tuesday/Thursday, every period short on Friday.
    static let exampleBells: [BellPeriod] = {
        func t(_ hour: Int, _ minute: Int) -> Int { hour * 60 + minute }
        let monWed: Set<Int> = [2, 4], tueThu: Set<Int> = [3, 5], fri: Set<Int> = [6]
        func on(_ days: Set<Int>, _ start: Int, _ end: Int) -> ClassMeeting { ClassMeeting(weekdays: days, start: start, end: end) }
        return [
            BellPeriod(name: "1", meetings: [on(tueThu, t(8, 0), t(9, 30)), on(fri, t(8, 0), t(8, 45))]),
            BellPeriod(name: "2", meetings: [on(tueThu, t(9, 40), t(11, 10)), on(fri, t(8, 50), t(9, 35))]),
            BellPeriod(name: "3", meetings: [on(tueThu, t(12, 0), t(13, 30)), on(fri, t(9, 40), t(10, 25))]),
            BellPeriod(name: "4", meetings: [on(monWed, t(8, 0), t(9, 30)), on(fri, t(10, 45), t(11, 30))]),
            BellPeriod(name: "5", meetings: [on(monWed, t(10, 30), t(12, 0)), on(fri, t(11, 35), t(12, 20))]),
            BellPeriod(name: "6", meetings: [on(monWed, t(12, 50), t(14, 20)), on(fri, t(13, 10), t(13, 55))]),
            BellPeriod(name: "Advisory", isBreak: true, meetings: [on(monWed, t(9, 35), t(10, 5))]),
            BellPeriod(name: "Snack", isBreak: true, meetings: [on(monWed, t(10, 5), t(10, 20)), on(fri, t(10, 25), t(10, 40))]),
            BellPeriod(name: "Lunch", isBreak: true, meetings: [on(tueThu, t(11, 10), t(11, 55)), on(monWed, t(12, 0), t(12, 45)),
                                                               on(fri, t(12, 20), t(13, 5))]),
        ]
    }()

    // MARK: Self-test

    /// `keepForRelaunch`: leave the School Space (with a split and a class site selected) saved,
    /// for SAIL_CLASSES_RELAUNCH to check after a relaunch.
    func runClassesSelfTest(_ check: (Bool, String) -> Void, keepForRelaunch: Bool = false) async {
        guard store.isTestStore else {
            check(false, "classes self-test skipped: launch with SAIL_STATE_DIR=<empty dir> so real classes aren't touched")
            return
        }
        let calendar = Self.classTestCalendar
        func at(_ day: String, _ hour: Int, _ minute: Int = 0) -> Date { Self.classTestDate(day, hour, minute) }
        func m(_ hour: Int, _ minute: Int = 0) -> Int { hour * 60 + minute }
        // 2026-11-02 is a Monday, the day after the clocks went back (DST ended 2026-11-01).
        let bio = UUID(), chem = UUID(), english = UUID()
        let times: ClassSchedule.ClassTimes = [
            (bio, [ClassMeeting(weekdays: [2, 4], rotationDays: [0], start: m(8, 25), end: m(9, 55))]),
            (chem, [ClassMeeting(weekdays: [2], rotationDays: [1], start: m(10, 5), end: m(11, 35))]),
            (english, [ClassMeeting(weekdays: [2], start: m(12, 40), end: m(14, 10))]),
        ]
        var schedule = ClassSchedule()

        // The schedule, worked out from dates.
        do {
            func shown(_ date: Date, _ s: ClassSchedule = schedule) -> UUID? { s.now(at: date, classes: times, calendar: calendar).current?.classID }
            let early = schedule.now(at: at("2026-11-02", 8), classes: times, calendar: calendar)
            check(early.current == nil && early.next?.classID == bio && early.nextChange == at("2026-11-02", 8, 20),
                  "classes: before school nothing shows, next is Bio, and the clock wakes at the lead (8:20)")
            check(shown(at("2026-11-02", 8, 21)) == bio && shown(at("2026-11-02", 9)) == bio,
                  "classes: Bio shows 5 minutes early and while it meets")
            check(shown(at("2026-11-02", 9, 57)) == bio && shown(at("2026-11-02", 10, 0)) == chem,
                  "classes: a short passing period keeps Bio until Chemistry's lead (10:00)")
            check(shown(at("2026-11-02", 11, 45)) == nil
                  && schedule.now(at: at("2026-11-02", 11, 45), classes: times, calendar: calendar).next?.classID == english,
                  "classes: lunch (an hour off) shows nothing, next is English")
            var longLead = schedule
            longLead.leadMinutes = 15
            check(shown(at("2026-11-02", 9, 52), longLead) == bio && shown(at("2026-11-02", 9, 56), longLead) == chem,
                  "classes: a lead longer than the passing period never cuts into the class you're in")
            let occurrence = schedule.occurrences(on: at("2026-11-02", 12), classes: times, calendar: calendar).first
            check(occurrence?.start == at("2026-11-02", 8, 25) && calendar.component(.hour, from: occurrence!.start) == 8,
                  "classes: times are local clock times the day after DST ends")
            check(shown(at("2026-11-03", 9)) == nil && shown(at("2026-11-04", 9)) == bio,
                  "classes: weekly days (Bio Mon/Wed, nothing Tuesday)")
            let friday = schedule.now(at: at("2026-11-06", 15), classes: times, calendar: calendar)
            check(friday.next?.start == at("2026-11-09", 8, 25) && friday.nextChange == at("2026-11-07", 0),
                  "classes: Friday afternoon, next is Monday 8:25; the clock still wakes at midnight")
            var lunchLead = schedule
            lunchLead.leadMinutes = 10
            let lunchTimes: ClassSchedule.ClassTimes = [(bio, [ClassMeeting(weekdays: [2], start: m(11, 0), end: m(11, 50))]),
                                                        (chem, [ClassMeeting(weekdays: [2], start: m(12, 15), end: m(13, 0))])]
            check(lunchLead.now(at: at("2026-11-02", 11, 55), classes: lunchTimes, calendar: calendar).current == nil,
                  "classes: a 25-minute lunch isn't a passing period, even with a 10-minute lead")
            var offDay = schedule
            offDay.offScheduleDays = ["2026-11-02"]
            check(offDay.now(at: at("2026-11-02", 9), classes: times, calendar: calendar).next?.classID == chem
                  && offDay.now(at: at("2026-11-02", 9), classes: times, calendar: calendar).nextChange == at("2026-11-02", 10, 5),
                  "classes: off schedule, “next” keeps up with the clock")
            check(ClassTime.end("9:55", after: m(13)) == m(21, 55) && ClassTime.end("9:55a", after: m(13)) == m(9, 55)
                  && ClassTime.end("12:40", after: m(11, 50)) == m(12, 40) && ClassTime.end("7:40", after: m(18, 50)) == m(19, 40),
                  "classes: an end before the start reads as the afternoon unless am/pm is typed")
            let backwards = try? JSONDecoder().decode(ClassMeeting.self, from: Data(#"{"weekdays":[2],"start":600,"end":595}"#.utf8))
            check(backwards?.end == 595 && schedule.occurrences(on: at("2026-11-02", 12), classes: [(bio, [backwards!])], calendar: calendar).isEmpty,
                  "classes: a saved meeting that ends before it starts stays that way (and never meets)")
            var off = schedule
            off.daysOff = ["2026-11-02"]
            check(shown(at("2026-11-02", 9), off) == nil, "classes: a day off shows no class")
            var picked = schedule
            picked.offScheduleDays = ["2026-11-02"]
            let pickedNow = picked.now(at: at("2026-11-02", 9), classes: times, calendar: calendar)
            check(pickedNow.current == nil && pickedNow.offSchedule
                  && picked.order(on: at("2026-11-02", 9), classes: times, calendar: calendar) == [bio, chem, english],
                  "classes: an off-schedule day picks nothing itself and offers today's usual order")
        }

        // Rotating A/B days.
        do {
            var ab = ClassSchedule()
            ab.kind = .rotating
            func letter(_ day: String, _ s: ClassSchedule) -> String {
                s.rotationIndex(on: at(day, 12), calendar: calendar).map(ClassSchedule.rotationName) ?? "-"
            }
            check(letter("2026-11-02", ab) == "-", "classes: a rotation with no day set yet shows nothing (asks which day)")
            var weekend = ab
            weekend.setRotation(0, on: at("2026-11-07", 12), calendar: calendar)
            check(weekend.anchorDay == "2026-11-09" && letter("2026-11-09", weekend) == "A",
                  "classes: “Saturday is A” anchors the rotation on Monday")
            ab.setRotation(0, on: at("2026-11-02", 12), calendar: calendar)
            let week = ["2026-10-30", "2026-10-31", "2026-11-02", "2026-11-03", "2026-11-04", "2026-11-05", "2026-11-06", "2026-11-07", "2026-11-09"]
                .map { letter($0, ab) }.joined()
            check(week == "B-ABABA-B", "classes: A/B days skip the weekend, back and forward (got \(week))")
            ab.daysOff = ["2026-11-04"]
            let withOff = ["2026-11-03", "2026-11-04", "2026-11-05", "2026-11-06"].map { letter($0, ab) }.joined()
            check(withOff == "B-AB", "classes: a day off doesn't move the rotation on (got \(withOff))")
            ab.setRotation(0, on: at("2026-11-04", 12), calendar: calendar)
            check(letter("2026-11-04", ab) == "A" && letter("2026-11-05", ab) == "B" && !ab.daysOff.contains("2026-11-04"),
                  "classes: “Today is A” re-anchors the rotation (and that day is a school day)")
            check(ab.now(at: at("2026-11-04", 9), classes: times, calendar: calendar).current?.classID == bio
                  && ab.now(at: at("2026-11-05", 10, 30), classes: times, calendar: calendar).current?.classID == chem,
                  "classes: rotating meetings use their A/B days (Bio A, Chemistry B)")
            var three = ab
            three.rotationLength = 3
            three.setRotation(2, on: at("2026-11-02", 12), calendar: calendar)
            check(letter("2026-11-03", three) == "A" && letter("2026-11-02", three) == "C", "classes: three-day rotations wrap")
            var old = ab
            old.anchorDay = "2016-09-01"
            let started = Date.now
            for _ in 0..<200 { _ = old.now(at: at("2026-11-02", 9), classes: times, calendar: calendar) }
            check(Date.now.timeIntervalSince(started) < 1, "classes: a rotation set years ago is still quick to work out")
        }

        // Typed times and saved data.
        do {
            let cases: [(String, Int?)] = [("8:25", m(8, 25)), ("825", m(8, 25)), ("8.25", m(8, 25)), ("1:05", m(13, 5)),
                                           ("2:30p", m(14, 30)), ("14:30", m(14, 30)), ("12:40", m(12, 40)), ("noon", m(12)),
                                           ("7:5", nil), ("9;55", nil), ("25:00", nil), ("8:25 AM", m(8, 25)), ("12a", 0)]
            let wrong = cases.filter { ClassTime.parse($0.0) != $0.1 }.map(\.0)
            check(wrong.isEmpty, "classes: typed times read as school times (wrong: \(wrong))")

            let json = """
            {"schedule": {"kind": "biweekly", "leadMinutes": 999, "daysOff": ["2026-11-26", "nope"], "anchorDay": "x"},
             "classes": [
               {"id": "\(bio.uuidString)", "name": "Biology", "icon": "leaf", "colorHex": "#34C759",
                "meetings": [{"weekdays": [2, 4, 9], "start": 505, "end": 595}, {"start": "x"}, 7],
                "sites": [{"id": "\(UUID().uuidString)", "url": "https://example.com/", "title": "Bio", "lastActive": "2026-11-02T08:00:00Z"},
                          {"title": "no id"}]},
               {"name": "no id"},
               "garbage"
             ]}
            """
            let record = try? JSONDecoder.iso8601.decode(ClassesRecord.self, from: Data(json.utf8))
            let item = record?.classes.first
            check(record?.classes.count == 1 && item?.meetings.first?.weekdays == [2, 4] && item?.sites.count == 1
                  && record?.schedule.kind == .weekly && record?.schedule.leadMinutes == 30
                  && record?.schedule.daysOff == ["2026-11-26"] && record?.schedule.anchorDay == nil,
                  "classes: a garbled class, meeting or site is dropped alone; odd settings fall back")
            let space = """
            {"id": "\(UUID().uuidString)", "name": "S", "icon": "book", "colorHex": "#5856D6", "profileID": "\(UUID().uuidString)",
             "archiveAfter": "hours12", "pinned": [], "today": [], "classes": "oops"}
            """
            let old = """
            {"id": "\(UUID().uuidString)", "name": "S", "icon": "book", "colorHex": "#5856D6", "profileID": "\(UUID().uuidString)",
             "archiveAfter": "hours12", "pinned": [], "today": []}
            """
            let garbled = try? JSONDecoder.iso8601.decode(SpaceRecord.self, from: Data(space.utf8))
            let older = try? JSONDecoder.iso8601.decode(SpaceRecord.self, from: Data(old.utf8))
            check(garbled != nil && garbled?.classes?.classes.isEmpty == true && older != nil && older?.classes == nil,
                  "classes: unreadable classes never stop a Space loading; a file from before classes loads")
        }

        // The bell schedule, by period: none at first, then the made-up one.
        do {
            check(ClassSchedule().periods.isEmpty, "classes: a new Space starts with no bell schedule")
            var bells = ClassSchedule()
            bells.periods = Self.exampleBells
            let p = Dictionary(uniqueKeysWithValues: bells.periods.map { ($0.name, $0.id) })
            let physics = UUID(), precalc = UUID()
            let byPeriod: ClassSchedule.ClassTimes = [(physics, bells.meetings(period: p["4"], own: [])),
                                                      (precalc, bells.meetings(period: p["5"], own: []))]
            let breaks = bells.breakTimes(used: [p["4"], p["5"]])
            func now(_ date: Date) -> ClassSchedule.Now { bells.now(at: date, classes: byPeriod, breaks: breaks, calendar: calendar) }
            func spans(_ day: String) -> [String] {
                bells.occurrences(on: at(day, 12), classes: byPeriod, calendar: calendar).map { occurrence in
                    let parts = calendar.dateComponents([.hour, .minute], from: occurrence.start)
                    let end = calendar.dateComponents([.hour, .minute], from: occurrence.end)
                    return "\(parts.hour!):\(String(format: "%02d", parts.minute!))-\(end.hour!):\(String(format: "%02d", end.minute!))"
                }
            }
            let week = ["2026-11-02", "2026-11-03", "2026-11-04", "2026-11-05", "2026-11-06"].map { spans($0).joined(separator: ",") }
            check(week == ["8:00-9:30,10:30-12:00", "", "8:00-9:30,10:30-12:00", "", "10:45-11:30,11:35-12:20"],
                  "classes: periods 4 and 5 meet at the block times Monday/Wednesday, not Tuesday/Thursday, and at Friday's short times (got \(week))")
            check(now(at("2026-11-06", 11, 32)).current?.classID == precalc && now(at("2026-11-06", 11, 29)).current?.classID == physics,
                  "classes: Friday's 5-minute passing period goes straight from period 4 to period 5")
            let advisory = now(at("2026-11-04", 9, 40))
            check(advisory.current == nil && advisory.breakName == "Advisory" && advisory.breakEnd == at("2026-11-04", 10, 5)
                  && advisory.next?.classID == precalc,
                  "classes: Wednesday 9:40 is Advisory until 10:05; next is period 5")
            let snack = now(at("2026-11-04", 10, 10))
            check(snack.breakName == "Snack" && snack.nextChange == at("2026-11-04", 10, 20)
                  && now(at("2026-11-04", 10, 22)).breakName == nil && now(at("2026-11-04", 10, 26)).current?.classID == precalc,
                  "classes: Snack until 10:20 (the clock wakes then), then the passing period, then period 5's lead at 10:25")
            check(now(at("2026-11-06", 12, 30)).breakName == "Lunch" && now(at("2026-11-06", 12, 30)).breakEnd == at("2026-11-06", 13, 5),
                  "classes: Friday lunch is 12:20–1:05")
            check(bells.breakTimes(used: [nil, nil]).isEmpty
                  && bells.breakTimes(used: [p["4"], p["Advisory"]]).map(\.name) == ["Snack", "Lunch"],
                  "classes: breaks are named only once a class uses the bell schedule, and not one a class is in")
            let saved = ClassesRecord(schedule: bells, classes: [ClassRecord(name: "Physics", icon: "atom", colorHex: "#30B0C7",
                                                                             periodID: p["4"], meetings: [], sites: [])])
            let back = (try? JSONEncoder.iso8601.encode(saved)).flatMap { try? JSONDecoder.iso8601.decode(ClassesRecord.self, from: $0) }
            let before = try? JSONDecoder().decode(ClassSchedule.self, from: Data(#"{"kind": "weekly"}"#.utf8))
            let emptied = try? JSONDecoder().decode(ClassSchedule.self, from: Data(#"{"periods": [], "kind": "weekly"}"#.utf8))
            let garbled = try? JSONDecoder().decode(ClassSchedule.self, from: Data(
                #"{"periods": [{"name": "no id"}, {"id": "B0000000-0000-4000-8000-000000000099", "name": "8", "meetings": [7]}]}"#.utf8))
            check(back?.classes.first?.periodID == p["4"] && back?.schedule.periods == bells.periods
                  && before?.periods.isEmpty == true && emptied?.periods.isEmpty == true
                  && garbled?.periods.map(\.name) == ["8"] && garbled?.periods.first?.meetings.isEmpty == true,
                  "classes: a class's period and the bell schedule are saved; older files get none; a removed one stays removed")
        }

        // Live: a School Space with three classes, on a fake clock.
        let home = space
        let savedClock = classCenter.clock
        let savedCalendar = classCenter.calendarOverride
        var clock = at("2026-11-02", 9)
        classCenter.clock = { clock }
        classCenter.calendarOverride = calendar
        func tick(_ date: Date) { clock = date; refreshClasses() }

        let school = Space(id: UUID(), name: "School", icon: "graduationcap", colorHex: "#5856D6", profile: home.profile,
                           archiveAfter: .never)
        spaces.append(school)
        switchSpace(to: school)
        let biology = addClass(in: school, name: "Biology")
        biology.meetings = [ClassMeeting(weekdays: [2, 4], start: m(8, 25), end: m(9, 55))]
        let chemistry = addClass(in: school, name: "Chemistry")
        chemistry.meetings = [ClassMeeting(weekdays: [2], start: m(10, 5), end: m(11, 35))]
        let lit = addClass(in: school, name: "Lit")
        lit.meetings = [ClassMeeting(weekdays: [2], start: m(12, 40), end: m(14, 10))]
        check(addClassSite("example.com/bio", to: biology, in: school) == nil
              && addClassSite("https://example.org/chem", to: chemistry, in: school) == nil
              && addClassSite("example.com/bio/", to: biology, in: school) != nil
              && addClassSite("not a site", to: biology, in: school) != nil,
              "classes: sites are added by address; the same site twice, or a search, is refused")
        _ = addClassSite("example.com/bio-notes", to: biology, in: school)
        tick(at("2026-11-02", 9))
        let bioSite = biology.tabs[0]
        check(school.shownClassID == biology.id && school.classRows.map(\.id) == biology.tabs.map(\.id)
              && biology.tabs.allSatisfy { !$0.isAwake && $0.isPinned },
              "classes: at 9:00 Monday the sidebar shows Biology's sites, asleep until clicked")
        let fire = classCenter.timer?.fireDate.timeIntervalSince(Date.now) ?? -1
        check(fire > 55 * 60 - 5 && fire < 55 * 60 + 5, "classes: one timer, set to the next change (Biology ends at 9:55; got \(Int(fire)) s)")
        select(bioSite)
        check(bioSite.isAwake && selectedTab === bioSite, "classes: clicking a class site loads it")
        tick(at("2026-11-02", 10, 1))
        check(school.shownClassID == chemistry.id && school.strayClassTabs.map(\.id) == [bioSite.id]
              && school.classRows.contains { $0 === bioSite } && selectedTab === bioSite,
              "classes: at 10:01 Chemistry shows; the Biology page you're on keeps its row")
        check(school.orderedTabs.contains { $0 === bioSite } && !school.orderedTabs.contains { $0 === biology.tabs[1] },
              "classes: ⌘1–9 count the class section's rows, not hidden classes' sites")
        tick(at("2026-11-04", 9))
        check(school.shownClassID == biology.id && biology.tabs.first === bioSite && biology.tabs.count == 2,
              "classes: Biology on Wednesday reuses the same tabs (none duplicated)")
        // Showing another class by hand.
        tick(at("2026-11-02", 10, 2))
        showClass(lit)
        let duringLead = school.shownClassID == lit.id
        tick(at("2026-11-02", 10, 6))
        check(duringLead && school.shownClassID == chemistry.id,
              "classes: a class picked during the next one's lead gives way when that class starts")
        tick(at("2026-11-02", 9))
        showClass(chemistry)
        tick(at("2026-11-02", 9, 30))
        let heldMidClass = school.shownClassID == chemistry.id
        tick(at("2026-11-02", 9, 57))
        let heldPassing = school.shownClassID == chemistry.id
        tick(at("2026-11-02", 10, 1))
        check(heldMidClass && heldPassing && school.shownClassID == chemistry.id && school.classOverride == nil,
              "classes: “Show Chemistry” holds until the schedule moves on, then the schedule takes over")
        tick(at("2026-11-02", 19))
        showClass(lit)
        tick(at("2026-11-02", 23))
        let evening = school.shownClassID == lit.id
        tick(at("2026-11-03", 0, 1))
        check(evening && school.shownClassID == nil && school.classOverride == nil,
              "classes: a class opened in the evening stays until midnight")
        tick(at("2026-11-02", 9))
        setOffSchedule(true, in: school)
        let offNone = school.shownClassID == nil
        showClass(chemistry)
        tick(at("2026-11-02", 13))
        let offHeld = school.shownClassID == chemistry.id
        showNextClassInOrder()
        check(offNone && offHeld && school.shownClassID == lit.id, "classes: off schedule, you pick; Next Class follows today's order")
        setOffSchedule(false, in: school)
        tick(at("2026-11-02", 9))
        setDayOff(true, on: classToday, in: school)
        let dayOff = school.shownClassID == nil
        tick(at("2026-11-02", 20))
        let eveningTarget = ClassSchedule.dayKey(classTargetDay(in: school), calendar: calendar)
        tick(at("2026-11-02", 9))
        check(eveningTarget == "2026-11-04", "classes: on a day off, after its classes, No School/Today is act on the next class day (got \(eveningTarget))")
        check(classDayName(at("2026-11-11", 9)) == "Wed, Nov 11" && classDayName(at("2026-11-05", 9)) == "Thursday",
              "classes: a class over a week away is named by date, not just its weekday")
        setDayOff(false, on: classToday, in: school)
        check(dayOff && school.shownClassID == biology.id, "classes: No School Today hides the class; undoing brings it back")
        school.classSchedule.paused = true
        refreshClasses()
        select(bioSite)
        let pausedRow = school.strayClassTabs.contains { $0 === bioSite }
        let paused = school.shownClassID == nil && pausedRow
        school.classSchedule.paused = false
        refreshClasses()
        check(paused && school.shownClassID == biology.id, "classes: pausing hides the section")

        // The Classes drawer: quick links to every other class's sites, packed up until opened.
        tick(at("2026-11-02", 9))
        let chemSite = chemistry.tabs[0]
        let packed = !school.classDrawerOpen && school.drawerClasses.map(\.id) == [chemistry.id, lit.id]
        school.classDrawerOpen = true
        school.openClassFolders = [chemistry.id]
        let drawerTodayBefore = school.today.count
        let launched = openFromClassDrawer(chemSite)
        check(packed && launched.map { tab in school.today.last === tab && selectedTab === tab } == true
              && launched?.url?.host() == "example.org" && chemistry.tabs.first === chemSite && !chemSite.isAwake
              && school.today.count == drawerTodayBefore + 1 && !school.classRows.contains { $0 === chemSite },
              "classes: a drawer site opens as a new tab in Today; the class keeps its site")
        check(school.classDrawerOpen && school.openClassFolders == [chemistry.id] && school.shownClassID == biology.id,
              "classes: the drawer stays open after opening a site from it, and the schedule's class stays")
        check(openFromClassDrawer(chemSite) === launched && school.today.count == drawerTodayBefore + 1,
              "classes: opening the same site again goes to the tab already open")
        if let launched { close(launched, discard: true) }
        // A site in a split: the new tab takes its place there.
        let partner = open(URL(string: "https://example.com/notes")!)
        addToSplit(chemSite, alongside: partner)
        let splitCopy = openFromClassDrawer(chemSite)
        let split = splitCopy.flatMap { school.split(containing: $0) }
        check(split.map { $0.tabIDs == [partner.id, splitCopy!.id] } == true && school.split(containing: chemSite) == nil
              && selectedTab === splitCopy && splitCopy?.url?.path == "/chem",
              "classes: a drawer site that was in a split opens in its place there; the split stays")
        select(partner)
        check(!school.classDrawerOpen && school.openClassFolders.isEmpty, "classes: switching to another tab packs the drawer up")
        if let splitCopy { close(splitCopy, discard: true) }
        close(partner, discard: true)
        school.classDrawerOpen = true
        tick(at("2026-11-02", 10, 1))
        check(school.drawerClasses.map(\.id) == [biology.id, lit.id], "classes: the drawer always lists the classes not showing above it")
        school.classDrawerOpen = false

        // Tabs in and out of a class.
        tick(at("2026-11-02", 10, 10))
        let page = open(URL(string: "https://example.com/lab")!)
        move(page, to: .classSite(chemistry, index: 0))
        check(chemistry.tabs.first === page && page.pinnedURL?.path == "/lab" && !school.today.contains { $0 === page },
              "classes: a tab dragged onto the class moves into it")
        if case .classSite(let item, 0) = dropTarget(before: page), item === chemistry {
            check(true, "classes: a drop above a class site goes into that class")
        } else {
            check(false, "classes: a drop above a class site goes into that class")
        }
        move(page, to: .today(index: 0))
        check(school.today.first === page && page.pinnedURL == nil && !chemistry.tabs.contains { $0 === page },
              "classes: dragged back to Today, it leaves the class")
        addTab(page, to: chemistry)
        let copy = open(URL(string: "https://example.com/lab#part2")!)
        addTab(copy, to: chemistry)
        check(chemistry.tabs.contains { $0 === page } && school.today.contains { $0 === copy },
              "classes: Add to Class moves a tab in, but never adds the same site twice")
        togglePin(page)
        close(page)
        check(chemistry.tabs.contains { $0 === page } && !page.isAwake,
              "classes: Pin/Unpin leaves a class site alone; ✕ only unloads it")
        let before = home.today.count
        move(page, toSpace: home)
        check(chemistry.tabs.contains { $0 === page } && home.today.count == before + 1,
              "classes: Move to Space gives the other Space a copy and keeps the class site")
        if let moved = home.today.last { close(moved, discard: true) }
        removeFromClass(page)
        check(school.today.first === page && page.pinnedURL == nil, "classes: Remove from class puts the tab in Today")
        let spare = biology.tabs[1]
        deleteClassSite(spare)
        check(!biology.tabs.contains { $0 === spare } && !school.allTabs.contains { $0 === spare },
              "classes: removing a site in the editor closes it")

        // Commands and the editor.
        let extra = addClass(in: school)
        let extraName = extra.name
        deleteClass(extra, in: school)
        let again = addClass(in: school)
        check(again.name == extraName && !school.classes.dropLast().contains { $0.name == again.name },
              "classes: new classes get a name no other class has")
        deleteClass(again, in: school)
        let titles = classActions().map(\.title)
        check(titles.contains("Show Biology") && titles.contains("Add Tab to Chemistry") && titles.contains("Edit Classes…"),
              "classes: ⌘T has Show <class>, Add Tab to <class> and Edit Classes (got \(titles))")
        openClassEditor()
        check(classCenter.editing?.spaceID == school.id, "classes: the editor opens for this Space")
        closeClassEditor()

        // Classes by period.
        let noPeriod = addClass(in: school, nextPeriod: true)
        check(school.classSchedule.periods.isEmpty && noPeriod.periodID == nil && noPeriod.meetings.count == 1,
              "classes: with no bell schedule, a new class gets its own time to edit")
        deleteClass(noPeriod, in: school)
        let added1 = addPeriod(isBreak: false, in: school), added2 = addPeriod(isBreak: false, in: school)
        let addedBreak = addPeriod(isBreak: true, in: school)
        check([added1, added2, addedBreak].map(\.name) == ["1", "2", "Break"] && addedBreak.isBreak
              && [added1, added2].flatMap(\.meetings) == [ClassMeeting(weekdays: [2, 3, 4, 5, 6], rotationDays: [0, 1], start: m(8, 30), end: m(9, 15)),
                                                         ClassMeeting(weekdays: [2, 3, 4, 5, 6], rotationDays: [0, 1], start: m(9, 20), end: m(10, 5))],
              "classes: Add Period makes 1, 2, … Monday to Friday, each after the one before")
        school.classSchedule.periods = Self.exampleBells
        tick(at("2026-11-03", 9))
        let first = addClass(in: school, nextPeriod: true)
        let period1 = school.classSchedule.periods[0]
        check(first.name == "Period 1" && first.periodID == period1.id && first.meetings.isEmpty && school.shownClassID == first.id,
              "classes: Add Class takes the next free period (named for it, to rename) and shows at once in it (Tue 9:00)")
        let second = addClass(in: school, nextPeriod: true)
        check(second.periodID == school.classSchedule.periods[1].id, "classes: the next new class takes period 2")
        deleteClass(second, in: school)
        tick(at("2026-11-03", 11, 40))
        check(school.shownClassID == nil && classNow(in: school)?.breakName == "Lunch"
              && classNow(in: school)?.breakEnd == at("2026-11-03", 11, 55),
              "classes: Tuesday 11:40 the sidebar says Lunch until 11:55")
        setPeriod(nil, of: first, in: school)
        let kept = first.meetings == period1.meetings
        setPeriod(period1, of: first, in: school)
        check(kept && first.meetings.isEmpty && first.periodID == period1.id,
              "classes: setting a class's period to None keeps its times as its own; back again, they aren't doubled")
        let zero = BellPeriod(name: "0", meetings: [ClassMeeting(weekdays: [3], start: m(7, 30), end: m(8, 20))])
        school.classSchedule.periods.append(zero)
        setPeriod(zero, of: first, in: school)
        deletePeriod(zero, in: school)
        check(first.periodID == nil && first.meetings == zero.meetings && !school.classSchedule.periods.contains(zero),
              "classes: removing a period from the bell schedule leaves its class with those times")
        school.classSchedule.periods.removeAll()
        deleteClass(first, in: school)

        // Saved and read back.
        do {
            let state = snapshot()
            let data = try? JSONEncoder.iso8601.encode(state)
            let back = data.flatMap { try? JSONDecoder.iso8601.decode(SavedState.self, from: $0) }
            let record = back?.spaces.first { $0.id == school.id }?.classes
            check(record?.classes.map(\.name) == ["Biology", "Chemistry", "Lit"]
                  && record?.classes.first?.sites.first?.id == bioSite.id
                  && record?.classes.first?.meetings == biology.meetings,
                  "classes: classes, times and sites are saved and read back")
            let none = back?.spaces.first { $0.id == home.id }
            check(none != nil && (none?.classes == nil || home.classes.isEmpty == false), "classes: a Space without classes saves no classes")
        }

        if keepForRelaunch {
            // For SAIL_CLASSES_RELAUNCH: a split of a class site and a Today tab, with the class site selected.
            tick(at("2026-11-02", 9))
            select(bioSite)
            addToSplit(page, alongside: bioSite)
            select(bioSite)
            saveNow()
            print("[selftest] saved a School Space for SAIL_CLASSES_RELAUNCH (split \(bioSite.id.uuidString.prefix(8)) + \(page.id.uuidString.prefix(8)))")
        } else {
            switchSpace(to: home)
            deleteSpace(school)
            classCenter.clock = savedClock
            classCenter.calendarOverride = savedCalendar
            refreshClasses()
        }
    }

    /// SAIL_CLASSES_RELAUNCH: what SAIL_CLASSES_TEST saved came back.
    func runClassesRelaunchCheck(_ check: (Bool, String) -> Void) {
        guard let school = spaces.first(where: { $0.name == "School" && !$0.classes.isEmpty }) else {
            check(false, "classes after relaunch: the School Space with classes is back")
            return
        }
        let names = school.classes.map(\.name)
        let bio = school.classes.first
        let split = school.splits.first
        check(names == ["Biology", "Chemistry", "Lit"] && bio?.tabs.count == 1 && bio?.tabs.first?.isPinned == true,
              "classes after relaunch: classes and sites are back (got \(names))")
        check(split.map { $0.tabIDs.count == 2 && $0.tabIDs.contains(bio?.tabs.first?.id ?? UUID()) } ?? false,
              "classes after relaunch: a split with a class site survives")
        check(school.selectedTabID == bio?.tabs.first?.id && school.selectedTab != nil,
              "classes after relaunch: the selected class site is still selected")
        check(school.classes.allSatisfy { $0.tabs.allSatisfy { $0.id != school.selectedTabID || $0 === school.selectedTab } },
              "classes after relaunch: no tab is duplicated")
    }

    // MARK: Renders

    /// The class pictures for SAIL_RENDER_FOCUS. Sets up a School Space on a fixed Monday, then
    /// calls `render(name, width, height, background, view)` for each.
    func renderClasses(_ render: (String, CGFloat, CGFloat?, Background, AnyView) -> Void) {
        let calendar = Self.classTestCalendar
        let home = space
        var clock = Self.classTestDate("2026-11-02", 10, 20)
        classCenter.clock = { clock }
        classCenter.calendarOverride = calendar
        func m(_ hour: Int, _ minute: Int = 0) -> Int { hour * 60 + minute }
        let school = Space(id: UUID(), name: "School", icon: "graduationcap", colorHex: "#5856D6", profile: home.profile,
                           archiveAfter: .never)
        spaces.append(school)
        currentSpaceID = school.id
        let plan: [(String, String, String, [ClassMeeting], [(String, String)])] = [
            ("Biology", "leaf", "#34C759", [ClassMeeting(weekdays: [2], start: m(8, 25), end: m(9, 55)),
                                           ClassMeeting(weekdays: [3, 5], start: m(8, 25), end: m(9, 55))],
             [("https://district.schoology.com/course/1", "Biology H · Schoology")]),
            ("Chemistry", "flask", "#FF9500", [ClassMeeting(weekdays: [2], start: m(10, 5), end: m(11, 35)),
                                              ClassMeeting(weekdays: [4, 6], start: m(10, 5), end: m(11, 35))],
             [("https://district.schoology.com/course/2", "Chemistry · Schoology"), ("https://openstax.org/chem", "Chemistry 2e textbook"),
              ("https://docs.google.com/document/d/1", "Lab report: Titration")]),
            ("PreCalc", "function", "#5856D6", [ClassMeeting(weekdays: [2, 3, 5], start: m(12, 40), end: m(14, 10))],
             [("https://www.desmos.com/calculator", "Desmos")]),
            ("Chinese 2", "character.bubble", "#FF2D55", [ClassMeeting(weekdays: [4, 6], start: m(12, 40), end: m(14, 10))], []),
            ("AP Physics 1", "atom", "#30B0C7", [ClassMeeting(weekdays: [3, 5], start: m(10, 5), end: m(11, 35)),
                                                 ClassMeeting(weekdays: [2], start: m(14, 20), end: m(15, 50))], []),
        ]
        for (name, icon, color, meetings, sites) in plan {
            let item = SchoolClass(name: name, icon: icon, colorHex: color, meetings: meetings)
            for (address, title) in sites {
                let tab = makeTab(url: URL(string: address)!, in: school)
                tab.pinnedURL = tab.url
                tab.title = title
                item.tabs.append(tab)
            }
            school.classes.append(item)
        }
        refreshClasses()
        let sidebar = { (rows: AnyView) in
            AnyView(VStack(spacing: 2) { rows }.frame(width: 234, alignment: .top))
        }
        // During Chemistry (its lead has just started: 10:00), then mid-class with a site selected.
        render("classes-section", 234, nil, .sidebar, sidebar(AnyView(ClassSection())))
        clock = Self.classTestDate("2026-11-02", 10, 40)
        refreshClasses()
        school.selectedTabID = school.classes[1].tabs[1].id
        render("classes-section-selected", 234, nil, .sidebar, sidebar(AnyView(ClassSection())))
        // Picked by hand.
        showClass(school.classes[2], in: school)
        render("classes-section-picked", 234, nil, .sidebar, sidebar(AnyView(ClassSection())))
        showClass(nil, in: school)
        school.selectedTabID = nil
        // Lunch: what's next.
        clock = Self.classTestDate("2026-11-02", 11, 50)
        refreshClasses()
        render("classes-next", 234, nil, .sidebar, sidebar(AnyView(ClassSection())))
        // The Classes drawer, opened, with Chemistry's folder open.
        school.classDrawerOpen = true
        school.openClassFolders = [school.classes[1].id]
        render("classes-drawer", 234, nil, .sidebar, sidebar(AnyView(ClassSection())))
        school.classDrawerOpen = false
        school.openClassFolders = []
        // After school: tomorrow.
        clock = Self.classTestDate("2026-11-02", 17, 0)
        refreshClasses()
        render("classes-tomorrow", 234, nil, .sidebar, sidebar(AnyView(ClassSection())))
        // A minimum day.
        clock = Self.classTestDate("2026-11-02", 9, 0)
        school.classSchedule.offScheduleDays = ["2026-11-02"]
        refreshClasses()
        render("classes-off-schedule", 234, nil, .sidebar, sidebar(AnyView(ClassSection())))
        school.classSchedule.offScheduleDays = []
        refreshClasses()

        // The editor: the week, then a class.
        school.classSchedule.daysOff = ["2026-11-26", "2026-11-27"]
        let editing = ClassEditing(spaceID: school.id)
        render("classes-editor-week", ClassesEditor.width, nil, .none,
               AnyView(ClassesEditor(editing: editing, space: school)))
        editing.selection = school.classes[1].id
        editing.timeDrafts["\(school.classes[1].id)-1-end"] = "1135"
        render("classes-editor-class", ClassesEditor.width, nil, .none,
               AnyView(ClassesEditor(editing: editing, space: school)))
        // Rotating A/B days.
        school.classSchedule.kind = .rotating
        school.classSchedule.setRotation(1, on: Self.classTestDate("2026-11-02", 12), calendar: calendar)
        for (index, item) in school.classes.enumerated() {
            item.meetings = item.meetings.map { var meeting = $0; meeting.rotationDays = [index % 2]; return meeting }
        }
        editing.selection = nil
        render("classes-editor-rotating", ClassesEditor.width, nil, .none,
               AnyView(ClassesEditor(editing: editing, space: school)))

        // By period, on the made-up bell schedule.
        school.classSchedule = ClassSchedule()
        school.classSchedule.periods = Self.exampleBells
        let periods = Dictionary(uniqueKeysWithValues: school.classSchedule.periods.map { ($0.name, $0.id) })
        for (item, period) in zip(school.classes, ["1", "3", "5", "6", "4"]) {
            item.periodID = periods[period]
            item.meetings = []
        }
        school.classes[0].meetings = [ClassMeeting(weekdays: [4], start: m(15, 15), end: m(16, 0))]
        editing.selection = nil
        clock = Self.classTestDate("2026-11-02", 9, 50)
        refreshClasses()
        render("classes-advisory", 234, nil, .sidebar, sidebar(AnyView(ClassSection())))
        clock = Self.classTestDate("2026-11-03", 11, 40)
        refreshClasses()
        render("classes-lunch", 234, nil, .sidebar, sidebar(AnyView(ClassSection())))
        render("classes-editor-week-bells", ClassesEditor.width, nil, .none,
               AnyView(ClassesEditor(editing: editing, space: school)))
        editing.selection = ClassEditing.bellPage
        render("classes-editor-bells", ClassesEditor.width, nil, .none,
               AnyView(ClassesEditor(editing: editing, space: school)))
        editing.selection = school.classes[0].id
        render("classes-editor-period", ClassesEditor.width, nil, .none,
               AnyView(ClassesEditor(editing: editing, space: school)))

        currentSpaceID = home.id
        spaces.removeAll { $0 === school }
        classCenter.clock = { Date.now }
        classCenter.calendarOverride = nil
        refreshClasses()
    }
}

extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

extension JSONEncoder {
    static var iso8601: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
