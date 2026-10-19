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

/// Handles a tab's web view events: new-window links become tabs, and navigation hooks.
final class TabDelegate: NSObject, WKUIDelegate, WKNavigationDelegate {
    var openInNewTab: ((URL) -> Void)?
    var willNavigateMainFrame: ((URL?, WKWebView) -> Void)?

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { openInNewTab?(url) }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if navigationAction.targetFrame?.isMainFrame == true {
            willNavigateMainFrame?(navigationAction.request.url, webView)
        }
        decisionHandler(.allow)
    }
}
