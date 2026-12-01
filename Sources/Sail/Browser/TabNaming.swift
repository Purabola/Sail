import Foundation
import PDFKit
import WebKit

/// Tab auto-naming (PLAN.md 59): a tab opened from a link (a Schoology attachment, a Drive file, a
/// PDF) whose page title says nothing ("Schoology", "document.pdf", a file id) is named after what
/// it shows. Cheap rules first: the PDF's own title or first heading, the file name the server
/// sent, the link text you clicked, the Schoology assignment it came from. Only when those say
/// nothing either, a small model on this Mac (LocalModel) reads the start of the page. A tab you
/// renamed is never touched, and "Use Page Title" undoes it.
enum TabNaming {
    /// What Sail knows about how a tab was opened, kept until its first real page has loaded.
    struct Context {
        var openerURL: URL?
        var openerTitle: String
        /// The text of the link you clicked (from the link under the mouse), if it was that link.
        var linkText: String?
        /// The Schoology assignment or material the link was on (its page heading).
        var openerHeading: String?
        let openedAt = Date.now
        var pagesSeen = 0
    }

    /// Where an automatic name came from (the tooltip on the sidebar's marker says).
    enum Source: String, Codable {
        case pdfTitle, pdfHeading, filename, linkText, openerName, cleanedTitle, model

        var label: String {
            switch self {
            case .pdfTitle: "the PDF's title"
            case .pdfHeading: "the PDF's first heading"
            case .filename: "the file's name"
            case .linkText: "the link you clicked"
            case .openerName: "the Schoology page it came from"
            case .cleanedTitle: "the page title, tidied"
            case .model: "a local model reading the page"
            }
        }
    }

    // MARK: Is a title worth keeping?

    /// Titles that only name a site or say nothing about the document.
    static let emptyWords: Set<String> = [
        "schoology", "google drive", "drive", "google docs", "google", "untitled", "untitled document",
        "document", "documents", "file", "files", "download", "downloads", "attachment", "attachments",
        "view", "viewer", "pdf", "pdf viewer", "preview", "loading", "loading…", "loading...", "home",
        "new tab", "about:blank", "page", "blank", "index", "scan", "image", "img", "print", "export",
        "open", "click here", "here", "link", "show", "get", "material", "materials", "resource",
    ]

    /// Known site names a title ends with (" | Schoology", " - Google Drive").
    private static let siteSuffixes = [" | schoology", " - schoology", " - google drive", " – google drive",
                                       " | powered by box", " - box", " - onedrive", " - dropbox"]

    /// The title without a trailing site name, if it had one.
    static func strippingSite(_ title: String) -> String {
        let lower = title.lowercased()
        for suffix in siteSuffixes where lower.hasSuffix(suffix) {
            return String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        return title
    }

    /// A page title that says nothing about the document: empty, the site's name or address, a
    /// file id, a generic file name.
    static func isUseless(_ raw: String, url: URL?) -> Bool {
        let title = strippingSite(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if title.isEmpty || title.contains("://") { return true }
        let lower = title.lowercased()
        if emptyWords.contains(lower) { return true }
        if let url {
            let host = (url.host() ?? "").lowercased()
            let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            if lower == host || lower == bare || lower == url.absoluteString.lowercased() { return true }
            if let site = bare.split(separator: ".").dropLast().last, lower == site { return true }  // "schoology"
        }
        if isFileName(title) { return cleanFileName(title) == nil }
        return isIDLike(title)
    }

    /// The title is a file name ("Unit_4 Notes.pdf"), which reads better tidied.
    static func isFileName(_ title: String) -> Bool {
        title.range(of: #"\.(pdf|docx?|pptx?|xlsx?|txt|rtf|odt|pages|key|numbers|csv|png|jpe?g|heic)$"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// An id, not a name: "5f3a9c0e21", "1234567", a UUID, "file_8237462".
    static func isIDLike(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.contains(" ") else { return false }
        let digits = t.filter(\.isNumber).count
        let letters = t.filter(\.isLetter).count
        if t.count >= 6, Double(digits) / Double(t.count) >= 0.4 { return true }
        if t.count >= 8, t.allSatisfy({ $0.isHexDigit || $0 == "-" || $0 == "_" }), digits > 0 { return true }
        return letters == 0
    }

    /// Whether a tab with this title should get a better name: a useless one, or a raw file name.
    static func needsName(_ title: String, url: URL?) -> Bool {
        isUseless(title, url: url) || isFileName(strippingSite(title))
    }

    // MARK: Tidying names

    /// A file name as a title: "Unit_4_Lab-Instructions (1).pdf" → "Unit 4 Lab-Instructions".
    /// nil for a generic or id-like name ("document.pdf", "8f3a9c21.pdf", "Scan 0042.pdf").
    static func cleanFileName(_ raw: String) -> String? {
        var name = (raw.removingPercentEncoding ?? raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
        if let dot = name.lastIndex(of: "."), name.distance(from: dot, to: name.endIndex) <= 6,
           name[name.index(after: dot)...].allSatisfy({ $0.isLetter || $0.isNumber }), dot != name.startIndex {
            name = String(name[..<dot])
        }
        name = name.replacingOccurrences(of: #"\s*\(\d+\)$"#, with: "", options: .regularExpression)  // "Notes (1)"
        name = name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "+", with: " ")
        if !name.contains(" ") { name = name.replacingOccurrences(of: "-", with: " ") }
        name = name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
        return usable(name)
    }

    /// A candidate name, trimmed, or nil if it says nothing (generic, an id, too long to be a title).
    static func usable(_ raw: String?) -> String? {
        guard var name = raw?.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        name = strippingSite(name)
        let lower = name.lowercased()
        if emptyWords.contains(lower) || isIDLike(name) || name.filter(\.isLetter).count < 3 { return nil }
        if lower.range(of: #"^(scan|img|image|document|file|download|attachment|untitled|screenshot)[ _-]?\d*$"#,
                       options: .regularExpression) != nil { return nil }
        if name.count > 90 { name = String(name.prefix(90)).trimmingCharacters(in: .whitespaces) + "…" }
        return name
    }

    /// Link text as a name: the file's name if it is one, else the text itself. "Download",
    /// "Open", "View" and the like say nothing.
    static func nameFromLinkText(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if isFileName(text) { return cleanFileName(text) }
        let lower = text.lowercased()
        if ["download", "open", "view", "preview", "click here", "here", "link", "attachment", "file", "pdf",
            "open in new tab", "open in new window", "view file", "download file", "more"].contains(lower) { return nil }
        return usable(text)
    }

    /// A PDF's Title metadata as a name. Word and other apps often leave their own label or the
    /// original file's name there ("Microsoft Word - unit4.docx").
    static func nameFromPDFTitle(_ raw: String?) -> String? {
        guard var title = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        title = title.replacingOccurrences(of: #"^(Microsoft (Word|PowerPoint|Excel)|Google (Docs|Slides)) - "#,
                                           with: "", options: .regularExpression)
        if isFileName(title) { return cleanFileName(title) }
        return usable(title)
    }

    /// The first line of a PDF's first page that reads like a heading: a few words, mostly
    /// letters, not a form line ("Name ____ Date ____ Period __") or a page number.
    static func firstHeading(in text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline).prefix(12) {
            let line = line.trimmingCharacters(in: .whitespaces)
            let lower = line.lowercased()
            let words = line.split(separator: " ").count
            guard words >= 2, words <= 12, line.count <= 90, !line.contains("__"), !line.contains("://"),
                  !lower.hasPrefix("name"), !lower.hasPrefix("date"), !lower.hasPrefix("period"),
                  !lower.contains("page ") else { continue }
            let letters = line.filter(\.isLetter).count
            guard Double(letters) / Double(line.count) >= 0.6 else { continue }
            return usable(line)
        }
        return nil
    }

    /// The model's reply as a title: its first line, without quotes, a "Title:" label, thinking,
    /// or trailing punctuation, at most 8 words.
    static func cleanModelReply(_ raw: String) -> String? {
        var text = raw.replacingOccurrences(of: #"(?s)<think>.*?</think>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "<think>", with: "")
        guard var line = text.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty }) else { return nil }
        line = line.replacingOccurrences(of: #"^(?i)(title|tab title|name)\s*:\s*"#, with: "", options: .regularExpression)
        line = line.replacingOccurrences(of: "**", with: "")
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’`*#").union(.whitespaces))
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: ".!,;:").union(.whitespaces))
        let words = line.split(separator: " ")
        if words.count > 8 { line = words.prefix(8).joined(separator: " ") }
        return usable(line)
    }

    /// The address a name belongs to: without the fragment (a PDF's "#page=3" is the same file).
    static func key(_ url: URL?) -> String? {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.fragment = nil
        return parts.url?.absoluteString
    }

    static func isSchoology(_ url: URL?) -> Bool {
        let host = url?.host()?.lowercased() ?? ""
        return host == "schoology.com" || host.hasSuffix(".schoology.com") || testSchoologyHosts.contains(host)
    }
    /// Self-test only: a local server's host stands in for Schoology.
    nonisolated(unsafe) static var testSchoologyHosts: Set<String> = []

    /// Schoology's assignment or material heading, read from the page that opened the link.
    static let openerHeadingScript = """
        const el = document.querySelector('#center-top h2.page-title, h2.page-title, .page-title, #main-inner h1, h1');
        return el ? el.textContent.replace(/\\s+/g, ' ').trim().slice(0, 200) : '';
        """

    // MARK: PDFs

    struct PDFFacts: Sendable {
        var title: String?
        var heading: String?
        var text: String
    }

    /// The PDF's Title metadata, first heading and the start of its text (up to `limit` characters).
    nonisolated static func facts(ofPDF data: Data, limit: Int = 1500) -> PDFFacts? {
        guard let document = PDFDocument(data: data) else { return nil }
        let title = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        var text = ""
        for index in 0..<min(document.pageCount, 3) where text.count < limit {
            text += (document.page(at: index)?.string ?? "") + "\n"
        }
        let first = document.page(at: 0)?.string ?? ""
        return PDFFacts(title: title, heading: firstHeading(in: first), text: String(text.prefix(limit)))
    }
}

// MARK: Naming tabs

extension Browser {
    /// A tab opened from `source`'s page: remember how, so its page can be named when it loads.
    func noteOpenedFromLink(_ tab: Tab, source: Tab?, url: URL?) {
        guard settings.tabAutoNaming, let source else { return }
        var context = TabNaming.Context(openerURL: source.url, openerTitle: source.displayTitle)
        if let url, let hovered = source.hoveredLink, TabNaming.key(URL(string: hovered)) == TabNaming.key(url) {
            context.linkText = source.hoveredLinkText
        }
        tab.naming = context
        // The assignment or material the attachment was on (Schoology only).
        if TabNaming.isSchoology(source.url), let webView = source.webView {
            Task { @MainActor [weak tab] in
                let heading = try? await webView.callAsyncJavaScript(TabNaming.openerHeadingScript, contentWorld: .defaultClient) as? String
                tab?.naming?.openerHeading = heading
            }
        }
    }

    /// A page finished loading in `tab`: name it if it was opened from a link and its title says
    /// nothing. Runs once per tab (on its first real page), never for a tab you renamed.
    func nameTabIfNeeded(_ tab: Tab, webView: WKWebView) {
        guard var context = tab.naming else { return }
        guard settings.tabAutoNaming, tab.customTitle == nil else { tab.naming = nil; return }
        guard let url = webView.url, url.scheme != "about" else { return }  // a popup's blank first page
        context.pagesSeen += 1
        // Gave up: it went through too many pages (a sign-in), or took too long.
        guard context.pagesSeen <= 3, Date.now.timeIntervalSince(context.openedAt) < 180 else { tab.naming = nil; return }
        tab.naming = context
        // A PDF's own title is often blank at first; wait for WebKit's viewer to settle.
        let title = webView.title ?? ""
        guard let key = TabNaming.key(url) else { return }
        if let cached = tabNameCache[key] {
            tab.naming = nil
            if let cached { applyAutoTitle(cached.title, source: cached.source, to: tab, key: key) }
            return
        }
        let isPDF = tab.isPDF || Browser.displaysPDF(webView, mime: tab.mainFrameMIME)
        guard isPDF || TabNaming.needsName(title, url: url) else {
            tab.naming = nil  // a title that already says what the page is
            return
        }
        tab.naming = nil  // once per tab from here on
        let filename = tab.mainFrameFilename
        let pdfData = tab.pdfDataForNaming
        tab.pdfDataForNaming = nil
        Task { @MainActor [weak self, weak tab, weak webView] in
            guard let self, let tab, let webView else { return }
            var facts: TabNaming.PDFFacts?
            if isPDF {
                let data: Data? = if let pdfData { pdfData } else { await self.pdfData(of: tab) }
                if let data { facts = await Task.detached { TabNaming.facts(ofPDF: data) }.value }
            }
            // A page can set its title just after it finishes loading: give it a moment.
            if (webView.title ?? "").isEmpty { try? await Task.sleep(for: .milliseconds(500)) }
            // The PDF viewer's title (WebKit shows the file's Title metadata when it has one).
            let pageTitle = webView.title ?? title
            if !isPDF, !TabNaming.needsName(pageTitle, url: url) {
                self.tabNameCache[key] = .some(nil)
                return
            }
            if isPDF, !TabNaming.needsName(pageTitle, url: url), facts?.title == nil || TabNaming.nameFromPDFTitle(facts?.title) == pageTitle {
                self.tabNameCache[key] = .some(nil)
                return
            }
            let rules: [(String?, TabNaming.Source)] = [
                (TabNaming.nameFromPDFTitle(facts?.title), .pdfTitle),
                (facts?.heading, .pdfHeading),
                (filename.flatMap(TabNaming.cleanFileName), .filename),
                (TabNaming.nameFromLinkText(context.linkText), .linkText),
                (TabNaming.usable(context.openerHeading).map(TabNaming.strippingSite), .openerName),
                (TabNaming.isSchoology(context.openerURL) ? TabNaming.usable(TabNaming.strippingSite(context.openerTitle)) : nil, .openerName),
                (TabNaming.isFileName(TabNaming.strippingSite(pageTitle)) ? TabNaming.cleanFileName(TabNaming.strippingSite(pageTitle)) : nil, .cleanedTitle),
                (TabNaming.cleanFileName(url.lastPathComponent).flatMap { TabNaming.isFileName(url.lastPathComponent) ? $0 : nil }, .filename),
            ]
            if let (name, source) = rules.first(where: { $0.0 != nil }), let name {
                self.tabNameCache[key] = (name, source)
                self.applyAutoTitle(name, source: source, to: tab, key: key)
                return
            }
            // Nothing in the rules: ask the local model about the page's text.
            guard self.settings.tabNamingUsesModel else { return }
            var text = facts?.text ?? ""
            if !isPDF {
                text = (try? await webView.callAsyncJavaScript(
                    "return (document.body ? document.body.innerText : '').slice(0, 1500)", contentWorld: .defaultClient) as? String) ?? ""
            }
            guard text.filter(\.isLetter).count >= 20 else { return }
            let name = await LocalModel.shared.title(forText: text, site: url.host() ?? "", url: key,
                                                     modelFile: self.settings.tabNamingModel, engine: self.settings.localModelEngine)
            self.tabNameCache[key] = name.map { ($0, .model) } ?? .some(nil)
            // Still on that page, and still not renamed by you meanwhile.
            guard let name, TabNaming.key(tab.url) == key, tab.customTitle == nil else { return }
            self.applyAutoTitle(name, source: .model, to: tab, key: key)
        }
    }

    private func applyAutoTitle(_ title: String, source: TabNaming.Source, to tab: Tab, key: String) {
        guard tab.customTitle == nil, title != tab.title else { return }
        navigationLog.log("auto-named a tab from \(source.rawValue, privacy: .public)")
        tab.autoTitle = title
        tab.autoTitleSource = source
        tab.autoTitleURL = key
        markDirty()
    }

    /// Right-click → Use Page Title: back to the page's own title (undoes a rename or an
    /// automatic name), and the tab isn't named again.
    func usePageTitle(_ tab: Tab) {
        tab.customTitle = nil
        tab.autoTitle = nil
        tab.autoTitleSource = nil
        tab.autoTitleURL = nil
        tab.naming = nil
        markDirty()
    }
}
