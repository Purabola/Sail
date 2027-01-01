import AppKit
import SwiftUI

/// The gate shown over the browser window for one app (PLAN.md section 70). A class so the reason
/// field can bind to it (this toolchain has no `@State`).
@MainActor @Observable
final class GatePrompt {
    let app: GateApp
    let group: AppGroup
    var step: GateStep
    /// When the 5 s pause lets the app through.
    var pauseEnds: Date?
    var reason = ""
    var asking = false
    /// What the agent said (a no keeps the card up with its reason).
    var verdict: GateVerdict?
    var error: String?

    init(app: GateApp, group: AppGroup, step: GateStep) {
        self.app = app
        self.group = group
        self.step = step
    }
}

/// Watches which app is in front during a focus and runs the friction ladder: pause and spend the
/// bank, ask the agent, or appeal through the challenge. Event-driven: workspace observers, and
/// the focus's existing 1 s tick checks the bank and passes. Nothing runs without a focus.
@MainActor @Observable
final class AppGateController {
    var prompt: GatePrompt?
    /// Settings › Focus's key field (cleared once saved; the key itself lives only in the Keychain).
    let keyField = FocusSiteField()

    @ObservationIgnored private weak var browser: Browser?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var lifeObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var wasFocusBlock = false
    /// The gated app in front now, as the gate last saw it.
    @ObservationIgnored private(set) var front: GateApp?
    /// The last normal app you were in that the gate lets through (not Sail), for "Back".
    @ObservationIgnored private var lastFree: GateApp?
    /// The app you last left while it was drawing on the bank, for the 60 s grace.
    @ObservationIgnored private var lastLeft: (app: String, at: Date)?
    /// An app just let through from the bank: its span opens when it really comes forward.
    @ObservationIgnored private var pendingBank: String?
    /// Passes already acted on when they ran out (by app and end), so each hides its app once.
    @ObservationIgnored private var expiredPasses: Set<String> = []
    /// Apps registered for https links (browsers), looked up once per focus.
    @ObservationIgnored private var webApps: Set<URL>?
    /// Self-tests other than the gate's own: never hide, open or read anything real.
    @ObservationIgnored private var inert = false
    @ObservationIgnored let watcher = FocusWatcher()
    @ObservationIgnored private var askTask: Task<Void, Never>?

    // Seams for the self-test: a fake judge, a fake key store, and no real hiding or activating.
    @ObservationIgnored var keyStore: OpenAIKeyStore = .keychain
    @ObservationIgnored var judgeOverride: GateJudge?
    @ObservationIgnored var hideApp: (GateApp) -> Void = { app in
        AppGateController.running(app).forEach { $0.hide() }
    }
    @ObservationIgnored var openApp: (GateApp) -> Void = { app in
        for running in AppGateController.running(app) {
            running.unhide()
            running.activate()
        }
    }
    @ObservationIgnored var bringSailForward: () -> Void = {
        guard ProcessInfo.processInfo.environment["SAIL_NO_ACTIVATE"] == nil else { return }
        // Not the polite `activate()`: macOS refuses it right after you clicked the other app.
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSWindow.browser {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
    }
    @ObservationIgnored var frontmost: () -> GateApp? = { nil }
    /// Normal apps running now, for the sweep when a focus block starts.
    @ObservationIgnored var runningApps: () -> [GateApp] = { [] }

    func attach(_ browser: Browser, env: [String: String]) {
        self.browser = browser
        frontmost = { [weak self] in NSWorkspace.shared.frontmostApplication.map { self?.describe($0) ?? Self.basicDescription($0) } }
        runningApps = { [weak self] in
            NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isHidden }
                .map { self?.describe($0) ?? Self.basicDescription($0) }
        }
        if browser.store.isTestStore, env["SAIL_APP_GATE_TEST"] == nil {
            // Other self-tests start focuses while the owner uses the Mac: the gate must not
            // hide their apps or read the real Keychain.
            inert = true
            keyStore = .memory()
            hideApp = { _ in }
            openApp = { _ in }
            bringSailForward = {}
            frontmost = { nil }
            runningApps = { [] }
        }
        if let mode = env["SAIL_GATE_FAKE_AGENT"], browser.store.isTestStore {
            judgeOverride = FakeGateJudge(mode: mode)
            keyStore = .memory("test")
        }
        watcher.configure(store: browser.store, env: env)
        // For every focus, gate or not: logout, restart and shutdown must never meet a reopening
        // Sail, and a plain quit tells the watcher it was on purpose.
        lifeObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.watcher.standDown() }
        })
        lifeObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sailQuitting() }
        })
    }

    // MARK: Following the focus

    /// The focus started, ended, or was restored: start or stop watching.
    func focusChanged() {
        guard let browser else { return }
        let gating = browser.focus?.gate != nil && !inert
        if gating, observers.isEmpty {
            webApps = nil
            settleSpanAfterRelaunch()
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.activated(self.describe(app))
                }
            })
            // Quitting the app on the meter (or hiding it yourself) stops the meter.
            for name in [NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification] {
                observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.wentAway(self.describe(app).bundleID)
                    }
                })
            }
        } else if !gating {
            observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
            observers.removeAll()
            closeAll()
        }
        if browser.focus != nil, browser.focus?.endedAt == nil { watcher.start() } else { watcher.stop() }
        tick()
    }

    /// Every focus second (and after any change): notices focus blocks starting and ending, the
    /// bank running out, a pass expiring and the pause finishing.
    func tick() {
        guard let browser, let session = browser.focus, let gate = session.gate, !inert else {
            if wasFocusBlock { closeAll() }
            wasFocusBlock = false
            return
        }
        let now = browser.focusClock()
        let isBlock = session.phase(at: now).isFocus
        defer { wasFocusBlock = isBlock }
        guard isBlock else {
            if wasFocusBlock { closeAll() }
            return
        }
        if !wasFocusBlock {
            // A block began (focus start, a break ended, a relaunch): every gated app without a
            // pass goes out of sight, and the one in front gets the gate.
            let frontApp = frontmost()
            for app in runningApps() where app.bundleID != frontApp?.bundleID {
                let group = group(of: app, gate)
                if group != .free, gate.pass(for: app.bundleID, at: now) == nil { hideApp(app) }
            }
            front = nil
            if let frontApp { activated(frontApp) }
            return
        }
        if let prompt, prompt.step == .pause, let ends = prompt.pauseEnds, now >= ends {
            letThroughFromBank(prompt.app)
            return
        }
        // What's really in front, not only what the notifications said: a Dock click on a hidden
        // app unhides and activates it at once, and macOS can drop a hide made in the middle of
        // that. A gated app in front with no pass, no meter and no pending opening is gated again.
        if let actual = frontmost(), actual.regular, actual.bundleID != Self.sailID,
           group(of: actual, gate) != .free, gate.openSpan?.app != actual.bundleID,
           gate.pass(for: actual.bundleID, at: now) == nil, pendingBank != actual.bundleID {
            activated(actual)
            return
        }
        // A pass that ran out hides its app, in front or not (a video playing behind Sail too).
        for pass in gate.passes where pass.end <= now && pass.end > now.addingTimeInterval(-3600) {
            let key = "\(pass.app)@\(pass.end.timeIntervalSince1970)"
            guard !expiredPasses.contains(key), gate.pass(for: pass.app, at: now) == nil else { continue }
            expiredPasses.insert(key)
            if let app = gateApp(pass.app) {
                if front?.bundleID == pass.app { block(app, group: group(of: app, gate)) } else { hideApp(app) }
            }
        }
        guard let front else { return }
        let group = group(of: front, gate)
        guard group != .free else { return }
        if let span = gate.openSpan, span.app == front.bundleID {
            if gate.balance(in: session, at: now) < 0.5 {
                updateGate { $0.closeSpan(at: now) }
                lastLeft = nil
                block(front, group: group)
            }
        } else if gate.pass(for: front.bundleID, at: now) == nil, prompt == nil {
            block(front, group: group)
        }
    }

    // MARK: An app came to the front

    func activated(_ app: GateApp) {
        guard let browser, let session = browser.focus, let gate = session.gate, !inert else { return }
        let now = browser.focusClock()
        // Leaving an app that was drawing on the bank stops the meter and puts it out of sight,
        // so it can't keep playing behind the next app for free. ⌘-Tab back unhides it.
        if let span = gate.openSpan, span.app != app.bundleID {
            updateGate { $0.closeSpan(at: now) }
            lastLeft = (span.app, now)
            if let left = gateApp(span.app) { hideApp(left) }
        }
        guard app.regular else { return }  // menu-bar and background apps pass, and aren't "Back"
        front = nil
        guard session.phase(at: now).isFocus else { return }
        let group = group(of: app, gate)
        if group == .free {
            if app.bundleID != Self.sailID { lastFree = app }
            return
        }
        front = app
        if !app.bundleID.hasPrefix("path:"), browser.settings.focusSeenApps[app.bundleID] != app.name {
            browser.settings.focusSeenApps[app.bundleID] = app.name
            browser.markDirty()
        }
        if pendingBank == app.bundleID {
            // Let through from the bank a moment ago: the meter starts now that it's here.
            pendingBank = nil
            updateGate { $0.openSpan(app: app.bundleID, rate: group.rate, at: now) }
            return
        }
        if gate.openSpan?.app == app.bundleID { return }
        let step = gate.step(for: app.bundleID, group: group, in: session, at: now, lastLeft: lastLeft, hasAgent: hasAgent)
        if step == .pass {
            // A pass from the agent or the appeal runs on its own clock; otherwise it's the bank.
            if gate.pass(for: app.bundleID, at: now) == nil {
                updateGate { $0.openSpan(app: app.bundleID, rate: group.rate, at: now) }
            }
            if prompt?.app.bundleID == app.bundleID { prompt = nil }
            return
        }
        block(app, group: group, step: step)
    }

    /// The app on the meter quit or was hidden: stop the meter.
    private func wentAway(_ bundleID: String) {
        guard let browser, let gate = browser.focus?.gate else { return }
        if gate.openSpan?.app == bundleID {
            let now = browser.focusClock()
            updateGate { $0.closeSpan(at: now) }
            lastLeft = (bundleID, now)
        }
        if front?.bundleID == bundleID { front = nil }
        if pendingBank == bundleID { pendingBank = nil }
    }

    /// Hides `app` and shows its gate in Sail.
    private func block(_ app: GateApp, group: AppGroup, step: GateStep? = nil) {
        guard let browser, let session = browser.focus, let gate = session.gate else { return }
        let now = browser.focusClock()
        let step = step ?? gate.step(for: app.bundleID, group: group, in: session, at: now, lastLeft: nil, hasAgent: hasAgent)
        guard step != .pass else { return }
        hideApp(app)
        if front?.bundleID == app.bundleID { front = nil }
        if let prompt, prompt.app.bundleID == app.bundleID, prompt.step == step || prompt.asking {
            // Same gate again (clicked the Dock icon): keep what's typed and the pause running.
        } else {
            let prompt = GatePrompt(app: app, group: group, step: step)
            if step == .pause { prompt.pauseEnds = now.addingTimeInterval(TimeInterval(AppGate.pauseSeconds)) }
            askTask?.cancel()
            self.prompt = prompt
        }
        if step == .browser { log(.browserRefused, app) }
        bringSailForward()
        // Check it took: a hide can be dropped while the app is still unhiding itself.
        for delay in [0.3, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, let browser = self.browser, let gate = browser.focus?.gate,
                      browser.focus?.phase(at: browser.focusClock()).isFocus == true,
                      gate.pass(for: app.bundleID, at: browser.focusClock()) == nil, self.pendingBank != app.bundleID,
                      self.frontmost()?.bundleID == app.bundleID else { return }
                self.hideApp(app)
                self.bringSailForward()
            }
        }
    }

    private func letThroughFromBank(_ app: GateApp) {
        log(.pause, app)
        prompt = nil
        pendingBank = app.bundleID
        openApp(app)
    }

    // MARK: The card's buttons

    /// Back: the app stays hidden; return to the last app that was let through (or stay in Sail).
    func back() {
        askTask?.cancel()
        askTask = nil
        prompt = nil
        if let lastFree, !Self.running(lastFree).isEmpty { openApp(lastFree) }
    }

    /// Whether Ask is offered: a key is set (read from the Keychain once, then cached).
    var hasAgent: Bool {
        _ = keyChanges  // views showing this redraw when the key is saved or removed
        if judgeOverride != nil { return true }
        if keyPresent == nil { keyPresent = keyStore.load() != nil }
        return keyPresent == true
    }
    @ObservationIgnored private var keyPresent: Bool?
    private var keyChanges = 0

    /// Settings › Focus: keep a new key, or remove it.
    @discardableResult
    func saveKey(_ key: String) -> Bool {
        let saved = keyStore.save(key)
        keyPresent = nil
        keyChanges += 1
        return saved
    }

    func deleteKey() {
        keyStore.delete()
        keyPresent = false
        keyChanges += 1
    }

    /// Ask: send the reason to the agent. A yes opens the app for its minutes; a no or a failure
    /// leaves the appeal.
    func ask() {
        guard let browser, let session = browser.focus, let gate = session.gate, let prompt, prompt.step == .ask, !prompt.asking else { return }
        let reason = prompt.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard reason.count >= Self.minimumReason else { return }
        let judge: GateJudge
        if let judgeOverride {
            judge = judgeOverride
        } else if let key = keyStore.load() {
            judge = OpenAIGateJudge(key: key)
        } else {
            prompt.step = .appeal
            return
        }
        let now = browser.focusClock()
        let earlier = gate.asks.map { item in
            (item.reason, item.verdict.map { $0.kind == .allowed ? "allowed \($0.minutes ?? 0) min" : $0.kind == .denied ? "denied" : "no answer" } ?? "no answer")
        }
        let request = GateAsk(app: prompt.app.name, group: prompt.group, reason: reason, task: session.task,
                              minutesLeft: max(0, Int(session.end().timeIntervalSince(now) / 60)),
                              ceiling: gate.agentCeiling, earlier: earlier)
        log(.ask, prompt.app, text: reason)
        prompt.asking = true
        prompt.error = nil
        askTask = Task { [weak self, weak prompt] in
            let result: Result<GateVerdict, Error>
            do { result = .success(try await judge.judge(request)) } catch { result = .failure(error) }
            guard !Task.isCancelled, let self, let prompt else { return }
            self.answered(prompt, result)
        }
    }

    static let minimumReason = 12

    private func answered(_ prompt: GatePrompt, _ result: Result<GateVerdict, Error>) {
        guard let browser, self.prompt === prompt else { return }
        prompt.asking = false
        switch result {
        case .success(let verdict) where verdict.allow:
            log(.allowed, prompt.app, text: verdict.reason, minutes: verdict.minutes)
            grant(prompt.app, minutes: verdict.minutes, source: .agent)
            browser.showToast("\(prompt.app.name) for \(verdict.minutes) min: \(verdict.reason)", symbol: "checkmark.seal")
        case .success(let verdict):
            log(.denied, prompt.app, text: verdict.reason)
            prompt.verdict = verdict
            prompt.step = .appeal
        case .failure(let error):
            // Only Sail's own wording is kept (never server text).
            let message = (error as? GateAgentError)?.errorDescription ?? "The agent couldn't be reached."
            log(.agentFailed, prompt.app, text: message)
            prompt.error = message
            prompt.step = .appeal
        }
    }

    /// Appeal: the challenge (§42), which grants a 5-minute pass when passed.
    func appeal() {
        guard let browser, let prompt else { return }
        askTask?.cancel()
        let kind = FocusChallengeKind.appAppeal(app: prompt.app.bundleID, name: prompt.app.name)
        appealApp = prompt.app
        self.prompt = nil
        browser.focusChallenge = kind
    }
    @ObservationIgnored private var appealApp: GateApp?

    /// The appeal was passed.
    func grantAppeal(app bundleID: String, name: String) {
        guard let browser else { return }
        let app = appealApp?.bundleID == bundleID ? appealApp! : (gateApp(bundleID) ?? GateApp(bundleID: bundleID, name: name, category: nil))
        appealApp = nil
        log(.appeal, app, minutes: AppGate.appealMinutes)
        browser.focusChallenge = nil
        grant(app, minutes: AppGate.appealMinutes, source: .appeal)
        browser.showToast("\(name) for \(AppGate.appealMinutes) min", symbol: "lock.open")
    }

    private func grant(_ app: GateApp, minutes: Int, source: AppPass.Source) {
        guard let browser else { return }
        let now = browser.focusClock()
        updateGate { $0.passes.append(AppPass(app: app.bundleID, start: now, end: now.addingTimeInterval(TimeInterval(minutes * 60)), source: source)) }
        prompt = nil
        openApp(app)
    }

    // MARK: Quitting and relaunching

    /// Sail is quitting. A logout, restart or shutdown stands the watcher down; any other quit
    /// during a focus leaves a note that it was on purpose (so the watcher always reopens it and
    /// doesn't count it as a crash). The meter stops at the quit.
    private func sailQuitting() {
        guard let browser, let session = browser.focus, session.endedAt == nil else { return }
        if session.gate?.openSpan != nil {
            let now = browser.focusClock()
            updateGate { $0.closeSpan(at: now) }
        }
        if Self.quitIsPowerOff() {
            watcher.standDown()
        } else {
            watcher.noteCleanQuit()
        }
    }

    /// The quit Apple event says logout, restart or shutdown.
    static func quitIsPowerOff() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == kCoreEventClass, event.eventID == kAEQuitApplication,
              let reason = event.attributeDescriptor(forKeyword: kAEQuitReason)?.typeCodeValue else { return false }
        return [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAEShowShutdownDialog, kAERestart, kAEShutDown]
            .map { OSType($0) }.contains(OSType(reason))
    }

    /// A span still open when Sail was last closed (a crash: a clean quit closes it): charge only
    /// up to when focus.json was last written, not the hours Sail was closed.
    private func settleSpanAfterRelaunch() {
        guard let browser, let span = browser.focus?.gate?.openSpan else { return }
        let written = (try? FileManager.default.attributesOfItem(atPath: browser.store.focusURL.path))?[.modificationDate] as? Date
        let end = max(span.start, min(written ?? span.start, browser.focusClock()))
        updateGate { $0.closeSpan(at: end) }
    }

    // MARK: Helpers

    private func group(of app: GateApp, _ gate: FocusGate) -> AppGroup {
        AppGate.group(for: app, overrides: gate.overrides)
    }

    private func closeAll() {
        askTask?.cancel()
        askTask = nil
        prompt = nil
        pendingBank = nil
        if let browser, browser.focus?.gate?.openSpan != nil {
            let now = browser.focusClock()
            updateGate { $0.closeSpan(at: now) }
        }
        lastLeft = nil
        front = nil
    }

    private func updateGate(_ change: (inout FocusGate) -> Void) {
        guard let browser, var session = browser.focus, var gate = session.gate else { return }
        change(&gate)
        session.gate = gate
        browser.focus = session
        browser.store.saveFocus(session)
    }

    private func log(_ kind: GateEvent.Kind, _ app: GateApp, text: String? = nil, minutes: Int? = nil) {
        guard let browser else { return }
        let event = GateEvent(kind: kind, app: app.bundleID, name: app.name, at: browser.focusClock(), text: text, minutes: minutes)
        updateGate { gate in
            gate.log.append(event)
            if gate.log.count > 200 { gate.log.removeFirst(gate.log.count - 200) }
        }
    }

    /// The app for a bundle ID, if it's running (or it's the one in front or at the gate).
    private func gateApp(_ bundleID: String) -> GateApp? {
        if let prompt, prompt.app.bundleID == bundleID { return prompt.app }
        if let front, front.bundleID == bundleID { return front }
        if let running = runningApps().first(where: { $0.bundleID == bundleID }) { return running }
        if !bundleID.hasPrefix("path:"), let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            return describe(running)
        }
        return browser?.settings.focusSeenApps[bundleID].map { GateApp(bundleID: bundleID, name: $0, category: nil) }
    }

    static let sailID = "io.github.purabola.sail"

    /// What the gate needs to know about a running app.
    func describe(_ app: NSRunningApplication) -> GateApp {
        var described = Self.basicDescription(app)
        if let url = app.bundleURL, described.bundleID != Self.sailID {
            if webApps == nil {
                webApps = Set(NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!).map(\.standardizedFileURL))
            }
            described.opensWeb = webApps?.contains(url.standardizedFileURL) == true
        }
        return described
    }

    nonisolated static func basicDescription(_ app: NSRunningApplication) -> GateApp {
        // Sail by its process (a `swift run` build has no bundle ID), others by bundle ID or path.
        let id: String
        if app.processIdentifier == getpid() {
            id = sailID
        } else if let bundleID = app.bundleIdentifier {
            id = bundleID
        } else {
            id = "path:" + (app.executableURL?.path ?? "pid\(app.processIdentifier)")
        }
        let category = app.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String }
        return GateApp(bundleID: id, name: app.localizedName ?? id, category: category, pid: app.processIdentifier,
                       regular: app.activationPolicy == .regular)
    }

    /// The running processes for `app`: by pid when it has no bundle ID, else every instance.
    nonisolated static func running(_ app: GateApp) -> [NSRunningApplication] {
        if app.bundleID.hasPrefix("path:") || app.bundleID == sailID {
            return app.pid.flatMap { NSRunningApplication(processIdentifier: $0) }.map { [$0] } ?? []
        }
        return NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID)
    }

    /// What the floating timer shows instead of the countdown while a gated app is in front: the
    /// bank draining (at that app's rate), or the time left on its pass.
    struct Meter: Equatable {
        var app: String
        var seconds: TimeInterval
        var rate: Double
        var isPass: Bool
        /// How full: the bank against the whole focus's share, or the pass against its length.
        var fraction: Double
    }

    func meter() -> Meter? {
        guard let browser, let session = browser.focus, let gate = session.gate, let front else { return nil }
        let now = browser.focusClock()
        guard session.phase(at: now).isFocus else { return nil }
        if let span = gate.openSpan, span.app == front.bundleID {
            let whole = Double(session.focusMinutes * 60 * gate.percent) / 100
            let balance = gate.balance(in: session, at: now)
            return Meter(app: front.name, seconds: balance, rate: span.rate, isPass: false,
                         fraction: whole > 0 ? min(1, balance / whole) : 0)
        }
        if let pass = gate.pass(for: front.bundleID, at: now) {
            let length = pass.end.timeIntervalSince(pass.start)
            let left = pass.end.timeIntervalSince(now)
            return Meter(app: front.name, seconds: left, rate: 1, isPass: true, fraction: length > 0 ? left / length : 0)
        }
        return nil
    }

    /// The bank now and the most it can reach this focus, for the sidebar card.
    func bankStatus() -> (balance: TimeInterval, whole: TimeInterval)? {
        guard let browser, let session = browser.focus, let gate = session.gate else { return nil }
        return (gate.balance(in: session, at: browser.focusClock()), Double(session.focusMinutes * 60 * gate.percent) / 100)
    }

    /// The bank left now, for the card.
    func balance() -> TimeInterval {
        guard let browser, let session = browser.focus, let gate = session.gate else { return 0 }
        return gate.balance(in: session, at: browser.focusClock())
    }
}

// MARK: - The watcher

/// Starts and keeps alive `SailWatch` (Sources/SailWatch) while a focus runs, so quitting Sail
/// reopens it. Only during a focus; no login item. Each side notices the other exiting through
/// the kernel (a kqueue source there, `terminationHandler` here), so neither polls.
@MainActor
final class FocusWatcher {
    private var process: Process?
    private var standingDown = false
    private var restarts = 0
    private var focusFile: URL?
    private var stateDir: URL?
    private var dryRun: String?
    private var enabled = false

    /// Sets where it watches. Off for a test store unless `SAIL_GATE_WATCH_DRYRUN=<file>` is set,
    /// where it writes "would relaunch" there instead of opening anything.
    func configure(store: Store, env: [String: String]) {
        focusFile = store.focusURL
        stateDir = store.directory
        if store.isTestStore {
            dryRun = env["SAIL_GATE_WATCH_DRYRUN"]
            enabled = dryRun != nil
        } else {
            enabled = true
        }
    }

    var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/SailWatch")
    }

    /// The note a plain quit leaves for the watcher (SailWatch reads and removes it).
    var cleanQuitURL: URL? { stateDir?.appendingPathComponent("focus-watch-quit") }

    var isRunning: Bool { process?.isRunning == true }
    var pid: Int32? { process?.isRunning == true ? process?.processIdentifier : nil }

    func start() {
        guard enabled, !standingDown, process?.isRunning != true, let focusFile, let stateDir,
              FileManager.default.isExecutableFile(atPath: helperURL.path) else { return }
        let process = Process()
        process.executableURL = helperURL
        var arguments = ["--pid", String(ProcessInfo.processInfo.processIdentifier),
                         "--focus", focusFile.path, "--state", stateDir.path,
                         "--app", Bundle.main.bundleURL.path]
        if let dryRun { arguments += ["--dry-run", dryRun] }
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] ended in
            let status = ended.terminationStatus
            DispatchQueue.main.async { self?.ended(status) }
        }
        do {
            try process.run()
            self.process = process
        } catch {
            print("[gate] watcher didn't start: \(error)")
        }
    }

    /// Killed or crashed while a focus runs: start it again, a few times per focus at most.
    private func ended(_ status: Int32) {
        process = nil
        guard !standingDown, enabled else { return }
        guard restarts < 5 else {
            print("[gate] watcher keeps exiting (\(status)); not restarting it this focus")
            return
        }
        restarts += 1
        start()
    }

    /// The focus ended: stop it (and allow it again for the next focus).
    func stop() {
        process?.terminationHandler = nil  // a stop on purpose isn't a reason to start it again
        process?.terminate()
        process = nil
        restarts = 0
    }

    /// Sail is quitting on purpose during a focus: say so, so the watcher reopens it without
    /// counting the quit toward its crash limit.
    func noteCleanQuit() {
        guard enabled, let cleanQuitURL else { return }
        try? Data().write(to: cleanQuitURL, options: .atomic)
    }

    /// Logout, restart or shutdown: stop it. If Sail is still running a minute and a half later,
    /// the logout was cancelled, so it starts again (a cancelled logout isn't a way out).
    func standDown() {
        standingDown = true
        process?.terminationHandler = nil
        process?.terminate()
        process = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
            guard let self, self.standingDown else { return }
            self.standingDown = false
            if let focusFile = self.focusFile, FileManager.default.fileExists(atPath: focusFile.path) { self.start() }
        }
    }
}
