import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit
import Observation

/// Downloads go straight to ~/Downloads (renamed "name 2.ext" etc. if the name is taken).
/// While one is running it's "name.ext.crdownload", as in Chrome, so an installer can't be opened
/// half-written (and the download sorter leaves it alone); it gets its real name once complete.
/// A failed or cancelled download's partial file is deleted.
/// The last 50 are remembered across launches in `downloads.json` (names and places only).
/// A download can go to the clipboard instead (PLAN.md 64): it's written to Sail's own temporary
/// folder, never ~/Downloads, and put on the clipboard as a file once complete.
@MainActor @Observable
final class Downloads: NSObject, WKDownloadDelegate {
    @MainActor @Observable
    final class Item: Identifiable {
        let id: UUID
        var filename: String
        /// The partial file while running, the finished file after.
        var destination: URL?
        var progress: Double = 0
        var state: State = .running
        var date: Date
        /// Goes (or went) to the clipboard instead of staying in Downloads.
        var toClipboard = false
        /// Follows the finished file when it's moved (the download sorter files it within seconds),
        /// so it can still be put on the clipboard.
        @ObservationIgnored var bookmark: Data?
        /// The file's number on its disk, so the bookmark only ever finds this very file.
        @ObservationIgnored var fileID: UInt64?
        @ObservationIgnored var download: WKDownload?
        @ObservationIgnored var observation: NSKeyValueObservation?

        enum State: String, Codable { case running, finished, failed }

        init(filename: String) {
            id = UUID()
            self.filename = filename
            date = .now
        }

        init(_ record: Record) {
            id = record.id
            filename = record.filename
            destination = record.destination
            date = record.date
            toClipboard = record.clipboard ?? false
            bookmark = record.bookmark
            fileID = record.fileID
            let state: State = record.state == .running ? .failed : record.state  // interrupted by quitting
            self.state = state
            progress = state == .finished ? 1 : 0
        }

        var record: Record {
            Record(id: id, filename: filename, destination: destination, state: state, date: date,
                   clipboard: toClipboard ? true : nil, bookmark: bookmark, fileID: fileID)
        }

        /// Keeps a bookmark and the file's number, to find it again after it's moved (PLAN.md 64).
        func remember(_ file: URL) {
            bookmark = try? file.bookmarkData()
            fileID = Downloads.fileNumber(file)
        }

        /// Finished, but the file has since been moved or deleted.
        var isMissing: Bool {
            state == .finished && !(destination.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
        }
    }

    struct Record: Codable {
        var id: UUID
        var filename: String
        var destination: URL?
        var state: Item.State
        var date: Date
        var clipboard: Bool?
        var bookmark: Data?
        var fileID: UInt64?
    }

    private(set) var items: [Item] = []
    @ObservationIgnored private let file: URL?
    /// ~/Downloads (the self-test uses a temporary folder).
    @ObservationIgnored let folder: URL
    /// Where clipboard downloads live, one subfolder each (so each keeps its real name).
    @ObservationIgnored let clipboardFolder: URL
    /// The general clipboard (the self-test uses a private one).
    @ObservationIgnored var pasteboard: NSPasteboard = .general
    /// Says a clipboard download is done: its name, and whether it's on the clipboard (a toast).
    @ObservationIgnored var onCopied: ((String, Bool) -> Void)?

    static let partialExtension = "crdownload"
    /// Images and PDFs up to this size also go on the clipboard as themselves, not only as a file.
    static let clipboardDataLimit = 25_000_000

    init(file: URL? = nil, folder: URL? = nil, clipboardFolder: URL? = nil) {
        self.file = file
        self.folder = folder ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        self.clipboardFolder = clipboardFolder
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("Sail Clipboard", isDirectory: true)
        super.init()
        sweepClipboardFolder()
        if let file, let data = try? Data(contentsOf: file),
           let records = try? JSONDecoder().decode([Record].self, from: data) {
            // Ones still running when Sail quit are failed: their partial files go.
            for record in records where record.state == .running { Self.removePartial(record.destination) }
            items = records.map(Item.init)
        }
    }

    private static func removePartial(_ url: URL?) {
        guard let url, url.pathExtension == partialExtension else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private func save() {
        guard let file else { return }
        let records = items.prefix(50).map(\.record)
        if let data = try? JSONEncoder().encode(Array(records)) { try? data.write(to: file, options: .atomic) }
    }
    var isShowingList = false

    var activeCount: Int { items.filter { $0.state == .running }.count }

    func track(_ download: WKDownload, toClipboard: Bool = false) {
        download.delegate = self
        let item = Item(filename: "Download")
        item.toClipboard = toClipboard
        item.download = download
        // WebKit reports every chunk. Publish only steps of 1% (and the end), so the list redraws
        // about 100 times per download, not thousands (PLAN.md §71).
        let throttle = ProgressThrottle()
        item.observation = download.progress.observe(\.fractionCompleted) { [weak item] progress, _ in
            let value = progress.fractionCompleted
            guard throttle.shouldPublish(value) else { return }
            Task { @MainActor in item?.progress = value }
        }
        items.insert(item, at: 0)
        if toClipboard { sweepClipboardFolder() } else { isShowingList = true }  // the toast says it's done
        save()
    }

    /// A file a page hands over whole (the PDF viewer's download button): written to the folder
    /// under a free name, through a .crdownload like any download, and listed as finished.
    @discardableResult
    func save(_ data: Data, suggestedFilename: String, from urls: [URL?]) -> URL? {
        let destination = uniqueURL(in: folder, for: Self.fitting(suggestedFilename))
        let partial = destination.appendingPathExtension(Self.partialExtension)
        guard (try? data.write(to: partial, options: .atomic)) != nil else { return nil }
        let final = Self.uniqueURL(in: folder, for: destination.lastPathComponent, taken: [], ownPartial: partial.path)
        guard (try? FileManager.default.moveItem(at: partial, to: final)) != nil else {
            try? FileManager.default.removeItem(at: partial)
            return nil
        }
        Self.noteWhereFrom(final, urls)
        let item = Item(filename: final.lastPathComponent)
        item.destination = final
        item.remember(final)
        item.state = .finished
        item.progress = 1
        items.insert(item, at: 0)
        isShowingList = true
        save()
        return final
    }

    func reveal(_ item: Item) {
        guard let url = item.destination else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func open(_ item: Item) {
        guard let url = item.destination, item.state == .finished else { return }
        NSWorkspace.shared.open(url)
    }

    func cancel(_ item: Item) {
        let partial = item.destination
        let clipboardFile = item.toClipboard ? partial.flatMap(clipboardSubfolder(of:)) : nil
        item.download?.cancel { _ in
            Task { @MainActor in
                Self.removePartial(partial)
                if let clipboardFile { try? FileManager.default.removeItem(at: clipboardFile) }
            }
        }
        item.download = nil
        item.state = .failed
        item.observation = nil
        save()
    }

    func clearFinished() {
        items.removeAll { $0.state != .running }
        save()
    }

    private func item(for download: WKDownload) -> Item? {
        items.first { $0.download === download }
    }

    // MARK: WKDownloadDelegate

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        // One cancelled before it began writing: nowhere.
        guard let found = item(for: download) else { return nil }
        if found.toClipboard {
            let item = found
            // An error page or an empty file is nothing to paste.
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            guard (200..<300).contains(status), status != 204, response.expectedContentLength != 0 else {
                item.filename = Self.fitting(suggestedFilename)
                fail(item)
                return nil
            }
            let destination = newClipboardSubfolder().appendingPathComponent(Self.fitting(suggestedFilename))
            item.filename = destination.lastPathComponent
            item.destination = destination
            save()
            return destination
        }
        let destination = uniqueURL(in: folder, for: Self.fitting(suggestedFilename))
        let partial = destination.appendingPathExtension(Self.partialExtension)
        if let item = item(for: download) {
            item.filename = destination.lastPathComponent
            item.destination = partial
            save()
        }
        return partial
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let item = item(for: download) else { return }
        if item.toClipboard {
            if let destination = item.destination {
                Self.noteWhereFrom(destination, [download.originalRequest?.url, download.webView?.url])
            }
            item.download = nil
            item.observation = nil
            finishOnClipboard(item, from: item.destination)
            return
        }
        if let partial = item.destination, partial.pathExtension == Self.partialExtension {
            // Its real name (or "name 2.ext" if that was taken meanwhile).
            let final = uniqueURL(in: partial.deletingLastPathComponent(), for: item.filename, skipping: item)
            if (try? FileManager.default.moveItem(at: partial, to: final)) != nil {
                item.destination = final
                item.filename = final.lastPathComponent
            }
        }
        if let destination = item.destination {
            Self.noteWhereFrom(destination, [download.originalRequest?.url, download.webView?.url])
        }
        if let destination = item.destination { item.remember(destination) }
        item.state = .finished
        item.progress = 1
        item.observation = nil
        save()
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let item = item(for: download) else { return }
        Self.removePartial(item.destination)
        if item.toClipboard {
            fail(item)
            return
        }
        item.state = .failed
        item.observation = nil
        save()
    }

    // MARK: The clipboard (PLAN.md 64)

    /// The Downloads list's clipboard button. A running download goes to the clipboard when it's
    /// complete (its partial file leaves ~/Downloads then); a finished one is taken from wherever it
    /// is now, even if the download sorter has filed it since.
    func moveToClipboard(_ item: Item) {
        guard !item.toClipboard || item.state == .finished else { return }
        switch item.state {
        case .running:
            item.toClipboard = true
            save()
        case .finished:
            guard let file = currentFile(of: item) else {
                onCopied?(item.filename, false)
                return
            }
            if file.path.hasPrefix(clipboardFolder.path + "/") {  // already there: copy it again
                if Self.put(file, on: pasteboard) { onCopied?(file.lastPathComponent, true) }
                return
            }
            // If it can't be moved, the download stays as it was (it's still a good file).
            guard let moved = moveIntoClipboardFolder(file, name: file.lastPathComponent) else {
                onCopied?(item.filename, false)
                return
            }
            item.toClipboard = true
            finishOnClipboard(item, from: moved)
        case .failed:
            break
        }
    }

    /// Where a finished download's file is now, found by its bookmark (it follows moves) and only if
    /// it's the very same file (another download may since have taken its name), not in the Trash
    /// (that's deleting it), and a file, not a folder. Downloads from before bookmarks: not found.
    func currentFile(of item: Item) -> URL? {
        let manager = FileManager.default
        if let destination = item.destination, clipboardSubfolder(of: destination) != nil {
            return manager.fileExists(atPath: destination.path) ? destination : nil
        }
        var stale = false
        guard let bookmark = item.bookmark, let fileID = item.fileID,
              let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              Self.fileNumber(url) == fileID else { return nil }
        let path = url.resolvingSymlinksInPath().path
        let trashes = manager.urls(for: .trashDirectory, in: .allDomainsMask).map { $0.resolvingSymlinksInPath().path }
            + [manager.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").resolvingSymlinksInPath().path]
        if trashes.contains(where: { path.hasPrefix($0 + "/") }) || path.contains("/.Trashes/") { return nil }
        return url
    }

    /// A file's number on its disk (it stays the same when the file is moved or renamed on that disk).
    nonisolated static func fileNumber(_ file: URL) -> UInt64? {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.systemFileNumber] as? NSNumber)?.uint64Value
    }

    /// Moves a file into a new clipboard subfolder, or nil (and nothing left behind) if it can't.
    private func moveIntoClipboardFolder(_ file: URL, name: String) -> URL? {
        let target = newClipboardSubfolder().appendingPathComponent(name)
        guard (try? FileManager.default.moveItem(at: file, to: target)) != nil else {
            try? FileManager.default.removeItem(at: target.deletingLastPathComponent())
            return nil
        }
        return target
    }

    /// Moves the finished file into its own clipboard subfolder (unless it's there already) under its
    /// real name, and puts it on the clipboard.
    private func finishOnClipboard(_ item: Item, from file: URL?) {
        let size = file.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0
        guard let file, size > 0 else {
            // Only ever a file Sail downloaded: its .crdownload, or its own clipboard folder (by fail).
            if let file, file.pathExtension == Self.partialExtension { Self.removePartial(file) }
            fail(item)
            return
        }
        var final = file
        if clipboardSubfolder(of: file) == nil {  // a running download's partial file in Downloads
            guard let moved = moveIntoClipboardFolder(file, name: item.filename) else {
                Self.removePartial(file)
                fail(item)
                return
            }
            final = moved
        }
        item.destination = final
        item.filename = final.lastPathComponent
        item.bookmark = nil
        item.fileID = nil
        item.state = .finished
        item.progress = 1
        save()
        onCopied?(final.lastPathComponent, Self.put(final, on: pasteboard))
    }

    private func fail(_ item: Item) {
        if let destination = item.destination, let subfolder = clipboardSubfolder(of: destination) {
            try? FileManager.default.removeItem(at: subfolder)
        }
        item.download = nil
        item.observation = nil
        item.state = .failed
        save()
        onCopied?(item.filename, false)
    }

    /// The clipboard subfolder a file is in, or nil if it's somewhere else.
    private func clipboardSubfolder(of file: URL) -> URL? {
        let folder = file.deletingLastPathComponent()
        return folder.deletingLastPathComponent().standardizedFileURL.path == clipboardFolder.standardizedFileURL.path
            ? folder : nil
    }

    private func newClipboardSubfolder() -> URL {
        let folder = clipboardFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Clipboard downloads from earlier days are deleted (by then they've been pasted, or replaced).
    func sweepClipboardFolder(olderThan age: TimeInterval = 86_400) {
        let manager = FileManager.default
        let cutoff = Date().addingTimeInterval(-age)
        let running = Set(items.filter { $0.state == .running }.compactMap { $0.destination.flatMap(clipboardSubfolder(of:))?.lastPathComponent })
        for old in (try? manager.contentsOfDirectory(at: clipboardFolder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        where !running.contains(old.lastPathComponent)
            && ((try? old.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) < cutoff {
            try? manager.removeItem(at: old)
        }
    }

    /// Puts a file on the clipboard as Finder does (so it pastes as a file in Finder, Mail, Messages and
    /// upload fields), plus, for an image or a PDF that isn't huge, the picture or PDF itself (so Notes,
    /// Preview and Docs paste the content). Never as text: that would paste a path into text fields.
    @discardableResult
    static func put(_ file: URL, on pasteboard: NSPasteboard) -> Bool {
        let item = NSPasteboardItem()
        item.setString(file.absoluteString, forType: .fileURL)
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
        if size <= clipboardDataLimit, let type = UTType(filenameExtension: file.pathExtension),
           type.conforms(to: .pdf) || type.conforms(to: .image), let data = try? Data(contentsOf: file) {
            if type.conforms(to: .pdf) {
                if data.starts(with: Data("%PDF".utf8)) { item.setData(data, forType: .pdf) }
            } else if let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 {
                item.setData(data, forType: NSPasteboard.PasteboardType(type.identifier))
                // Apps that only read PNG or TIFF (the common pasteboard picture types) still get it,
                // if it's small enough to convert at once (a TIFF is the picture uncompressed).
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
                let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
                if type != .png, type != .tiff, width > 0, height > 0, width * height <= 12_000_000, let tiff = NSImage(data: data)?.tiffRepresentation {
                    item.setData(tiff, forType: .tiff)
                }
            }
        }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    /// Records where a download came from, as Safari does (Finder's Get Info shows it). Spotlight
    /// indexes it, so Sail can still offer the file for uploading after it's been moved.
    static func noteWhereFrom(_ file: URL, _ urls: [URL?]) {
        let sources = urls.compactMap { $0 }.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
            .map(\.absoluteString)
        guard !sources.isEmpty,
              let data = try? PropertyListSerialization.data(fromPropertyList: sources, format: .binary, options: 0) else { return }
        _ = data.withUnsafeBytes { bytes in
            setxattr(file.path, "com.apple.metadata:kMDItemWhereFroms", bytes.baseAddress, data.count, 0, 0)
        }
    }

    /// Also skips names a running download already took (its file may not exist on disk yet, or
    /// only as its .crdownload).
    private func uniqueURL(in folder: URL, for name: String, skipping: Item? = nil) -> URL {
        let taken = Set(items.filter { $0.state == .running && $0 !== skipping }
            .compactMap { $0.destination.map { url in
                url.pathExtension == Self.partialExtension ? url.deletingPathExtension().path : url.path } })
        return Self.uniqueURL(in: folder, for: name, taken: taken, ownPartial: skipping?.destination?.path)
    }

    /// A name short enough that "name.crdownload" fits macOS's 255-byte limit: a very long name
    /// loses the end of its base, never its extension.
    static func fitting(_ name: String) -> String {
        let limit = 255 - partialExtension.utf8.count - 1
        guard name.utf8.count > limit else { return name.isEmpty ? "download" : name }
        let ext = (name as NSString).pathExtension
        let suffix = ext.isEmpty || ext.utf8.count > 32 ? "" : "." + ext
        var base = suffix.isEmpty ? name : (name as NSString).deletingPathExtension
        while !base.isEmpty, base.utf8.count + suffix.utf8.count > limit { base.removeLast() }
        return base.isEmpty ? "download" + suffix : base + suffix
    }

    /// `ownPartial`: the finishing download's own .crdownload, which doesn't count as taking its name.
    private static func uniqueURL(in folder: URL, for name: String, taken: Set<String>, ownPartial: String? = nil) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) || taken.contains(candidate.path)
                || (candidate.path + "." + partialExtension != ownPartial
                    && FileManager.default.fileExists(atPath: candidate.path + "." + partialExtension)) {
            // The base is shortened, never the number or extension, so "name.crdownload" still fits.
            let counter = ext.isEmpty ? " \(n)" : " \(n).\(ext)"
            var short = base
            while !short.isEmpty, short.utf8.count + counter.utf8.count > 255 - partialExtension.utf8.count - 1 {
                short.removeLast()
            }
            candidate = folder.appendingPathComponent(short + counter)
            n += 1
        }
        return candidate
    }
}

/// The last progress value published for one download. KVO calls come on any thread.
private final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1.0

    func shouldPublish(_ value: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard value >= 1 || abs(value - last) >= 0.01 else { return false }
        last = value
        return true
    }
}
