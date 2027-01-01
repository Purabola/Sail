import AppKit
import Sparkle

// In-app updates (PLAN.md §72): SAIL_UPDATE_TEST=1, then quit. Needs SAIL_STATE_DIR. Sparkle's updater is
// built at most, never started, so nothing is fetched and no preference is written. Run it on both kinds
// of bundle: the owner's (nothing may exist) and a friends one with SUFeedURL and SUPublicEDKey (the
// menu item is there). Waits use a stand-in for Sparkle's relaunch; SailWatch runs with --dry-run.
extension Browser {
    func runUpdateSelfTest(_ check: (Bool, String) -> Void) async {
        guard ProcessInfo.processInfo.environment["SAIL_STATE_DIR"] != nil, store.isTestStore else {
            check(false, "updates: needs SAIL_STATE_DIR (a throwaway state folder)")
            return
        }

        // 1. Who gets updates.
        let full: [String: Any] = ["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": "a2V5"]
        func without(_ key: String) -> [String: Any] { full.filter { $0.key != key } }
        func allowed(_ edition: Edition, _ info: [String: Any], _ env: [String: String] = [:]) -> Bool {
            Updates.allowed(edition: edition, info: info, env: env)
        }
        check(!allowed(.owner, full) && !allowed(.owner, full, ["SAIL_UPDATE_TEST": "1"]) && !allowed(.owner, [:]),
              "updates: off in the owner's build, even with a feed, a key and the test switch")
        check(!allowed(.friends, without("SUPublicEDKey")) && !allowed(.friends, without("SUFeedURL"))
                && !allowed(.friends, full.merging(["SUPublicEDKey": " "]) { $1 }) && !allowed(.friends, [:]),
              "updates: off in a friends build without the feed or the key")
        check(!allowed(.friends, full.merging(["SUFeedURL": "http://example.com/appcast.xml"]) { $1 }, ["SAIL_UPDATE_TEST": "1"]),
              "updates: off with a feed that isn't https")
        check(allowed(.friends, full), "updates: on in a friends build with both")
        check(!allowed(.friends, full, ["SAIL_STATE_DIR": "/tmp/x"]) && !allowed(.friends, full, ["SAIL_PDF_TEST": "1"])
                && !allowed(.friends, full, ["SAIL_BENCH_URLS": "a"]), "updates: off in a test run")
        check(allowed(.friends, full, ["SAIL_STATE_DIR": "/tmp/x", "SAIL_UPDATE_TEST": "1"])
                && !Updates.starts(env: ["SAIL_UPDATE_TEST": "1"]) && Updates.starts(env: [:]),
              "updates: this test may build the updater, never start it")

        // 2. This very build: the updater and the real menu.
        let info = Bundle.main.infoDictionary ?? [:]
        let expected = info["SailEdition"] as? String == "friends" && info["SUFeedURL"] != nil && info["SUPublicEDKey"] != nil
        let kind = expected ? "friends build with a feed" : "build without updates"
        let updates = Updates.shared
        for _ in 0..<30 where !updates.asked { try? await Task.sleep(for: .milliseconds(100)) }  // these hooks can run before launching ends
        check(updates.asked && Edition.hasUpdates == expected && (updates.controller != nil) == expected, "updates: \(kind): the updater \(expected ? "exists" : "was never created")")
        func appMenu() -> [NSMenuItem] { NSApp.mainMenu?.items.first?.submenu?.items ?? [] }
        for _ in 0..<30 where appMenu().isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        NSApp.mainMenu?.items.first?.submenu?.update()
        let titles = appMenu().map { $0.isSeparatorItem ? "-" : $0.title }
        let place = titles.firstIndex { $0.hasPrefix("Check for Updates") }
        check(!titles.isEmpty && (place != nil) == expected, "updates: \(kind): menu item \(expected ? "shown" : "absent") (\(titles.prefix(5)))")
        if expected {
            check(place == 1 && titles.first?.hasPrefix("About") == true, "updates: the menu item comes right after About")
            check(!updates.canCheck && place.map { !appMenu()[$0].isEnabled } == true, "updates: the item is greyed out while Sparkle can't check")
            check(updates.controller?.updater.sendsSystemProfile == false && updates.controller?.updater.sessionInProgress == false,
                  "updates: no system profile, and no check under way")
        }
        // Sparkle calls these by name and ignores a misspelt one, so check the names it looks for.
        let hooks = ["updater:mayPerformUpdateCheck:error:", "updater:shouldProceedWithUpdate:updateCheck:error:",
                     "updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:", "updater:didExtractUpdate:",
                     "allowedSystemProfileKeysForUpdater:", "standardUserDriverDidReceiveUserAttentionForUpdate:",
                     "standardUserDriverWillFinishUpdateSession", "updater:didAbortWithError:", "updater:willInstallUpdate:",
                     "updater:userDidMakeChoice:forUpdate:state:", "standardUserDriverShouldHandleShowingScheduledUpdate:andInImmediateFocus:",
                     "standardUserDriverWillHandleShowingUpdate:forUpdate:state:", "supportsGentleScheduledUpdateReminders"]
        let missing = hooks.filter { !Updates.instancesRespond(to: NSSelectorFromString($0)) }
        check(missing.isEmpty, "updates: Sparkle finds every hook (missing: \(missing))")

        // 3. Waiting for a focus to end, with the real focus and a stand-in relaunch.
        let side = Updates()
        side.attach(self)
        var relaunches = 0, checks = 0
        var savedFocusAtRelaunch = true
        side.checkAgain = { checks += 1 }
        let resume = { relaunches += 1; savedFocusAtRelaunch = self.store.loadFocus() != nil }
        func begin() {
            focus = FocusSession(task: "Update test", icon: "books.vertical", start: focusClock().addingTimeInterval(-60),
                                 focusMinutes: 30, breakEvery: nil, breakMinutes: 5, blocklist: [])
            store.saveFocus(focus)
        }
        func settle() async { try? await Task.sleep(for: .milliseconds(150)) }

        check(!side.postponesRelaunch(resume) && side.allowsCheck(scheduled: true), "updates: no focus: relaunch and checks go ahead")
        begin()
        check(side.postponesRelaunch(resume), "updates: a relaunch during a focus is postponed")
        check(!side.allowsCheck(scheduled: true) && side.allowsCheck(scheduled: false), "updates: during a focus a scheduled check is skipped, your own isn't")
        focus?.pauses.append(FocusPause(start: focusClock(), end: focusClock().addingTimeInterval(60)))
        await settle()
        check(relaunches == 0 && checks == 0, "updates: a break doesn't release it")
        endFocusEarly()
        check(relaunches == 0, "updates: nothing relaunches before the focus is wrapped up")
        await settle()
        check(relaunches == 1 && !savedFocusAtRelaunch && !appGate.watcher.isRunning && checks == 0,
              "updates: the end of the focus releases it once, after the focus is saved as over (\(relaunches))")
        begin()
        await settle()
        endFocusEarly()
        await settle()
        check(relaunches == 1, "updates: the next focus doesn't release it again")
        begin()
        _ = side.allowsCheck(scheduled: true)
        endFocusEarly()
        await settle()
        check(checks == 1 && relaunches == 1, "updates: a skipped check is made up once after the focus")
        begin()
        _ = side.postponesRelaunch(resume)
        endFocusEarly()
        begin()  // at once, before the release had its turn
        await settle()
        let heldOver = relaunches == 1
        endFocusEarly()
        await settle()
        check(heldOver && relaunches == 2, "updates: a new focus started right away keeps it waiting")

        // An update found while you were away: its window waits for you, and for the focus.
        var shown = 0, active = false
        side.showUpdate = { shown += 1 }
        side.sailIsActive = { active }
        side.updateFoundWaits(true)
        side.showWaitingUpdate()
        begin()
        active = true
        side.showWaitingUpdate()
        await settle()
        check(shown == 0 && side.updateWaits, "updates: a found update's window stays away while Sail is behind, and during a focus")
        endFocusEarly()
        await settle()
        side.showWaitingUpdate()
        check(shown == 1 && !side.updateWaits, "updates: it opens once when the focus ends (\(shown))")
        dismissFocusSummary()

        // 4. The last window closing.
        check(side.mayQuitWithoutWindows(), "updates: closing the last window quits Sail as before")
        side.handlingUpdateChanged(true)
        check(!side.mayQuitWithoutWindows(), "updates: not between Sparkle's update and download windows")
        side.installStarts()
        check(side.mayQuitWithoutWindows(), "updates: once the install starts, closing the window quits again")

        // 5. SailWatch and the installer.
        await runUpdateWatcherChecks(side, check)
    }

    /// A stand-in for Sail exits mid-focus with an update ready; the "installer" swaps the build later.
    private func runUpdateWatcherChecks(_ updates: Updates, _ check: (Bool, String) -> Void) async {
        let helper = appGate.watcher.helperURL
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            check(false, "updates: SailWatch missing from the app")
            return
        }
        let dir = store.directory.appendingPathComponent("update-watch")
        let app = dir.appendingPathComponent("Fake.app"), log = dir.appendingPathComponent("watch.log")
        let focusFile = dir.appendingPathComponent("focus.json"), plist = app.appendingPathComponent("Contents/Info.plist")
        let note = store.directory.appendingPathComponent("focus-watch-update")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        func setBuild(_ build: String) { (["CFBundleVersion": build] as NSDictionary).write(to: plist, atomically: true) }
        func logged() -> String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
        try? #"{"task":"a","start":0,"focusMinutes":30}"#.write(to: focusFile, atomically: true, encoding: .utf8)
        setBuild("100")
        updates.noteInstallOnQuit(build: "100")
        check((try? String(contentsOf: note, encoding: .utf8)) == "100", "updates: a prepared update leaves a note for SailWatch")

        updates.removeInstallNote()
        check(!FileManager.default.fileExists(atPath: note.path), "updates: a failed or skipped update takes the note back")
        updates.noteInstallOnQuit(build: "100")

        let sleeper = Process(), watch = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["30"]
        watch.executableURL = helper
        watch.arguments = ["--pid", "", "--focus", focusFile.path, "--state", store.directory.path, "--app", app.path, "--dry-run", log.path]
        do {
            try sleeper.run()
            watch.arguments?[1] = String(sleeper.processIdentifier)
            try watch.run()
        } catch { check(false, "updates: couldn't start SailWatch (\(error))"); return }
        defer { if sleeper.isRunning { sleeper.terminate() }; if watch.isRunning { watch.terminate() } }
        for _ in 0..<50 where !logged().contains("watching") { try? await Task.sleep(for: .milliseconds(20)) }
        sleeper.terminate()
        try? await Task.sleep(for: .seconds(1))
        let waited = watch.isRunning && !logged().contains("would relaunch")
        setBuild("101")
        for _ in 0..<30 where watch.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        check(waited && logged().contains("update installed") && logged().contains("would relaunch"),
              "updates: SailWatch reopens Sail only once the new build is in place (\(logged().replacingOccurrences(of: "\n", with: " | ")))")
        check(!FileManager.default.fileExists(atPath: note.path), "updates: the note is used once")
    }
}
