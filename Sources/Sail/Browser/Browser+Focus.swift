import SwiftUI
import AppKit
import WebKit

/// What the challenge is standing in front of.
enum FocusChallengeKind: Equatable {
    case unplannedBreak
    case endEarly
    /// The appeal at the app gate (PLAN.md section 70): passing it opens that app for 5 minutes.
    case appAppeal(app: String, name: String)

    /// The challenge card's title.
    var title: String {
        switch self {
        case .unplannedBreak: "Before your break"
        case .endEarly: "Before you end this focus"
        case .appAppeal(_, let name): "Before you open \(name)"
        }
    }

    /// The breathing stage's line under its title.
    var decideDetail: String {
        switch self {
        case .unplannedBreak: "Then decide: take the break, or keep going."
        case .endEarly: "Then decide: end this focus, or keep going."
        case .appAppeal(_, let name): "Then decide: open \(name), or keep going."
        }
    }

    /// The button that does what the challenge was for.
    func finishLabel(breakMinutes: Int) -> String {
        switch self {
        case .unplannedBreak: "Take my \(breakMinutes) minutes"
        case .endEarly: "End my focus"
        case .appAppeal(_, let name): "Open \(name) for \(AppGate.appealMinutes) minutes"
        }
    }
}

/// Settings › Focus "add a site" field.
@MainActor @Observable
final class FocusSiteField {
    var text = ""
}

/// Focus mode: a timer with planned breaks, sites that rest during focus blocks, and a challenge
/// before an unplanned break or ending early (Strict: quitting and relaunching resumes it).
/// The session is plain dates (FocusSession); this side applies it to tabs and the UI.
extension Browser {
    // MARK: Loading

    /// At launch, before any tab wakes: carry on with a saved focus, or log one that ended while
    /// Sail was closed and show its summary.
    func restoreFocus(_ env: [String: String]) {
        if store.isTestStore, let offset = env["SAIL_FOCUS_NOW_OFFSET"].flatMap(TimeInterval.init) {
            focusClock = { Date.now.addingTimeInterval(offset) }
        }
        focusSoundsEnabled = env["SAIL_SELFTEST"] == nil && env["SAIL_RENDER_FOCUS"] == nil
        focusLog = store.loadFocusLog()
        appGate.attach(self, env: env)
        if let session = store.loadFocus() { resumeFocus(session) }
        // Launched behind another app (at login, say) with a focus running: float the timer once
        // Sail is up, since no "Sail went to the background" will come.
        if focus != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.updateFocusPanel(appIsActive: NSApp.isActive)
            }
        }
    }

    /// A saved focus: carry on with it, or, if it's already over, log it.
    func resumeFocus(_ session: FocusSession) {
        if session.phase(at: focusClock()) == .finished {
            finishFocus(session, announce: false)
        } else {
            focus = session
            focusChanged(announce: false)
        }
    }

    // MARK: Starting

    /// Opens the Start Focus sheet, filled in with what you used last time.
    func openFocusSetup(task: String? = nil, minutes: Int? = nil) {
        guard focus == nil else { return }
        commandBar = nil
        focusSetup = defaultFocusDraft(task: task, minutes: minutes)
        // The task list shows what's cached at once; this only catches it up (never waited for).
    }

    func defaultFocusDraft(task: String? = nil, minutes: Int? = nil) -> FocusDraft {
        var draft = FocusDraft()
        draft.task = task ?? settings.focusLastTask
        draft.prefilledTask = task == nil ? draft.task : ""
        draft.icon = settings.focusLastIcon
        draft.minutes = min(max(minutes ?? settings.focusMinutes, 10), 240)
        draft.customMinutes = !FocusStyle.durationChoices.contains(draft.minutes)
        draft.breakEvery = settings.focusBreakEvery
        draft.breakMinutes = settings.focusBreakMinutes
        draft.blocklist = settings.focusBlocklist
        draft.offeredSites = settings.focusBlocklist + settings.focusOfferedSites.filter { !settings.focusBlocklist.contains($0) }
        return draft
    }

    /// The sites you left resting are the next focus's list; ones you switched off stay offered,
    /// unchecked. (Settings › Focus edits the same list.)
    func rememberSites(from draft: FocusDraft) {
        settings.focusBlocklist = draft.offeredSites.filter { draft.blocklist.contains($0) }
            + draft.blocklist.filter { !draft.offeredSites.contains($0) }
        settings.focusOfferedSites = draft.offeredSites.filter { !draft.blocklist.contains($0) }
    }

    func startFocus(_ draft: FocusDraft) {
        guard focus == nil else { return }
        screenTime?.update()  // time until now is before the focus, not in it
        var draft = draft
        var session = draft.session(start: focusClock())
        // Other apps (§70): the bank's share is copied now, so Settings can't change a running focus.
        if settings.focusGateApps {
            session.gate = FocusGate(percent: settings.focusGatePercent, overrides: settings.focusAppGroups)
        }
        // The next focus starts the same way.
        settings.focusMinutes = session.focusMinutes
        settings.focusBreakEvery = session.breakEvery ?? 0
        settings.focusBreakMinutes = session.breakMinutes
        settings.focusLastTask = draft.task.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.focusLastIcon = session.icon
        rememberSites(from: draft)
        markDirty()
        focusSetup = nil
        focusSummary = nil
        focus = session
        focusChanged(announce: false)
        showToast(session.blocklist.isEmpty ? "Focus started" : "Your sites are resting", symbol: "leaf.fill")
        focusPage()
    }

    // MARK: Breaks and ending

    /// The Break button: during focus it opens the challenge; it's free to come back early from a break.
    func requestFocusBreak() {
        guard let focus, focus.phase(at: focusClock()).isFocus else { return }
        focusChallenge = .unplannedBreak
    }

    func requestEndFocus() {
        guard focus != nil else { return }
        focusChallenge = .endEarly
    }

    /// "Never mind, back to focus": the challenge closes and its progress is gone.
    func cancelFocusChallenge() {
        focusChallenge = nil  // which gives the page the keyboard back
    }

    /// The challenge was passed: do what it was for.
    func passFocusChallenge() {
        switch focusChallenge {
        case .unplannedBreak: takeUnplannedBreak()
        case .endEarly: endFocusEarly()
        case .appAppeal(let app, let name): appGate.grantAppeal(app: app, name: name)
        case nil: break
        }
    }

    /// Starts an unplanned break (`settings.focusUnplannedBreakMinutes`) from now. The focus clock
    /// stops meanwhile, so it doesn't eat into your focus time. Only after the challenge.
    func takeUnplannedBreak() {
        guard var session = focus, session.phase(at: focusClock()).isFocus else { return }
        let now = focusClock()
        let minutes = Settings.clampUnplannedBreak(settings.focusUnplannedBreakMinutes)
        session.pauses.append(FocusPause(start: now, end: now.addingTimeInterval(TimeInterval(minutes * 60))))
        focusChallenge = nil
        focus = session
        focusChanged(announce: false)
        showToast("Enjoy your \(minutes) minutes", symbol: "cup.and.saucer.fill")
    }

    /// "Back to focus" during a break (planned or not): free, the rest of the plan moves earlier.
    func endBreakEarly() {
        guard var session = focus else { return }
        let now = focusClock()
        switch session.phase(at: now) {
        case .plannedBreak:
            guard let current = session.segments().first(where: { $0.kind == .plannedBreak && now >= $0.start && now < $0.end })
            else { return }
            session.breaksEndedEarly[current.block] = now
        case .unplannedBreak:
            guard let index = session.pauses.lastIndex(where: { now >= $0.start && now < $0.end }) else { return }
            session.pauses[index].end = now
        default:
            return
        }
        focus = session
        focusChanged(announce: true)
    }

    /// Ends the focus now (after the challenge).
    func endFocusEarly() {
        guard var session = focus else { return }
        session.endedAt = focusClock()
        session.endedEarly = true
        finishFocus(session, announce: false)
        showToast("Focus ended. Your sites are open again", symbol: "leaf.fill")
    }

    func dismissFocusSummary() {
        focusSummary = nil
    }

    /// Logs a finished focus, shows its summary, and opens every resting site again.
    private func finishFocus(_ session: FocusSession, announce: Bool) {
        let now = focusClock()
        var entry = FocusLog.entry(for: session, at: min(now, session.end()))
        entry.screenTime = screenTime?.takeFocusSummary(for: session, end: entry.end)
        entry.gateSummary = session.gate?.summary(at: min(now, session.end()))
        focusLog.append(entry)
        if focusLog.count > FocusLog.limit { focusLog.removeFirst(focusLog.count - FocusLog.limit) }
        store.saveFocusLog(focusLog)
        focus = nil
        focusPhase = nil
        focusChallenge = nil
        focusSummary = entry
        focusChanged(announce: false)
        if announce {
            playFocusSound()
            showToast("Focus done. Nice work", symbol: "sparkles")
        }
    }

    // MARK: Keeping up with the clock

    /// After any change to the session: save it at once, then catch up with the clock.
    private func focusChanged(announce: Bool) {
        store.saveFocus(focus)
        if focus != nil, focusTimer == nil {
            // Common modes: it keeps ticking while a menu is open or a modal alert is up.
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.focusTick() }
            }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            focusTimer = timer
        } else if focus == nil {
            focusTimer?.invalidate()
            focusTimer = nil
        }
        focusTick(announce: announce)
        appGate.focusChanged()
        // Not while Sail is still starting up (not active yet, but about to be).
        if NSApp?.isRunning == true { updateFocusPanel(appIsActive: NSApp.isActive) }
    }

    /// Every second while a focus runs: notices a new phase (break time, back to focus, done) and
    /// applies it. Nothing changes between phases, so most ticks do nothing.
    func focusTick(announce: Bool = true) {
        defer { appGate.tick() }  // other apps (§70): bank, passes, the pause
        guard let session = focus else {
            if focusPhase != nil { focusPhase = nil }
            applyFocusBlocking()
            return
        }
        let now = focusClock()
        focusNow = now
        let phase = session.phase(at: now)
        if phase == .finished {
            finishFocus(session, announce: announce)
            return
        }
        // Once a minute (it reads and decodes the file): a focus.json deleted or edited meanwhile.
        focusFileCheck += 1
        if focusFileCheck >= 60 {
            focusFileCheck = 0
            store.ensureFocusSaved(session)
        }
        guard phase != focusPhase else { return }
        let previous = focusPhase
        focusPhase = phase
        applyFocusBlocking()
        // A planned break (or the end) arriving mid-challenge closes it: nothing left to unlock.
        if !phase.isFocus { focusChallenge = nil }
        guard announce, let previous else { return }
        if previous.isFocus, case .plannedBreak(let until) = phase {
            playFocusSound()
            let minutes = max(1, Int((until.timeIntervalSince(focusClock()) / 60).rounded()))
            showToast("Break time — \(minutes) min", symbol: "cup.and.saucer.fill")
        } else if previous.isBreak, phase.isFocus {
            playFocusSound()
            showToast("Back to \(session.task)", symbol: "leaf.fill")
        }
    }

    private func playFocusSound() {
        guard focusSoundsEnabled else { return }
        NSSound(named: "Glass")?.play()
    }

    // MARK: Resting sites

    /// Whether `url` is kept from opening right now: a focus block is on and its site is listed.
    func isBlocking(_ url: URL?) -> Bool {
        guard let focus, let url else { return false }
        return focus.phase(at: focusClock()).isFocus && FocusSession.blocks(url, list: focus.blocklist)
    }

    /// Covers (or uncovers) every tab on a resting site, for the phase now. Covered tabs on screen
    /// stop their media; ones in the background are put to sleep. Uncovered ones load again.
    func applyFocusBlocking() {
        let blocking = focus.map { $0.phase(at: focusClock()).isFocus } ?? false
        let list = focus?.blocklist ?? []
        let visible = visibleTabs
        for tab in allTabs {
            let url = tab.focusBlockedURL ?? tab.url
            if blocking, FocusSession.blocks(url, list: list) {
                if tab.focusBlockedURL == nil { tab.focusBlockedURL = url }
                guard let webView = tab.webView else { continue }
                if visible.contains(where: { $0 === tab }) {
                    FullscreenDiagnostics.shared.note("[sail] focus block covers the tab on screen: \(FullscreenDiagnostics.host(tab))")
                    if tab.isAudible || tab.isPlayingVideo { tab.setPaused(true) }
                    webView.setAllMediaPlaybackSuspended(true, completionHandler: nil)
                    // No full screen (left the way Esc leaves it) and no picture in picture.
                    if !tab.leaveVideoFullScreen() { webView.closeAllMediaPresentations {} }
                } else {
                    tab.sleep()
                }
            } else if let blocked = tab.focusBlockedURL {
                tab.focusBlockedURL = nil
                if let webView = tab.webView {
                    webView.setAllMediaPlaybackSuspended(false, completionHandler: nil)
                    // Its load was refused: load it now (unless it's already opening another
                    // page, from the resting page's Go Back or ⌘L). A restored history item
                    // loads in place, keeping its back and forward lists.
                    if Self.showsNoPage(webView, tab: tab), !webView.isLoading || webView.url == blocked {
                        if let item = webView.backForwardList.currentItem, !tab.hasCommittedPage, item.url == blocked {
                            webView.go(to: item)
                        } else {
                            tab.load(blocked)
                        }
                    }
                }
            }
        }
        if blocking, selectedTab?.focusBlockedURL != nil, let window = selectedTab?.webView?.window,
           let webView = selectedTab?.webView,
           window.firstResponder === webView || (window.firstResponder as? NSView)?.isDescendant(of: webView) == true {
            window.makeFirstResponder(nil)  // Space mustn't reach the page under the resting page
        }
    }

    /// The Start Focus sheet or the challenge covers the window: Sail's own bars (⌘T, ⌘L, ⌘F…)
    /// would open under it and take the keyboard unseen.
    var focusOverlayOpen: Bool { focusSetup != nil || focusChallenge != nil || appGate.prompt != nil }

    /// A refused navigation: a tab with nothing on it shows the resting page; a tab already on a
    /// page stays there, with a note. A covered page (already under the resting page) is refused
    /// quietly: its own refreshes and redirects aren't the user's doing.
    func refuseBlocked(_ url: URL, in tab: Tab?, webView: WKWebView) {
        if let tab, Self.showsNoPage(webView, tab: tab) {
            tab.focusBlockedURL = url
            tab.url = url
            if tab === selectedTab, webView.window?.firstResponder === webView { webView.window?.makeFirstResponder(nil) }
        } else if tab?.focusBlockedURL != nil {
            return
        } else {
            showFocusRefusal(url)
        }
    }

    /// Nothing committed yet (or only about:blank). Not `webView.url`: through a redirect (t.co,
    /// google.com/url) that's already the redirector's provisional address. Not the back-forward
    /// list alone: a tab waking from saved history has a current item before anything loads.
    static func showsNoPage(_ webView: WKWebView, tab: Tab?) -> Bool {
        tab?.hasCommittedPage == false || webView.backForwardList.currentItem == nil
            || webView.url?.absoluteString == "about:blank"
    }

    func showFocusRefusal(_ url: URL) {
        let site = ContentBlocker.siteKey(url) ?? "This site"
        showToast("\(site) is resting until \(Self.focusTime(focusSitesOpen().date))", symbol: "moon.fill")
    }

    /// When resting sites open again: the next planned break, or the end.
    func focusSitesOpen() -> (date: Date, isBreak: Bool) {
        focus?.sitesOpen(after: focusClock()) ?? (focusClock(), false)
    }

    /// "3:40" (or "15:40"): times in focus UI, without AM/PM.
    nonisolated static func focusTime(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute(.twoDigits))
    }

    /// Focus time today, finished focuses plus the one running.
    func focusedToday() -> TimeInterval {
        FocusLog.focusedToday(focusLog, running: focus, now: focusClock())
    }

    // MARK: Floating timer

    /// The timer floats over other apps only while Sail isn't in front (inside Sail it's the
    /// sidebar card) or its window is minimized (the card is in the Dock then), and only with the
    /// browser window open: hiding the panel when it's the last window would count as "last
    /// window closed" and quit Sail.
    func updateFocusPanel(appIsActive: Bool) {
        if focus != nil, let window = NSWindow.browser, !appIsActive || window.isMiniaturized {
            if focusPanel == nil { focusPanel = FocusPanel(browser: self) }
            focusPanel?.show()
        } else {
            focusPanel?.hide()
        }
    }

    // MARK: Command bar

    /// ⌘T rows for "focus…": "focus" or "fo" offers Start Focus; "focus 50 essay" also offers to
    /// start 50 minutes on "essay" right away. While a focus runs: Take a Break and End Focus.
    /// Nil when the text isn't about focus.
    func focusCommandResults(_ text: String) -> [CommandResult]? {
        let words = text.lowercased().split(separator: " ").map(String.init)
        guard let first = words.first, first.count >= 2, "focus".hasPrefix(first) else { return nil }
        guard words.count == 1 || first == "focus" else { return nil }
        if focus != nil {
            var rows: [CommandResult] = []
            if focusPhase?.isBreak == true {
                rows.append(CommandResult(id: "focus-back", icon: .symbol("leaf"), title: "Back to Focus", detail: "Focus") { [unowned self] in
                    commandBar = nil
                    endBreakEarly()
                })
            } else {
                rows.append(CommandResult(id: "focus-break", icon: .symbol("cup.and.saucer"), title: "Take a Break…", detail: "Focus") { [unowned self] in
                    commandBar = nil
                    requestFocusBreak()
                })
            }
            rows.append(CommandResult(id: "focus-end", icon: .symbol("stop.circle"), title: "End Focus…", detail: "Focus") { [unowned self] in
                commandBar = nil
                requestEndFocus()
            })
            return rows
        }
        let rest = Array(words.dropFirst())
        let minutes = rest.first.flatMap(Int.init).map { min(max($0, 10), 240) }
        // The task as typed (keeping its capitals), after "focus" and the minutes.
        let original = text.split(separator: " ").map(String.init)
        let task = original.dropFirst(minutes == nil ? 1 : 2).joined(separator: " ")
        var rows: [CommandResult] = []
        if let minutes {
            rows.append(CommandResult(id: "focus-now", icon: .symbol("timer"),
                                      title: task.isEmpty ? "Focus for \(minutes) min" : "Focus for \(minutes) min · \(task)",
                                      detail: "Start Now") { [unowned self] in
                commandBar = nil
                startFocus(defaultFocusDraft(task: task.isEmpty ? nil : task, minutes: minutes))
            })
        }
        rows.append(CommandResult(id: "focus-setup", icon: .symbol("leaf"), title: "Start Focus…", detail: "Focus") { [unowned self] in
            openFocusSetup(task: task.isEmpty ? nil : task, minutes: minutes)
        })
        return rows
    }

    /// Focus commands for the bar's command list.
    func focusActions() -> [CommandResult] {
        func make(_ id: String, _ title: String, _ symbol: String, _ run: @escaping () -> Void) -> CommandResult {
            CommandResult(id: id, icon: .symbol(symbol), title: title, detail: "Command") { [unowned self] in
                commandBar = nil
                run()
            }
        }
        guard focus != nil else {
            return [make("action-start-focus", "Start Focus", "leaf") { [unowned self] in openFocusSetup() }]
        }
        var list: [CommandResult] = []
        if focusPhase?.isFocus == true {
            list.append(make("action-focus-break", "Take a Break", "cup.and.saucer") { [unowned self] in requestFocusBreak() })
        }
        list.append(make("action-end-focus", "End Focus", "stop.circle") { [unowned self] in requestEndFocus() })
        return list
    }
}
