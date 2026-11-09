import AppKit
import Foundation
import Network
import PDFKit
import WebKit

// Which responses may become downloads (run from `runSelfTest`; alone with SAIL_DOWNLOAD_POLICY_TEST=1).
// The cause it reproduces: Reddit rate-limits page loads with a 429 whose body is empty
// application/octet-stream; WebKit "can't show" that, and Sail saved it as a 0-byte file named
// after the post. Also: a page saving files by itself, without a click or key press, and a frame's
// file. Real downloads after a click still work. Needs a test store (SAIL_STATE_DIR), whose
// downloads go to its own folder, never ~/Downloads.
extension Browser {
    func runDownloadPolicySelfTest(_ check: (Bool, String) -> Void) async {
        guard store.isTestStore else {
            print("[selftest] SKIP download policy (needs SAIL_STATE_DIR: it would download into ~/Downloads)")
            return
        }
        // The decision table.
        typealias D = TabDelegate.ResponseDecision
        let decide = { (main: Bool, status: Int, length: Int64, attachment: Bool, unshowable: Bool, acted: Bool) -> D in
            TabDelegate.responseDecision(isMainFrame: main, status: status, length: length, attachment: attachment,
                                         unshowable: unshowable, userActed: acted)
        }
        check(decide(true, 429, 0, false, true, true) == .showError && decide(true, 503, -1, false, true, true) == .showError
              && decide(true, 200, 0, false, true, true) == .cancel && decide(true, 200, -1, false, true, false) == .cancel
              && decide(true, 200, -1, false, true, true) == .download && decide(false, 200, 9, true, true, true) == .download
              && decide(false, 200, 9, true, true, false) == .cancel && decide(false, 200, 9, false, true, true) == .cancel
              && decide(false, 404, 9, true, true, true) == .cancel && decide(true, 404, 9, true, false, true) == .allow,
              "download policy: only a real file you asked for downloads; errors, empty bodies and frames' files don't")

        guard let server = try? DownloadPolicyServer(), let port = await server.start() else {
            check(false, "download policy: the local test server starts")
            return
        }
        defer { server.stop() }
        let base = "http://127.0.0.1:\(port)"
        let folder = downloads.folder
        func files() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }
        let filesBefore = files()
        let itemsBefore = downloads.items.count
        func newFiles() -> [String] { files().filter { !filesBefore.contains($0) } }
        func settle(_ seconds: Double = 1.5) async { try? await Task.sleep(for: .seconds(seconds)) }

        let tab = open(URL(string: "\(base)/page")!)
        var visits = 0
        /// A fresh copy of the page (each with its own address, so the wait is for this one).
        func openPage() async {
            visits += 1
            let url = URL(string: "\(base)/page?visit=\(visits)")!
            tab.load(url)
            for _ in 0..<25 {
                try? await Task.sleep(for: .milliseconds(200))
                let current = try? await tab.webView?.callAsyncJavaScript(
                    "return document.readyState == 'complete' ? location.search : ''", contentWorld: .page) as? String
                if current == "?visit=\(visits)" { break }
            }
            try? await Task.sleep(for: .milliseconds(300))
            (tab.webView as? SailWebView)?.lastUserInput = nil  // nothing clicked or typed in it yet
        }
        /// Runs a script without waiting for its result (one that navigates may never report back).
        func run(_ js: String) async {
            tab.webView?.evaluateJavaScript(js + "; 0", completionHandler: nil)
            try? await Task.sleep(for: .milliseconds(200))
        }
        /// A click in the page (the whole page is one button), which runs `action`. Returns whether
        /// Sail noted the click, and whether the page itself got it: it doesn't while the test window
        /// isn't the active one (WebKit takes it as the click that activates the window), and then the
        /// test runs the action itself, after the click Sail noted.
        func click(_ action: String) async -> (noted: Bool, pageGotIt: Bool) {
            await run("window.clicks = 0; window.action = () => { \(action) }")
            guard let webView = tab.webView as? SailWebView, let window = webView.window else { return (false, false) }
            window.makeFirstResponder(webView)
            webView.lastUserInput = nil
            let point = webView.convert(NSPoint(x: webView.bounds.midX, y: webView.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1) else { return (false, false) }
                if type == .leftMouseDown { webView.mouseDown(with: event) } else { webView.mouseUp(with: event) }
            }
            let noted = webView.lastUserInput != nil
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(100))
                if (try? await webView.callAsyncJavaScript("return window.clicks || 0", contentWorld: .page) as? Int) ?? 0 > 0 {
                    return (noted, true)
                }
            }
            await run("window.action()")
            return (noted, false)
        }

        // 1. The Reddit case: a page you opened answers 429 with nothing in it. No file; an error page.
        await openPage()
        tab.load(URL(string: "\(base)/rate-limited")!)
        for _ in 0..<20 where tab.loadError == nil { try? await Task.sleep(for: .milliseconds(200)) }
        await settle(0.5)
        let limited = tab.loadError?.title ?? "none"
        check(limited.contains("busy") && newFiles().isEmpty && downloads.items.count == itemsBefore,
              "download policy: a 429 with an empty octet-stream body (Reddit's rate limit) shows an error page, not a 0-byte download (got \"\(limited)\", \(newFiles()))")
        tab.loadError = nil

        // 2. An empty file isn't saved either.
        tab.load(URL(string: "\(base)/empty.bin")!)
        await settle()
        check(newFiles().isEmpty && downloads.items.count == itemsBefore,
              "download policy: an empty octet-stream page isn't downloaded (got \(newFiles()))")

        // 3. A page that saves files by itself, with no click or key press: nothing downloads.
        // (The test window comes to the front: if you click or type in it meanwhile, that's a real
        // click, and the check is skipped.)
        await openPage()
        var stray = false
        func unattended(_ js: String) async {
            (tab.webView as? SailWebView)?.lastUserInput = nil
            await run(js)
            await settle()
            if (tab.webView as? SailWebView)?.lastUserInput != nil { stray = true }
        }
        await unattended("""
            for (const src of ['/attach', '/frame-file']) {
              const f = document.createElement('iframe'); f.src = src; document.body.append(f) }
            """)
        await unattended("const a = document.createElement('a'); a.href = '/file.bin'; a.download = 'auto.bin'; document.body.append(a); a.click()")
        await unattended("location.href = '/file.bin'")
        if stray {
            print("[selftest] SKIP download policy: a page you haven't clicked in can't start downloads (someone clicked or typed in the test window)")
            for name in newFiles() { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        } else {
            check(newFiles().isEmpty && downloads.items.count == itemsBefore,
                  "download policy: a page you haven't clicked in can't start downloads (frame attachment, frame file, <a download>, a file page: got \(newFiles()))")
        }

        // 4. After your click: a hidden frame's attachment (Drive), and a file page, download.
        await openPage()
        let clicked = await click("const f = document.createElement('iframe'); f.style.display = 'none'; f.src = '/attach'; document.body.append(f)")
        for _ in 0..<25 where !newFiles().contains("Notes.zip") { try? await Task.sleep(for: .milliseconds(200)) }
        let afterFrame = newFiles()
        let clickedAgain = await click("location.href = '/file.bin'")
        for _ in 0..<25 where !newFiles().contains("file.bin") { try? await Task.sleep(for: .milliseconds(200)) }
        let afterPage = newFiles()
        let notes = try? Data(contentsOf: folder.appendingPathComponent("Notes.zip"))
        check(clicked.noted && clickedAgain.noted && afterFrame == ["Notes.zip"] && afterPage == ["Notes.zip", "file.bin"]
              && notes?.count == DownloadPolicyServer.fileBody.utf8.count,
              "download policy: after a click, a frame's attachment and a file page download (click noted \(clicked.noted)/\(clickedAgain.noted), page got it \(clicked.pageGotIt)/\(clickedAgain.pageGotIt), got \(afterFrame) → \(afterPage))")

        // 5. Schoology's assignment PDFs open in the tab, not as a new copy in Downloads on every
        // click: one typed as a PDF but sent as an attachment, and one behind a redirect to a signed
        // URL that sends it as octet-stream. <a download> on the same file still downloads.
        func shownPDF() async -> String {
            for _ in 0..<25 {
                try? await Task.sleep(for: .milliseconds(200))
                if tab.webView?.isLoading == false,
                   let type = try? await tab.webView?.callAsyncJavaScript("return document.contentType", contentWorld: .page) as? String,
                   type == "application/pdf" { return "\(tab.webView?.url?.path() ?? "-") \(type)" }
            }
            return "\(tab.webView?.url?.path() ?? "-") not a pdf"
        }
        let beforePDFs = newFiles()
        await openPage()
        _ = await click("location.href = '/files-cdn/assignment'")
        let attachmentPDF = await shownPDF()
        await openPage()
        _ = await click("location.href = '/attachment/worksheet'")
        let redirectedPDF = await shownPDF()
        check(attachmentPDF == "/files-cdn/assignment application/pdf" && redirectedPDF == "/signed/worksheet application/pdf"
              && newFiles() == beforePDFs,
              "download policy: a clicked PDF opens in the tab, as an attachment or as octet-stream behind a redirect (got \(attachmentPDF); \(redirectedPDF); new files \(newFiles().filter { !beforePDFs.contains($0) }))")
        await openPage()
        _ = await click("const a = document.createElement('a'); a.href = '/files-cdn/assignment'; a.download = ''; document.body.append(a); a.click()")
        for _ in 0..<25 where !newFiles().contains("Assignment.pdf") { try? await Task.sleep(for: .milliseconds(200)) }
        await openPage()
        _ = await click("location.href = '/signed/not-really.pdf'")
        for _ in 0..<25 where !newFiles().contains("not-really.pdf") { try? await Task.sleep(for: .milliseconds(200)) }
        let saved = try? Data(contentsOf: folder.appendingPathComponent("Assignment.pdf"))
        check(saved == DownloadPolicyServer.pdfBody && newFiles().contains("not-really.pdf")
              && !TabDelegate.opensAsPDF(mime: "application/pdf", disposition: "attachment; filename=\"x.pdf\"",
                                         url: URL(string: "https://docs.google.com/document/d/x/export?format=pdf")!, status: 200, length: 9),
              "download policy: <a download> on a PDF still downloads; a .pdf that isn't one downloads; Google's Download → PDF stays a download (got \(newFiles()))")

        close(tab, discard: true)
        downloads.isShowingList = false
        for name in newFiles() { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }
}

/// The test's pages and files. Runs on the main queue.
final class DownloadPolicyServer: @unchecked Sendable {
    static let fileBody = String(repeating: "0123456789", count: 400)
    private let listener: NWListener
    private var ready = false

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
    }

    func start() async -> UInt16? {
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                connection.send(content: Self.respond(to: path), isComplete: true,
                                completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        return await withCheckedContinuation { (done: CheckedContinuation<UInt16?, Never>) in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.ready else { return }
                switch state {
                case .ready: self.ready = true; done.resume(returning: self.listener.port?.rawValue)
                case .failed, .cancelled: self.ready = true; done.resume(returning: nil)
                default: break
                }
            }
            listener.start(queue: .main)
        }
    }

    func stop() { listener.cancel() }

    /// A one-page PDF (what Schoology's assignment files are).
    static let pdfBody: Data = {
        let document = PDFDocument()
        let image = NSImage(size: NSSize(width: 300, height: 200), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        if let page = PDFPage(image: image) { document.insert(page, at: 0) }
        return document.dataRepresentation() ?? Data()
    }()

    private static func respond(to path: String) -> Data {
        func reply(_ status: String, _ headers: String, _ body: Data = Data()) -> Data {
            Data("HTTP/1.1 \(status)\r\n\(headers)Content-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
        }
        func reply(_ status: String, _ headers: String, _ body: String) -> Data { reply(status, headers, Data(body.utf8)) }
        switch path.split(separator: "?").first.map(String.init) ?? path {
        case "/page":
            return reply("200 OK", "Content-Type: text/html; charset=utf-8\r\n", """
                <!doctype html><title>policy page</title><style>body { margin: 0 }</style>
                <button style="position: fixed; inset: 0; width: 100%; height: 100%"
                  onclick="window.clicks = (window.clicks || 0) + 1; window.action && window.action()">click</button>
                """)
        case "/rate-limited":  // what reddit.com answered: an empty octet-stream
            return reply("429 Too Many Requests", "Content-Type: application/octet-stream\r\n")
        case "/empty.bin":
            return reply("200 OK", "Content-Type: application/octet-stream\r\n")
        case "/attach":
            return reply("200 OK", "Content-Type: application/zip\r\nContent-Disposition: attachment; filename=\"Notes.zip\"\r\n", fileBody)
        case "/frame-file", "/file.bin":
            return reply("200 OK", "Content-Type: application/octet-stream\r\n", fileBody)
        case "/files-cdn/assignment":  // Schoology's files-cdn: a PDF, as an attachment
            return reply("200 OK", "Content-Type: application/pdf\r\nContent-Disposition: attachment; filename=\"Assignment.pdf\"\r\n", pdfBody)
        case "/attachment/worksheet":  // a file link that redirects to a signed storage URL…
            return reply("302 Found", "Location: /signed/worksheet?Signature=abc&Expires=1\r\n")
        case "/signed/worksheet":  // …which sends the PDF as untyped bytes
            return reply("200 OK", "Content-Type: binary/octet-stream\r\nContent-Disposition: attachment; filename=\"Worksheet.pdf\"\r\n", pdfBody)
        case "/signed/not-really.pdf":  // named .pdf, but isn't one
            return reply("200 OK", "Content-Type: application/octet-stream\r\n", fileBody)
        default:
            return reply("404 Not Found", "")
        }
    }
}
