import AppKit
import WebKit

/// Everyday basics: history, per-site zoom, find in page, print.
extension Browser {

    // MARK: History (one per profile)

    func history(for profile: Profile) -> History {
        if let existing = histories[profile.id] { return existing }
        let file = store.directory.appendingPathComponent("history-\(profile.id.uuidString).json")
        let history = History(fileURL: file, enabled: ProcessInfo.processInfo.environment["SAIL_BENCH_URLS"] == nil)
        histories[profile.id] = history
        return history
    }

    func recordVisit(_ tab: Tab) {
        guard let url = tab.url, let space = spaces.first(where: { $0.allTabs.contains { $0 === tab } }) else { return }
        history(for: space.profile).record(url, title: tab.title)
    }

    // MARK: Zoom (remembered per site)

    private static let zoomSteps: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    /// ⌘+ / ⌘− step through the levels; ⌘0 (`step` 0) resets to 100%.
    func zoom(step: Int) {
        guard let tab = selectedTab, let webView = tab.webView, let site = ContentBlocker.siteKey(tab.url) else { return }
        let current = webView.pageZoom
        let next: Double
        if step == 0 {
            next = 1
        } else if step > 0 {
            next = Self.zoomSteps.first { $0 > current + 0.001 } ?? Self.zoomSteps.last!
        } else {
            next = Self.zoomSteps.last { $0 < current - 0.001 } ?? Self.zoomSteps.first!
        }
        webView.pageZoom = next
        settings.zoomLevels[site] = next == 1 ? nil : next
        markDirty()
    }

    /// Applied when a page starts showing, so each site opens at its remembered zoom.
    func applyZoom(to webView: WKWebView) {
        let level = ContentBlocker.siteKey(webView.url).flatMap { settings.zoomLevels[$0] } ?? 1
        if webView.pageZoom != level { webView.pageZoom = level }
    }

    // MARK: Find in page

    func showFind() {
        guard selectedTab?.webView != nil else { return }
        isFinding = true
        findFocusRequest += 1
    }

    func find(backwards: Bool = false) {
        guard let webView = selectedTab?.webView, !findText.isEmpty else { return }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = false
        config.wraps = true
        webView.find(findText, configuration: config) { [weak self] result in
            MainActor.assumeIsolated { self?.findFoundMatch = result.matchFound }
        }
    }

    func closeFind() {
        isFinding = false
        findFoundMatch = true
        // Clears the highlighted match.
        selectedTab?.webView?.evaluateJavaScript("window.getSelection().removeAllRanges()")
        focusPage()
    }

    // MARK: Keyboard focus

    /// Gives the shown page keyboard focus, so typing, Space and the arrow keys go to it. Called on
    /// every tab switch and whenever one of Sail's text boxes (⌘T/⌘L, find, rename) closes. A new
    /// page's web view may not be in the window yet, so this retries for a moment.
    func focusPage() {
        Task { @MainActor in
            // A brand-new tab can take a moment to join the window; keep trying for ~2 s.
            for delay in [30, 120, 250, 400, 600, 800] {
                try? await Task.sleep(for: .milliseconds(delay))
                // One of Sail's own text boxes is open: leave focus with it.
                if commandBar != nil || renamingID != nil || isFinding { return }
                guard let webView = selectedTab?.webView, let window = webView.window else { continue }
                if window.firstResponder === webView || (window.firstResponder as? NSView)?.isDescendant(of: webView) == true {
                    return
                }
                window.makeFirstResponder(webView)
                return
            }
        }
    }

    // MARK: Print

    func printPage() {
        guard let webView = selectedTab?.webView, let window = webView.window else { return }
        let operation = webView.printOperation(with: NSPrintInfo.shared)
        operation.view?.frame = webView.bounds
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }
}
