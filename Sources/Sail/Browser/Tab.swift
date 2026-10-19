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
    var pinnedURL: URL?
    /// When the tab was last on screen; the sleep timer and auto-archive count from here.
    var lastActive: Date

    private(set) var webView: WKWebView?
    var isAwake: Bool { webView != nil }
    var isLoading = false
    var canGoBack = false
    var canGoForward = false
    /// Media state from the page (see Media.swift). Muted stays on across page loads.
    var isAudible = false
    var isPlayingVideo = false
    var isMuted = false
    /// Paused from the sidebar's media controls (the row stays so it can be resumed).
    var isMediaPaused = false
    @ObservationIgnored var mediaFrames: [String: (audible: Bool, video: Bool)] = [:]
    @ObservationIgnored let mediaBridge = Media.Bridge()
    /// Sites with a login form in this page (see Passwords.swift), and the frame each one is in.
    var loginSites: Set<String> = []
    @ObservationIgnored var loginFrames: [String: WKFrameInfo] = [:]
    @ObservationIgnored let loginBridge = Passwords.Bridge()

    var displayTitle: String { customTitle ?? title }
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
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private let delegate = TabDelegate()
    @ObservationIgnored weak var browser: Browser?
    /// Builds the web view configuration (profile's cookies, extensions) when the tab wakes.
    @ObservationIgnored var makeConfiguration: () -> WKWebViewConfiguration

    init(record: TabRecord, browser: Browser, makeConfiguration: @escaping () -> WKWebViewConfiguration) {
        id = record.id
        url = record.url
        title = record.title
        customTitle = record.customTitle
        pinnedURL = record.pinnedURL
        lastActive = record.lastActive
        savedState = record.interactionState
        self.browser = browser
        self.makeConfiguration = makeConfiguration
        super.init()
        delegate.openInNewTab = { [weak browser] in browser?.open($0) }
        delegate.willNavigateMainFrame = { [weak self] url, webView in
            // Blocking can be off for some sites, so pick the rules for the site being opened.
            self?.browser?.blocker.apply(to: webView.configuration.userContentController, for: url)
        }
        delegate.didCommit = { [weak self] webView in
            self?.browser?.applyZoom(to: webView)
            self?.resetMedia()
            self?.resetLogins()
        }
        delegate.didFinish = { [weak self] _ in
            guard let self else { return }
            self.browser?.recordVisit(self)
            if isMuted { setMuted(true) }  // a muted tab stays muted on its next page
        }
        delegate.didStartDownload = { [weak browser] download in
            browser?.downloads.track(download)
        }
    }

    convenience init(url: URL, browser: Browser, makeConfiguration: @escaping () -> WKWebViewConfiguration) {
        let record = TabRecord(id: UUID(), url: url, title: url.host() ?? url.absoluteString, lastActive: .now)
        self.init(record: record, browser: browser, makeConfiguration: makeConfiguration)
    }

    var record: TabRecord {
        TabRecord(id: id, url: url, title: title, customTitle: customTitle, pinnedURL: pinnedURL,
                  lastActive: lastActive, interactionState: currentState)
    }

    /// The live page's history/scroll if awake, otherwise what was saved when it fell asleep.
    private var currentState: Data? {
        (webView?.interactionState as? Data) ?? savedState
    }

    // MARK: Sleep and wake

    func wake() {
        guard webView == nil else { return }
        let webView = WKWebView(frame: .zero, configuration: makeConfiguration())
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.uiDelegate = delegate
        webView.navigationDelegate = delegate
        installMediaWatcher(on: webView)
        installPasswordWatcher(on: webView)
        self.webView = webView
        observe(webView)

        if let savedState {
            webView.interactionState = savedState
        } else if let url {
            webView.load(URLRequest(url: url))
        }
        savedState = nil
    }

    /// Frees the page process. Keeps everything needed to come back to the same spot.
    func sleep() {
        guard let webView else { return }
        savedState = webView.interactionState as? Data
        removeMediaWatcher(from: webView)
        removePasswordWatcher(from: webView)
        observers = []
        webView.stopLoading()
        webView.removeFromSuperview()
        self.webView = nil
        isLoading = false
    }

    func load(_ url: URL) {
        if webView == nil {
            self.url = url
            savedState = nil
            wake()
        } else {
            webView?.load(URLRequest(url: url))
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
                    self.url = url
                    self.changed(.URL)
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

    private func changed(_ properties: WKWebExtension.TabChangedProperties) {
        browser?.extensions.controller.didChangeTabProperties(properties, for: self)
        if properties != .loading { browser?.markDirty() }
    }
}

/// Handles a tab's web view events: new-window links become tabs, downloads, and navigation hooks.
final class TabDelegate: NSObject, WKUIDelegate, WKNavigationDelegate {
    var openInNewTab: ((URL) -> Void)?
    var willNavigateMainFrame: ((URL?, WKWebView) -> Void)?
    var didCommit: ((WKWebView) -> Void)?
    var didFinish: ((WKWebView) -> Void)?
    var didStartDownload: ((WKDownload) -> Void)?

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { openInNewTab?(url) }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        if navigationAction.targetFrame?.isMainFrame == true {
            willNavigateMainFrame?(navigationAction.request.url, webView)
        }
        decisionHandler(.allow)
    }

    /// Files the page can't display, or that the server marks as attachments, are downloaded.
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let disposition = (navigationResponse.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        if navigationResponse.isForMainFrame && (!navigationResponse.canShowMIMEType || disposition.hasPrefix("attachment")) {
            decisionHandler(.download)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        didStartDownload?(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        didStartDownload?(download)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        didCommit?(webView)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        didFinish?(webView)
    }
}
