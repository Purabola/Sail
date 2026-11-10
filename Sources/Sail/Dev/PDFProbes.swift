import AppKit
import PDFKit
import WebKit

// PDF tools' self-test checks (run from the files self-test, or alone with SAIL_PDF_TEST=1): a PDF
// tab is recognised, Go to Page jumps (and refuses pages that aren't there), find, printing and
// Export as PDF keep every page, and zoom works on a local file. Everything is in a temporary folder.
extension Browser {
    func runPDFSelfTest(_ check: (Bool, String) -> Void) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sail pdf test \(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdf = folder.appendingPathComponent("Chapter 4 Reading.pdf")
        let html = folder.appendingPathComponent("page.html")
        Self.writeTextPDF(to: pdf, pages: 4, word: (page: 3, text: "photosynthesis"))
        try? Data("<title>not a pdf</title><p>hello</p>".utf8).write(to: html)

        let page = open(html)
        await Self.waitForLoads([page])
        check(!page.isPDF, "a web page isn't taken for a PDF")
        let tab = open(pdf)
        await Self.waitForLoads([tab])
        check(tab.isPDF, "a PDF tab is recognised as a PDF")

        // Go to Page: not in a web page; in the PDF the bar shows the page count.
        select(page)
        toast = nil
        showGoToPage()
        check(!isGoingToPage && toast == "Go to Page works in PDFs", "Go to Page in a web page only says it's for PDFs (got \(toast ?? "none"))")
        select(tab)
        showGoToPage()
        for _ in 0..<30 where pdfPageCount == nil { try? await Task.sleep(for: .milliseconds(100)) }
        check(isGoingToPage && pdfPageCount == 4 && !pageMayTakeFocus, "Go to Page opens with the PDF's page count (got \(pdfPageCount ?? -1))")

        let top = await Self.snapshot(tab)
        pageText = "9"
        let tooFar = goToTypedPage()
        pageText = "0"
        let zero = goToTypedPage()
        check(!tooFar && !zero && isGoingToPage && pageInvalid, "a page past the end, or page 0, isn't jumped to")
        pageText = "3"
        let went = goToTypedPage()
        try? await Task.sleep(for: .milliseconds(800))
        let third = await Self.snapshot(tab)
        let backs = tab.webView?.backForwardList.backList.count ?? -1
        check(went && !isGoingToPage && tab.url?.fragment == "page=3" && top != nil && third != nil && top != third && backs == 0,
              "Go to Page jumps to the page, closes, and adds no Back step (went \(went), bar \(isGoingToPage), "
              + "fragment \(tab.url?.fragment ?? "nil"), snapshots \(top != nil) \(third != nil) \(top != third), back \(backs))")
        goToPage(1, in: tab)
        try? await Task.sleep(for: .milliseconds(800))
        let first = await Self.snapshot(tab)
        goToPage(3, in: tab)
        try? await Task.sleep(for: .milliseconds(800))
        let thirdAgain = await Self.snapshot(tab)
        check(first != nil && first != third && thirdAgain == third, "going back to page 1, then to page 3 again, lands on each")

        // Switching tabs closes the bar.
        showGoToPage()
        select(page)
        check(!isGoingToPage, "the page bar closes when you switch tabs")
        select(tab)
        await Self.waitForLoads([tab])

        // ⌘F finds words in the PDF.
        findText = "photosynthesis"
        find()
        try? await Task.sleep(for: .milliseconds(600))
        let found = findFoundMatch
        findText = "notinthisdocument"
        find()
        try? await Task.sleep(for: .milliseconds(600))
        check(found && !findFoundMatch, "find in page finds a word in the PDF, and says when one isn't there")
        closeFind()

        // Printing goes through WebKit's PDF printing: every page (saved to a file here, no sheet).
        if let webView = tab.webView, let window = webView.window {
            let printed = folder.appendingPathComponent("printed.pdf")
            savePDF(of: webView, to: printed, window: window)
            for _ in 0..<50 where PDFDocument(url: printed) == nil { try? await Task.sleep(for: .milliseconds(100)) }
            let doc = PDFDocument(url: printed)
            check(doc?.pageCount == 4 && doc?.string?.contains("photosynthesis") == true,
                  "printing a PDF tab prints every page (got \(doc?.pageCount ?? -1) pages)")
        }

        // Export as PDF saves the original file, under its own name.
        let data = await pdfData(of: tab)
        check(data == (try? Data(contentsOf: pdf)) && Browser.pdfFileName(for: tab) == "Chapter 4 Reading.pdf",
              "Export as PDF saves the original file (got \(data?.count ?? -1) bytes, name \(Browser.pdfFileName(for: tab)))")

        // The viewer's own download button: WebKit hands the PDF to the UI delegate, which saves it
        // into Downloads (the test store's own folder) and lists it. The hook is called directly
        // (the button bar sometimes isn't there yet in a test launch), then the button itself is
        // pressed when it is.
        if let webView = tab.webView, let delegate = webView.uiDelegate as? NSObject, let original = try? Data(contentsOf: pdf) {
            let hook = Selector(("_webView:saveDataToFile:suggestedFilename:mimeType:originatingURL:"))
            func newDownload(after before: UUID?) async -> (item: Downloads.Item?, data: Data?) {
                for _ in 0..<50 where downloads.items.first?.id == before { try? await Task.sleep(for: .milliseconds(100)) }
                let item = downloads.items.first.flatMap { $0.id == before ? nil : $0 }
                let data = item?.destination.flatMap { try? Data(contentsOf: $0) }
                if let file = item?.destination { try? FileManager.default.removeItem(at: file) }
                return (item, data)
            }
            var before = downloads.items.first?.id
            if delegate.responds(to: hook) {
                typealias Save = @convention(c) (NSObject, Selector, WKWebView, NSData, NSString, NSString, NSURL?) -> Void
                let save = unsafeBitCast(delegate.method(for: hook), to: Save.self)
                save(delegate, hook, webView, original as NSData, "" as NSString, "application/pdf" as NSString, nil)
            }
            let direct = await newDownload(after: before)
            check(direct.item?.state == .finished && direct.item?.filename == "Chapter 4 Reading.pdf" && direct.data == original
                  && direct.item?.destination?.deletingLastPathComponent().standardizedFileURL == downloads.folder.standardizedFileURL,
                  "the PDF viewer's download hook saves the PDF to Downloads under its name (got \(direct.item?.filename ?? "nothing"))")
            let save = Selector(("performPDFSaveToPDF"))
            if let bar = webView.subviews.first(where: { "\(type(of: $0))" == "WKPDFHUDView" }), bar.responds(to: save) {
                before = downloads.items.first?.id
                bar.perform(save)
                let pressed = await newDownload(after: before)
                check(pressed.item?.state == .finished && pressed.data == original,
                      "pressing the PDF viewer's download button saves the PDF (got \(pressed.item?.filename ?? "nothing"))")
            } else {
                print("[selftest] note: no PDF button bar in this launch; only the hook was checked")
            }
        }

        // Zoom works on a local file (nothing to remember it under).
        let levels = settings.zoomLevels
        zoom(step: 1)
        try? await Task.sleep(for: .milliseconds(500))  // WebKit reports the new zoom a moment later
        let zoomed = tab.webView?.pageZoom ?? 1
        zoom(step: 0)
        try? await Task.sleep(for: .milliseconds(500))
        check(zoomed > 1 && tab.webView?.pageZoom == 1 && settings.zoomLevels == levels,
              "⌘+ zooms a local PDF without remembering a level (got \(zoomed))")

        // A PDF that loaded as a background tab (two dropped at once) is full size once shown,
        // not laid out for the zero-size view it loaded in.
        let other = folder.appendingPathComponent("Second.pdf")
        Self.writeTextPDF(to: other, pages: 2, word: (page: 2, text: "mitosis"))
        let pair = openFiles([other, pdf])
        await Self.waitForLoads(pair)
        if let behind = pair.first {
            select(behind)
            await Self.waitForLoads([behind])
            let shown = await Self.snapshot(behind).flatMap(Self.isPageAt30Percent)
            check(shown == true, "a PDF loaded in a background tab is full size when shown (got \(shown.map(String.init) ?? "no snapshot"))")
            close(behind, discard: true)
        }

        close(tab, discard: true)
        close(page, discard: true)
    }

    /// Whether the snapshot is white (a page) 30% of the way across, halfway down: true for a page
    /// fitted to the width, false for one shrunk to a narrow column in the middle.
    private static func isPageAt30Percent(_ tiff: Data) -> Bool? {
        guard let rep = NSBitmapImageRep(data: tiff),
              let color = rep.colorAt(x: rep.pixelsWide * 3 / 10, y: rep.pixelsHigh / 2)?.usingColorSpace(.deviceRGB) else { return nil }
        return color.brightnessComponent > 0.9
    }

    private static func waitForLoads(_ tabs: [Tab]) async {
        for _ in 0..<100 where tabs.contains(where: { $0.isLoading || $0.webView?.url == nil }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(600))
    }

    private static func snapshot(_ tab: Tab) async -> Data? {
        guard let webView = tab.webView, let image = try? await webView.takeSnapshot(configuration: nil) else { return nil }
        return image.tiffRepresentation
    }

    /// A PDF of real text, one line per page ("Page 3 of 4"), with `word` on one page.
    static func writeTextPDF(to url: URL, pages: Int, word: (page: Int, text: String)) {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        for number in 1...pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            let line = "Page \(number) of \(pages)" + (number == word.page ? " \(word.text)" : "")
            line.draw(at: NSPoint(x: 72, y: 700), withAttributes: [.font: NSFont.systemFont(ofSize: 28 + CGFloat(number) * 6)])
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
    }
}
