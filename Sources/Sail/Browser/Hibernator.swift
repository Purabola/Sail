import Foundation
import WebKit

/// Puts background tabs to sleep so their page processes are freed:
/// - after `settings.sleepAfterMinutes` off screen (checked once a minute), and
/// - immediately for every background tab when macOS reports memory pressure.
/// Tabs on screen or playing audio/video are never put to sleep.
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

    /// Sleeps background tabs that have been off screen longer than the setting.
    func sweep() {
        let cutoff = Date.now.addingTimeInterval(-Double(browser.settings.sleepAfterMinutes) * 60)
        for tab in backgroundAwakeTabs() where tab.lastActive < cutoff {
            sleepUnlessPlaying(tab)
        }
    }

    func sleepAllBackground(reason: String) {
        let tabs = backgroundAwakeTabs()
        guard !tabs.isEmpty else { return }
        print("[hibernator] \(reason): putting \(tabs.count) background tab(s) to sleep")
        tabs.forEach(sleepUnlessPlaying)
    }

    private func backgroundAwakeTabs() -> [Tab] {
        let visible = browser.visibleTabs
        return browser.allTabs.filter { tab in tab.isAwake && !visible.contains { $0 === tab } }
    }

    private func sleepUnlessPlaying(_ tab: Tab) {
        Task { @MainActor in
            guard let webView = tab.webView, await !Self.isInUse(tab, webView) else { return }
            // It may have come on screen while we were checking.
            guard !browser.visibleTabs.contains(where: { $0 === tab }) else { return }
            tab.sleep()
        }
    }

    /// True for a call (camera/mic on) or sound you can hear. Muted autoplay videos (ads, previews)
    /// don't count, otherwise most news and video sites would never sleep. `tab.isAudible` comes from
    /// the media script in every frame (including embedded players); the check below is a fallback.
    private static func isInUse(_ tab: Tab, _ webView: WKWebView) async -> Bool {
        if webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none { return true }
        if tab.isAudible { return true }
        guard await webView.requestMediaPlaybackState() == .playing else { return false }
        let script = """
        return [...document.querySelectorAll('video, audio')]
          .some(m => !m.paused && !m.muted && m.volume > 0);
        """
        let audible = try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient)
        return (audible as? Bool) ?? false
    }
}
