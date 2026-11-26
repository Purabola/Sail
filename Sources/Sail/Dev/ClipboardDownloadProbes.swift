import AppKit
import Foundation
import Network
import WebKit

// Download to the clipboard (PLAN.md 64), alone with SAIL_CLIPBOARD_DOWNLOAD_TEST=1. A local server,
// temporary folders and a private pasteboard: nothing reaches ~/Downloads or your clipboard.
// Needs a test store (SAIL_STATE_DIR), whose own downloads go to its own folder.
extension Browser {
    func runClipboardDownloadSelfTest(_ check: (Bool, String) -> Void) async {
        guard store.isTestStore else {
            print("[selftest] SKIP download to clipboard (needs SAIL_STATE_DIR: it would download into ~/Downloads)")
            return
        }
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("sail-clipboard-test-\(UUID().uuidString)")
        let downloadsDir = root.appendingPathComponent("Downloads"), clipDir = root.appendingPathComponent("Clipboard")
        let sortedDir = root.appendingPathComponent("Sorted")
        for dir in [downloadsDir, clipDir, sortedDir] { try? manager.createDirectory(at: dir, withIntermediateDirectories: true) }
        let pasteboard = NSPasteboard.withUniqueName()
        let realFolderBefore = Set((try? manager.contentsOfDirectory(atPath: downloads.folder.path)) ?? [])
        defer {
            try? manager.removeItem(at: root)
            pasteboard.releaseGlobally()
            downloads.pasteboard = .general
            downloads.isShowingList = false
            for name in Set((try? manager.contentsOfDirectory(atPath: downloads.folder.path)) ?? []).subtracting(realFolderBefore) {
                try? manager.removeItem(at: downloads.folder.appendingPathComponent(name))
            }
        }
        guard let server = try? ClipboardTestServer(), let port = await server.start(),
              let half = try? HalfServer(body: Data((0..<200_000).map { UInt8($0 % 251) }), filename: "big.bin"),
              let halfPort = await half.start() else {
            check(false, "download to clipboard: the local test servers start")
            return
        }
        defer { server.stop(); half.stop() }
        let base = "http://127.0.0.1:\(port)"

        let local = Downloads(folder: downloadsDir, clipboardFolder: clipDir)
        local.pasteboard = pasteboard
        var copied: [(String, Bool)] = []
        local.onCopied = { copied.append(($0, $1)) }

        let tab = open(URL(string: "about:blank")!)
        try? await Task.sleep(for: .seconds(1))
        func files(_ dir: URL) -> [String] {
            ((try? manager.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }
        /// Every file in the clipboard folder's subfolders.
        func clipFiles() -> [String] { files(clipDir).flatMap { files(clipDir.appendingPathComponent($0)) }.sorted() }
        func pasted() -> URL? {
            pasteboard.pasteboardItems?.first?.string(forType: .fileURL).flatMap(URL.init(string:))
        }
        func types() -> [NSPasteboard.PasteboardType] { pasteboard.pasteboardItems?.first?.types ?? [] }
        func start(_ url: String, toClipboard: Bool, in downloads: Downloads) async -> Downloads.Item? {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                tab.webView?.startDownload(using: URLRequest(url: URL(string: url)!)) { download in
                    downloads.track(download, toClipboard: toClipboard)
                    done.resume()
                }
            }
            return downloads.items.first
        }
        func finish(_ item: Downloads.Item?) async {
            for _ in 0..<60 where item?.state == .running { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(200))
        }

        // 1. A PDF: a file on the clipboard, plus the PDF itself; nothing in Downloads; no list pop-up.
        let pdf = await start("\(base)/report.pdf", toClipboard: true, in: local)
        await finish(pdf)
        let pdfFile = pasted()
        check(files(downloadsDir).isEmpty && pdf?.state == .finished && pdf?.toClipboard == true && !local.isShowingList
              && pdfFile?.lastPathComponent == "report.pdf" && pdfFile?.path.hasPrefix(clipDir.path) == true
              && pasteboard.data(forType: .pdf) == ClipboardTestServer.pdfBody && !types().contains(.string)
              && copied.last?.0 == "report.pdf" && copied.last?.1 == true,
              "download to clipboard: a PDF goes on the clipboard as a file and as the PDF, never to Downloads (got \(pdfFile?.path ?? "-"), types \(types().map(\.rawValue)), downloads \(files(downloadsDir)))")

        // 2. An image: the file plus the picture. 3. Any other file: only the file (named by Content-Disposition).
        let png = await start("\(base)/photo.png", toClipboard: true, in: local)
        await finish(png)
        let pngOK = pasted()?.lastPathComponent == "photo.png" && pasteboard.data(forType: .png) == ClipboardTestServer.pngBody
        let zip = await start("\(base)/notes", toClipboard: true, in: local)
        await finish(zip)
        check(pngOK && pasted()?.lastPathComponent == "Notes.zip" && types() == [.fileURL] && files(downloadsDir).isEmpty,
              "download to clipboard: an image goes as file + picture; a zip only as a file, named from Content-Disposition (got png \(pngOK), \(pasted()?.lastPathComponent ?? "-") \(types().map(\.rawValue)))")

        // 4. A 404 and an empty file: nothing copied, the clipboard as it was, nothing left behind.
        let clipBefore = clipFiles(), changeBefore = pasteboard.changeCount
        let missing = await start("\(base)/missing", toClipboard: true, in: local)
        await finish(missing)
        let empty = await start("\(base)/empty", toClipboard: true, in: local)
        await finish(empty)
        check(missing?.state == .failed && empty?.state == .failed && pasteboard.changeCount == changeBefore
              && clipFiles() == clipBefore && copied.last?.1 == false,
              "download to clipboard: an error or an empty file copies nothing (got \(missing?.state.rawValue ?? "-")/\(empty?.state.rawValue ?? "-"), clipboard changed \(pasteboard.changeCount != changeBefore), files \(clipFiles()))")

        // 5. Cancelled half-way: no file anywhere, the clipboard as it was.
        half.reset()
        let cancelled = await start("http://127.0.0.1:\(halfPort)/big.bin", toClipboard: true, in: local)
        for _ in 0..<50 where !half.halfSent { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(300))
        let midway = clipFiles()
        if let cancelled { local.cancel(cancelled) }
        try? await Task.sleep(for: .seconds(1))
        check(midway.contains("big.bin") && clipFiles() == clipBefore && pasteboard.changeCount == changeBefore
              && cancelled?.state == .failed && files(downloadsDir).isEmpty,
              "download to clipboard: cancelled half-way, its file is deleted and the clipboard is untouched (got \(midway) → \(clipFiles()))")

        // 6. The list's button on a running download: its partial file leaves Downloads when complete.
        half.reset()
        let running = await start("http://127.0.0.1:\(halfPort)/big.bin", toClipboard: false, in: local)
        for _ in 0..<50 where !half.halfSent || files(downloadsDir) != ["big.bin.crdownload"] {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let partialSeen = files(downloadsDir)
        if let running { local.moveToClipboard(running) }
        half.finish()
        await finish(running)
        let whole = pasted().flatMap { try? Data(contentsOf: $0) }?.count == 200_000
        check(partialSeen == ["big.bin.crdownload"] && files(downloadsDir).isEmpty && pasted()?.lastPathComponent == "big.bin"
              && pasted()?.path.hasPrefix(clipDir.path) == true && whole && running?.toClipboard == true,
              "download to clipboard: switched while running, it ends on the clipboard, not in Downloads (got \(partialSeen) → \(files(downloadsDir)), \(pasted()?.lastPathComponent ?? "-"), whole \(whole))")

        // 7. The button on a finished download the sorter has since filed (moved and renamed): found by
        // its bookmark, also after a relaunch (a saved record), taken out of there onto the clipboard.
        let finished = await start("\(base)/notes", toClipboard: false, in: local)
        await finish(finished)
        let filed = sortedDir.appendingPathComponent("Filed Notes.zip")
        let wasSaved = files(downloadsDir) == ["Notes.zip"]
        try? manager.moveItem(at: downloadsDir.appendingPathComponent("Notes.zip"), to: filed)
        let relaunched = finished.flatMap { try? JSONDecoder().decode(Downloads.Record.self, from: JSONEncoder().encode($0.record)) }
            .map(Downloads.Item.init)
        let found = relaunched.flatMap(local.currentFile(of:))
        let foundRight = found?.resolvingSymlinksInPath().path == filed.resolvingSymlinksInPath().path  // while it's there
        if let finished { local.moveToClipboard(finished) }
        check(wasSaved && foundRight && files(sortedDir).isEmpty
              && pasted()?.lastPathComponent == "Filed Notes.zip" && pasted()?.path.hasPrefix(clipDir.path) == true
              && finished?.toClipboard == true && copied.last?.1 == true,
              "download to clipboard: a finished file is taken from where it was filed since, also after a relaunch (saved \(wasSaved), found \(found?.path ?? "-"), left \(files(sortedDir)), pasted \(pasted()?.path ?? "-"), copied \(copied.last.map { "\($0)" } ?? "-"))")
        let gone = await start("\(base)/notes", toClipboard: false, in: local)
        await finish(gone)
        // Deleted, and another file has taken its name since: not that one.
        let reused = downloadsDir.appendingPathComponent("Notes.zip")
        try? manager.removeItem(at: reused)
        try? Data("someone else's file".utf8).write(to: reused)
        let changeGone = pasteboard.changeCount
        if let gone { local.moveToClipboard(gone) }
        check(pasteboard.changeCount == changeGone && copied.last?.1 == false && gone?.toClipboard == false
              && (try? Data(contentsOf: reused)) == Data("someone else's file".utf8),
              "download to clipboard: a deleted file can't be copied, nor a new file that took its name; the clipboard stays as it was")
        try? manager.removeItem(at: reused)

        // One that can't be moved (locked): it stays where it is and stays a good download.
        let locked = await start("\(base)/notes", toClipboard: false, in: local)
        await finish(locked)
        let lockedFile = downloadsDir.appendingPathComponent("Notes.zip")
        try? manager.setAttributes([.immutable: true], ofItemAtPath: lockedFile.path)
        let changeLocked = pasteboard.changeCount
        if let locked { local.moveToClipboard(locked) }
        let stayed = manager.fileExists(atPath: lockedFile.path)
        try? manager.setAttributes([.immutable: false], ofItemAtPath: lockedFile.path)
        check(stayed && locked?.state == .finished && locked?.toClipboard == false && pasteboard.changeCount == changeLocked
              && copied.last?.1 == false,
              "download to clipboard: a file that can't be moved is left where it is, still a finished download (got there \(stayed), \(locked?.state.rawValue ?? "-"))")
        try? manager.removeItem(at: lockedFile)

        // 8. Which clicks mean "to the clipboard": a plain ⌥-click on a web, blob: or data: link.
        let web = URL(string: "https://example.com/a.pdf")
        let wants = { (flags: NSEvent.ModifierFlags, type: WKNavigationType, button: Int, url: URL?) in
            TabDelegate.wantsClipboardDownload(flags: flags, type: type, button: button, url: url)
        }
        check(wants(.option, .linkActivated, 0, web) && wants([.option, .capsLock], .linkActivated, 0, URL(string: "blob:https://x/1"))
              && !wants([.option, .command], .linkActivated, 0, web) && !wants([.option, .shift], .linkActivated, 0, web)
              && !wants(.shift, .linkActivated, 0, web) && !wants(.command, .linkActivated, 0, web) && !wants([], .linkActivated, 0, web)
              && !wants(.option, .linkActivated, 4, web) && !wants(.option, .formSubmitted, 0, web)
              && !wants(.option, .linkActivated, 0, URL(string: "mailto:a@b.c")),
              "download to clipboard: only a plain ⌥-click on a link counts (not ⌥⌘, ⌥⇧, ⇧, ⌘, middle click, forms or mailto:)")

        // 9. A ⌥-click in a page: the link loads as usual, and its response goes to the clipboard if
        // it's a file (a PDF skips the in-tab viewer); a web page just opens. An <a download> link is
        // a download at once. Only after a click of yours. (WebKit gives a script's fake click no
        // modifier keys, and a real click doesn't reach a page in a window that isn't in front, so
        // the navigation and its response are handed over as WebKit would. A real ⌥-click is a
        // SHAKEDOWN check.)
        downloads.pasteboard = pasteboard
        let realBefore = Set(files(downloads.folder))
        guard let webView = tab.webView else { check(false, "download to clipboard: the test tab has a page"); return }
        let delegate = tab.delegateForTesting
        func policy(_ action: WKNavigationAction, userActed: Bool) async -> WKNavigationActionPolicy {
            (webView as? SailWebView)?.lastUserInput = userActed ? .now : nil
            return await withCheckedContinuation { (done: CheckedContinuation<WKNavigationActionPolicy, Never>) in
                delegate.webView(webView, decidePolicyFor: action) { done.resume(returning: $0) }
            }
        }
        func policy(_ response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            await withCheckedContinuation { (done: CheckedContinuation<WKNavigationResponsePolicy, Never>) in
                delegate.webView(webView, decidePolicyFor: response) { done.resume(returning: $0) }
            }
        }
        /// The download WebKit then makes, handed to the delegate as it would be.
        func downloadAs(_ url: String, action: WKNavigationAction? = nil, response: WKNavigationResponse? = nil) async -> Downloads.Item? {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                webView.startDownload(using: URLRequest(url: URL(string: url)!)) { download in
                    if let action { delegate.webView(webView, navigationAction: action, didBecome: download) }
                    if let response { delegate.webView(webView, navigationResponse: response, didBecome: download) }
                    done.resume()
                }
            }
            let item = downloads.items.first
            await finish(item)
            return item
        }
        let pdfURL = "\(base)/report.pdf"
        let pdfLink = TestNavigationAction(url: pdfURL, flags: .option)
        let pdfResponse = TestNavigationResponse(url: pdfURL, mime: "application/pdf")
        let tabsBefore = allTabs.count
        let pdfAction = await policy(pdfLink, userActed: true)
        let pdfAnswer = await policy(pdfResponse)
        let clicked = pdfAnswer == .download ? await downloadAs(pdfURL, response: pdfResponse) : nil
        let clickedFile = pasted()?.lastPathComponent
        let named = TestNavigationAction(url: "\(base)/notes", flags: .option, download: true)
        let namedAction = await policy(named, userActed: true)
        let namedItem = namedAction == .download ? await downloadAs("\(base)/notes", action: named) : nil
        check(pdfAction == .allow && pdfAnswer == .download && clicked?.toClipboard == true && clicked?.state == .finished
              && clickedFile == "report.pdf" && namedAction == .download && namedItem?.toClipboard == true
              && pasted()?.lastPathComponent == "Notes.zip" && allTabs.count == tabsBefore
              && Set(files(downloads.folder)) == realBefore && !downloads.isShowingList,
              "download to clipboard: a ⌥-click on a PDF link copies it (no viewer), and on an <a download> link; nothing in Downloads (got \(pdfAction.rawValue)/\(pdfAnswer.rawValue), \(clickedFile ?? "-"), download link \(namedAction.rawValue), files \(Set(files(downloads.folder)).subtracting(realBefore)))")

        // A ⌥-click on a link to a web page (or an error) just opens it: nothing copied. An
        // attachment typed as HTML is a file, so it's copied.
        let changePage = pasteboard.changeCount
        _ = await policy(TestNavigationAction(url: "\(base)/page", flags: .option), userActed: true)
        let pageAnswer = await policy(TestNavigationResponse(url: "\(base)/page", mime: "text/html"))
        _ = await policy(TestNavigationAction(url: "\(base)/missing", flags: .option), userActed: true)
        let errorAnswer = await policy(TestNavigationResponse(url: "\(base)/missing", mime: "application/pdf", status: 404))
        _ = await policy(TestNavigationAction(url: "\(base)/export", flags: .option), userActed: true)
        let attachmentAnswer = await policy(TestNavigationResponse(url: "\(base)/export", mime: "text/html",
                                                                   disposition: "attachment; filename=\"export.html\""))
        _ = await policy(TestNavigationResponse(url: "\(base)/export", mime: "text/html"))  // the request was used up
        check(pageAnswer == .allow && errorAnswer != .download && attachmentAnswer == .download
              && pasteboard.changeCount == changePage && delegate.clipboardLinkResponseAt == nil,
              "download to clipboard: a ⌥-click on a web page link just opens the page (and an error isn't copied); an attachment is (got page \(pageAnswer.rawValue), error \(errorAnswer.rawValue), attachment \(attachmentAnswer.rawValue))")
        _ = await downloadAs("\(base)/notes", response: TestNavigationResponse(url: "\(base)/notes", mime: "application/zip"))  // its download

        // A target=_blank link: the ⌥-click's request moves to the new tab, where its response arrives.
        _ = await policy(TestNavigationAction(url: pdfURL, flags: .option), userActed: true)
        let popup = delegate.webView(webView, createWebViewWith: webView.configuration.copy() as! WKWebViewConfiguration,
                                     for: TestNavigationAction(url: pdfURL, flags: .option), windowFeatures: WKWindowFeatures())
        let moved = (popup?.navigationDelegate as? TabDelegate)?.clipboardLinkResponseAt != nil && delegate.clipboardLinkResponseAt == nil
        if let popupTab = allTabs.first(where: { $0.webView === popup }) { close(popupTab, discard: true) }
        check(moved, "download to clipboard: a ⌥-click on a target=_blank link hands its request to the new tab")

        let faked = await policy(pdfLink, userActed: false)
        let fakedAnswer = await policy(pdfResponse)
        let plain = await policy(TestNavigationAction(url: pdfURL, flags: []), userActed: true)
        let plainAnswer = await policy(pdfResponse)
        check(faked != .download && fakedAnswer != .download && plain != .download && plainAnswer != .download
              && delegate.clipboardLinkResponseAt == nil && delegate.clipboardLinkDownloadAt == nil,
              "download to clipboard: without a click of yours a ⌥-click does nothing special (a page can't fill the clipboard), nor does a plain click (got \(faked.rawValue)/\(fakedAnswer.rawValue), \(plain.rawValue)/\(plainAnswer.rawValue))")

        // 10. The right-click item's route for blob:/data: links: WebKit's own download, sent to the
        // clipboard because it was asked for; the next one isn't.
        func viaContextMenu() async -> Downloads.Item? {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                webView.startDownload(using: URLRequest(url: URL(string: "\(base)/notes")!)) { download in
                    delegate.webView(webView, contextMenuDidCreateDownload: download)
                    done.resume()
                }
            }
            let item = downloads.items.first
            await finish(item)
            return item
        }
        tab.sendNextDownloadToClipboard()
        let asked = await viaContextMenu()
        let askedFile = pasted()?.lastPathComponent
        let next = await viaContextMenu()
        check(asked?.toClipboard == true && askedFile == "Notes.zip" && next?.toClipboard == false,
              "download to clipboard: a context-menu download asked for goes to the clipboard, and only that one (got \(asked?.toClipboard ?? false)/\(next?.toClipboard ?? true))")

        // 11. Old clipboard downloads are cleared out; today's stay.
        let old = clipDir.appendingPathComponent("old"), fresh = clipDir.appendingPathComponent("fresh")
        for dir in [old, fresh] { try? manager.createDirectory(at: dir, withIntermediateDirectories: true) }
        try? manager.setAttributes([.creationDate: Date().addingTimeInterval(-2 * 86_400)], ofItemAtPath: old.path)
        local.sweepClipboardFolder()
        check(!manager.fileExists(atPath: old.path) && manager.fileExists(atPath: fresh.path),
              "download to clipboard: folders older than a day are deleted, newer ones kept")

        close(tab, discard: true)
    }
}

/// A link click as WebKit reports it (a script's fake click carries no modifier keys).
final class TestNavigationAction: WKNavigationAction {
    private let testRequest: URLRequest
    private let flags: NSEvent.ModifierFlags
    private let download: Bool
    init(url: String, flags: NSEvent.ModifierFlags, download: Bool = false) {
        testRequest = URLRequest(url: URL(string: url)!)
        self.flags = flags
        self.download = download
        super.init()
    }
    override var request: URLRequest { testRequest }
    override var navigationType: WKNavigationType { .linkActivated }
    override var modifierFlags: NSEvent.ModifierFlags { flags }
    override var buttonNumber: Int { 0 }
    override var targetFrame: WKFrameInfo? { nil }  // as for a target=_blank link
    override var shouldPerformDownload: Bool { download }
}

/// A main-frame response as WebKit reports it. Never freed: WebKit's own dealloc expects the
/// internal object a real one has, and crashes without it.
final class TestNavigationResponse: WKNavigationResponse {
    @MainActor private static var kept: [TestNavigationResponse] = []
    private let testResponse: URLResponse
    init(url: String, mime: String, status: Int = 200, disposition: String? = nil) {
        var headers = ["Content-Type": mime, "Content-Length": "4000"]
        if let disposition { headers["Content-Disposition"] = disposition }
        testResponse = HTTPURLResponse(url: URL(string: url)!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        super.init()
        MainActor.assumeIsolated { Self.kept.append(self) }
    }
    override var response: URLResponse { testResponse }
    override var isForMainFrame: Bool { true }
    override var canShowMIMEType: Bool { true }
}

/// The test's page and files. Runs on the main queue.
final class ClipboardTestServer: @unchecked Sendable {
    static let pdfBody = DownloadPolicyServer.pdfBody
    static let pngBody: Data = {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        return rep?.representation(using: .png, properties: [:]) ?? Data()
    }()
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

    private static func respond(to path: String) -> Data {
        func reply(_ status: String, _ headers: String, _ body: Data = Data()) -> Data {
            Data("HTTP/1.1 \(status)\r\n\(headers)Content-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
        }
        switch path.split(separator: "?").first.map(String.init) ?? path {
        case "/page":
            return reply("200 OK", "Content-Type: text/html; charset=utf-8\r\n", Data("""
                <!doctype html><title>clipboard page</title>
                <a id="pdf" href="/report.pdf">report</a>
                <a id="blank" href="/report.pdf?blank" target="_blank">report in a new tab</a>
                <a id="zip" href="/notes">notes</a>
                """.utf8))
        case "/report.pdf":  // a PDF that would open in the tab
            return reply("200 OK", "Content-Type: application/pdf\r\n", pdfBody)
        case "/photo.png":
            return reply("200 OK", "Content-Type: image/png\r\n", pngBody)
        case "/notes":
            return reply("200 OK", "Content-Type: application/zip\r\nContent-Disposition: attachment; filename=\"Notes.zip\"\r\n",
                         Data(String(repeating: "0123456789", count: 400).utf8))
        case "/empty":
            return reply("200 OK", "Content-Type: application/octet-stream\r\n")
        default:
            return reply("404 Not Found", "Content-Type: text/html\r\n", Data("<h1>missing</h1>".utf8))
        }
    }
}
