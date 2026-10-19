import SwiftUI
import WebKit
import Observation

/// One open page. Owns its WKWebView so switching tabs keeps page state.
@MainActor @Observable
final class Tab: NSObject, Identifiable {
    let id = UUID()
    let webView: WKWebView
    var title = "New Tab"
    var url: URL?
    var isLoading = false
    var canGoBack = false
    var canGoForward = false

    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private let delegate = TabDelegate()
    @ObservationIgnored weak var browser: Browser?

    init(url: URL?, configuration: WKWebViewConfiguration, browser: Browser) {
        webView = WKWebView(frame: .zero, configuration: configuration)
        self.browser = browser
        super.init()
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        delegate.openInNewTab = { [weak browser] in browser?.open($0) }
        webView.uiDelegate = delegate
        self.url = url

        observers = [
            webView.observe(\.title) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let t = wv.title, !t.isEmpty { self.title = t }
                    self.changed(.title)
                }
            },
            webView.observe(\.url) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    self?.url = wv.url
                    self?.changed(.URL)
                }
            },
            webView.observe(\.isLoading) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    self?.isLoading = wv.isLoading
                    self?.changed(.loading)
                }
            },
            webView.observe(\.canGoBack) { [weak self] wv, _ in
                MainActor.assumeIsolated { self?.canGoBack = wv.canGoBack }
            },
            webView.observe(\.canGoForward) { [weak self] wv, _ in
                MainActor.assumeIsolated { self?.canGoForward = wv.canGoForward }
            },
        ]

        if let url {
            title = url.host() ?? url.absoluteString
            webView.load(URLRequest(url: url))
        }
    }

    func load(_ url: URL) {
        webView.load(URLRequest(url: url))
    }

    /// Lets extensions know this tab's title, URL or loading state changed (chrome.tabs.onUpdated).
    private func changed(_ properties: WKWebExtension.TabChangedProperties) {
        browser?.extensions.controller.didChangeTabProperties(properties, for: self)
    }
}

/// Sends links that want a new window (target=_blank, window.open) to a new tab.
final class TabDelegate: NSObject, WKUIDelegate {
    var openInNewTab: ((URL) -> Void)?

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { openInNewTab?(url) }
        return nil
    }
}

/// A Space is a separate set of tabs with its own cookies and logins.
@MainActor @Observable
final class Space: Identifiable {
    let id: UUID
    var name: String
    var color: Color
    var tabs: [Tab] = []
    var selectedTabID: Tab.ID?
    @ObservationIgnored let dataStore: WKWebsiteDataStore

    init(id: UUID, name: String, color: Color) {
        self.id = id
        self.name = name
        self.color = color
        // A stable identifier keeps this Space's logins across launches.
        dataStore = WKWebsiteDataStore(forIdentifier: id)
    }

    var selectedTab: Tab? { tabs.first { $0.id == selectedTabID } }

    func makeConfiguration(extensions: WKWebExtensionController) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        // Attaching the controller is what lets extensions see and act on this tab.
        config.webExtensionController = extensions
        // Without this, some sites treat WKWebView as an unknown browser and serve a degraded page.
        config.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        return config
    }
}

enum CommandBarMode {
    case newTab
    case editCurrent
}

@MainActor @Observable
final class Browser {
    var spaces: [Space]
    var currentSpaceID: Space.ID
    var sidebarVisible = true
    var commandBar: CommandBarMode? = nil {
        didSet {
            if commandBar == .editCurrent {
                commandText = selectedTab?.url?.absoluteString ?? ""
            } else if commandBar == .newTab {
                commandText = ""
            }
        }
    }
    var commandText = ""
    var hoveredTabID: Tab.ID?
    let extensions: ExtensionManager

    init() {
        let defaults = [
            Space(id: UUID(uuidString: "6A1B1C2D-0000-4000-8000-000000000001")!, name: "Personal", color: .indigo),
            Space(id: UUID(uuidString: "6A1B1C2D-0000-4000-8000-000000000002")!, name: "Work", color: .teal),
        ]
        spaces = defaults
        currentSpaceID = defaults[0].id
        extensions = ExtensionManager()
        extensions.attach(to: self)

        let env = ProcessInfo.processInfo.environment
        let start = env["SAIL_START_URL"].flatMap(URL.init(string:)) ?? URL(string: "https://www.apple.com")!
        Task {
            if env["SAIL_NO_EXTENSIONS"] == nil {
                await extensions.loadInstalled()
            }
            // Opened after extensions load, so an extension page as the start URL resolves.
            open(start)
            if env["SAIL_PROBE"] != nil {
                runAdBlockProbe()
            }
            if let script = env["SAIL_EVAL"] {
                runEvalProbe(script)
            }
        }
    }

    var space: Space { spaces.first { $0.id == currentSpaceID } ?? spaces[0] }
    var selectedTab: Tab? { space.selectedTab }

    @discardableResult
    func open(_ url: URL) -> Tab {
        let space = self.space
        let configuration = extensions.configuration(for: url)
            ?? space.makeConfiguration(extensions: extensions.controller)
        let tab = Tab(url: url, configuration: configuration, browser: self)
        space.tabs.append(tab)
        extensions.controller.didOpenTab(tab)
        activate(tab)
        return tab
    }

    /// Every tab switch goes through here so extensions hear about it (chrome.tabs.onActivated).
    private func activate(_ tab: Tab?) {
        let previous = selectedTab
        space.selectedTabID = tab?.id
        if let tab, tab !== previous {
            extensions.controller.didActivateTab(tab, previousActiveTab: previous)
        }
    }

    func submit(_ input: String) {
        guard let url = Self.resolve(input) else { return }
        if commandBar == .editCurrent, let tab = selectedTab {
            tab.load(url)
        } else {
            open(url)
        }
        commandBar = nil
    }

    func select(_ tab: Tab) {
        activate(tab)
    }

    func close(_ tab: Tab) {
        let space = self.space
        guard let index = space.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tab.webView.removeFromSuperview()
        let wasSelected = space.selectedTabID == tab.id
        space.tabs.remove(at: index)
        extensions.controller.didCloseTab(tab)
        if wasSelected {
            let next = space.tabs.indices.contains(index) ? space.tabs[index] : space.tabs.last
            activate(next)
        }
    }

    func closeSelected() {
        if let tab = selectedTab { close(tab) }
    }

    func selectTab(offset: Int) {
        let tabs = space.tabs
        guard !tabs.isEmpty else { return }
        let current = tabs.firstIndex { $0.id == space.selectedTabID } ?? 0
        let next = (current + offset + tabs.count) % tabs.count
        activate(tabs[next])
    }

    func switchSpace(offset: Int) {
        guard let current = spaces.firstIndex(where: { $0.id == currentSpaceID }) else { return }
        switchSpace(to: spaces[(current + offset + spaces.count) % spaces.count])
    }

    func switchSpace(to newSpace: Space) {
        let previous = selectedTab
        currentSpaceID = newSpace.id
        if let tab = selectedTab {
            extensions.controller.didActivateTab(tab, previousActiveTab: previous)
        }
    }

    /// Turns what the user typed into a URL: a full URL, a bare domain, or a search.
    static func resolve(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.contains("://"), let url = URL(string: text) { return url }
        if !text.contains(" "), text.contains("."), let url = URL(string: "https://" + text) { return url }
        var components = URLComponents(string: "https://duckduckgo.com/")!
        components.queryItems = [URLQueryItem(name: "q", value: text)]
        return components.url
    }
}
