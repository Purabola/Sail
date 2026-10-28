import AppKit
import WebKit
import os

/// Page loads, popups and load errors, in the system log (Console: subsystem com.example.sail).
/// Only the site and path are logged: never query strings, which can carry sign-in tokens.
let navigationLog = Logger(subsystem: "com.example.sail", category: "navigation")

private func logged(_ url: URL?) -> String {
    guard let url else { return "-" }
    return "\(url.scheme ?? "")://\(url.host() ?? "")\(url.path())"
}

/// WebKit's callbacks for one tab: navigation, downloads, and the things a page can ask the browser
/// for (new tabs, dialogs, files, camera/microphone, logins). Plain AppKit dialogs, shown as sheets on
/// the window, and only for the tab you're looking at.
final class TabDelegate: NSObject, WKUIDelegate, WKNavigationDelegate {
    weak var tab: Tab?
    var willNavigateMainFrame: ((URL?, WKWebView) -> Void)?
    var didCommit: ((WKWebView) -> Void)?
    var didFinish: ((WKWebView) -> Void)?
    var didStartDownload: ((WKDownload) -> Void)?

    /// "Don't show more dialogs from this page" was ticked; resets when the page changes.
    private var dialogsSuppressed = false

    @MainActor private var browser: Browser? { tab?.browser }

    // MARK: Links and new tabs

    /// Links that open a new window (target=_blank, window.open) become a new tab right after this
    /// one. With ⌘ held, it opens in the background instead. The new tab's web view is returned to
    /// WebKit, so the two pages stay linked: sign-in popups (Google, LTI tools in Schoology…) report
    /// back to the page that opened them, and form posts into a new window keep their data.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        navigationLog.log("popup from \(logged(webView.url), privacy: .public) to \(logged(navigationAction.request.url), privacy: .public)")
        return MainActor.assumeIsolated {
            if let url = navigationAction.request.url, !Self.webSchemes.contains(url.scheme?.lowercased() ?? "") {
                openInApp(url, from: webView)  // a mailto: link with target=_blank: no empty tab
                return nil
            }
            // A resting site during focus: no new tab (it would only show the resting page).
            if let url = navigationAction.request.url, browser?.isBlocking(url) == true {
                browser?.showFocusRefusal(url)
                return nil
            }
            let flags = navigationAction.modifierFlags
            return browser?.openPopup(navigationAction.request.url, from: tab, configuration: configuration,
                                      inBackground: flags.contains(.command) && !flags.contains(.shift))
        }
    }

    /// The page called window.close() (a sign-in popup that's done, for example).
    func webViewDidClose(_ webView: WKWebView) {
        navigationLog.log("page closed itself: \(logged(webView.url), privacy: .public)")
        MainActor.assumeIsolated {
            guard let tab, tab.webView === webView else { return }
            browser?.close(tab, discard: true)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        // mailto:, zoommtg:, msteams:, slack:… belong to other apps: WebKit can't load them.
        if let url = navigationAction.request.url, !Self.webSchemes.contains(url.scheme?.lowercased() ?? "") {
            decisionHandler(.cancel)
            MainActor.assumeIsolated { openInApp(url, from: webView) }
            return
        }
        // During focus, resting sites don't open (before the ⌘-click branch, so a refused ⌘-click
        // leaves no empty background tab behind). Subframes (embedded videos) are left alone.
        if let url = navigationAction.request.url, navigationAction.targetFrame?.isMainFrame ?? true,
           MainActor.assumeIsolated({ browser?.isBlocking(url) == true }) {
            decisionHandler(.cancel)
            MainActor.assumeIsolated { browser?.refuseBlocked(url, in: tab, webView: webView) }
            return
        }
        // ⌘-click or middle-click a link: new background tab (⌘⇧-click: new tab, switch to it).
        let flags = navigationAction.modifierFlags
        let middleClick = navigationAction.buttonNumber == 4
        if navigationAction.navigationType == .linkActivated, flags.contains(.command) || middleClick,
           let url = navigationAction.request.url {
            decisionHandler(.cancel)
            browser?.openLink(url, from: tab, inBackground: !flags.contains(.shift))
            return
        }
        if navigationAction.targetFrame?.isMainFrame == true {
            navigationLog.log("load \(navigationAction.request.httpMethod ?? "GET", privacy: .public) \(logged(navigationAction.request.url), privacy: .public)")
            willNavigateMainFrame?(navigationAction.request.url, webView)
        } else if navigationAction.targetFrame != nil {
            navigationLog.log("frame load \(navigationAction.request.httpMethod ?? "GET", privacy: .public) \(logged(navigationAction.request.url), privacy: .public) in \(logged(webView.url), privacy: .public)")
        }
        decisionHandler(.allow)
    }

    private static let webSchemes: Set<String> = ["http", "https", "about", "data", "blob", "file",
                                                  "javascript", "webkit-extension", "safari-web-extension"]
    /// Apps you've said "always open" for, per site and scheme, until Sail quits.
    private static var alwaysOpen: Set<String> = []

    /// Asks before opening another app ("Open this link in Zoom?"), only for the tab on screen,
    /// so a background page can't launch apps by itself.
    @MainActor private func openInApp(_ url: URL, from webView: WKWebView) {
        guard let window = webView.window, window.attachedSheet == nil,
              let app = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            navigationLog.log("no app for \(url.scheme ?? "", privacy: .public): link")
            return
        }
        let key = "\(webView.url?.host() ?? "")|\(url.scheme ?? "")"
        if Self.alwaysOpen.contains(key) {
            NSWorkspace.shared.open(url)
            return
        }
        let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        let alert = NSAlert()
        alert.messageText = "Open this link in \(name)?"
        alert.informativeText = webView.url?.host().map { "\($0) wants to open \(name)." } ?? ""
        alert.icon = NSWorkspace.shared.icon(forFile: app.path)
        alert.addButton(withTitle: "Open \(name)")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Always open \(name) links from this site"
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            if alert.suppressionButton?.state == .on { Self.alwaysOpen.insert(key) }
            NSWorkspace.shared.open(url)
        }
    }

    /// Files the page can't display, or that the server marks as attachments, are downloaded.
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let disposition = (navigationResponse.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
        // Attachments download from frames too (Drive and others download through a hidden frame).
        // A web page is never downloaded unless the server says "attachment": WebKit sometimes
        // reports it can't show an HTML response (YouTube's page was saved as www.youtube.com.html).
        let mime = navigationResponse.response.mimeType?.lowercased() ?? ""
        if !navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            // Why an embed stays blank: an error, or a site that refuses to be shown in a frame.
            let xfo = http.value(forHTTPHeaderField: "X-Frame-Options") ?? "-"
            let ancestors = (http.value(forHTTPHeaderField: "Content-Security-Policy") ?? "")
                .split(separator: ";").first { $0.contains("frame-ancestors") }.map(String.init) ?? "-"
            navigationLog.log("frame response \(http.statusCode) \(logged(http.url), privacy: .public) \(mime, privacy: .public), x-frame-options \(xfo, privacy: .public), \(ancestors.trimmingCharacters(in: .whitespaces), privacy: .public)")
        }
        let isPage = mime.isEmpty || mime.hasPrefix("text/") || mime.contains("html") || mime.contains("xml")
        if disposition.hasPrefix("attachment")
            || (navigationResponse.isForMainFrame && !navigationResponse.canShowMIMEType && !isPage) {
            navigationLog.log("download \(logged(navigationResponse.response.url), privacy: .public): \(mime, privacy: .public), disposition \(disposition.isEmpty ? "-" : "set", privacy: .public), main frame \(navigationResponse.isForMainFrame)")
            decisionHandler(.download)
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        didStartDownload?(download)
        closeIfOnlyADownload(webView)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        didStartDownload?(download)
        closeIfOnlyADownload(webView)
    }

    /// The picture-in-picture window's "back to tab" button: WebKit asks the browser to show the
    /// page first (Safari selects its tab), then puts the video back in it. Unanswered, the button
    /// did nothing.
    @objc(_webViewFullscreenMayReturnToInline:)
    func webViewFullscreenMayReturnToInline(_ webView: WKWebView) {
        MainActor.assumeIsolated {
            guard let tab, tab.webView === webView else { return }
            tab.browser?.showTabForReturningVideo(tab)
        }
    }

    /// Right-click → Download Image / Download Linked File. WebKit reports these through its own
    /// callback; without it the download has no one to say where it goes, and silently never saves.
    @objc(_webView:contextMenuDidCreateDownload:)
    func webView(_ webView: WKWebView, contextMenuDidCreateDownload download: AnyObject) {
        guard let download = download as? WKDownload else { return }
        didStartDownload?(download)
    }

    /// A download link that opened a new tab (target=_blank, common for Drive/Schoology/Canvas
    /// attachments) would leave an empty tab behind: close it and go back to the page you were on.
    /// The download carries on without it.
    private func closeIfOnlyADownload(_ webView: WKWebView) {
        MainActor.assumeIsolated {
            guard let tab, tab.opener != nil, tab.webView === webView, webView.backForwardList.currentItem == nil else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak tab] in
                guard let tab, tab.webView === webView, webView.backForwardList.currentItem == nil else { return }
                tab.browser?.close(tab, discard: true)
            }
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            tab?.httpFallbackHost = nil
            tab?.loadError = nil
            // An allowed page took the tab's place (Go Back from the resting page, say).
            // Its media was suspended while covered: let the new page play.
            if browser?.isBlocking(webView.url) != true, tab?.focusBlockedURL != nil {
                tab?.focusBlockedURL = nil
                webView.setAllMediaPlaybackSuspended(false, completionHandler: nil)
            }
        }
        dialogsSuppressed = false
        didCommit?(webView)
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        navigationLog.log("redirect to \(logged(webView.url), privacy: .public)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Self.reveal(webView)
        let nsError = error as NSError
        // A typed domain whose https doesn't work (no https server, or a bad certificate): try http.
        let httpsFailures: Set<Int> = [NSURLErrorCannotConnectToHost, NSURLErrorSecureConnectionFailed,
                                       NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
                                       NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
                                       NSURLErrorClientCertificateRejected]
        if nsError.domain == NSURLErrorDomain, httpsFailures.contains(nsError.code),
           let failed = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL, failed.scheme == "https",
           MainActor.assumeIsolated({ tab?.httpFallbackHost }) == failed.host(),
           var parts = URLComponents(url: failed, resolvingAgainstBaseURL: false) {
            parts.scheme = "http"
            MainActor.assumeIsolated { tab?.httpFallbackHost = nil }
            if let http = parts.url {
                navigationLog.log("https failed for \(logged(failed), privacy: .public); trying http")
                webView.load(URLRequest(url: http))
                return
            }
        }
        MainActor.assumeIsolated {
            guard let tab, tab.webView === webView else { return }
            tab.loadError = LoadError(error, url: nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? webView.url)
        }
        navigationLog.error("load failed \(logged(webView.url), privacy: .public): \(error.localizedDescription, privacy: .public) (\((error as NSError).domain, privacy: .public) \((error as NSError).code))")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationLog.error("page failed \(logged(webView.url), privacy: .public): \(error.localizedDescription, privacy: .public) (\((error as NSError).domain, privacy: .public) \((error as NSError).code))")
    }

    /// WebKit's first-paint signal: show a new web view now (it starts invisible, see Tab.makeWebView).
    @objc(_webView:renderingProgressDidChange:)
    func webView(_ webView: WKWebView, renderingProgressDidChange progress: UInt) {
        Self.reveal(webView)
    }

    private static func reveal(_ webView: WKWebView) {
        guard webView.alphaValue < 1 else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.08
            webView.animator().alphaValue = 1
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Self.reveal(webView)
        didFinish?(webView)
    }

    // MARK: A crashed page

    /// The page's process crashed (or macOS ended it for memory). On screen: reload it. In the
    /// background: put the tab to sleep, so it reloads when you go back to it.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if ProcessInfo.processInfo.environment["SAIL_CRASH_TEST"] != nil { print("[crash] process ended; recovering") }
        MainActor.assumeIsolated {
            guard let tab else { return }
            if browser?.visibleTabs.contains(where: { $0 === tab }) == true {
                webView.reload()
            } else {
                tab.sleep()
            }
        }
    }

    // MARK: Dialogs from the page (alert, confirm, prompt)

    private func dialog(_ webView: WKWebView, frame: WKFrameInfo, message: String,
                        buttons: [String], input: NSTextField? = nil, done: @escaping (Int) -> Void) {
        MainActor.assumeIsolated {
            if ProcessInfo.processInfo.environment["SAIL_AUTO_DIALOGS"] != nil {  // self-test only
                done(0)
                return
            }
            // Only for the tab on screen, and not after "don't show more".
            guard !dialogsSuppressed, let window = webView.window,
                  browser?.visibleTabs.contains(where: { $0.webView === webView }) == true else {
                done(-1)
                return
            }
            let alert = NSAlert()
            alert.messageText = frame.securityOrigin.host.isEmpty ? "This page says" : "\(frame.securityOrigin.host) says"
            alert.informativeText = message
            buttons.forEach { alert.addButton(withTitle: $0) }
            alert.accessoryView = input
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Don't show more dialogs from this page"
            alert.beginSheetModal(for: window) { [weak self] response in
                if alert.suppressionButton?.state == .on { self?.dialogsSuppressed = true }
                done(response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
            }
            if let input { alert.window.initialFirstResponder = input }
        }
    }

    /// window.print() from the page (WebKit asks through these internal callbacks; older and newer
    /// WebKit use different ones).
    @objc(_webView:printFrame:)
    func webView(_ webView: WKWebView, printFrame frame: Any?) {
        MainActor.assumeIsolated {
            guard let tab, tab === browser?.selectedTab || browser?.visibleTabs.contains(where: { $0 === tab }) == true else { return }
            browser?.printPage(of: tab)
        }
    }

    @objc(_webView:printFrame:pdfFirstPageSize:completionHandler:)
    func webView(_ webView: WKWebView, printFrame frame: Any?, pdfFirstPageSize size: CGSize, completionHandler: @escaping () -> Void) {
        self.webView(webView, printFrame: frame)
        completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        dialog(webView, frame: frame, message: message, buttons: ["OK"]) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        dialog(webView, frame: frame, message: message, buttons: ["OK", "Cancel"]) { completionHandler($0 == 0) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        let field = NSTextField(string: defaultText ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        dialog(webView, frame: frame, message: prompt, buttons: ["OK", "Cancel"], input: field) {
            completionHandler($0 == 0 ? field.stringValue : nil)
        }
    }

    // MARK: File uploads

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.prompt = "Upload"
        if let window = webView.window {
            panel.beginSheetModal(for: window) { response in completionHandler(response == .OK ? panel.urls : nil) }
        } else {
            completionHandler(panel.runModal() == .OK ? panel.urls : nil)
        }
    }

    // MARK: Camera and microphone

    /// Asks once per site and kind (camera, microphone, both) while Sail is open.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        MainActor.assumeIsolated {
            let what = switch type {
            case .camera: "camera"
            case .microphone: "microphone"
            default: "camera and microphone"
            }
            let key = "\(origin.host) \(what)"
            if let remembered = browser?.mediaPermissions[key] {
                decisionHandler(remembered)
                return
            }
            guard let window = webView.window else {
                decisionHandler(.deny)
                return
            }
            let alert = NSAlert()
            alert.messageText = "Allow \(origin.host) to use your \(what)?"
            alert.informativeText = "Sail remembers your answer for this site until you quit."
            alert.addButton(withTitle: "Allow")
            alert.addButton(withTitle: "Don't Allow")
            alert.beginSheetModal(for: window) { [weak self] response in
                MainActor.assumeIsolated {
                    let decision: WKPermissionDecision = response == .alertFirstButtonReturn ? .grant : .deny
                    self?.browser?.mediaPermissions[key] = decision
                    decisionHandler(decision)
                }
            }
        }
    }

    // MARK: Sites that ask for a username and password (HTTP authentication)

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let method = challenge.protectionSpace.authenticationMethod
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM].contains(method) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        MainActor.assumeIsolated {
            guard challenge.previousFailureCount < 3, let window = webView.window else {
                completionHandler(.cancelAuthenticationChallenge, nil)
                return
            }
            let host = challenge.protectionSpace.host
            let username = NSTextField(string: challenge.proposedCredential?.user ?? "")
            username.placeholderString = "Username"
            let password = NSSecureTextField(string: "")
            password.placeholderString = "Password"
            // Offer a saved login for this site, if there is one.
            if let site = PasswordStore.site(for: URL(string: "https://\(host)")),
               let store = browser?.passwords, let saved = store.logins(for: site).first {
                username.stringValue = saved.username
                if challenge.previousFailureCount == 0 { password.stringValue = store.password(for: saved) ?? "" }
            }
            let stack = NSStackView(views: [username, password])
            stack.orientation = .vertical
            stack.spacing = 6
            stack.frame = NSRect(x: 0, y: 0, width: 260, height: 54)
            [username, password].forEach { $0.frame.size.width = 260 }

            let alert = NSAlert()
            alert.messageText = "Sign in to \(host)"
            alert.informativeText = challenge.previousFailureCount > 0
                ? "That didn't work. Check the username and password."
                : (challenge.protectionSpace.realm.map { "The site says: \($0)" } ?? "This site needs a username and password.")
            alert.addButton(withTitle: "Sign In")
            alert.addButton(withTitle: "Cancel")
            alert.accessoryView = stack
            alert.window.initialFirstResponder = username.stringValue.isEmpty ? username : password
            alert.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated {
                    guard response == .alertFirstButtonReturn else {
                        completionHandler(.cancelAuthenticationChallenge, nil)
                        return
                    }
                    completionHandler(.useCredential,
                                      URLCredential(user: username.stringValue, password: password.stringValue, persistence: .forSession))
                }
            }
        }
    }
}
