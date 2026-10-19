import AppKit
import WebKit
import Observation

/// Downloads go straight to ~/Downloads (renamed "name 2.ext" etc. if the name is taken).
/// The list lives in memory for this session; the files are what matter.
@MainActor @Observable
final class Downloads: NSObject, WKDownloadDelegate {
    @MainActor @Observable
    final class Item: Identifiable {
        let id = UUID()
        var filename: String
        var destination: URL?
        var progress: Double = 0
        var state: State = .running
        @ObservationIgnored var download: WKDownload?
        @ObservationIgnored var observation: NSKeyValueObservation?

        enum State { case running, finished, failed }

        init(filename: String) { self.filename = filename }
    }

    private(set) var items: [Item] = []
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
    }

    func clearFinished() {
        items.removeAll { $0.state != .running }
    }

    private func item(for download: WKDownload) -> Item? {
        items.first { $0.download === download }
    }

    // MARK: WKDownloadDelegate

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let destination = Self.uniqueURL(in: folder, for: suggestedFilename)
        if let item = item(for: download) {
            item.filename = destination.lastPathComponent
            item.destination = destination
        }
        return destination
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let item = item(for: download) else { return }
        item.state = .finished
        item.progress = 1
        item.observation = nil
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let item = item(for: download) else { return }
        item.state = .failed
        item.observation = nil
    }

    private static func uniqueURL(in folder: URL, for name: String) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }
}
