import AppKit
import WebKit
import Observation

/// Downloads go straight to ~/Downloads (renamed "name 2.ext" etc. if the name is taken).
/// The last 50 are remembered across launches in `downloads.json` (names and places only).
@MainActor @Observable
final class Downloads: NSObject, WKDownloadDelegate {
    @MainActor @Observable
    final class Item: Identifiable {
        let id: UUID
        var filename: String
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

    init(file: URL? = nil) {
        self.file = file
        super.init()
        if let file, let data = try? Data(contentsOf: file),
           let records = try? JSONDecoder().decode([Record].self, from: data) {
            items = records.map(Item.init)
        }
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

    func reveal(_ item: Item) {
        guard let url = item.destination else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func open(_ item: Item) {
        guard let url = item.destination, item.state == .finished else { return }
        NSWorkspace.shared.open(url)
    }

    func cancel(_ item: Item) {
        item.download?.cancel { _ in }
        item.state = .failed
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
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let destination = uniqueURL(in: folder, for: suggestedFilename)
        if let item = item(for: download) {
            item.filename = destination.lastPathComponent
            item.destination = destination
            save()
        }
        return destination
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let item = item(for: download) else { return }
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

    /// Also skips names a running download already took (its file may not exist on disk yet).
    private func uniqueURL(in folder: URL, for name: String) -> URL {
        let taken = Set(items.filter { $0.state == .running }.compactMap { $0.destination?.path })
        return Self.uniqueURL(in: folder, for: name, taken: taken)
    }

    private static func uniqueURL(in folder: URL, for name: String, taken: Set<String>) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) || taken.contains(candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }
}
