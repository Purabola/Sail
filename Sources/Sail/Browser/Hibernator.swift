import Foundation
import WebKit

/// Puts background tabs to sleep so their page processes are freed:
/// - after `settings.sleepAfterMinutes` off screen (checked once a minute), and
/// - immediately for every background tab when macOS reports memory pressure.
/// Tabs on screen or playing audio/video are never put to sleep, nor are tabs with text you've
/// typed and not sent, or a sign-in popup and the page that opened it. The Memory window
/// (ProcessMemory.swift) sleeps tabs through the same checks.
@MainActor
final class Hibernator {
    private unowned let browser: Browser
    private var timer: Timer?
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)

    init(browser: Browser) {
        self.browser = browser
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweep() }
        }
        timer?.tolerance = 10  // let macOS batch the wakeup with others
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // A warning (it can come again and again on a busy Mac) spares tabs you were on in
                // the last 5 minutes, so tabs you flip between aren't closed and reloaded each
                // time. Critical sleeps them all (PLAN.md §71).
                let critical = self.pressure.data.contains(.critical)
                self.sleepAllBackground(reason: critical ? "memory pressure (critical)" : "memory pressure",
                                        sparingSince: critical ? nil : Date.now.addingTimeInterval(-Self.recentlyUsed))
            }
        }
        pressure.activate()
    }

    /// Sleeps background tabs that have been off screen longer than the setting. Not a tab on a
    /// site you allowed to show notifications (Gmail, Calendar, Slack): sleeping closes its page,
    /// which takes its notifications out of Notification Center and stops new ones. Memory
    /// pressure still sleeps those too.
    private var sweeps = 0

    func sweep() {
        // Every 5 minutes: awake tabs' histories that changed (TabHistories.swift).
        sweeps += 1
        if sweeps % 5 == 0 { browser.saveTabHistories(awakeOnly: true) }
        let cutoff = Date.now.addingTimeInterval(-Double(browser.settings.sleepAfterMinutes) * 60)
        for tab in backgroundAwakeTabs() where tab.lastActive < cutoff && !mayNotify(tab) {
            sleepUnlessPlaying(tab)
        }
    }

    func mayNotify(_ tab: Tab) -> Bool {
        SiteNotifications.origin(of: tab.url).map { browser.settings.notificationSites[$0] == true } ?? false
    }

    /// Tabs on screen within this many seconds are spared by a memory pressure warning.
    static let recentlyUsed: TimeInterval = 5 * 60

    func sleepAllBackground(reason: String, sparingSince: Date? = nil) {
        let tabs = backgroundAwakeTabs().filter { tab in sparingSince.map { tab.lastActive < $0 } ?? true }
        guard !tabs.isEmpty else { return }
        print("[hibernator] \(reason): putting \(tabs.count) background tab(s) to sleep")
        FullscreenDiagnostics.shared.note("[sail] hibernator (\(reason)): \(tabs.count) background tab(s) to sleep")
        tabs.forEach(sleepUnlessPlaying)
    }

    /// Awake tabs that aren't on screen (the selected tab and the panes of its split are).
    func backgroundAwakeTabs() -> [Tab] {
        let visible = browser.visibleTabs
        return browser.allTabs.filter { tab in tab.isAwake && !visible.contains { $0 === tab } }
    }

    private func sleepUnlessPlaying(_ tab: Tab) {
        Task { @MainActor in
            if await reasonToKeepAwake(tab) == nil { tab.sleep() }
        }
    }

    /// Why a tab mustn't be put to sleep now, or nil when it may be. Checked just before every
    /// sleep (the timer, memory pressure and the Memory window's buttons).
    func reasonToKeepAwake(_ tab: Tab) async -> KeepAwake? {
        if let reason = quickReasonToKeepAwake(tab) { return reason }
        guard let webView = tab.webView else { return .asleep }
        if let reason = await reasonInUse(tab, webView) { return reason }
        // It may have come on screen while we were checking.
        if browser.visibleTabs.contains(where: { $0 === tab }) { return .onScreen }
        return nil
    }

    /// What can be told without asking the page: on screen, full screen, picture in picture,
    /// sound playing. (The Memory window's estimates use this.)
    func quickReasonToKeepAwake(_ tab: Tab) -> KeepAwake? {
        guard let webView = tab.webView else { return .asleep }
        if browser.visibleTabs.contains(where: { $0 === tab }) { return .onScreen }
        // Never a page in video full screen (WebKit's window is showing it).
        if webView.fullscreenState != .notInFullscreen { return .fullScreen }
        // Nor one whose video is floating in picture in picture (you're watching it, and
        // closing it there took WebKit's PiP teardown, PLAN.md 56).
        if tab.isInPictureInPicture { return .pictureInPicture }
        if webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none { return .call }
        if tab.isAudible { return .sound }
        return nil
    }

    enum KeepAwake: String {
        case asleep = "already asleep", onScreen = "on screen", fullScreen = "in full screen",
             pictureInPicture = "in picture in picture", call = "on a call", sound = "playing sound",
             signIn = "signing in", draft = "has unsent text"
    }

    /// A call (camera/mic on) or sound you can hear. Muted autoplay videos (ads, previews)
    /// don't count, otherwise most news and video sites would never sleep. `tab.isAudible` comes from
    /// the media script in every frame (including embedded players); the check below is a fallback.
    /// Also text you typed and haven't sent, and a sign-in popup or the page that opened it.
    private func reasonInUse(_ tab: Tab, _ webView: WKWebView) async -> KeepAwake? {
        if webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none { return .call }
        if tab.isAudible { return .sound }
        // A sign-in popup reports back to the page that opened it: closing either breaks it.
        if await isSigningIn(tab) { return .signIn }
        if (try? await webView.callAsyncJavaScript(Self.hasDraft, contentWorld: .defaultClient)) as? Bool == true {
            return .draft
        }
        guard await webView.requestMediaPlaybackState() == .playing else { return nil }
        let script = """
        return [...document.querySelectorAll('video, audio')]
          .some(m => !m.paused && !m.muted && m.volume > 0);
        """
        let audible = try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient)
        return (audible as? Bool) == true ? .sound : nil
    }

    /// A popup still linked to the page that opened it, opened in the last 10 minutes: a sign-in
    /// (Google, Schoology, Microsoft) may still be going on, and closing either page breaks it.
    ///
    /// Every link with target=_blank also comes through WebKit's new-window path, so `opener`
    /// alone was set for most tabs opened from Schoology, Gmail, Drive and the like, and the
    /// tab and the page it came from kept each other awake for good: "signing in" was the
    /// reason more than 90% of tabs refused to sleep (PLAN.md section 63). Such a link gives the
    /// new page no `window.opener` (target=_blank implies noopener), and a real sign-in popup
    /// closes itself within minutes, so both are required now. "Recent" is 10 minutes from
    /// when it opened or from your last click or key press in it (a slow 2FA step).
    func isSigningIn(_ tab: Tab) async -> Bool {
        let popups = browser.allTabs.filter { $0.isAwake && $0.opener === tab } + [tab].filter { $0.opener?.isAwake == true }
        let recent = { (date: Date?) in date.map { Date.now.timeIntervalSince($0) < Self.signInWindow } ?? false }
        for popup in popups where popup.openedAsPopupAt != nil
            && (recent(popup.openedAsPopupAt) || recent((popup.webView as? SailWebView)?.lastUserInput)) {
            guard let webView = popup.webView else { continue }
            // A popup whose page doesn't answer within a second (an alert open, a busy script)
            // counts as signing in: keeping it awake is the safe side, and one stuck page mustn't
            // hold up the Memory window's buttons.
            if await Self.hasOpener(webView) != false { return true }
        }
        return false
    }

    static let signInWindow: TimeInterval = 10 * 60

    /// Whether the page still has `window.opener`, or nil when it didn't answer in time.
    private static func hasOpener(_ webView: WKWebView) async -> Bool? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool?, Never>) in
            var answered = false
            let answer = { (value: Bool?) in
                guard !answered else { return }
                answered = true
                continuation.resume(returning: value)
            }
            Task { @MainActor in
                let linked = try? await webView.callAsyncJavaScript("return window.opener != null", contentWorld: .defaultClient)
                answer((linked as? Bool) ?? false)  // a failed call (page gone, navigating): no link
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                answer(nil)
            }
        }
    }

    /// Notes the fields and editable areas you type into (only real typing: a page filling in
    /// fields itself doesn't count). Runs in Sail's own script world, invisible to the page.
    static let draftWatcher = WKUserScript(source: """
        window.__sailTyped = new Set();
        addEventListener('input', e => {
          if (!e.isTrusted) return;
          const el = e.target.closest && (e.target.closest('[contenteditable]') || e.target);
          if (el && el.type !== 'password' && el.type !== 'search') window.__sailTyped.add(el);
        }, true);
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)

    /// True while the page has text you typed and haven't sent (sending usually clears the field
    /// or removes it from the page).
    private static let hasDraft = """
        return [...(window.__sailTyped || [])].some(e =>
          e.isConnected && ('value' in e ? e.value : e.innerText).trim().length > 0);
        """
}
