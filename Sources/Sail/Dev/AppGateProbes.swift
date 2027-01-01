import AppKit

/// SAIL_APP_GATE_TEST=1 (PLAN.md section 70): grouping, the bank, the ladder, the agent's reply
/// handling and the watcher. Fake clock, fake front app, fake judge (`SAIL_GATE_FAKE_AGENT` is
/// ignored here: judges are set per check), a memory key store. No Keychain, no network, no real
/// app is hidden or opened. Needs SAIL_STATE_DIR.
extension Browser {
    func runAppGateSelfTest(_ check: (Bool, String) -> Void) async {
        guard store.isTestStore else {
            check(false, "app gate self-test skipped: launch with SAIL_STATE_DIR=<empty dir>")
            return
        }
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
        let discord = GateApp(bundleID: "com.hnc.Discord", name: "Discord", category: "public.app-category.social-networking")
        let steam = GateApp(bundleID: "com.valvesoftware.steam", name: "Steam", category: nil)
        let safari = GateApp(bundleID: "com.apple.Safari", name: "Safari", category: nil)
        let xcode = GateApp(bundleID: "com.apple.dt.Xcode", name: "Xcode", category: "public.app-category.developer-tools")
        let sail = GateApp(bundleID: "io.github.purabola.sail", name: "Sail", category: nil)

        // Groups.
        check(AppGate.group(for: discord) == .soft, "group: Discord is soft (known ID beats its category)")
        check(AppGate.group(for: steam) == .hard, "group: Steam is hard")
        check(AppGate.group(for: safari) == .browser, "group: Safari is a browser")
        check(AppGate.group(for: xcode) == .free, "group: Xcode is free")
        check(AppGate.group(for: sail, overrides: ["io.github.purabola.sail": .hard]) == .free, "group: Sail is never gated")
        check(AppGate.group(for: GateApp(bundleID: "x.y.unknown", name: "U", category: nil)) == .soft, "group: unknown app is soft (§70.1)")
        check(AppGate.group(for: GateApp(bundleID: "x.y.g", name: "G", category: "public.app-category.puzzle-games")) == .hard, "group: a games category is hard")
        check(AppGate.group(for: GateApp(bundleID: "x.y.p", name: "P", category: "public.app-category.productivity")) == .free, "group: productivity is free")
        check(AppGate.group(for: GateApp(bundleID: "com.apple.someagent", name: "A", category: nil)) == .free, "group: Apple helpers without a category are free")
        check(AppGate.group(for: discord, overrides: [discord.bundleID: .free]) == .free, "group: your override wins")
        check(AppGate.group(for: GateApp(bundleID: "net.waterfox", name: "Waterfox", category: "public.app-category.productivity", opensWeb: true)) == .browser,
              "group: an unlisted app that opens web links is a browser, whatever its category")

        // Settings › Add App: what an installed app is, read from its bundle.
        do {
            let calculator = AppGate.installedApp(at: URL(fileURLWithPath: "/System/Applications/Calculator.app"))
            check(calculator?.bundleID == "com.apple.calculator" && calculator?.name == "Calculator" && calculator?.opensWeb == false,
                  "add app: Calculator read from its bundle (\(calculator?.bundleID ?? "nil"), \(calculator?.name ?? "nil"))")
            let safariApp = AppGate.installedApp(at: URL(fileURLWithPath: "/Applications/Safari.app"))
            check(safariApp.map { AppGate.group(for: $0) } == .browser, "add app: Safari reads as a browser")
            check(AppGate.installedApp(at: Bundle.main.bundleURL) == nil, "add app: Sail itself can't be added")
        }

        // The bank.
        do {
            let s = FocusSession(task: "Essay", icon: "books.vertical", start: t0, focusMinutes: 60, breakEvery: nil, breakMinutes: 5, blocklist: [])
            var g = FocusGate(percent: 15)
            check(g.earned(in: s, at: t0) == 120, "bank: 2 minutes upfront")
            check(g.earned(in: s, at: at(10)) == 120, "bank: the upfront counts against the share (10 min → still 2:00)")
            check(abs(g.earned(in: s, at: at(20)) - 180) < 0.01, "bank: 15 % of 20 min is 3:00")
            check(abs(g.earned(in: s, at: at(90)) - 540) < 0.01, "bank: never more than 15 % of the whole focus (9:00)")
            let short = FocusSession(task: "s", icon: "books.vertical", start: t0, focusMinutes: 10, breakEvery: nil, breakMinutes: 5, blocklist: [])
            check(abs(g.earned(in: short, at: t0) - 90) < 0.01, "bank: a 10-minute focus gets 1:30, not 2:00")
            g.openSpan(app: discord.bundleID, rate: 1, at: at(20))
            // Earning goes on meanwhile: 15 % of 21 min = 189 s, minus 60 s spent.
            check(abs(g.balance(in: s, at: at(21)) - 129) < 0.01, "bank: 1× drains a minute per minute (and keeps earning)")
            g.closeSpan(at: at(21))
            g.openSpan(app: steam.bundleID, rate: 2, at: at(21))
            // 15 % of 21.5 min = 193.5 s, minus 60 s at 1× and 30 s at 2×.
            check(abs(g.balance(in: s, at: at(21.5)) - 73.5) < 0.01, "bank: 2× drains twice as fast")
            g.closeSpan(at: at(21.5))
            var saved = s
            saved.gate = g
            let data = try? JSONEncoder().encode(saved)
            let back = data.flatMap { try? JSONDecoder().decode(FocusSession.self, from: $0) }
            check(back?.gate == g, "bank: saved with the focus, so a relaunch keeps it")
            let old = try? JSONDecoder().decode(FocusSession.self, from: Data(#"{"task":"a","icon":"x","start":0,"focusMinutes":30}"#.utf8))
            check(old != nil && old?.gate == nil, "bank: a focus saved before §70 still loads, with no gate")
        }

        // The ladder.
        do {
            let s = FocusSession(task: "Essay", icon: "books.vertical", start: t0, focusMinutes: 60, breakEvery: nil, breakMinutes: 5, blocklist: [])
            var g = FocusGate(percent: 15)
            check(g.step(for: xcode.bundleID, group: .free, in: s, at: at(1), lastLeft: nil, hasAgent: true) == .pass, "ladder: free apps pass")
            check(g.step(for: safari.bundleID, group: .browser, in: s, at: at(1), lastLeft: nil, hasAgent: true) == .browser, "ladder: browsers are refused even with bank")
            check(g.step(for: discord.bundleID, group: .soft, in: s, at: at(1), lastLeft: nil, hasAgent: true) == .pause, "ladder: bank has time → pause")
            check(g.step(for: discord.bundleID, group: .soft, in: s, at: at(1), lastLeft: (discord.bundleID, at(0.5)), hasAgent: true) == .pass,
                  "ladder: back within 60 s skips the pause")
            check(g.step(for: discord.bundleID, group: .soft, in: s, at: at(1), lastLeft: (discord.bundleID, at(-1)), hasAgent: true) == .pause,
                  "ladder: back after 60 s pauses again")
            g.openSpan(app: discord.bundleID, rate: 1, at: at(1))
            g.closeSpan(at: at(4))
            check(g.step(for: discord.bundleID, group: .soft, in: s, at: at(4), lastLeft: nil, hasAgent: true) == .ask, "ladder: bank empty → ask")
            check(g.step(for: discord.bundleID, group: .soft, in: s, at: at(4), lastLeft: nil, hasAgent: false) == .appeal, "ladder: no key → appeal")
            check(g.step(for: discord.bundleID, group: .soft, in: s, at: at(4), lastLeft: nil, hasAgent: true, denied: true) == .appeal, "ladder: after a no → appeal")
            g.passes.append(AppPass(app: discord.bundleID, start: at(4), end: at(7), source: .agent))
            check(g.step(for: discord.bundleID, group: .soft, in: s, at: at(5), lastLeft: nil, hasAgent: true) == .pass, "ladder: a pass lets it through")
            check(g.step(for: discord.bundleID, group: .soft, in: s, at: at(7), lastLeft: nil, hasAgent: true) == .ask, "ladder: an expired pass doesn't")
            var c = FocusGate(percent: 15)
            var ceilings: [Int] = []
            for _ in 0..<5 {
                ceilings.append(c.agentCeiling)
                c.log.append(GateEvent(kind: .allowed, app: "a", name: "a", at: t0, text: nil, minutes: 1))
            }
            check(ceilings == [5, 3, 2, 1, 1], "agent: ceiling halves after each yes (5, 3, 2, 1)")
        }

        // The agent's request and reply.
        do {
            let ask = GateAsk(app: "Discord", group: .soft, reason: "Lab partner sent the data table I need", task: "Physics lab",
                              minutesLeft: 30, ceiling: 3, earlier: [("bored", "denied")])
            let body = OpenAIGateJudge.body(ask)
            let format = body["response_format"] as? [String: Any]
            let schema = format?["json_schema"] as? [String: Any]
            check(body["model"] as? String == "gpt-6-luna" && schema?["strict"] as? Bool == true, "agent: gpt-6-luna with a strict schema")
            let user = ((body["messages"] as? [[String: Any]])?.last?["content"] as? String) ?? ""
            check(user.contains("Physics lab") && user.contains("Ceiling: 3") && user.contains("\"bored\" → denied"), "agent: sees the task, ceiling and earlier asks")
            let capped = OpenAIGateJudge.verdict(from: #"{"verdict":"allow","minutes":9,"reason":"Ok"}"#, ceiling: 3)
            check(capped == GateVerdict(allow: true, minutes: 3, reason: "Ok"), "agent: a yes is held to the ceiling")
            let no = OpenAIGateJudge.verdict(from: #"{"verdict":"deny","minutes":4,"reason":"Wait"}"#, ceiling: 3)
            check(no?.allow == false && no?.minutes == 0, "agent: a no grants nothing")
            check(OpenAIGateJudge.verdict(from: "sure, go ahead", ceiling: 3) == nil, "agent: an unreadable reply is no verdict")
            check(OpenAIGateJudge.verdict(from: #"{"verdict":"allow","minutes":0,"reason":"x"}"#, ceiling: 3)?.allow == false, "agent: allow with 0 minutes is a no")
        }

        // The controller, driven by fake apps.
        let savedSettings = settings
        var now = at(0)
        focusClock = { now }
        let gate = appGate
        var hidden: [String] = []
        var opened: [String] = []
        var frontApp: GateApp? = sail
        var running: [GateApp] = []
        // Like the real thing: hiding the front app leaves Sail in front; opening one brings it forward.
        gate.hideApp = { app in
            hidden.append(app.bundleID)
            if frontApp?.bundleID == app.bundleID { frontApp = sail }
        }
        gate.openApp = { app in
            opened.append(app.bundleID)
            frontApp = app
        }
        func bring(_ app: GateApp) {
            frontApp = app
            gate.activated(app)
        }
        gate.bringSailForward = {}
        gate.frontmost = { frontApp }
        gate.runningApps = { running }
        gate.keyStore = .memory("test")
        settings.focusGateApps = true
        settings.focusGatePercent = 15
        settings.focusUseClaude = false  // the appeal's challenge mustn't call Claude here
        settings.focusAppGroups = [:]
        running = [discord, steam]  // already open behind Sail when the focus starts
        var draft = defaultFocusDraft(task: "Gate test", minutes: 60)
        draft.breakEvery = 0
        draft.blocklist = []
        startFocus(draft)
        check(focus?.gate?.percent == 15, "controller: a new focus carries the gate at 15 %")
        check(Set(hidden) == [discord.bundleID, steam.bundleID], "controller: gated apps open behind Sail are hidden when the block starts")
        hidden.removeAll()
        running = []
        settings.focusAppGroups[discord.bundleID] = .free
        check(focus?.gate?.overrides[discord.bundleID] == nil, "controller: Settings changed mid-focus don't reach the running gate")

        bring(discord)
        check(hidden.last == discord.bundleID && gate.prompt?.step == .pause, "controller: Discord is hidden and the pause shows")
        now = at(0.05)
        focusTick()
        check(opened.isEmpty, "controller: not opened before the pause ends")
        now = at(0.1)
        focusTick()
        check(opened.last == discord.bundleID && gate.prompt == nil && focus?.gate?.openSpan == nil,
              "controller: after 5 s it opens; the meter waits until it's really in front")
        bring(discord)
        check(focus?.gate?.openSpan?.app == discord.bundleID, "controller: in front, it draws on the bank")
        let bankMeter = gate.meter()
        check(bankMeter?.isPass == false && bankMeter?.app == "Discord" && bankMeter.map { $0.seconds > 100 && $0.seconds <= 120 } == true,
              "pill: shows the bank draining while Discord is in front")
        check(gate.bankStatus().map { abs($0.whole - 540) < 0.01 } == true, "sidebar: the card shows the bank against 9:00 for an hour")
        now = at(0.5)
        bring(xcode)
        check(focus?.gate?.openSpan == nil && hidden.last == discord.bundleID, "controller: leaving it stops the meter and hides it")
        now = at(0.6)
        bring(discord)
        check(gate.prompt == nil && focus?.gate?.openSpan?.app == discord.bundleID, "controller: back within 60 s, no pause")
        now = at(2.2)
        focusTick()
        check(hidden.last == discord.bundleID && gate.prompt?.step == .ask && focus?.gate?.openSpan == nil,
              "controller: bank used up → hidden again, Ask offered")

        gate.judgeOverride = FakeGateJudge(mode: "allow:3")
        gate.prompt?.reason = "short"
        gate.ask()
        check(gate.prompt?.asking == false, "controller: a reason under 12 characters isn't sent")
        gate.prompt?.reason = "My lab partner just sent the data table"
        let openedBefore = opened.count
        gate.ask()
        for _ in 0..<50 where gate.prompt != nil { try? await Task.sleep(for: .milliseconds(20)) }
        check(gate.prompt == nil && opened.count == openedBefore + 1 && focus?.gate?.pass(for: discord.bundleID, at: now) != nil,
              "controller: the agent's yes opens it with a pass")
        check(focus?.gate?.passes.last.map { Int($0.end.timeIntervalSince($0.start) / 60) } == 3, "controller: the pass lasts the minutes granted")
        bring(discord)
        check(gate.meter()?.isPass == true && gate.meter().map { $0.seconds > 170 && $0.seconds <= 180 } == true, "pill: shows the pass running down")
        bring(discord)
        bring(xcode)
        let hiddenBeforeExpiry = hidden.count
        check(focus?.gate?.openSpan == nil, "controller: an app on a pass draws nothing from the bank")
        now = at(5.3)
        focusTick()
        check(hidden.count == hiddenBeforeExpiry + 1 && hidden.last == discord.bundleID && gate.prompt == nil,
              "controller: a pass running out hides the app even when it's behind")
        bring(discord)
        check(gate.prompt?.step == .ask, "controller: coming back after the pass brings the gate back")

        gate.judgeOverride = FakeGateJudge(mode: "deny")
        gate.prompt?.reason = "I just want to check the server quickly"
        gate.ask()
        for _ in 0..<50 where gate.prompt?.asking != false || gate.prompt?.step == .ask { try? await Task.sleep(for: .milliseconds(20)) }
        check(gate.prompt?.step == .appeal && gate.prompt?.verdict?.allow == false, "controller: a no leaves the reason and the appeal")

        gate.back()
        bring(discord)
        gate.judgeOverride = FakeGateJudge(mode: "fail")
        gate.prompt?.reason = "Teacher posted the rubric in the class chat"
        gate.ask()
        for _ in 0..<50 where gate.prompt?.step == .ask { try? await Task.sleep(for: .milliseconds(20)) }
        check(gate.prompt?.step == .appeal && gate.prompt?.error != nil && focus?.gate?.pass(for: discord.bundleID, at: now) == nil,
              "controller: a failed call is a no, never a yes")

        gate.appeal()
        check(focusChallenge == .appAppeal(app: discord.bundleID, name: "Discord") && gate.prompt == nil, "controller: the appeal opens the challenge")
        passFocusChallenge()
        check(focusChallenge == nil && focus?.gate?.passes.last?.source == .appeal
              && focus?.gate?.passes.last.map { Int($0.end.timeIntervalSince($0.start) / 60) } == 5, "controller: passing it opens the app for 5 minutes")

        frontApp = safari
        bring(safari)
        check(gate.prompt?.step == .browser && hidden.last == safari.bundleID, "controller: Safari is refused outright")
        gate.back()
        // A Dock click: Safari is in front again, and no activation reached the gate (or the hide was dropped).
        frontApp = safari
        let beforeDock = hidden.count
        focusTick()
        check(gate.prompt?.step == .browser && hidden.count == beforeDock + 1, "controller: Safari back in front by the Dock is gated again within a second")
        gate.back()

        frontApp = xcode
        let hiddenCount = hidden.count
        bring(xcode)
        check(gate.prompt == nil && hidden.count == hiddenCount, "controller: Xcode passes")
        bring(GateApp(bundleID: "com.example.vpn", name: "VPN", category: nil, regular: false))
        check(gate.prompt == nil && hidden.count == hiddenCount, "controller: a menu-bar app is never gated")
        let unbundled = GateApp(bundleID: "path:/usr/local/bin/game", name: "game", category: nil, pid: 4242)
        bring(unbundled)
        check(hidden.last == unbundled.bundleID && settings.focusSeenApps[unbundled.bundleID] == nil,
              "controller: an app without a bundle ID is gated but not remembered in Settings")
        gate.back()
        let hiddenCount2 = hidden.count

        takeUnplannedBreak()
        focusTick()
        frontApp = steam
        bring(steam)
        check(gate.prompt == nil && hidden.count == hiddenCount2, "controller: nothing is gated during a break")
        endBreakEarly()
        focusTick()
        check(gate.prompt?.app.bundleID == steam.bundleID, "controller: the app in front is gated when the block starts again")
        gate.back()

        endFocusEarly()
        check(focusSummary?.gateSummary?.contains("appeal") == true && focusSummary?.gateSummary?.contains("ask") == true,
              "controller: the summary lists bank, asks and appeals (\(focusSummary?.gateSummary ?? "none"))")
        check(gate.prompt == nil && !gate.watcher.isRunning, "controller: ending the focus closes the gate and the watcher")
        settings = savedSettings
        focusClock = { Date.now }

        await runWatcherChecks(check)
    }

    /// The watcher, alone: a stand-in process for Sail, a temp focus file, `--dry-run`.
    private func runWatcherChecks(_ check: (Bool, String) -> Void) async {
        let helper = appGate.watcher.helperURL
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            check(false, "watcher: SailWatch missing from the app (build with scripts/bundle.sh)")
            return
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sail-watch-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let focusFile = dir.appendingPathComponent("focus.json")
        let log = dir.appendingPathComponent("watch.log")

        func run(focus: String?) async -> String {
            if let focus { try? focus.write(to: focusFile, atomically: true, encoding: .utf8) } else { try? FileManager.default.removeItem(at: focusFile) }
            try? FileManager.default.removeItem(at: log)
            let sleeper = Process()
            sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
            sleeper.arguments = ["30"]
            try? sleeper.run()
            let watch = Process()
            watch.executableURL = helper
            watch.arguments = ["--pid", String(sleeper.processIdentifier), "--focus", focusFile.path, "--state", dir.path,
                               "--app", "/nonexistent/Sail.app", "--dry-run", log.path]
            try? watch.run()
            for _ in 0..<50 where !((try? String(contentsOf: log, encoding: .utf8)) ?? "").contains("watching") {
                try? await Task.sleep(for: .milliseconds(20))
            }
            sleeper.terminate()
            for _ in 0..<100 where watch.isRunning { try? await Task.sleep(for: .milliseconds(20)) }
            if watch.isRunning { watch.terminate() }
            return (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        }

        let running = #"{"task":"a","start":0,"focusMinutes":30}"#
        check(await run(focus: running).contains("would relaunch"), "watcher: Sail exiting mid-focus reopens it")
        check(await run(focus: #"{"task":"a","start":0,"focusMinutes":30,"endedAt":10}"#).contains("focus over"), "watcher: an ended focus doesn't reopen")
        check(await run(focus: nil).contains("focus over"), "watcher: no focus file doesn't reopen")
        _ = await run(focus: running)
        _ = await run(focus: running)
        check(await run(focus: running).contains("giving up"), "watcher: gives up after 3 crashes in 5 minutes")
        try? Data().write(to: dir.appendingPathComponent("focus-watch-quit"))
        let afterQuit = await run(focus: running)
        check(afterQuit.contains("quit on purpose") && afterQuit.contains("would relaunch"),
              "watcher: a plain ⌘Q always reopens, even past the crash limit")

        // Sail's side: starts it, restarts it when killed, stops it.
        let side = FocusWatcher()
        let dryStore = store
        side.configure(store: dryStore, env: ["SAIL_GATE_WATCH_DRYRUN": log.path])
        side.start()
        let first = side.pid
        check(first != nil, "watcher: Sail starts it during a focus")
        if let first { kill(first, SIGKILL) }
        for _ in 0..<100 where side.pid == nil || side.pid == first { try? await Task.sleep(for: .milliseconds(20)) }
        check(side.pid != nil && side.pid != first, "watcher: killed, it's started again")
        let second = side.pid
        side.stop()
        try? await Task.sleep(for: .milliseconds(300))
        check(!side.isRunning && second.map { kill($0, 0) != 0 } == true, "watcher: stopped on purpose, it stays stopped")
    }
}
