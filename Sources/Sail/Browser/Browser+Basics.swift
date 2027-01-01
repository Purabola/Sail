import AppKit
import PDFKit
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
        guard let tab = selectedTab, let webView = tab.webView else { return }
        // A local file (a PDF, say) has no site to remember a level for, but still zooms.
        let site = ContentBlocker.siteKey(tab.url)
        let current = webView.pageZoom
        let next: Double
        if step == 0 {
            next = 1
        } else if step > 0 {
            // WebKit can report 100% as 0.9999999999999999 (a PDF): steps are 0.05+ apart, so a
            // looser margin keeps ⌘+ from "stepping" to the level it's already at.
            next = Self.zoomSteps.first { $0 > current + 0.01 } ?? Self.zoomSteps.last!
        } else {
            next = Self.zoomSteps.last { $0 < current - 0.01 } ?? Self.zoomSteps.first!
        }
        webView.pageZoom = next
        guard let site else { return }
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
        if isGoingToPage { closeGoToPage() }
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
                if commandBar != nil || renamingID != nil || isFinding || isGoingToPage || focusSetup != nil || focusChallenge != nil
                    || appGate.prompt != nil { return }
                // A resting site's page stays without the keyboard (Space would play its video).
                if selectedTab?.focusBlockedURL != nil { return }
                guard let webView = selectedTab?.webView, let window = webView.window else { continue }
                if window.firstResponder === webView || (window.firstResponder as? NSView)?.isDescendant(of: webView) == true {
                    return
                }
                window.makeFirstResponder(webView)
                return
            }
        }
    }

    // MARK: Default browser

    /// Whether web links from other apps open in Sail.
    var isDefaultBrowser: Bool {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) else { return false }
        return Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    /// Asks macOS to make Sail the default for web links. macOS shows its own confirmation; nothing
    /// changes unless you choose Sail there.
    func makeDefaultBrowser() {
        let app = Bundle.main.bundleURL
        Task { @MainActor in
            for scheme in ["http", "https"] {
                try? await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme)
            }
            defaultBrowserRevision += 1
        }
    }

    // MARK: Appearance

    /// Applies Settings → Appearance to Sail's windows and to every open page.
    func applyAppearance() {
        NSApp.appearance = switch settings.appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        for tab in allTabs { tab.webView?.appearance = siteAppearance }
    }

    /// For a page's web view: nil follows Sail's own look.
    var siteAppearance: NSAppearance? {
        switch settings.siteAppearance {
        case .matchSail: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    /// View → Toggle Dark Mode: flips Sail (and pages that match it) between light and dark.
    func toggleDarkMode() {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        settings.appearance = isDark ? .light : .dark
        applyAppearance()
        markDirty()
    }

    // MARK: Web Inspector

    /// ⌥⌘I: WebKit's Web Inspector for the page you're looking at.
    func showWebInspector() {
        guard let webView = selectedTab?.webView,
              let inspector = webView.perform(Selector(("_inspector")))?.takeUnretainedValue() as? NSObject else { return }
        let show = Selector(("show"))
        if inspector.responds(to: show) { inspector.perform(show) }
    }

    // MARK: Print and PDF

    /// ⌘P: the macOS print sheet for the page you're looking at. Its PDF menu also saves a PDF.
    func printPage() {
        guard let tab = selectedTab else { return }
        printPage(of: tab)
    }

    /// Also used for window.print() from a page.
    func printPage(of tab: Tab) {
        if let printRequestHook { return printRequestHook(tab) }
        // ⌘P in Google Slides presses its own Print (the slides as a PDF), not a print of the editor.
        if let url = tab.url, url.host() == "docs.google.com", url.path().hasPrefix("/presentation/"),
           let webView = tab.webView {
            webView.callAsyncJavaScript("""
                const button = [...document.querySelectorAll('[aria-label]')]
                  .find(e => /^Print\\b/.test(e.getAttribute('aria-label')) && e.offsetParent);
                if (!button) return false;
                for (const type of ['mousedown', 'mouseup', 'click'])
                  button.dispatchEvent(new MouseEvent(type, { bubbles: true, view: window }));
                return true;
                """, in: nil, in: .defaultClient) { [weak self] result in
                if case .success(let pressed as Bool) = result, pressed { return }
                self?.printWebPage(of: tab)
            }
            return
        }
        printWebPage(of: tab)
    }

    private func printWebPage(of tab: Tab) {
        guard let webView = tab.webView, let window = webView.window, !webView.bounds.isEmpty else { return }
        let operation = Self.printOperation(for: webView, info: NSPrintInfo.shared.copy() as! NSPrintInfo)
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// A PDF a page fetched to print (Google Slides' Print): the print sheet for it, as Chrome
    /// does. It isn't saved anywhere.
    func printPDF(_ data: Data, title: String, in tab: Tab) {
        guard let document = PDFDocument(data: data) else { return }
        if let printPDFHook { return printPDFHook(tab, document) }
        guard let window = tab.webView?.window else { return }
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        guard let operation = document.printOperation(for: info, scalingMode: .pageScaleToFit, autoRotate: true) else { return }
        operation.jobTitle = title
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// File → Export as PDF…: the page as a paginated PDF, like the print sheet's "Save as PDF".
    func exportPDF() {
        guard let tab = selectedTab, let webView = tab.webView, let window = webView.window else { return }
        if tab.isPDF { return exportOriginalPDF(of: tab, webView: webView, window: window) }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = Self.fileName(for: tab) + ".pdf"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            self.savePDF(of: webView, to: url, window: window)
        }
    }

    /// Writes the page to `url` as a PDF through the print system (so pages break like printing).
    func savePDF(of webView: WKWebView, to url: URL, window: NSWindow) {
        guard webView.window != nil, !webView.bounds.isEmpty else { return }
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        let operation = Self.printOperation(for: webView, info: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// WebKit lays the page out for paper itself, so the print info's pagination is left alone
    /// (changing it gave blank pages). Only for a page on screen, run as a sheet: outside a window,
    /// or with a blocking run(), WebKit paginates forever (a test made a million-page PDF).
    private static func printOperation(for webView: WKWebView, info: NSPrintInfo) -> NSPrintOperation {
        let operation = webView.printOperation(with: info)
        operation.view?.frame = webView.bounds
        operation.jobTitle = webView.title ?? ""
        return operation
    }

    /// The page title, made safe for a file name.
    private static func fileName(for tab: Tab) -> String {
        let name = tab.displayTitle.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>")).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Page" : String(name.prefix(120))
    }
}
