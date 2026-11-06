import AppKit
import Foundation
import CoreTransferable
import UniformTypeIdentifiers

// Local files' self-test checks (run from `runSelfTest`, or alone with SAIL_FILES_TEST=1): the
// address bar's paths, opening files as tabs (sidebar drops, Finder's open event), refusing kinds
// Sail can't show without downloading them. Everything is in a temporary folder.
// SAIL_FILES_ICLOUD=<file>: also open this file, which iCloud has moved off the Mac (it gets downloaded).
extension Browser {
    func runFileSelfTest(_ check: (Bool, String) -> Void) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sail file test \(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdf = folder.appendingPathComponent("Alex Doe - Notes (v2).pdf")
        let png = folder.appendingPathComponent("pic.png")
        let html = folder.appendingPathComponent("page one.html")
        let text = folder.appendingPathComponent("notes.txt")
        let json = folder.appendingPathComponent("data.json")
        let wav = folder.appendingPathComponent("tone.wav")
        let docx = folder.appendingPathComponent("Report.docx")
        Self.writeSamplePDF(to: pdf)
        try? Self.samplePNG().write(to: png)
        try? Data("<title>Sail file test</title><p>hello</p>".utf8).write(to: html)
        try? Data("plain notes".utf8).write(to: text)
        try? Data(#"{"a": 1}"#.utf8).write(to: json)
        try? Self.sampleWAV().write(to: wav)
        try? Data("PK\u{3}\u{4} not really a document".utf8).write(to: docx)

        // The address bar: spaces, quotes, Terminal's escapes, file:// URLs; a missing path searches.
        let escaped = pdf.path.replacingOccurrences(of: " ", with: "\\ ").replacingOccurrences(of: "(", with: "\\(")
            .replacingOccurrences(of: ")", with: "\\)")
        let typed = [pdf.path, "'\(pdf.path)'", "\"\(pdf.path)\"", escaped, "file://\(pdf.path)",
                     pdf.absoluteString, "file://localhost\(pdf.path)"].map { resolve($0)?.path }
        let page = resolve("file://\(pdf.path)#page=2")
        let home = resolve("~/" + String(folder.path.dropFirst(NSHomeDirectory().count + 1)) + "/page one.html")
        check(typed.allSatisfy { $0 == pdf.path } && page?.fragment == "page=2" && page?.isFileURL == true
              && (folder.path.hasPrefix(NSHomeDirectory()) ? home?.path == html.path : true)
              && resolve("/no such folder/x y.pdf")?.host() == "www.google.com" && resolve("/tmp")?.isFileURL == true
              && resolve("~")?.host() == "www.google.com" && Browser.address(from: "'quoted words'") == nil,
              "the address bar opens file paths with spaces, quotes or escapes, and file:// URLs (got \(typed.map { $0 == pdf.path }))")

        // What Sail shows, and the list Finder is given (Info.plist) is the same one.
        let shown = [pdf, png, html, text, json, wav].map(Browser.canShow(file:))
        check(shown.allSatisfy { $0 } && !Browser.canShow(file: docx) && !Browser.canShow(file: folder),
              "PDFs, pictures, pages, text and audio open in tabs; other files and folders don't (got \(shown))")
        if let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] {
            let registered = Set(types.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] })
            let viewable = Set(Browser.viewableTypes.map(\.identifier))
            check(registered == viewable, "Finder's Open With list matches what Sail shows (only registered: "
                  + "\(registered.subtracting(viewable).sorted()), only shown: \(viewable.subtracting(registered).sorted()))")
        }

        // Opening files: new tabs at the end of Today, the last one selected; others refused.
        let downloadsBefore = downloads.items.count
        let todayBefore = space.today.count
        let opened = openFiles([pdf, docx, png])
        let refusal = toast
        await Self.waitUntilLoaded(opened)
        check(opened.count == 2 && space.today.count == todayBefore + 2 && space.today.last === opened.last
              && selectedTab === opened.last && opened.allSatisfy { $0.loadError == nil && $0.webView?.url?.path == $0.url?.path }
              && refusal == "Sail can't show Report.docx" && downloads.items.count == downloadsBefore,
              "dropped files open as tabs, a kind Sail can't show is refused (got \(opened.count) tabs, toast \(refusal ?? "none"))")
        let kind = try? await opened.first?.webView?.evaluateJavaScript("document.contentType") as? String
        let image = try? await opened.last?.webView?.evaluateJavaScript("document.images.length") as? Int
        check(kind == "application/pdf" && image == 1, "the PDF and the picture are shown, not downloaded (got \(kind ?? "nil"), \(image ?? -1) images)")

        // The same file again shows its tab; a drop at a position goes there (Today, Pinned).
        let again = openFiles([pdf])
        let reselected = selectedTab === opened.first
        let first = openFiles([html, text], at: .today(index: 0))
        let pinned = openFiles([json], at: .pinned(folder: nil, index: 0))
        await Self.waitUntilLoaded(first + pinned)
        let title = try? await first.first?.webView?.evaluateJavaScript("document.title") as? String
        check(again.first === opened.first && reselected && space.today.count == todayBefore + 4
              && space.today.prefix(2).map(\.url?.lastPathComponent) == ["page one.html", "notes.txt"]
              && space.pinnedTabs.first === pinned.first && pinned.first?.pinnedURL?.isFileURL == true && title == "Sail file test",
              "a file already open is shown again; drops go where they land, in Today or Pinned (got \(title ?? "nil"))")

        // An asleep file tab loads again when it wakes.
        if let tab = first.first {
            tab.sleep()
            select(tab)
            await Self.waitUntilLoaded([tab])
            let woke = try? await tab.webView?.evaluateJavaScript("document.title") as? String
            check(woke == "Sail file test", "a file tab that went to sleep shows the file again (got \(woke ?? "nil"))")
        }

        // A local file Sail can't show, loaded anyway (a link, a restored tab), is refused before
        // WebKit shows its bytes as text, and not downloaded; typed in ⌘T, it opens no tab at all.
        func toastSaid(_ name: String) async -> String? {
            for _ in 0..<30 {
                if toast?.hasSuffix(name) == true { return toast }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return nil
        }
        toast = nil
        let loadedDocx = open(docx)
        let said = await toastSaid("Report.docx")
        try? await Task.sleep(for: .seconds(1))
        let docxItem = loadedDocx.webView?.backForwardList.currentItem?.url.lastPathComponent
        check(downloads.items.count == downloadsBefore && said == "Sail can't show Report.docx" && docxItem == nil,
              "a file Sail can't show isn't loaded or downloaded (got \(downloads.items.count - downloadsBefore) downloads, toast \(said ?? "none"), page \(docxItem ?? "none"))")
        close(loadedDocx, discard: true)
        toast = nil
        let tabsBefore = space.allTabs.count
        commandBar = .newTab
        submit("'\(docx.path)'")
        let typedSaid = toast
        submit(folder.path)
        check(space.allTabs.count == tabsBefore && typedSaid == "Sail can't show Report.docx" && toast?.hasSuffix(folder.lastPathComponent) == true,
              "a typed path to a .docx or a folder opens no tab, only says why (got \(space.allTabs.count - tabsBefore) tabs, \(typedSaid ?? "none"))")
        // A page's target=_blank link to one leaves no empty tab behind.
        let links = folder.appendingPathComponent("links.html")
        try? Data(#"<a id="l" href="Report.docx" target="_blank">doc</a>"#.utf8).write(to: links)
        let linkPage = open(links)
        await Self.waitUntilLoaded([linkPage])
        let withPage = space.allTabs.count
        _ = try? await linkPage.webView?.evaluateJavaScript("document.getElementById('l').click(); 1")
        try? await Task.sleep(for: .seconds(2))
        check(space.allTabs.count == withPage && downloads.items.count == downloadsBefore,
              "a link opening a .docx in a new tab leaves no empty tab (got \(space.allTabs.count - withPage) extra tabs)")
        close(linkPage, discard: true)

        // Symlinks open what they point to (here: the PDF, already open); .m3u playlists don't open;
        // an open file dropped in Pinned moves there.
        let link = folder.appendingPathComponent("link.pdf")
        let playlist = folder.appendingPathComponent("list.m3u")
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: pdf)
        try? Data("#EXTM3U\ntone.wav\n".utf8).write(to: playlist)
        let linked = openFiles([link])
        let moved = openFiles([png], at: .pinned(folder: nil, index: 0))
        check(linked.first === opened.first && Browser.canShow(file: link) && !Browser.canShow(file: playlist)
              && moved.first === opened.last && space.pinnedTabs.first === opened.last,
              "a symlink opens its file, a playlist doesn't, and an open file dropped in Pinned moves there")

        // A file dropped on a collapsed folder, or opened again while its folder is collapsed: the
        // folder opens, so the tab has a row to come back to.
        let shelved = folder.appendingPathComponent("shelved notes.txt")
        try? Data("in a folder".utf8).write(to: shelved)
        let shelf = Folder(name: "Sail file test shelf", isExpanded: false)
        space.pinned.append(.folder(shelf))
        let inShelf = openFiles([shelved], at: .pinned(folder: shelf, index: 0)).first
        let droppedShown = shelf.isExpanded && inShelf.map { tab in space.shownTabs.contains { $0 === tab } } == true
        shelf.isExpanded = false
        if let other = opened.first { select(other) }
        let reopened = openFiles([shelved]).first
        check(droppedShown && reopened === inShelf && selectedTab === inShelf && shelf.isExpanded
              && shelf.items.contains { $0.id == inShelf?.id },
              "a file dropped on a collapsed folder, or opened again inside one, opens the folder to show its tab")
        deleteFolder(shelf)

        // What a local page may link to still loads (CSS, XML, other text); RTF doesn't. A typed
        // symlink opens its target; a typed file:// URL to a missing file gets WebKit's error page.
        let css = folder.appendingPathComponent("style.css"), xml = folder.appendingPathComponent("feed.xml")
        let rtf = folder.appendingPathComponent("letter.rtf")
        try? Data("p { color: red }".utf8).write(to: css)
        try? Data("<?xml version=\"1.0\"?><feed/>".utf8).write(to: xml)
        try? Data(#"{\rtf1\ansi hello}"#.utf8).write(to: rtf)
        try? Data(#"<a id="c" href="style.css">css</a>"#.utf8).write(to: links)
        let cssPage = open(links)
        await Self.waitUntilLoaded([cssPage])
        _ = try? await cssPage.webView?.evaluateJavaScript("document.getElementById('c').click(); 1")
        try? await Task.sleep(for: .seconds(1.5))
        let cssText = try? await cssPage.webView?.evaluateJavaScript("document.body.innerText") as? String
        close(cssPage, discard: true)
        let tabsNow = space.allTabs.count
        commandBar = .newTab
        submit("file:///no/such/file.pdf")
        let missing = space.today.last
        check(cssText?.contains("color: red") == true && Browser.canLoad(file: xml) && !Browser.canLoad(file: rtf)
              && !Browser.canShow(file: css) && resolve(link.path)?.path == pdf.path
              && space.allTabs.count == tabsNow + 1 && missing?.url?.path == "/no/such/file.pdf",
              "a local page's link to CSS still loads, RTF doesn't; a typed symlink opens its file; a missing file gets a tab (got \(cssText ?? "nil"))")
        if let missing { close(missing, discard: true) }

        // Sidebar drops: Finder's file (which also carries its name as text) is a file; a tab is text.
        let finder = NSItemProvider(contentsOf: wav) ?? NSItemProvider()
        finder.registerObject(wav.lastPathComponent as NSString, visibility: .all)
        let fromFinder = await Self.load(SidebarDrop.self, from: finder)
        let fromTab = await Self.load(SidebarDrop.self, from: NSItemProvider(object: "sail-tab:\(UUID().uuidString)" as NSString))
        var dropped = "nil", tabText = "nil"
        if case .file(let url) = fromFinder { dropped = url.path } else if case .text(let t) = fromFinder { dropped = "text " + t }
        if case .text(let t) = fromTab { tabText = t }
        check(dropped == wav.path && tabText.hasPrefix("sail-tab:"), "a file dragged from Finder drops as a file, a tab as itself (got \(dropped), \(tabText))")

        // Finder's Open With / the Dock icon: an "open documents" Apple event, sent to Sail itself.
        let before = space.today.count
        if let wavEvent = Self.openDocumentsEvent([wav]) {
            // Sent off the main thread, which has to be free to receive it.
            let sent = await Task.detached { () -> String? in
                do { _ = try wavEvent.sendEvent(options: [.noReply], timeout: 5); return nil } catch { return "\(error)" }
            }.value
            if let sent { print("[selftest] open event: \(sent)") }
            for _ in 0..<40 where space.today.count == before { try? await Task.sleep(for: .milliseconds(100)) }
            check(space.today.count == before + 1 && selectedTab?.url?.path == wav.path,
                  "a file opened from Finder becomes a new tab (got \(selectedTab?.url?.lastPathComponent ?? "nil"))")
        }

        // A file iCloud has moved off this Mac is downloaded before it's shown.
        if let path = ProcessInfo.processInfo.environment["SAIL_FILES_ICLOUD"] {
            let file = URL(fileURLWithPath: path)
            let evicted = Browser.isEvicted(file)
            let tab = openFiles([file]).first
            for _ in 0..<60 where tab?.webView?.url == nil { try? await Task.sleep(for: .milliseconds(500)) }
            await Self.waitUntilLoaded([tab].compactMap { $0 })
            let shownKind = try? await tab?.webView?.evaluateJavaScript("document.contentType") as? String
            check(evicted && !Browser.isEvicted(file) && tab?.loadError == nil && shownKind != nil,
                  "a file iCloud moved off the Mac is downloaded and shown (was evicted: \(evicted), shown as \(shownKind ?? "nil"))")
            if let tab { close(tab, discard: true) }
        }

        for tab in space.allTabs where tab.url?.isFileURL == true { close(tab, discard: true) }
        await runPDFSelfTest(check)
    }

    private static func waitUntilLoaded(_ tabs: [Tab]) async {
        for _ in 0..<100 where tabs.contains(where: { $0.isLoading || $0.webView?.url == nil }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(300))
    }

    private static func load<T: Transferable>(_ type: T.Type, from provider: NSItemProvider) async -> T? {
        await withCheckedContinuation { (done: CheckedContinuation<T?, Never>) in
            _ = provider.loadTransferable(type: type) { result in done.resume(returning: try? result.get()) }
        }
    }

    private static func openDocumentsEvent(_ files: [URL]) -> NSAppleEventDescriptor? {
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenDocuments),
                                           targetDescriptor: NSAppleEventDescriptor(processIdentifier: getpid()),
                                           returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        let list = NSAppleEventDescriptor.list()
        for (index, file) in files.enumerated() { list.insert(NSAppleEventDescriptor(fileURL: file), at: index + 1) }
        event.setParam(list, forKeyword: keyDirectObject)
        return event
    }

    private static func writeSamplePDF(to url: URL) {
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        for _ in 0..<2 {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
            context.fill(CGRect(x: 40, y: 40, width: 120, height: 60))
            context.endPDFPage()
        }
        context.closePDF()
    }

    private static func samplePNG() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        return rep?.representation(using: .png, properties: [:]) ?? Data()
    }

    /// A tenth of a second of silence, 8 kHz mono.
    private static func sampleWAV() -> Data {
        let samples = 800
        func le32(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
        func le16(_ v: UInt16) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
        var bytes = Array("RIFF".utf8) + le32(UInt32(36 + samples * 2)) + Array("WAVEfmt ".utf8)
        bytes += le32(16) + le16(1) + le16(1) + le32(8000) + le32(16000) + le16(2) + le16(16)
        bytes += Array("data".utf8) + le32(UInt32(samples * 2)) + [UInt8](repeating: 0, count: samples * 2)
        return Data(bytes)
    }
}
