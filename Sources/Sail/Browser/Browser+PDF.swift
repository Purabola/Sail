import AppKit
import PDFKit
import WebKit

/// PDFs in tabs. WebKit's own viewer shows them, and already does find (⌘F, through
/// `WKWebView.find`) and printing (⌘P prints every page). Sail adds Go to Page (⌥⌘G) with the page
/// count, and Export as PDF saves the original file rather than a re-print of it.
extension Browser {

    /// Whether the web view shows a PDF in WebKit's viewer. `mime` is the main frame's last
    /// response type, for a WebKit without the private flag.
    static func displaysPDF(_ webView: WKWebView, mime: String?) -> Bool {
        if webView.responds(to: Selector(("_isDisplayingPDF"))),
           let shown = webView.value(forKey: "_isDisplayingPDF") as? Bool {
            return shown
        }
        return mime == "application/pdf"
    }

    // MARK: Go to Page

    /// ⌥⌘G: the page bar, for a tab showing a PDF. Elsewhere it says why nothing happened.
    func showGoToPage() {
        guard let tab = selectedTab, tab.webView != nil else { return }
        guard tab.isPDF else {
            showToast("Go to Page works in PDFs", symbol: "doc.text.magnifyingglass")
            return
        }
        if isFinding { closeFind() }
        isGoingToPage = true
        pageText = ""
        pageInvalid = false
        pageFocusRequest += 1
        pdfPageCount = nil
        Task { @MainActor in
            let count = await pageCount(of: tab)
            if selectedTab === tab, isGoingToPage { pdfPageCount = count }
        }
    }

    func closeGoToPage() {
        guard isGoingToPage else { return }
        isGoingToPage = false
        focusPage()
    }

    /// Jumps the selected PDF to the typed page. False (and the bar stays) when it isn't a page.
    @discardableResult
    func goToTypedPage() -> Bool {
        guard let page = Int(pageText.trimmingCharacters(in: .whitespaces)), page >= 1,
              pdfPageCount.map({ page <= $0 }) ?? true, let tab = selectedTab else {
            pageInvalid = !pageText.isEmpty
            return false
        }
        goToPage(page, in: tab)
        closeGoToPage()
        return true
    }

    /// Scrolls a PDF tab to `page` (from 1). WebKit's viewer follows the URL's "#page=N", also
    /// within the page. Replacing it twice makes the same page work again after scrolling away,
    /// and leaves no Back entries.
    func goToPage(_ page: Int, in tab: Tab) {
        tab.webView?.evaluateJavaScript("location.replace('#'); location.replace('#page=\(page)')")
    }

    /// How many pages the tab's PDF has, or nil if its file can't be read.
    func pageCount(of tab: Tab) async -> Int? {
        guard let data = await pdfData(of: tab) else { return nil }
        return await Task.detached { PDFDocument(data: data)?.pageCount }.value
    }

    /// The PDF the tab shows, as its original bytes: read from disk for a local file, fetched
    /// again (with the tab's cookies, for a signed-in site's file) otherwise.
    func pdfData(of tab: Tab) async -> Data? {
        guard let webView = tab.webView, var url = tab.url else { return nil }
        if var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.fragment = nil
            url = parts.url ?? url
        }
        if url.isFileURL {
            return await Task.detached { try? Data(contentsOf: url, options: .mappedIfSafe) }.value
        }
        guard url.scheme == "https" || url.scheme == "http" else { return nil }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        var request = URLRequest(url: url)
        for (field, value) in HTTPCookie.requestHeaderFields(with: cookies.filter { Self.cookie($0, appliesTo: url) }) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        guard let (data, response) = try? await URLSession(configuration: configuration).data(for: request),
              (response as? HTTPURLResponse)?.statusCode ?? 200 < 400, data.starts(with: Data("%PDF".utf8)) else { return nil }
        return data
    }

    private static func cookie(_ cookie: HTTPCookie, appliesTo url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        let domain = cookie.domain.lowercased()
        let matchesHost = domain.hasPrefix(".")
            ? host == domain.dropFirst() || host.hasSuffix(domain)
            : host == domain
        let path = url.path().isEmpty ? "/" : url.path()
        return matchesHost && path.hasPrefix(cookie.path) && (!cookie.isSecure || url.scheme == "https")
            && (cookie.expiresDate.map { $0 > .now } ?? true)
    }

    /// The name to save a PDF tab under: its file's name, else its title.
    static func pdfFileName(for tab: Tab) -> String {
        if let name = tab.url?.lastPathComponent.removingPercentEncoding, name.lowercased().hasSuffix(".pdf"),
           name.count > 4 {
            return name
        }
        let title = tab.displayTitle.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>")).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        let base = title.isEmpty ? "Document" : String(title.prefix(120))
        return base.lowercased().hasSuffix(".pdf") ? base : base + ".pdf"
    }

    /// Export as PDF… on a PDF tab: the original file, saved where you choose. If it can't be read
    /// again, the page is printed to the file as for any page.
    func exportOriginalPDF(of tab: Tab, webView: WKWebView, window: NSWindow) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = Self.pdfFileName(for: tab)
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                if let data = await self.pdfData(of: tab), (try? data.write(to: url, options: .atomic)) != nil { return }
                self.savePDF(of: webView, to: url, window: window)
            }
        }
    }
}
