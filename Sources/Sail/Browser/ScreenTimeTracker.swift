import AppKit
import CoreGraphics

/// Counts active time for Screen Time. Nothing runs per second: Sail notes the moment what you're
/// using changes (tab, site, Space, app) and, every 20 s, how long it's been since your last
/// input anywhere on the Mac (a system counter; no permission needed).
///
/// Time counts up to your last input, or to sound playing in the Sail tab on screen (a lecture
/// with no clicks still counts). Once the last input is `idle limit` old, the time since it is
/// left out, so a walk away never counts. Locking, sleep and the screensaver stop it at once; the
/// 20 s check itself stops until all of them are over.
@MainActor
final class ScreenTimeTracker {
    private unowned let browser: Browser
    private(set) var log: ScreenTimeLog
    /// What's being counted, and up to when it's already in `log`. Nil: not counting (idle,
    /// locked, asleep, or turned off).
    private var current: ScreenTimeContext?
    private var countedUntil = Date()
    /// Why counting is held: each reason ends on its own (a display waking under a locked screen
    /// doesn't start it).
    private var locked = false
    private var asleep = false
    private var screensaver = false
    private var paused: Bool { locked || asleep || screensaver }
    private var lastSound = Date.distantPast
    private var timer: Timer?
    /// When counting began this launch: an input from before Sail opened doesn't count.
    var startedAt = Date()
    /// When counting last stopped (idle, held, turned off): coming back counts from after it.
    private var stoppedAt: Date?
    private var dirty = false
    private var lastSave = Date()

    /// Self-test hooks: the clock, and seconds since the last input.
    var clock: () -> Date = { Date() }
    var secondsSinceInput: () -> TimeInterval = {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
    /// Self-test only: no file writes, and a made-up "what you're using".
    var savesToDisk = true
    var usesTimer = true
    var contextOverride: (() -> ScreenTimeContext)?

    /// Self-test and design renders: start from this log.
    func replaceLog(_ log: ScreenTimeLog) {
        self.log = log
        current = nil
        stoppedAt = nil
        browser.screenTimeRevision += 1
    }

    init(browser: Browser, log: ScreenTimeLog) {
        self.browser = browser
        self.log = log
        self.log.trim(now: Date())
    }

    private var idleLimit: TimeInterval { TimeInterval(browser.settings.screenTimeIdleMinutes * 60) }
    private var enabled: Bool { browser.settings.screenTimeEnabled }

    // MARK: Starting and stopping

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let holds: [(NotificationCenter, Notification.Name, ReferenceWritableKeyPath<ScreenTimeTracker, Bool>, Bool)] = [
            (distributed, Notification.Name("com.apple.screenIsLocked"), \.locked, true),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), \.locked, false),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, \.locked, true),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, \.locked, false),
            (workspace, NSWorkspace.willSleepNotification, \.asleep, true),
            (workspace, NSWorkspace.didWakeNotification, \.asleep, false),
            (workspace, NSWorkspace.screensDidSleepNotification, \.asleep, true),
            (workspace, NSWorkspace.screensDidWakeNotification, \.asleep, false),
            (distributed, Notification.Name("com.apple.screensaver.didstart"), \.screensaver, true),
            (distributed, Notification.Name("com.apple.screensaver.didstop"), \.screensaver, false),
        ]
        for (center, name, flag, value) in holds {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hold(flag, value) }
            }
        }
        let app = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification] {
            app.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
        app.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }
        startedAt = clock()
        update()
    }

    private func startTimer() {
        guard timer == nil, usesTimer else { return }
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    /// Locked, asleep or screensaver: stop now (counted up to your last input), and stop checking
    /// until every hold is over.
    func hold(_ flag: ReferenceWritableKeyPath<ScreenTimeTracker, Bool>, _ value: Bool) {
        let wasPaused = paused
        self[keyPath: flag] = value
        if paused && !wasPaused {
            stop(at: lastActivity(at: clock()))
            stopTimer()
            save()
        } else if !paused && wasPaused {
            update()
        }
    }

    /// Self-test: locked or asleep, or not.
    func setLocked(_ value: Bool) { hold(\.locked, value) }
    func setAsleep(_ value: Bool) { hold(\.asleep, value) }

    /// On quit: count up to your last input and write it out.
    func finish() {
        stop(at: lastActivity(at: clock()))
        save(wait: true)
    }

    // MARK: Counting

    /// The browser window, if it's showing (not minimized or fully covered).
    private var browserWindowShowing: Bool {
        guard let window = NSApp?.windows.first(where: \.isBrowserWindow) else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    /// Your last input, or sound playing in a Sail tab on screen while Sail is in front.
    private func lastActivity(at now: Date) -> Date {
        if NSApp?.isActive == true, browserWindowShowing, browser.visibleTabs.contains(where: \.isAudible) { lastSound = now }
        return max(now.addingTimeInterval(-secondsSinceInput()), min(lastSound, now))
    }

    /// Sail's own windows other than the browser (Settings, History, Screen Time…): time there is
    /// Sail's, not the site's. Sheets, alerts and a video's full-screen window belong to the page.
    private static let ownWindows: Set<String> = ["history", "passwords", "arc-import", "archive", "screen-time", MemoryMonitor.windowID]

    /// What you're using right now. A tab on a site that's resting during focus shows Sail's
    /// rest page, so it counts as Sail, not the site.
    func context() -> ScreenTimeContext {
        if let contextOverride { return contextOverride() }
        guard NSApp?.isActive ?? true else { return .otherApps }
        let space = browser.space.id
        if let key = NSApp?.keyWindow, !key.isBrowserWindow,
           Self.ownWindows.contains(key.identifier?.rawValue ?? "") || key.identifier?.rawValue.contains("Settings") == true {
            return .sail(site: nil, space: space)
        }
        guard browserWindowShowing, let tab = browser.selectedTab else { return .sail(site: nil, space: space) }
        let url = tab.url
        let web = ["http", "https"].contains(url?.scheme?.lowercased() ?? "")
        let site = web && !browser.isBlocking(url) ? ContentBlocker.siteKey(url)?.lowercased() : nil
        return .sail(site: site, space: space)
    }

    /// Catches up: stops at your last input once you've been idle `idleLimit`, starts again when
    /// you're back, and moves to whatever you're using now. Called on every change and every 20 s.
    func update() {
        guard !paused else { return }
        let now = clock()
        // The clock went back (set by hand, or a time zone fix): carry on from now.
        if countedUntil > now { countedUntil = now }
        guard enabled else {
            stop(at: lastActivity(at: now))
            stopTimer()
            return
        }
        startTimer()
        let last = lastActivity(at: now)
        if now.timeIntervalSince(last) >= idleLimit {
            stop(at: last)
            return
        }
        let using = context()
        if current == nil {
            // Back (or just started): from your latest input, never before Sail opened or stopped.
            current = using
            countedUntil = min(max(last, stoppedAt ?? startedAt), now)
            stoppedAt = nil
        } else if using != current {
            // Counted up to your last input only: a change while you're away (an app popping up,
            // a page redirecting) mustn't keep the idle minutes before it.
            commit(until: last)
            current = using
            countedUntil = max(countedUntil, min(last, now))
        } else {
            // Same thing: count up to the last input; the rest waits to see if you're still here.
            commit(until: last)
        }
        if let space = using.space, let name = browser.spaces.first(where: { $0.id == space })?.name,
           log.spaceNames[space.uuidString] != name {
            log.spaceNames[space.uuidString] = name
        }
        saveSoon(now)
    }

    /// Adds the time from `countedUntil` up to `end` to what's being counted (and to a running
    /// focus, for the part inside it). A span longer than any gap between checks means the Mac
    /// slept without saying so, or the clock jumped: only the last bit of it counts.
    private func commit(until end: Date) {
        guard let current, end > countedUntil else { return }
        let start = max(countedUntil, end.addingTimeInterval(-(idleLimit + 120)))
        log.add(from: start, to: end, current)
        if let session = browser.focus {
            let inside = min(end, session.end()).timeIntervalSince(max(start, session.start))
            if inside > 0 {
                if log.focus?.focusID != session.id { log.focus = FocusTally(focusID: session.id) }
                log.focus?.add(inside, current)
            }
        }
        countedUntil = end
        dirty = true
    }

    private func stop(at end: Date) {
        guard current != nil else { return }
        commit(until: max(end, countedUntil))
        current = nil
        stoppedAt = max(end, countedUntil)
    }

    /// A tab on screen started or stopped playing sound.
    func soundChanged() {
        if NSApp?.isActive == true, browserWindowShowing { lastSound = clock() }
        update()
    }

    // MARK: Reading

    /// A day's totals, including what's being counted but not yet in the log.
    func day(_ key: String) -> ScreenTimeDay? {
        guard let current, key == ScreenTimeLog.dayKey(clock()), !paused, enabled else { return log.day(key) }
        let now = clock()
        let last = lastActivity(at: now)
        guard now.timeIntervalSince(last) < idleLimit, last > countedUntil else { return log.day(key) }
        var copy = ScreenTimeLog()
        copy.days = log.day(key).map { [$0] } ?? []
        copy.add(from: countedUntil, to: last, current)
        return copy.day(key)
    }

    /// A finished focus's Screen Time (nil if Screen Time is off or nothing was counted). Away is
    /// the focus's length less its active time: idle, locked, asleep or Sail closed.
    func takeFocusSummary(for session: FocusSession, end: Date) -> FocusScreenTime? {
        update()
        defer {
            if log.focus?.focusID == session.id {
                log.focus = nil
                dirty = true
                save()
            }
        }
        guard enabled, let tally = log.focus, tally.focusID == session.id else { return nil }
        return tally.summary(resting: session.blocklist, length: end.timeIntervalSince(session.start))
    }

    func clearAll() {
        let keep = log.focus
        log = ScreenTimeLog()
        log.focus = keep.map { FocusTally(focusID: $0.focusID) }
        countedUntil = max(countedUntil, clock())
        dirty = true
        save()
        browser.screenTimeRevision += 1
    }

    // MARK: Saving

    private func saveSoon(_ now: Date) {
        if dirty, now.timeIntervalSince(lastSave) >= 120 { save() }
    }

    func save(wait: Bool = false) {
        guard dirty else { return }
        dirty = false
        lastSave = clock()
        log.trim(now: clock())
        if savesToDisk { browser.store.saveScreenTime(log, wait: wait) }
    }
}

extension ScreenTimeContext {
    var space: UUID? {
        if case .sail(_, let space) = self { return space }
        return nil
    }
}
