import AppKit
import WebKit
import os

/// Page loads, popups and load errors, in the system log (Console: subsystem io.github.purabola.sail).
/// Only the site and path are logged: never query strings, which can carry sign-in tokens.
let navigationLog = Logger(subsystem: "io.github.purabola.sail", category: "navigation")

func logged(_ url: URL?) -> String {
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
    /// The main frame's last response type ("application/pdf"…).
    var mainFrameMIME: String?
    private var navigatingHistory = false
    /// The file name the main frame's server gave (Content-Disposition), for naming the tab.
    var mainFrameFilename: String?
    /// A download began; true when it goes to the clipboard (PLAN.md 64).
    var didStartDownload: ((WKDownload, Bool) -> Void)?
    /// A ⌥-click on an <a download> link asked for the download it becomes to go to the clipboard.
    var clipboardLinkDownloadAt: Date?
    /// A ⌥-click on any other link: its response goes to the clipboard if it's a file, not a web page.
    var clipboardLinkResponseAt: Date?
    /// That response is being downloaded to the clipboard.
    private var clipboardNextResponse = false
    /// The right-click item asked for WebKit's next context-menu download to go to the clipboard.
    var clipboardMenuDownloadAt: Date?

    /// You pressed Print in Google Docs/Slides, or a frame asked for a PDF "not as an attachment"
    /// (what Slides does for Chrome). The PDF a hidden frame then loads is printed, not downloaded.
    /// For Safari, Slides' Print and Download → PDF send the very same request, so it's the click
    /// that tells them apart.
    private var printRequestedAt: Date?
    private var printNextDownload = false
    /// The next download is a PDF sent as octet-stream, fetched to be shown in the tab.
    private var viewNextDownload = false
    /// The error page for a response refused as a download (an HTTP error with nothing to show).
    private var refusedResponseError: LoadError?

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
            // Shift-click on a target=_blank link: Peek (PLAN.md 60).
            if navigationAction.navigationType == .linkActivated, browser?.wantsPeek(flags, from: tab) == true,
               let browser, let tab, browser.linkPeek !== tab {
                return browser.openPeekPopup(navigationAction.request.url, from: tab, configuration: configuration)
            }
            let popup = browser?.openPopup(navigationAction.request.url, from: tab, configuration: configuration,
                                           inBackground: flags.contains(.command) && !flags.contains(.shift))
            // A ⌥-click on a target=_blank link: its response arrives in the new tab, which closes
            // again if it was only a file for the clipboard (PLAN.md 64).
            if let asked = clipboardLinkResponseAt, let delegate = popup?.navigationDelegate as? TabDelegate {
                delegate.clipboardLinkResponseAt = asked
                clipboardLinkResponseAt = nil
            }
            return popup
        }
    }

    /// The page called window.close() (a sign-in popup that's done, for example).
    func webViewDidClose(_ webView: WKWebView) {
        navigationLog.log("page closed itself: \(logged(webView.url), privacy: .public)")
        MainActor.assumeIsolated {
            guard let tab, tab.webView === webView else { return }
            if browser?.linkPeek === tab { browser?.closePeek(); return }
            browser?.close(tab, discard: true)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // ⌥-click a link: its file goes to the clipboard, not Downloads (PLAN.md 64). Only for a
        // click of yours (a page can't fake one to fill the clipboard), and never a resting site.
        // An <a download> link is a download already; any other link loads as usual, and its
        // response is a download to the clipboard only if it's a file (decided with the response),
        // so a ⌥-click on a link to a web page just opens it.
        if Self.wantsClipboardDownload(flags: navigationAction.modifierFlags, type: navigationAction.navigationType,
                                       button: navigationAction.buttonNumber, url: navigationAction.request.url),
           MainActor.assumeIsolated({ userActedRecently(in: webView) && browser?.isBlocking(navigationAction.request.url) != true }) {
            if navigationAction.shouldPerformDownload {
                navigationLog.log("download to clipboard \(logged(navigationAction.request.url), privacy: .public)")
                clipboardLinkDownloadAt = .now
                decisionHandler(.download)
                return
            }
            clipboardLinkResponseAt = .now
        }
        if navigationAction.shouldPerformDownload {
            // <a download>: only from a page you've been using (not one that saves files by itself).
            let intended = MainActor.assumeIsolated { userActedRecently(in: webView) }
            if !intended {
                navigationLog.log("refused download (no click or key press in the page) \(logged(navigationAction.request.url), privacy: .public)")
            }
            decisionHandler(intended ? .download : .cancel)
            return
        }
        // mailto:, zoommtg:, msteams:, slack:… belong to other apps: WebKit can't load them.
        if let url = navigationAction.request.url, !Self.webSchemes.contains(url.scheme?.lowercased() ?? "") {
            decisionHandler(.cancel)
            MainActor.assumeIsolated { openInApp(url, from: webView) }
            return
        }
        // A local document WebKit would show as its raw bytes (a .docx, an .rtf, an archive) or a
        // folder. A missing file is left to WebKit's error page.
        if let url = navigationAction.request.url, url.isFileURL, navigationAction.targetFrame?.isMainFrame ?? true,
           FileManager.default.fileExists(atPath: url.path), !Browser.canLoad(file: url) {
            decisionHandler(.cancel)
            refuseLocalFile(url, in: webView)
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
        // Shift-click a link: Peek (PLAN.md 60). Only when the page let the click through: a page
        // that uses shift-click itself (selecting a range of mail, cells) calls preventDefault, and
        // then no navigation reaches Sail. A shift-click inside the Peek just goes there.
        if navigationAction.navigationType == .linkActivated, navigationAction.targetFrame?.isMainFrame ?? true,
           !middleClick, let url = navigationAction.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           MainActor.assumeIsolated({ browser?.wantsPeek(flags, from: tab) == true }) {
            decisionHandler(.cancel)
            MainActor.assumeIsolated { browser?.openPeek(url, from: tab) }
            return
        }
        // Arc's other trigger, a switch here (off unless turned on): a plain click in a pinned tab
        // on a link to another site opens it in a Peek, so the pinned tab stays where it was.
        if navigationAction.navigationType == .linkActivated, navigationAction.targetFrame?.isMainFrame ?? true,
           !middleClick, flags.intersection([.shift, .command, .option, .control]).isEmpty, let url = navigationAction.request.url,
           MainActor.assumeIsolated({ browser?.wantsPinnedPeek(url, from: tab) == true }) {
            decisionHandler(.cancel)
            MainActor.assumeIsolated { browser?.openPeek(url, from: tab) }
            return
        }
        if navigationAction.navigationType == .linkActivated, flags.contains(.command) || middleClick,
           let url = navigationAction.request.url {
            decisionHandler(.cancel)
            browser?.openLink(url, from: tab, inBackground: !flags.contains(.shift))
            return
        }
        if navigationAction.targetFrame?.isMainFrame == false, let url = navigationAction.request.url,
           Self.asksToPrint(url) {
            printRequestedAt = .now
        }
        if navigationAction.targetFrame?.isMainFrame == true {
            navigatingHistory = navigationAction.navigationType == .backForward
            printRequestedAt = nil  // a print that never came back doesn't carry over to the next page
            navigationLog.log("load \(navigationAction.request.httpMethod ?? "GET", privacy: .public) \(logged(navigationAction.request.url), privacy: .public)")
            willNavigateMainFrame?(navigationAction.request.url, webView)
        } else if navigationAction.targetFrame != nil {
            navigationLog.log("frame load \(navigationAction.request.httpMethod ?? "GET", privacy: .public) \(logged(navigationAction.request.url), privacy: .public) in \(logged(webView.url), privacy: .public)")
        }
        decisionHandler(.allow)
    }

    /// A plain ⌥-click (no other modifier, not the middle button) on a link to a web, blob: or data: address.
    nonisolated static func wantsClipboardDownload(flags: NSEvent.ModifierFlags, type: WKNavigationType,
                                                   button: Int, url: URL?) -> Bool {
        guard type == .linkActivated, button != 4,
              flags.intersection([.shift, .command, .option, .control]) == .option,
              let scheme = url?.scheme?.lowercased() else { return false }
        return ["http", "https", "blob", "data"].contains(scheme)
    }

    /// What a ⌥-click's response must be to go to the clipboard: a real file (a success with a body)
    /// that isn't a web page, or one the server sends as an attachment.
    nonisolated static func isClipboardFile(mime: String, disposition: String, status: Int, length: Int64) -> Bool {
        guard (200..<300).contains(status), status != 204, length != 0 else { return false }
        return disposition.hasPrefix("attachment") || !(mime.contains("html"))
    }

    /// Whether the download just starting goes to the clipboard: asked for in the last 10 seconds,
    /// on the same route (a link answered with a download, or WebKit's context menu), so a download
    /// the page starts by itself never does. Used up by that download.
    private static func take(_ request: inout Date?) -> Bool {
        defer { request = nil }
        return request.map { Date.now.timeIntervalSince($0) < 10 } ?? false
    }

    private static let webSchemes: Set<String> = ["http", "https", "about", "data", "blob", "file",
                                                  "javascript", "webkit-extension", "safari-web-extension"]
    /// Apps you've said "always open" for, per site and scheme, until Sail quits.
    private static var alwaysOpen: Set<String> = []
    /// sail:// navigations refused from pages (for the self-test).
    @MainActor static var refusedControlURLs: [URL] = []

    /// Asks before opening another app ("Open this link in Zoom?"), only for the tab on screen,
    /// so a background page can't launch apps by itself.
    @MainActor private func openInApp(_ url: URL, from webView: WKWebView) {
        // sail:// is Sail's own control scheme (PLAN.md 65): never from a page, and never handed to
        // NSWorkspace, which would send it straight back to Sail.
        if url.scheme?.lowercased() == "sail" {
            navigationLog.log("refused sail:// from a page \(logged(webView.url), privacy: .public)")
            Self.refusedControlURLs.append(url)
            return
        }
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

    /// Files the page can't display, or that the server marks as attachments, are downloaded, when
    /// you asked for them (see `responseDecision`).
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
        if navigationResponse.isForMainFrame {
            mainFrameMIME = mime
            mainFrameFilename = Self.filename(fromDisposition: (navigationResponse.response as? HTTPURLResponse)?
                .value(forHTTPHeaderField: "Content-Disposition"))
        }
        let isPage = mime.isEmpty || mime.hasPrefix("text/") || mime.contains("html") || mime.contains("xml")
        // The response to a ⌥-click (PLAN.md 64): a file (anything but a web page, or an attachment)
        // goes to the clipboard, before the PDF viewer or a download could take it; a web page or an
        // error opens as usual.
        if navigationResponse.isForMainFrame, Self.take(&clipboardLinkResponseAt),
           Self.isClipboardFile(mime: mime, disposition: disposition,
                                status: (navigationResponse.response as? HTTPURLResponse)?.statusCode ?? 200,
                                length: navigationResponse.response.expectedContentLength) {
            navigationLog.log("download to clipboard \(logged(navigationResponse.response.url), privacy: .public) \(mime, privacy: .public)")
            clipboardNextResponse = true
            decisionHandler(.download)
            return
        }
        // The PDF a frame asked for to print (after redirects, so the request is remembered).
        if !navigationResponse.isForMainFrame, mime == "application/pdf", let url = navigationResponse.response.url,
           Self.isPrintSource(url), let asked = printRequestedAt, Date.now.timeIntervalSince(asked) < 20 {
            printRequestedAt = nil
            printNextDownload = true
            navigationLog.log("print pdf \(logged(navigationResponse.response.url), privacy: .public)")
            decisionHandler(.download)
            return
        }
        // A local file WebKit can't show would only be copied into Downloads (and then sorted away).
        // (Most are refused before loading, in decidePolicyFor navigationAction.)
        if navigationResponse.isForMainFrame, let file = navigationResponse.response.url, file.isFileURL,
           !navigationResponse.canShowMIMEType, !isPage {
            navigationLog.log("refused local file of type \(mime, privacy: .public)")
            decisionHandler(.cancel)
            refuseLocalFile(file, in: webView)
            return
        }
        // A PDF you open from a page (Schoology's assignments) is shown in the tab, even when the
        // server calls it an attachment or sends it as octet-stream: downloading it saved a new copy
        // on every click. <a download> links still download (decided before this, from the link).
        if navigationResponse.isForMainFrame, let url = navigationResponse.response.url,
           Self.opensAsPDF(mime: mime, disposition: disposition, url: url,
                           status: (navigationResponse.response as? HTTPURLResponse)?.statusCode ?? 200,
                           length: navigationResponse.response.expectedContentLength) {
            // Fetched (with the page's cookies), then loaded as a PDF: WebKit shows an attachment it's
            // told to allow as a sandboxed document, and can't show octet-stream at all.
            navigationLog.log("view pdf in the tab (\(mime, privacy: .public)) \(logged(url), privacy: .public)")
            viewNextDownload = true
            decisionHandler(.download)
            return
        }
        let unshowable = !navigationResponse.canShowMIMEType && !isPage
        guard disposition.hasPrefix("attachment") || unshowable else {
            decisionHandler(.allow)
            return
        }
        let main = navigationResponse.isForMainFrame
        let status = (navigationResponse.response as? HTTPURLResponse)?.statusCode ?? 200
        let what = "\(logged(navigationResponse.response.url)): \(status) \(mime), disposition \(disposition.isEmpty ? "-" : "set"), main frame \(main)"
        switch Self.responseDecision(isMainFrame: main, status: status,
                                     length: navigationResponse.response.expectedContentLength,
                                     attachment: disposition.hasPrefix("attachment"), unshowable: unshowable,
                                     userActed: MainActor.assumeIsolated { userActedRecently(in: webView) }) {
        case .download:
            navigationLog.log("download \(what, privacy: .public)")
            decisionHandler(.download)
        case .showError:
            // An error with nothing to show (Reddit's rate limit: 429, an empty octet-stream). Saving it gave
            // a 0-byte file named after the page; say what the site answered instead.
            navigationLog.log("not downloading an error response \(what, privacy: .public)")
            // WebKit then reports the load as interrupted, which would clear it: kept until then.
            refusedResponseError = LoadError(status: status, url: navigationResponse.response.url)
            decisionHandler(.cancel)
            MainActor.assumeIsolated {
                guard let tab, tab.webView === webView else { return }
                tab.loadError = refusedResponseError
            }
        case .cancel:
            navigationLog.log("not downloading \(what, privacy: .public)")
            decisionHandler(.cancel)
        case .allow:
            decisionHandler(.allow)
        }
    }

    /// A PDF that would otherwise download, to be shown in the tab instead: one typed as a PDF but
    /// sent as an attachment, or one sent as octet-stream but named .pdf. Google's own downloads
    /// (Docs/Slides/Sheets → Download → PDF, Drive) are downloads you chose from a menu, so they
    /// stay downloads.
    nonisolated static func opensAsPDF(mime: String, disposition: String, url: URL, status: Int, length: Int64) -> Bool {
        guard (200..<300).contains(status), status != 204, length != 0, !url.isFileURL else { return false }
        let host = url.host()?.lowercased() ?? ""
        if host == "google.com" || host.hasSuffix(".google.com") || host.hasSuffix(".googleusercontent.com") { return false }
        if mime == "application/pdf" { return disposition.hasPrefix("attachment") }
        let generic: Set<String> = ["application/octet-stream", "binary/octet-stream", "application/x-download",
                                    "application/force-download", "application/download", "application/x-pdf",
                                    "application/unknown", ""]
        guard generic.contains(mime) else { return false }
        let named = disposition.range(of: #"filename\*?=[^;]*\.pdf\b"#, options: .regularExpression) != nil
            || (!disposition.contains("filename") && url.pathExtension.lowercased() == "pdf")
        return named
    }

    /// The file name in a Content-Disposition header: `filename*=UTF-8''…` (percent-encoded)
    /// first, else `filename="…"`.
    nonisolated static func filename(fromDisposition header: String?) -> String? {
        guard let header, !header.isEmpty else { return nil }
        if let range = header.range(of: #"filename\*\s*=\s*[^']*'[^']*'([^;]+)"#, options: [.regularExpression, .caseInsensitive]) {
            let value = header[range].split(separator: "'", maxSplits: 2).last.map(String.init) ?? ""
            if let decoded = value.trimmingCharacters(in: .whitespaces).removingPercentEncoding, !decoded.isEmpty { return decoded }
        }
        if let range = header.range(of: #"filename\s*=\s*("[^"]*"|[^;]+)"#, options: [.regularExpression, .caseInsensitive]) {
            let value = header[range].split(separator: "=", maxSplits: 1).last.map(String.init) ?? ""
            let name = value.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
            return name.isEmpty ? nil : name
        }
        return nil
    }

    enum ResponseDecision { case download, showError, cancel, allow }

    /// What to do with a response that's an attachment or that WebKit can't show. Only something you
    /// asked for downloads: a real file (a success with a body) in a page you've clicked or typed in
    /// lately (or that Sail opened for you). An error page or empty body never becomes a file; in a
    /// frame, or without your doing, it's dropped quietly.
    nonisolated static func responseDecision(isMainFrame: Bool, status: Int, length: Int64, attachment: Bool,
                                             unshowable: Bool, userActed: Bool) -> ResponseDecision {
        // A frame downloads only what the server marks as an attachment (Drive's hidden-frame
        // downloads); any other file a frame can't show is dropped.
        guard attachment || (isMainFrame && unshowable) else { return unshowable ? .cancel : .allow }
        let failed = !(200..<300).contains(status) || status == 204 || status == 205
        if failed { return isMainFrame && unshowable ? .showError : (unshowable ? .cancel : .allow) }
        if length == 0 || !userActed { return isMainFrame || unshowable ? .cancel : .allow }
        return .download
    }

    /// How long after your last click or key press a page can still start a download: long enough
    /// for one a site prepares first (Drive zipping a folder), not for a page left open to save files.
    static let userIntentWindow: TimeInterval = 300

    /// You clicked or typed in this page (or in the page that opened it) lately, or Sail loaded it for you.
    @MainActor private func userActedRecently(in webView: WKWebView) -> Bool {
        let recent = { (date: Date?) in date.map { Date.now.timeIntervalSince($0) < Self.userIntentWindow } ?? false }
        if recent((webView as? SailWebView)?.lastUserInput) { return true }
        var opener = tab?.opener
        for _ in 0..<4 {
            guard let current = opener else { break }
            if recent((current.webView as? SailWebView)?.lastUserInput) { return true }
            opener = current.opener
        }
        return false
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        didStartDownload?(download, Self.take(&clipboardLinkDownloadAt))
        closeIfOnlyADownload(webView)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        if clipboardNextResponse {
            clipboardNextResponse = false
            didStartDownload?(download, true)
            closeIfOnlyADownload(webView)
            return
        }
        if viewNextDownload {
            viewNextDownload = false
            MainActor.assumeIsolated {
                guard let tab else { return }
                PDFViewDownload.start(download, url: navigationResponse.response.url, tab: tab)
            }
            return
        }
        if printNextDownload {
            printNextDownload = false
            MainActor.assumeIsolated {
                guard let tab else { return }
                PrintDownload.start(download, title: webView.title ?? "", tab: tab)
            }
            return
        }
        didStartDownload?(download, false)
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
        didStartDownload?(download, Self.take(&clipboardMenuDownloadAt))
    }

    /// Says why a local file didn't open; a tab a link opened just for it closes again.
    private func refuseLocalFile(_ url: URL, in webView: WKWebView) {
        MainActor.assumeIsolated {
            tab?.browser?.showToast("Sail can't show \(url.lastPathComponent)", symbol: "exclamationmark.triangle.fill")
        }
        closeIfOnlyADownload(webView)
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
            if FullscreenDiagnostics.shared.enabled, webView.fullscreenState != .notInFullscreen || FullscreenDiagnostics.shared.isNearFullscreen {
                FullscreenDiagnostics.shared.note("[page] navigation committed in \(FullscreenDiagnostics.host(tab)) (\(FullscreenDiagnostics.describe(webView)))")
            }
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
        (webView as? SailWebView)?.pageReveal.committed(navigation, mime: mainFrameMIME, history: navigatingHistory)
        navigatingHistory = false
        didCommit?(webView)
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        navigationLog.log("redirect to \(logged(webView.url), privacy: .public)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigatingHistory = false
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
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            // A replacement load can cancel the initial request. Let it start
            // before deciding that the user pressed Stop.
            (webView as? SailWebView)?.pageReveal.stoppedLoading()
        } else {
            (webView as? SailWebView)?.pageReveal.failed(navigation)
        }
        let refused = refusedResponseError
        refusedResponseError = nil
        MainActor.assumeIsolated {
            guard let tab, tab.webView === webView else { return }
            tab.loadError = LoadError(error, url: nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? webView.url) ?? refused
        }
        navigationLog.error("load failed \(logged(webView.url), privacy: .public): \(error.localizedDescription, privacy: .public) (\((error as NSError).domain, privacy: .public) \((error as NSError).code))")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigatingHistory = false
        (webView as? SailWebView)?.pageReveal.failed(navigation)
        navigationLog.error("page failed \(logged(webView.url), privacy: .public): \(error.localizedDescription, privacy: .public) (\((error as NSError).domain, privacy: .public) \((error as NSError).code))")
    }

    // This can fire before commit. Only a committed document can start the dark-mode check.
    @objc(_webView:renderingProgressDidChange:)
    func webView(_ webView: WKWebView, renderingProgressDidChange progress: UInt) {
        guard progress & PageReveal.paintEvents != 0 else { return }
        (webView as? SailWebView)?.pageReveal.progress()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        (webView as? SailWebView)?.pageReveal.progress(finished: navigation)
        didFinish?(webView)
    }

    // MARK: A crashed page

    /// The page's process crashed (or macOS ended it for memory). On screen: reload it. In the
    /// background: put the tab to sleep, so it reloads when you go back to it.
    /// WebKit calls the variant with a reason when the delegate has it (instead of the public one).
    @objc(_webView:webContentProcessDidTerminateWithReason:)
    func webView(_ webView: WKWebView, webContentProcessDidTerminateWithReason reason: Int) {
        // _WKProcessTerminationReason
        let names = [0: "over its memory limit", 1: "over its CPU limit", 2: "ended by Sail", 3: "crashed",
                     4: "ended for being idle", 5: "ended by the system"]
        pageProcessEnded(webView, reason: names[reason] ?? "reason \(reason)")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pageProcessEnded(webView, reason: "no reason given")
    }

    private func pageProcessEnded(_ webView: WKWebView, reason: String) {
        if ProcessInfo.processInfo.environment["SAIL_CRASH_TEST"] != nil { print("[crash] process ended (\(reason)); recovering") }
        MainActor.assumeIsolated {
            FullscreenDiagnostics.shared.note("[crash] page process \(reason): \(FullscreenDiagnostics.host(tab)) (\(FullscreenDiagnostics.describe(webView))); full-screen windows on screen: \(FullscreenDiagnostics.webKitFullscreenWindows.count)")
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

    /// The PDF viewer's download button: WebKit hands over the file's bytes and leaves saving them
    /// to the app (Safari puts them in Downloads). Without this the button did nothing.
    @objc(_webView:saveDataToFile:suggestedFilename:mimeType:originatingURL:)
    func webView(_ webView: WKWebView, saveDataToFile data: Data, suggestedFilename: String?, mimeType: String?,
                 originatingURL: URL?) {
        MainActor.assumeIsolated {
            guard let tab, let browser = tab.browser else { return }
            var name = (suggestedFilename ?? "").trimmingCharacters(in: .whitespaces)
            if name.isEmpty { name = Browser.pdfFileName(for: tab) }
            if mimeType == "application/pdf", !name.lowercased().hasSuffix(".pdf") { name += ".pdf" }
            navigationLog.log("save data \(data.count) bytes from \(logged(originatingURL), privacy: .public)")
            if browser.downloads.save(data, suggestedFilename: name, from: [originatingURL, webView.url]) == nil {
                browser.showToast("Couldn't save \(name) to Downloads", symbol: "exclamationmark.triangle.fill")
            }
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

    /// Offers the clipboard and your latest files first (UploadChooser), then Finder.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        MainActor.assumeIsolated {
            let site = frame.securityOrigin.host.isEmpty ? webView.url?.host ?? "" : frame.securityOrigin.host
            // Sail's own unfinished downloads (already at their final name) aren't offered.
            let unfinished = Set(browser?.downloads.items.filter { $0.state != .finished }
                .compactMap { $0.destination?.resolvingSymlinksInPath().path } ?? [])
            UploadChooser.offer(for: parameters, site: site, window: webView.window,
                                enabled: browser?.settings.uploadSuggestions ?? false, excluding: unfinished,
                                completion: completionHandler)
        }
    }

    // MARK: Camera and microphone

    /// Who a permission sheet names, and the start of the key its answer is remembered under.
    /// WebKit passes the tab's site; the one asking may be a frame in it (Edpuzzle in Schoology).
    /// Name both, so the answer is for that pair only. A sandboxed frame has no site of its own,
    /// so it's never mistaken for the page.
    static func siteAsking(_ origin: WKSecurityOrigin, _ frame: WKFrameInfo) -> String {
        let frameHost = frame.securityOrigin.host
        if frame.isMainFrame || frameHost == origin.host { return origin.host }
        if frameHost.isEmpty { return "a sandboxed frame in \(origin.host)" }
        return "\(frameHost) (in \(origin.host))"
    }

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
            let who = Self.siteAsking(origin, frame)
            let key = "\(who) \(what)"
            if let remembered = browser?.mediaPermissions[key] {
                decisionHandler(remembered)
                return
            }
            guard let window = webView.window else {
                decisionHandler(.deny)
                return
            }
            let alert = NSAlert()
            alert.messageText = "Allow \(who) to use your \(what)?"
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

    // MARK: Screen sharing

    /// An answer to "see your screen?", in WebKit's own numbers (WKDisplayCapturePermissionDecision).
    enum ScreenShareAnswer: Int { case dontAllow = 0, screen = 1, window = 2 }

    /// getDisplayMedia: Meet's Present, Zoom on the web. WebKit asks which picker to show, then
    /// macOS's picker lets you choose the screen or window. Asked once per site while Sail is open;
    /// a remembered Share answer goes straight to that picker.
    @objc(_webView:requestDisplayCapturePermissionForOrigin:initiatedByFrame:withSystemAudio:decisionHandler:)
    func webView(_ webView: WKWebView, requestDisplayCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, withSystemAudio: Bool,
                 decisionHandler: @escaping (Int) -> Void) {
        MainActor.assumeIsolated {
            let who = Self.siteAsking(origin, frame)
            let key = "\(who) screen"
            if let remembered = browser?.screenSharePermissions[key] {
                decisionHandler(remembered.rawValue)
                return
            }
            guard let window = webView.window else {
                decisionHandler(ScreenShareAnswer.dontAllow.rawValue)
                return
            }
            let browser = self.browser
            askOnce(key, in: window, answers: [ScreenShareAnswer.screen, .window, .dontAllow], alert: {
                let alert = NSAlert()
                alert.messageText = withSystemAudio ? "Allow \(who) to see your screen and hear its sound?"
                                                    : "Allow \(who) to see your screen?"
                alert.informativeText = "macOS then asks what to share. The first time, it asks you to allow Sail "
                    + "in System Settings → Privacy & Security → Screen & System Audio Recording. "
                    + "Sail remembers your answer for this site until you quit."
                alert.addButton(withTitle: "Share Screen…")
                alert.addButton(withTitle: "Share Window…")
                alert.addButton(withTitle: "Don't Allow").keyEquivalent = "\u{1b}"
                return alert
            }) { answer in
                browser?.screenSharePermissions[key] = answer
                decisionHandler(answer.rawValue)
            }
        }
    }

    // MARK: Location

    /// Which callbacks asked for a location, in order ("public" on macOS 27, "private" before);
    /// both lead to `askForLocation`. Only for the self-test, which empties it.
    @MainActor static var locationAskedThrough: [String] = []

    /// navigator.geolocation: Maps' "find me", store finders. WebKit before macOS 27 asks here.
    /// The positions themselves come from Location.swift. This callback's answer is a
    /// WKPermissionDecision (an NSInteger: 0 prompt, 1 grant, 2 deny), not a yes/no: a Bool `false`
    /// would arrive as 0, "prompt", and WebKit would ask again with its own alert.
    @objc(_webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:)
    func webViewAsksForLocation(_ webView: WKWebView, origin: WKSecurityOrigin, frame: WKFrameInfo,
                                decisionHandler: @escaping (Int) -> Void) {
        MainActor.assumeIsolated {
            askForLocation(webView, origin: origin, frame: frame, through: "private") {
                decisionHandler(($0 ? WKPermissionDecision.grant : .deny).rawValue)
            }
        }
    }

    /// The same question through macOS 27's public callback.
    @available(macOS 27.0, *)
    @objc(webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:)
    func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        MainActor.assumeIsolated {
            askForLocation(webView, origin: origin, frame: frame, through: "public") { decisionHandler($0 ? .grant : .deny) }
        }
    }

    /// Asks once per site while Sail is open, like the camera and microphone.
    @MainActor private func askForLocation(_ webView: WKWebView, origin: WKSecurityOrigin, frame: WKFrameInfo,
                                           through entry: String, answer: @escaping (Bool) -> Void) {
        if Self.locationAskedThrough.count < 20 { Self.locationAskedThrough.append(entry) }
        let who = Self.siteAsking(origin, frame)
        let key = "\(who) location"
        if let remembered = browser?.mediaPermissions[key] {
            answer(remembered == .grant)
            return
        }
        guard let window = webView.window else {
            answer(false)
            return
        }
        let browser = self.browser
        askOnce(key, in: window, answers: [true, false], alert: {
            let alert = NSAlert()
            alert.messageText = "Allow \(who) to use your location?"
            alert.informativeText = "Sail remembers your answer for this site until you quit."
            alert.addButton(withTitle: "Allow")
            alert.addButton(withTitle: "Don't Allow").keyEquivalent = "\u{1b}"
            return alert
        }) { allowed in
            browser?.mediaPermissions[key] = allowed ? .grant : .deny
            answer(allowed)
        }
    }

    /// Permission sheets up now, by what they ask, with everyone waiting for the answer.
    @MainActor private static var asking: [String: [(Int) -> Void]] = [:]

    /// Shows the sheet `alert` makes, unless the same question is already up (WebKit asking twice
    /// for one request, or a page asking again before you've answered): then this waits for that
    /// answer instead of stacking a second sheet. `answers` are the buttons' answers, in order.
    @MainActor private func askOnce<Answer>(_ key: String, in window: NSWindow, answers: [Answer],
                                            alert makeAlert: () -> NSAlert, then: @escaping (Answer) -> Void) {
        let waiter = { (index: Int) in then(answers.indices.contains(index) ? answers[index] : answers[answers.count - 1]) }
        if Self.asking[key] != nil {
            Self.asking[key]?.append(waiter)
            return
        }
        Self.asking[key] = [waiter]
        makeAlert().beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                for waiting in Self.asking.removeValue(forKey: key) ?? [] { waiting(index) }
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

extension TabDelegate {
    func notePrintIntent() { printRequestedAt = .now }

    /// Self-test only: any page's "attachment=false" PDF counts (the test can't serve Google's).
    static var printFromAnySite = false

    /// Google Docs/Slides/Sheets ask for an export "not as an attachment" when it's for printing
    /// (Download → PDF asks for the same export without it). Other sites' use of the flag is theirs.
    static func asksToPrint(_ url: URL) -> Bool {
        let flagged = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .contains { $0.name == "attachment" && $0.value == "false" } == true
        return flagged && (printFromAnySite || (url.host() == "docs.google.com" && url.path().contains("/export")))
    }

    /// Where that export's PDF comes from (it redirects to googleusercontent.com).
    static func isPrintSource(_ url: URL) -> Bool {
        let host = url.host() ?? ""
        return printFromAnySite || host == "docs.google.com" || host.hasSuffix(".googleusercontent.com")
    }
}

/// Fetches a PDF a server sent as octet-stream into a temporary file, then shows it in the tab
/// (loaded as a PDF, at its own address) and deletes the file. If it isn't a PDF after all, it's
/// downloaded the usual way.
@MainActor
final class PDFViewDownload: NSObject, WKDownloadDelegate {
    private static var running: Set<PDFViewDownload> = []
    private let url: URL?
    private weak var tab: Tab?
    private weak var webView: WKWebView?
    private var file: URL?

    private init(url: URL?, tab: Tab) {
        self.url = url
        self.tab = tab
        webView = tab.webView
    }

    static func start(_ download: WKDownload, url: URL?, tab: Tab) {
        let viewer = PDFViewDownload(url: url, tab: tab)
        running.insert(viewer)
        download.delegate = viewer
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Sail PDF \(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("view.pdf")
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let file, let data = try? Data(contentsOf: file), let tab, let webView, tab.webView === webView {
            if data.starts(with: Data("%PDF".utf8)) {
                if tab.naming != nil { tab.pdfDataForNaming = data }
                webView.load(data, mimeType: "application/pdf", characterEncodingName: "",
                             baseURL: url ?? URL(string: "about:blank")!)
            } else if let url {
                navigationLog.log("not a pdf after all; downloading \(url.host() ?? "", privacy: .public)")
                webView.startDownload(using: URLRequest(url: url)) { [weak tab] download in
                    tab?.browser?.downloads.track(download)
                }
            }
        }
        finish()
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        navigationLog.log("pdf for the tab failed: \(error.localizedDescription, privacy: .public)")
        finish()
    }

    private func finish() {
        if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        Self.running.remove(self)
    }
}

/// Fetches a PDF to print into a temporary file, then hands it to the print sheet and deletes it.
@MainActor
final class PrintDownload: NSObject, WKDownloadDelegate {
    private static var running: Set<PrintDownload> = []
    private let title: String
    private weak var tab: Tab?
    private var file: URL?

    private init(title: String, tab: Tab) {
        self.title = title
        self.tab = tab
    }

    static func start(_ download: WKDownload, title: String, tab: Tab) {
        let printer = PrintDownload(title: title, tab: tab)
        running.insert(printer)
        download.delegate = printer
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Sail Print \(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent(suggestedFilename.isEmpty ? "print.pdf" : suggestedFilename)
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let file, let data = try? Data(contentsOf: file), let tab {
            tab.browser?.printPDF(data, title: title, in: tab)
        }
        finish()
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        navigationLog.log("print pdf failed: \(error.localizedDescription, privacy: .public)")
        finish()
    }

    private func finish() {
        if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        Self.running.remove(self)
    }
}
