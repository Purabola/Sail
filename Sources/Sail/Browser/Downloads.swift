import AppKit
import WebKit
import Observation

/// Downloads go straight to ~/Downloads (renamed "name 2.ext" etc. if the name is taken).
/// While one is running it's "name.ext.crdownload", as in Chrome, so an installer can't be opened
/// half-written (and the download sorter leaves it alone); it gets its real name once complete.
/// A failed or cancelled download's partial file is deleted.
/// The last 50 are remembered across launches in `downloads.json` (names and places only).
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
            let state: State = record.state == .running ? .failed : record.state  // interrupted by quitting
            self.state = state
            progress = state == .finished ? 1 : 0
        }

        var record: Record { Record(id: id, filename: filename, destination: destination, state: state, date: date) }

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
    }

    private(set) var items: [Item] = []
    @ObservationIgnored private let file: URL?
    /// ~/Downloads (the self-test uses a temporary folder).
    @ObservationIgnored let folder: URL

    static let partialExtension = "crdownload"

    init(file: URL? = nil, folder: URL? = nil) {
        self.file = file
        self.folder = folder ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        super.init()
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

    func track(_ download: WKDownload) {
        download.delegate = self
        let item = Item(filename: "Download")
        item.download = download
        item.observation = download.progress.observe(\.fractionCompleted) { [weak item] progress, _ in
            let value = progress.fractionCompleted
            Task { @MainActor in item?.progress = value }
        }
        items.insert(item, at: 0)
        isShowingList = true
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
        item.download?.cancel { _ in Task { @MainActor in Self.removePartial(partial) } }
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
        item.state = .finished
        item.progress = 1
        item.observation = nil
        save()
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let item = item(for: download) else { return }
        Self.removePartial(item.destination)
        item.state = .failed
        item.observation = nil
        save()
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
