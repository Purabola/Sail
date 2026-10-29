import AppKit
import WebKit

// The upload chooser's self-test checks (run from `runSelfTest`). They use a private pasteboard
// and made-up files in a temporary folder, never your clipboard; the one look at your real recent
// files only counts them.
extension Browser {
    func runUploadSelfTest(_ check: (Bool, String) -> Void) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sail-upload-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func file(_ name: String, _ data: Data = Data("x".utf8)) -> URL {
            let url = folder.appendingPathComponent(name)
            try? data.write(to: url)
            return url
        }
        let pixel = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = pixel.representation(using: .png, properties: [:])!

        // A page's accept: extensions and types (image/* is any image); none means anything.
        let images = UploadFilter(extensions: [".pdf"], mimeTypes: ["image/*"])
        let photo = URL(fileURLWithPath: "/x/a.PNG"), report = URL(fileURLWithPath: "/x/b.Pdf"), doc = URL(fileURLWithPath: "/x/c.docx")
        check(images.accepts(photo) && images.accepts(report) && !images.accepts(doc) && UploadFilter().accepts(doc)
              && !UploadFilter(mimeTypes: ["application/pdf"]).accepts(photo),
              "uploads: a page's accept (extensions, image/*) decides which files are offered")

        // The clipboard: an image is offered and saved as a PNG (or a JPEG for a JPEG-only site),
        // not for a PDF-only one; files copied in Finder are offered by name.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        let offer = ClipboardOffer.detect(pasteboard, filter: images)
        let pasted = offer?.take(from: pasteboard, filter: images)?.first
        let jpegOnly = UploadFilter(mimeTypes: ["image/jpeg"])
        let asJPEG = ClipboardOffer.detect(pasteboard, filter: jpegOnly)?.take(from: pasteboard, filter: jpegOnly)?.first
        let pdfOnly = ClipboardOffer.detect(pasteboard, filter: UploadFilter(extensions: ["pdf"]))
        pasteboard.clearContents()
        let copied = file("Lab report.pdf")
        pasteboard.writeObjects([copied as NSURL])
        let files = ClipboardOffer.detect(pasteboard, filter: images)
        let filesForImages = ClipboardOffer.detect(pasteboard, filter: UploadFilter(mimeTypes: ["image/*"]))
        check(offer?.kind == .image && pasted?.pathExtension == "png" && (try? Data(contentsOf: pasted!)) == png
              && asJPEG?.pathExtension == "jpg" && NSImage(contentsOf: asJPEG!) != nil && pdfOnly == nil
              && files?.kind == .files(1) && files?.names == ["Lab report.pdf"] && filesForImages == nil,
              "uploads: the clipboard's image (PNG, or JPEG) and Finder's files are offered when the page takes them")
        for url in [pasted, asJPEG].compactMap({ $0 }) { try? FileManager.default.removeItem(at: url) }

        // Recent files: the newest 3 the page takes; never installers, hidden or empty files.
        let now = Date()
        let candidates = [("old.png", 900.0), ("new.png", 10), ("notes.txt", 20), ("Setup.dmg", 5), (".hidden.png", 1),
                          ("mid.jpg", 60), ("older.png", 500)]
        let recent = candidates.compactMap { name, age in RecentFile(url: file(name), date: now - age) }
            + [RecentFile(url: file("empty.png", Data()), date: now)].compactMap { $0 }
        let picked = RecentFile.pick(recent, filter: UploadFilter(mimeTypes: ["image/*"])).map(\.name)
        check(picked == ["new.png", "mid.jpg", "older.png"],
              "uploads: the 3 newest files the page takes are offered, no installers or hidden files (got \(picked))")
        let unfinished = RecentFile.pick(recent, filter: UploadFilter(mimeTypes: ["image/*"]),
                                         excluding: [folder.appendingPathComponent("new.png").resolvingSymlinksInPath().path]).map(\.name)
        check(unfinished == ["mid.jpg", "older.png", "old.png"],
              "uploads: Sail's own unfinished downloads aren't offered (got \(unfinished))")

        // Something copied while the chooser is open is picked up (types only).
        pasteboard.clearContents()
        let live = UploadChooser(site: "example.com", filter: UploadFilter(), multiple: false, pasteboard: pasteboard)
        live.refreshClipboard()
        let before = live.clipboard
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        live.refreshClipboard()
        check(before == nil && live.clipboard?.kind == .image,
              "uploads: an image copied while the chooser is open is offered")
        let started = Date()
        let yours = RecentFile.find(filter: UploadFilter())
        check(yours.count <= 3 && Date().timeIntervalSince(started) < 3,
              "uploads: finding your recent files takes \(Int(Date().timeIntervalSince(started) * 1000)) ms (\(yours.count) found)")

        // A download remembers where it came from (Spotlight finds it after it's moved).
        let download = file("from-web.pdf")
        Downloads.noteWhereFrom(download, [URL(string: "https://example.com/a.pdf"), URL(string: "blob:x")])
        var buffer = [UInt8](repeating: 0, count: 1024)
        let size = getxattr(download.path, "com.apple.metadata:kMDItemWhereFroms", &buffer, buffer.count, 0, 0)
        let froms = size > 0 ? (try? PropertyListSerialization.propertyList(from: Data(buffer.prefix(size)), format: nil)) as? [String] : nil
        check(froms == ["https://example.com/a.pdf"], "downloads record where they came from (got \(froms ?? []))")

        // End to end: a page's file button gets the clipboard's image, then a recent file.
        let tab = open(URL(string: "https://example.com/")!)
        try? await Task.sleep(for: .seconds(2))
        tab.webView?.loadHTMLString("<input type='file' id='f' accept='image/*'>", baseURL: URL(string: "https://example.com/upload"))
        try? await Task.sleep(for: .seconds(2))
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        let photoFile = file("Photo.png", png)
        UploadChooser.testPasteboard = pasteboard
        UploadChooser.testRecents = [photoFile, file("essay.txt")]
        var asked: (site: String, recents: [String], clipboard: Bool)?
        func upload(_ pick: @escaping (UploadChooser) -> UploadChooser.Choice) async -> String {
            UploadChooser.testPick = { chooser in
                asked = (chooser.site, chooser.recents.map(\.name), chooser.clipboard != nil)
                return pick(chooser)
            }
            _ = try? await tab.webView?.callAsyncJavaScript("document.getElementById('f').value = ''; document.getElementById('f').click()",
                                                            contentWorld: .page)
            for _ in 0..<20 {
                let got = try? await tab.webView?.callAsyncJavaScript(
                    "const f = document.getElementById('f').files[0]; return f ? `${f.name} ${f.type} ${f.size}` : ''",
                    contentWorld: .page) as? String
                if let got, !got.isEmpty { return got }
                try? await Task.sleep(for: .milliseconds(150))
            }
            return ""
        }
        let viaClipboard = await upload { _ in .clipboard }
        let offered = asked
        let viaRecent = await upload { chooser in chooser.recents.first.map { .recent($0.url) } ?? .cancel }
        UploadChooser.testPick = nil
        UploadChooser.testPasteboard = nil
        UploadChooser.testRecents = nil
        close(tab, discard: true)
        check(viaClipboard.hasPrefix("Pasted Image ") && viaClipboard.hasSuffix(".png image/png \(png.count)")
              && viaRecent == "Photo.png image/png \(png.count)"
              && offered?.site == "example.com" && offered?.recents == ["Photo.png"] && offered?.clipboard == true,
              "uploads: a page's file button gets the clipboard's image or a recent file (got \"\(viaClipboard)\", \"\(viaRecent)\")")
    }
}
