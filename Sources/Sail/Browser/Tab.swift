import SwiftUI
import WebKit
import Observation

/// One tab. It is either awake (has a WKWebView and a page process, which costs real memory)
/// or asleep (just its URL, title and saved history, a few KB). It looks the same either way.
@MainActor @Observable
final class Tab: NSObject, Identifiable {
    let id: UUID
    var url: URL?
    var title: String
    var customTitle: String?
    /// A name Sail gave a tab opened from a link whose page title said nothing (TabNaming.swift),
    /// for the page at `autoTitleURL` only. A name you type (`customTitle`) always wins.
    var autoTitle: String?
    var autoTitleSource: TabNaming.Source?
    @ObservationIgnored var autoTitleURL: String?
    /// How this tab was opened from a link, until its first page has loaded and been named.
    @ObservationIgnored var naming: TabNaming.Context?
    /// A PDF Sail fetched to show in this tab (PDFViewDownload), kept for naming it.
    @ObservationIgnored var pdfDataForNaming: Data?
    var pinnedURL: URL?
    /// When the tab was last on screen; the sleep timer and auto-archive count from here.
    var lastActive: Date
    /// The pointer is over this tab's sidebar row (set through Browser.hoveredTabID). Per tab, so
    /// a hover redraws two rows, not all of them (PLAN.md §71).
    var isHovered = false

    private(set) var webView: WKWebView?
    /// The view the web view lives in for as long as it lives (see PageHolder): the holders on
    /// screen show this, never the web view directly.
    @ObservationIgnored private(set) var pageHolder: PageHolder?
    var isAwake: Bool { webView != nil }
    var isLoading = false {
        didSet {
            guard isLoading != oldValue else { return }
            loadingSince = isLoading ? .now : nil
            stuckCheck?.cancel()
            stuckCheck = nil
            if isLoadingStuck { isLoadingStuck = false }
            guard isLoading else { return }
            // One check at 10 s, no repeating timer: nothing ticks while the page loads.
            stuckCheck = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.stuckAfter))
                guard let self, !Task.isCancelled, self.isLoading else { return }
                self.isLoadingStuck = true
            }
        }
    }
    /// When the current load started (nil while not loading).
    @ObservationIgnored private(set) var loadingSince: Date?
    /// Still loading after `stuckAfter` seconds: the sidebar shows a still hourglass, not the spinner.
    private(set) var isLoadingStuck = false
    @ObservationIgnored private var stuckCheck: Task<Void, Never>?
    static let stuckAfter: Double = 10
    /// Showing a PDF in WebKit's viewer (Go to Page works then).
    var isPDF = false
    /// A PDF that finished loading outside the window (a background tab) is laid out as a sliver
    /// and stays that way; it's reloaded once when it joins the window.
    @ObservationIgnored var pdfLoadedOffscreen = false
    /// The last page load failed (offline, unknown site, bad certificate…): shown over the page.
    var loadError: LoadError?
    /// The resting site this tab was kept from during focus (shown as a page over the tab until
    /// the break or the end of the focus, when it loads).
    var focusBlockedURL: URL?
    var canGoBack = false
    var canGoForward = false
    /// Media state from the page (see Media.swift). Muted stays on across page loads.
    var isAudible = false
    var isPlayingVideo = false
    var isMuted = false
    /// Subframes whose media script checked in (see Media.swift), so Sail can reach them.
    @ObservationIgnored var scriptFrames: [WKFrameInfo] = []
    /// Paused from the sidebar's media controls (the row stays so it can be resumed).
    var isMediaPaused = false
    @ObservationIgnored var mediaFrames: [String: (audible: Bool, video: Bool)] = [:]
    @ObservationIgnored let mediaBridge = Media.Bridge()
    /// Address of the link under the mouse (shown at the bottom-left of the page).
    var hoveredLink: String?
    /// That link's text (for naming the tab it opens).
    @ObservationIgnored var hoveredLinkText: String?
    @ObservationIgnored let linkBridge = Media.LinkBridge()
    /// Sites with a login form in this page (see Passwords.swift), and the frame each one is in.
    var loginSites: Set<String> = []
    @ObservationIgnored var loginFrames: [String: WKFrameInfo] = [:]
    /// Sites already filled in automatically on this page.
    @ObservationIgnored var autofilledSites: Set<String> = []
    /// The frame whose verification-code field was last focused.
    @ObservationIgnored var codeFrame: WKFrameInfo?
    /// A card a payment form in this page was filled in with, kept in memory only until the form
    /// is submitted or the page changes and Sail offers to save it (Cards.swift).
    @ObservationIgnored var enteredCard: (site: String, card: CardStore.Card, at: Date)?
    /// Frames in this page that hold some of a card form (Stripe puts the number, expiry and CVC
    /// in frames of their own), so one pick can fill them all. Cleared with the page.
    @ObservationIgnored var cardFrames: [WKFrameInfo] = []
    /// When this tab was last on screen (this session), for "back to the tab you were on".
    @ObservationIgnored var lastShown: Date?
    /// When Sail itself last took this tab's video out of picture in picture (vs. you pressing the
    /// PiP window's "back to tab" button).
    @ObservationIgnored var sailEndedPictureInPictureAt: Date?
    /// WebKit is bringing this tab's video back from picture in picture (its "back to tab"
    /// button): Sail mustn't toggle picture in picture meanwhile, or a second, empty one opens.
    @ObservationIgnored var videoReturningUntil: Date?
    /// Sail's last picture-in-picture change is still animating until then (PLAN.md 56): a new
    /// one waits for it. An enter and exit that crossed left WebKit's PiP half open, and the
    /// page's next exit crashed Sail.
    @ObservationIgnored var pictureInPictureSettlesAt: Date?
    /// What Sail asked for last (on or off), and the change waiting for the last one to finish.
    @ObservationIgnored var pictureInPictureRequested: Bool?
    @ObservationIgnored var pictureInPicturePending: Bool?
    @ObservationIgnored let loginBridge = Passwords.Bridge()

    var displayTitle: String { customTitle ?? autoTitle ?? title }
    var isPinned: Bool { pinnedURL != nil }

    /// A pinned tab that has navigated away from its pinned page (shows the "back" button).
    var isAwayFromPinnedURL: Bool {
        guard let pinnedURL, let url else { return false }
        return Self.normalized(url) != Self.normalized(pinnedURL)
    }

    /// Host + path without "www." or a trailing slash, so trivial differences don't count.
    private static func normalized(_ url: URL) -> String {
        let host = (url.host() ?? "").replacingOccurrences(of: "www.", with: "")
        var path = url.path()
        if path.hasSuffix("/") { path.removeLast() }
        return host + path
    }

    @ObservationIgnored private var savedState: Data?
    /// A local file load waiting for iCloud to download the file (see `afterDownload`).
    @ObservationIgnored private var pendingFileLoad: UUID?
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private let delegate = TabDelegate()
    @ObservationIgnored weak var browser: Browser?
    /// Builds the web view configuration (profile's cookies, extensions) when the tab wakes.
    @ObservationIgnored var makeConfiguration: () -> WKWebViewConfiguration
    /// The tab whose page opened this one with window.open (sign-in popups and the like).
    @ObservationIgnored weak var opener: Tab?
    /// When a page opened this tab as a new window (`opener` set), for the Hibernator's sign-in
    /// rule: only a recent popup can be a sign-in still going on (PLAN.md section 63).
    @ObservationIgnored var openedAsPopupAt: Date?
    /// A domain typed without "https://": if https can't connect, load it over http instead.
    @ObservationIgnored var httpFallbackHost: String?
    /// This web view has committed a page. Restoring saved history fills the back-forward list
    /// before anything loads, so the list alone can't tell a refused restore from a page.
    @ObservationIgnored var hasCommittedPage = false

    init(record: TabRecord, browser: Browser, makeConfiguration: @escaping () -> WKWebViewConfiguration) {
        id = record.id
        url = record.url
        title = record.title
        customTitle = record.customTitle
        autoTitle = record.autoTitle
        autoTitleSource = record.autoTitleSource.flatMap(TabNaming.Source.init(rawValue:))
        autoTitleURL = record.autoTitleURL
        pinnedURL = record.pinnedURL
        lastActive = record.lastActive
        savedState = record.interactionState
        // An older state.json (or a reopened tab) carries the history inline: give it its file.
        if let inline = record.interactionState { browser.store.tabHistories.save(record.id, inline) }
        isMuted = record.muted ?? false
        self.browser = browser
        self.makeConfiguration = makeConfiguration
        super.init()
        delegate.tab = self
        delegate.willNavigateMainFrame = { [weak self] url, webView in
            // Blocking can be off for some sites, so pick the rules for the site being opened.
            self?.browser?.blocker.apply(to: webView.configuration.userContentController, for: url)
        }
        delegate.didCommit = { [weak self] webView in
            self?.hasCommittedPage = true
            // An automatic name belongs to its page: another page shows its own title.
            if let self, self.autoTitle != nil, TabNaming.key(webView.url) != self.autoTitleURL {
                self.autoTitle = nil
                self.autoTitleSource = nil
                self.autoTitleURL = nil
            }
            self?.updateIsPDF(webView)
            self?.browser?.applyZoom(to: webView)
            self?.resetMedia()
            self?.resetLogins()
            if let self, self.browser?.visibleTabs.contains(where: { $0 === self }) == true { self.browser?.screenTime?.update() }
        }
        delegate.didFinish = { [weak self] webView in
            guard let self else { return }
            updateIsPDF(webView)
            self.browser?.recordVisit(self)
            self.browser?.nameTabIfNeeded(self, webView: webView)
            if isMuted { setMuted(true) }  // a muted tab stays muted on its next page
        }
        delegate.didStartDownload = { [weak browser] download, toClipboard in
            browser?.downloads.track(download, toClipboard: toClipboard)
        }
    }

    convenience init(url: URL, browser: Browser, makeConfiguration: @escaping () -> WKWebViewConfiguration) {
        let record = TabRecord(id: UUID(), url: url, title: url.host() ?? url.absoluteString, lastActive: .now)
        self.init(record: record, browser: browser, makeConfiguration: makeConfiguration)
    }

    var record: TabRecord { record(history: true) }

    /// `history: false` for state.json: tab histories are saved in their own files (TabHistories.swift).
    func record(history: Bool) -> TabRecord {
        TabRecord(id: id, url: url, title: title, customTitle: customTitle, pinnedURL: pinnedURL,
                  lastActive: lastActive, interactionState: history ? currentState : nil, muted: isMuted ? true : nil,
                  autoTitle: autoTitle, autoTitleSource: autoTitle == nil ? nil : autoTitleSource?.rawValue,
                  autoTitleURL: autoTitle == nil ? nil : autoTitleURL)
    }

    /// The live page's history/scroll if awake, otherwise what was saved when it fell asleep.
    private var currentState: Data? {
        // savedState: still waiting for iCloud (see wake). A tab asleep since launch: its file.
        webView.flatMap(Self.history) ?? savedState ?? browser?.store.tabHistories.load(id)
    }

    /// What its history file should hold: the live page's history, or the one kept at sleep.
    /// nil (asleep since launch, file not read) leaves the file as it is.
    var historyForSaving: Data? { webView.flatMap(Self.history) ?? savedState }

    /// A web view's history, or nil when it has no current item (nothing loaded, or a refused
    /// first load): WebKit still hands back a small state then, and restoring it loads nothing,
    /// so the tab would stay blank instead of loading its URL.
    private static func history(_ webView: WKWebView) -> Data? {
        webView.backForwardList.currentItem == nil ? nil : webView.interactionState as? Data
    }

    // MARK: Sleep and wake

    func wake() {
        guard webView == nil else { return }
        FullscreenDiagnostics.shared.noteNearFullscreen("[sail] tab waking: \(FullscreenDiagnostics.host(self))")
        makeWebView(configuration: makeConfiguration())
        if savedState == nil { savedState = browser?.store.tabHistories.load(id) }  // TabHistories.swift
        if let savedState {
            if let url, url.isFileURL, Browser.isEvicted(url) {
                // A file iCloud moved off this Mac since: downloaded before its history comes back.
                // Until then savedState stays, so sleeping or quitting meanwhile keeps the history.
                afterDownload(of: url) { [weak self] webView in
                    webView.interactionState = savedState
                    self?.savedState = nil
                }
                return
            } else {
                webView?.interactionState = savedState
            }
        } else if let url {
            (webView as? SailWebView)?.noteUserIntent()  // a tab you opened or selected loading its page
            load(url, in: webView)
        }
        savedState = nil
    }

    /// A local file gets read access to its folder (for its images, scripts and styles). One that
    /// iCloud moved off this Mac is downloaded first.
    private func load(_ url: URL, in webView: WKWebView?) {
        pendingFileLoad = nil  // a newer load replaces one waiting for iCloud (and its history)
        savedState = nil
        if url.isFileURL {
            guard Browser.isEvicted(url) else {
                webView?.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
                return
            }
            afterDownload(of: url) { $0.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) }
        } else {
            webView?.load(URLRequest(url: url))
        }
    }

    /// Runs `then` once iCloud has downloaded `url`, unless the tab has gone somewhere else (or to
    /// sleep) meanwhile: a large file can take a while, and the page you went to since stays.
    private func afterDownload(of url: URL, then: @escaping (WKWebView) -> Void) {
        let token = UUID()
        pendingFileLoad = token
        let before = webView?.backForwardList.currentItem
        Task { @MainActor [weak self, weak webView] in
            await Browser.download(url)
            guard let self, let webView, self.webView === webView, self.pendingFileLoad == token,
                  webView.backForwardList.currentItem === before else { return }
            self.pendingFileLoad = nil
            then(webView)
        }
    }

    /// A page opened this tab with window.open. WebKit supplies the configuration, which links the
    /// two pages (window.opener, postMessage), and loads the page itself.
    func wakeAsPopup(configuration: WKWebViewConfiguration) -> WKWebView? {
        guard webView == nil else { return nil }
        // The copy shares the opener's script controller, which already has Sail's handlers (adding
        // them twice throws). Use this tab's own one, with the content blocker rules for the site.
        configuration.userContentController = makeConfiguration().userContentController
        makeWebView(configuration: configuration)
        savedState = nil
        return webView
    }

    private func makeWebView(configuration: WKWebViewConfiguration) {
        let webView = SailWebView(frame: .zero, configuration: configuration)
        webView.tab = self
        hasCommittedPage = false
        if isMuted { WebKitInternals.set(webView, "_setPageMuted:", UInt(1)) }
        webView.appearance = browser?.siteAppearance
        // Before a page paints (and when scrolling past its edges): the window's color, not white
        // (a white flash before dark pages, in dark mode).
        webView.underPageBackgroundColor = .windowBackgroundColor
        // A new web view paints white before the site's first frame: keep it invisible until
        // WebKit reports its first paint (TabDelegate), so the window color shows meanwhile.
        webView.alphaValue = 0
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak webView] in webView?.alphaValue = 1 }
        // Right-click → Inspect Element, and Safari's Develop menu. Costs nothing until opened.
        if ProcessInfo.processInfo.environment["SAIL_NO_INSPECT"] == nil {  // performance experiment switch
            webView.isInspectable = true
            WebKitInternals.set(configuration.preferences, "_setDeveloperExtrasEnabled:", true)
        }
        WebKitInternals.setOffscreenScale(webView, inWindow: false)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.uiDelegate = delegate
        webView.navigationDelegate = delegate
        if ProcessInfo.processInfo.environment["SAIL_NO_PAGE_SCRIPTS"] == nil {  // benchmark baseline
            installMediaWatcher(on: webView)
            installPasswordWatcher(on: webView)
        }
        let holder = PageHolder(webView)
        webView.holder = holder
        pageHolder = holder
        self.webView = webView
        observe(webView)
        FullscreenDiagnostics.shared.watch(webView, tab: self)
    }

    /// Frees the page process. Keeps everything needed to come back to the same spot.
    func sleep() {
        guard let webView else { return }
        FullscreenDiagnostics.shared.noteNearFullscreen("[sail] tab going to sleep: \(FullscreenDiagnostics.host(self)) (\(FullscreenDiagnostics.describe(webView)))")
        savedState = Self.history(webView) ?? savedState  // savedState: history waiting for iCloud
        FullscreenDiagnostics.shared.unwatch(webView)
        browser?.store.tabHistories.save(id, savedState)
        removeMediaWatcher(from: webView)
        removePasswordWatcher(from: webView)
        observers = []
        webView.stopLoading()
        // WebKit keeps a released page's process running for 10–20 s, so sound would carry on
        // after the tab is gone. Stop all media now, then close the page (as Safari does).
        webView.pauseAllMediaPlayback()
        let holder = pageHolder
        if webView.fullscreenState == .notInFullscreen {
            Self.closePage(webView, holder: holder)
        } else {
            // In video full screen: leave it first (the way Esc does) and close the page once
            // WebKit is out. Closing it in full screen took WebKit's teardown path, which left its
            // empty full-screen Space over the window. The tab is asleep from now on either way.
            leaveVideoFullScreen()
            Task { @MainActor in
                for _ in 0..<40 where webView.fullscreenState != .notInFullscreen {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                try? await Task.sleep(for: .milliseconds(100))  // WebKit finishes handing the page back
                Self.closePage(webView, holder: holder)
            }
        }
        pageHolder = nil
        self.webView = nil
        isLoading = false
        isPDF = false
    }

    /// Stops a page for good: no picture in picture, then the page closed (WebKit's `_close`).
    private static func closePage(_ webView: WKWebView, holder: PageHolder?) {
        webView.closeAllMediaPresentations()
        let close = Selector(("_close"))
        if webView.responds(to: close) { webView.perform(close) }
        webView.removeFromSuperview()
        holder?.removeFromSuperview()
    }

    func load(_ url: URL) {
        if webView == nil {
            self.url = url
            savedState = nil
            wake()
        } else {
            (webView as? SailWebView)?.noteUserIntent()
            load(url, in: webView)
        }
    }

    private func observe(_ webView: WKWebView) {
        observers = [
            webView.observe(\.title) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    guard let self, let t = wv.title, !t.isEmpty else { return }
                    self.title = t
                    self.changed(.title)
                }
            },
            webView.observe(\.url) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    guard let self, let url = wv.url else { return }
                    // Another page (or another path) here: a card typed into the old one gets its
                    // save offer now (a Stripe frame's Pay button lives in the page around it).
                    let moved = self.url.map { Self.normalized($0) != Self.normalized(url) } ?? true
                    self.url = url
                    self.changed(.URL)
                    if moved { self.browser?.tabURLChanged(self) }
                }
            },
            webView.observe(\.isLoading) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    self?.isLoading = wv.isLoading
                    self?.changed(.loading)
                    if !wv.isLoading { self?.browser?.favicons.update(from: wv) }
                }
            },
            webView.observe(\.canGoBack) { [weak self] wv, _ in
                MainActor.assumeIsolated { self?.canGoBack = wv.canGoBack }
            },
            webView.observe(\.canGoForward) { [weak self] wv, _ in
                MainActor.assumeIsolated { self?.canGoForward = wv.canGoForward }
            },
        ]
    }

    private func updateIsPDF(_ webView: WKWebView) {
        let shown = Browser.displaysPDF(webView, mime: delegate.mainFrameMIME)
        if isPDF != shown { isPDF = shown }
        pdfLoadedOffscreen = shown && webView.window == nil
        if !shown, browser?.selectedTab === self { browser?.closeGoToPage() }
    }

    private func changed(_ properties: WKWebExtension.TabChangedProperties) {
        // A Peek isn't a tab yet: extensions don't know it and nothing about it is saved.
        if browser?.linkPeek === self { return }
        browser?.extensions.controller.didChangeTabProperties(properties, for: self)
        // A title change alone isn't worth a state.json write (pages retitle often: unread counts,
        // timers). The title is saved with the next real change, and at quit (PLAN.md §71).
        if properties != .loading && properties != .title { browser?.markDirty() }
    }
}

/// Why a page couldn't be opened, in plain words, for the error page over the tab.
struct LoadError: Equatable {
    let url: URL?
    let title: String
    let detail: String
    let symbol: String

    /// nil for failures that aren't worth a page (cancelled loads, downloads, links for other apps).
    init?(_ error: Error, url: URL?) {
        let error = error as NSError
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return nil }
        if error.domain == "WebKitErrorDomain" && [102, 101, 204].contains(error.code) { return nil }  // interrupted, can't show, plug-in
        self.url = url
        let host = url?.host() ?? "this site"
        switch (error.domain, error.code) {
        case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet):
            (title, detail, symbol) = ("You're offline", "Check your Wi-Fi or network connection, then try again.", "wifi.slash")
        case (NSURLErrorDomain, NSURLErrorCannotFindHost), (NSURLErrorDomain, NSURLErrorDNSLookupFailed):
            (title, detail, symbol) = ("Can't find \(host)", "Check the address for typos. The site may not exist.", "questionmark.circle")
        case (NSURLErrorDomain, NSURLErrorTimedOut):
            (title, detail, symbol) = ("\(host) is taking too long", "The site didn't answer in time.", "clock")
        case (NSURLErrorDomain, NSURLErrorServerCertificateHasBadDate), (NSURLErrorDomain, NSURLErrorServerCertificateUntrusted),
             (NSURLErrorDomain, NSURLErrorServerCertificateHasUnknownRoot), (NSURLErrorDomain, NSURLErrorServerCertificateNotYetValid),
             (NSURLErrorDomain, NSURLErrorSecureConnectionFailed):
            (title, detail, symbol) = ("This connection isn't private",
                                       "\(host)'s certificate isn't valid, so Sail didn't open it. Someone could be pretending to be the site.",
                                       "lock.slash")
        case (NSURLErrorDomain, NSURLErrorCannotConnectToHost), (NSURLErrorDomain, NSURLErrorNetworkConnectionLost):
            (title, detail, symbol) = ("Can't connect to \(host)", "The site isn't answering right now.", "bolt.horizontal.circle")
        default:
            (title, detail, symbol) = ("Can't open this page", error.localizedDescription, "exclamationmark.triangle")
        }
    }
}

extension LoadError {
    /// A page answered with an HTTP error and nothing WebKit can show (Reddit's rate limit is a 429
    /// with an empty application/octet-stream body). Shown instead of saving that body as a download.
    init(status: Int, url: URL?) {
        self.url = url
        let host = url?.host() ?? "This site"
        switch status {
        case 429:
            (title, detail, symbol) = ("\(host) is busy", "The site says too many pages were asked for too quickly (429). Wait a moment, then try again.", "hourglass")
        case 500...:
            (title, detail, symbol) = ("\(host) is having trouble", "The site answered with an error (\(status)). Try again in a moment.", "exclamationmark.triangle")
        default:
            (title, detail, symbol) = ("Can't open this page", "\(host) answered with an error (\(status)).", "exclamationmark.triangle")
        }
    }
}

/// Adds "Open Link in <Space>" to a link's right-click menu, for every other Space (any profile),
/// and "Download to Clipboard" (PLAN.md 64).
/// Also remembers when you last clicked or typed in the page: only then may it start a download.
final class SailWebView: WKWebView {
    weak var tab: Tab?
    /// The tab's PageHolder (the tab keeps it).
    weak var holder: PageHolder?
    /// Your last click or key press in this page, or Sail loading a page in it for you.
    var lastUserInput: Date?

    func noteUserIntent() { lastUserInput = .now }

    override func mouseDown(with event: NSEvent) { noteUserIntent(); super.mouseDown(with: event) }
    override func rightMouseDown(with event: NSEvent) { noteUserIntent(); super.rightMouseDown(with: event) }
    override func otherMouseDown(with event: NSEvent) { noteUserIntent(); super.otherMouseDown(with: event) }
    override func keyDown(with event: NSEvent) { noteUserIntent(); super.keyDown(with: event) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, let tab, tab.pdfLoadedOffscreen, tab.webView === self, !isLoading {
            tab.pdfLoadedOffscreen = false
            reload()
        }
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let tab, let browser = tab.browser, let link = tab.hoveredLink.flatMap(URL.init(string:)),
              let index = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierOpenLinkInNewWindow" })
        else { return }
        // Right after WebKit's own Download Linked File.
        if let download = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierDownloadLinkedFile" }) {
            let item = NSMenuItem(title: "Download to Clipboard", action: #selector(downloadLinkToClipboard(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = (link, menu.items[download])
            item.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil)
            menu.insertItem(item, at: download + 1)
        }
        let others = browser.spaces.filter { space in !space.allTabs.contains { $0 === tab } }
        for (offset, space) in others.enumerated() {
            let item = NSMenuItem(title: "Open Link in \(space.name)", action: #selector(openLinkInSpace(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = (link, space.id)
            item.image = NSImage(systemSymbolName: space.icon, accessibilityDescription: nil)
            menu.insertItem(item, at: index + 1 + offset)
        }
    }

    /// A web link is fetched with this page's cookies; a blob: or data: link exists only inside the
    /// page, so WebKit's own Download Linked File fetches it, told to send it to the clipboard.
    @objc private func downloadLinkToClipboard(_ item: NSMenuItem) {
        guard let (link, webKitItem) = item.representedObject as? (URL, NSMenuItem), let tab else { return }
        if ["http", "https"].contains(link.scheme?.lowercased() ?? "") {
            startDownload(using: URLRequest(url: link)) { [weak tab] download in
                tab?.browser?.downloads.track(download, toClipboard: true)
            }
        } else if let action = webKitItem.action {
            tab.sendNextDownloadToClipboard()
            NSApp.sendAction(action, to: webKitItem.target, from: webKitItem)
        }
    }

    @objc private func openLinkInSpace(_ item: NSMenuItem) {
        guard let (link, spaceID) = item.representedObject as? (URL, UUID),
              let browser = tab?.browser, let space = browser.spaces.first(where: { $0.id == spaceID }) else { return }
        browser.open(link, inSpace: space)
    }
}

extension Tab {
    /// The main frame's last response type, and the file name its server gave (Content-Disposition).
    var mainFrameMIME: String? { delegate.mainFrameMIME }
    var mainFrameFilename: String? { delegate.mainFrameFilename }

    /// You pressed Print in Google Docs/Slides: the PDF it fetches next is printed (see TabDelegate).
    func printIntended() { delegate.notePrintIntent() }

    /// WebKit's next context-menu download, in the next few seconds, goes to the clipboard (PLAN.md 64).
    func sendNextDownloadToClipboard() { delegate.clipboardMenuDownloadAt = .now }

    /// For the self-tests: the page's navigation and download callbacks.
    var delegateForTesting: TabDelegate { delegate }
}
