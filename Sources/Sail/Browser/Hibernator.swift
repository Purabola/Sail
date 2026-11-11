import Foundation
import WebKit

/// Puts background tabs to sleep so their page processes are freed:
/// - after `settings.sleepAfterMinutes` off screen (checked once a minute), and
/// - immediately for every background tab when macOS reports memory pressure.
/// Tabs on screen or playing audio/video are never put to sleep, nor are tabs with text you've
/// typed and not sent, or a sign-in popup and the page that opened it.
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
            MainActor.assumeIsolated { self?.sleepAllBackground(reason: "memory pressure") }
        }
        pressure.activate()
    }

    /// Sleeps background tabs that have been off screen longer than the setting. Not a tab on a
    /// site you allowed to show notifications (Gmail, Calendar, Slack): sleeping closes its page,
    /// which takes its notifications out of Notification Center and stops new ones. Memory
    /// pressure still sleeps those too.
    func sweep() {
        let cutoff = Date.now.addingTimeInterval(-Double(browser.settings.sleepAfterMinutes) * 60)
        for tab in backgroundAwakeTabs() where tab.lastActive < cutoff && !mayNotify(tab) {
            sleepUnlessPlaying(tab)
        }
    }

    func mayNotify(_ tab: Tab) -> Bool {
        SiteNotifications.origin(of: tab.url).map { browser.settings.notificationSites[$0] == true } ?? false
    }

    func sleepAllBackground(reason: String) {
        let tabs = backgroundAwakeTabs()
        guard !tabs.isEmpty else { return }
        print("[hibernator] \(reason): putting \(tabs.count) background tab(s) to sleep")
        FullscreenDiagnostics.shared.note("[sail] hibernator (\(reason)): \(tabs.count) background tab(s) to sleep")
        tabs.forEach(sleepUnlessPlaying)
    }

    private func backgroundAwakeTabs() -> [Tab] {
        let visible = browser.visibleTabs
        return browser.allTabs.filter { tab in tab.isAwake && !visible.contains { $0 === tab } }
    }

    private func sleepUnlessPlaying(_ tab: Tab) {
        Task { @MainActor in
            // Never a page in video full screen (WebKit's window is showing it).
            // Nor one whose video is floating in picture in picture (you're watching it, and
            // closing it there took WebKit's PiP teardown, PLAN.md 56).
            guard let webView = tab.webView, webView.fullscreenState == .notInFullscreen, !tab.isInPictureInPicture,
                  await !isInUse(tab, webView) else { return }
            // It may have come on screen while we were checking.
            guard !browser.visibleTabs.contains(where: { $0 === tab }) else { return }
            tab.sleep()
        }
    }

    /// True for a call (camera/mic on) or sound you can hear. Muted autoplay videos (ads, previews)
    /// don't count, otherwise most news and video sites would never sleep. `tab.isAudible` comes from
    /// the media script in every frame (including embedded players); the check below is a fallback.
    private func isInUse(_ tab: Tab, _ webView: WKWebView) async -> Bool {
        if webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none { return true }
        if tab.isAudible { return true }
        // A sign-in popup reports back to the page that opened it: closing either breaks it.
        if browser.allTabs.contains(where: { $0.isAwake && $0.opener === tab }) { return true }
        if let opener = tab.opener, opener.isAwake { return true }
        if (try? await webView.callAsyncJavaScript(Self.hasDraft, contentWorld: .defaultClient)) as? Bool == true {
            return true
        }
        guard await webView.requestMediaPlaybackState() == .playing else { return false }
        let script = """
        return [...document.querySelectorAll('video, audio')]
          .some(m => !m.paused && !m.muted && m.volume > 0);
        """
        let audible = try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient)
        return (audible as? Bool) ?? false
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
