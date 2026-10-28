import Foundation

// Screen Time's self-test checks (run from `runSelfTest`) and the made-up week its design-review
// render shows (SAIL_RENDER_FOCUS). Nothing here touches the real screentime.json: the checks use
// their own tracker, with its own clock and input, that never saves.
extension Browser {
    func runScreenTimeSelfTest(_ check: (Bool, String) -> Void) async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
        }

        // Days run 4 a.m. to 4 a.m.; time across 4 a.m. is split between them.
        do {
            var log = ScreenTimeLog()
            let space = UUID()
            log.add(from: at(28, 3, 30), to: at(28, 4, 30), .sail(site: "youtube.com", space: space), calendar: calendar)
            let late = log.day("2026-10-27"), early = log.day("2026-10-28")
            check(ScreenTimeLog.dayKey(at(28, 3, 59), calendar: calendar) == "2026-10-27"
                  && ScreenTimeLog.dayKey(at(28, 4), calendar: calendar) == "2026-10-28"
                  && late?.sail == 1800 && early?.sites?["youtube.com"] == 1800 && early?.spaces[space.uuidString] == 1800,
                  "Screen Time days run 4 a.m. to 4 a.m., time across it is split (got \(late?.sail ?? -1), \(early?.sail ?? -1))")
            // Which sites are kept 90 days; totals for good. And it survives a save file trip.
            log.add(from: at(1, 12), to: at(1, 13), .sail(site: "old.example", space: nil), calendar: calendar)
            log.trim(now: at(28, 12), calendar: calendar)
            let old = log.days.first { $0.day == "2026-10-01" }
            log.add(from: at(28, 13), to: at(28, 13, 1), .sail(site: "x.example", space: nil), calendar: calendar)
            let calendar90 = calendar
            var future = log
            future.trim(now: calendar90.date(byAdding: .day, value: 91, to: at(28, 12))!, calendar: calendar90)
            let encoder = JSONEncoder(), decoder = JSONDecoder()
            let back = (try? encoder.encode(future)).flatMap { try? decoder.decode(ScreenTimeLog.self, from: $0) }
            check(old?.sites?["old.example"] == 3600 && future.day("2026-10-28")?.sites == nil
                  && future.day("2026-10-28")?.sail == 1800 + 60 && back == future,
                  "Screen Time keeps sites 90 days and totals for good, and saves intact")
        }

        // The tracker: counts up to your last input; idle 5 minutes and the time since it is left out.
        do {
            let tracker = ScreenTimeTracker(browser: self, log: ScreenTimeLog())
            tracker.savesToDisk = false
            tracker.usesTimer = false
            var now = Date(timeIntervalSince1970: 1_900_000_000)
            var lastInput = now
            var using = ScreenTimeContext.sail(site: "docs.google.com", space: nil)
            tracker.clock = { now }
            tracker.secondsSinceInput = { now.timeIntervalSince(lastInput) }
            tracker.contextOverride = { using }
            tracker.startedAt = now
            let limit = TimeInterval(settings.screenTimeIdleMinutes * 60)
            func step(_ seconds: TimeInterval, input: Bool) {
                now += seconds
                if input { lastInput = now }
                tracker.update()
            }
            func sites(_ site: String) -> TimeInterval {
                tracker.log.days.compactMap { $0.sites?[site] }.reduce(0, +)
            }
            tracker.update()
            for _ in 0..<6 { step(10, input: true) }          // 60 s working
            step(limit + 60, input: false)                     // walked away
            let afterIdle = sites("docs.google.com")
            step(30, input: true)                              // back
            step(30, input: true)
            let afterBack = sites("docs.google.com")
            using = .sail(site: "youtube.com", space: nil)     // switched tab (Sail updates as it happens)
            step(0, input: true)
            step(20, input: true)
            using = .otherApps                                 // switched app
            step(0, input: true)
            step(40, input: true)
            step(20, input: true)
            let other = tracker.log.days.map(\.otherApps).reduce(0, +)
            tracker.setLocked(true)                            // locked
            step(600, input: false)
            let whileLocked = tracker.log.days.map(\.total).reduce(0, +)
            check(afterIdle == 60 && afterBack == 90 && sites("youtube.com") == 20 && other == 60 && whileLocked == 170,
                  "Screen Time counts active time only: idle time left out, back counts again, other apps, lock stops it (got \(afterIdle), \(afterBack), \(sites("youtube.com")), \(other), \(whileLocked))")

            // A change while you're away (a page redirecting, an app popping up) keeps none of the
            // idle minutes before it; the display waking under a locked screen doesn't count.
            let drift = ScreenTimeTracker(browser: self, log: ScreenTimeLog())
            drift.savesToDisk = false
            drift.usesTimer = false
            var driftUsing = ScreenTimeContext.sail(site: "district.schoology.com", space: nil)
            drift.clock = { now }
            drift.secondsSinceInput = { now.timeIntervalSince(lastInput) }
            drift.contextOverride = { driftUsing }
            lastInput = now
            drift.startedAt = now
            drift.update()
            now += 30; lastInput = now; drift.update()         // 30 s working, then away
            now += limit - 60
            driftUsing = .sail(site: "accounts.google.com", space: nil)
            drift.update()                                     // the page signed itself out
            now += 120
            drift.update()                                     // idle limit passed
            let kept = drift.log.days.map(\.sail).reduce(0, +)
            drift.setLocked(true)
            drift.setAsleep(true)
            drift.setAsleep(false)                             // display wakes, still locked
            now += 60; lastInput = now; drift.update()         // typing the password
            let whileLockedInput = drift.log.days.map(\.sail).reduce(0, +)
            drift.setLocked(false)
            now += 30; lastInput = now; drift.update()
            let afterUnlock = drift.log.days.map(\.sail).reduce(0, +)
            check(kept == 30 && whileLockedInput == 30 && afterUnlock == 60,
                  "Screen Time: a change while away keeps no idle time, and nothing counts until unlocked (got \(kept), \(whileLockedInput), \(afterUnlock))")

            // Sound playing in Sail counts as activity (a lecture with no input).
            let quiet = ScreenTimeTracker(browser: self, log: ScreenTimeLog())
            quiet.savesToDisk = false
            quiet.usesTimer = false
            quiet.clock = { now }
            quiet.secondsSinceInput = { now.timeIntervalSince(lastInput) }
            quiet.contextOverride = { .sail(site: "youtube.com", space: nil) }
            lastInput = now
            quiet.startedAt = now
            quiet.update()
            now += limit + 120
            quiet.update()
            let silent = quiet.log.days.map(\.sail).reduce(0, +)
            check(silent == 0, "Screen Time: a quiet page with no input stops counting (got \(silent))")
        }

        // A focus's summary: top sites, and time on its resting sites (during breaks).
        do {
            var tally = FocusTally(focusID: UUID())
            tally.add(1200, .sail(site: "docs.google.com", space: nil))
            tally.add(300, .sail(site: "youtube.com", space: nil))
            tally.add(120, .otherApps)
            let summary = tally.summary(resting: ["youtube.com"], length: 1500 + 120 + 240)
            check(summary.topSites.first?.site == "docs.google.com" && summary.resting == 300 && summary.sail == 1500
                  && summary.otherApps == 120 && summary.away == 240,
                  "a focus's Screen Time summary: top site, resting sites, other apps, away")
        }
    }

    /// A week of made-up Screen Time for the design-review render.
    func screenTimeSample(now: Date) -> ScreenTimeLog {
        var log = ScreenTimeLog()
        let ids = spaces.map(\.id)
        let space = { (i: Int) in ids.isEmpty ? nil : ids[i % ids.count] }
        let start = ScreenTimeLog.dayStart(of: now)
        let plan: [(String, Int, Double)] = [
            ("docs.google.com", 0, 1.6), ("district.schoology.com", 0, 1.1), ("youtube.com", 1, 0.9),
            ("edpuzzle.com", 0, 0.4), ("github.com", 1, 0.5), ("mail.google.com", 0, 0.3),
            ("wikipedia.org", 1, 0.2), ("reddit.com", 2, 0.15), ("khanacademy.org", 0, 0.25),
        ]
        for back in 0..<7 {
            let dayStart = Calendar.current.date(byAdding: .day, value: -back, to: start)!.addingTimeInterval(5 * 3600)
            let scale = [1.0, 0.8, 1.2, 0.6, 1.1, 0.9, 0.7][back]
            var cursor = dayStart
            for (site, index, hours) in plan {
                let seconds = hours * 3600 * scale * (back == 0 ? 0.7 : 1)
                log.add(from: cursor, to: cursor + seconds, .sail(site: site, space: space(index)))
                cursor += seconds
            }
            log.add(from: cursor, to: cursor + 3600 * 0.8 * scale, .otherApps)
        }
        return log
    }
}
