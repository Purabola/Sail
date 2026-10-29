import AppKit
import CoreServices
import QuickLookThumbnailing
import UniformTypeIdentifiers
import WebKit

/// When a page asks for a file (an upload button), Sail first offers what you most likely want:
/// what's on the clipboard (a screenshot, an image copied from a page, files copied in Finder) and
/// the 3 files you saved most recently, with Finder one click (or Return) away. Folder pickers go
/// straight to Finder. Settings › General can turn it off.
@MainActor @Observable
final class UploadChooser {
    enum Choice: Equatable {
        case clipboard
        case recent(URL)
        case finder
        case cancel
    }

    let site: String
    let filter: UploadFilter
    let multiple: Bool
    private(set) var clipboard: ClipboardOffer?
    private(set) var recents: [RecentFile] = []
    /// Thumbnails, filled in after the sheet shows (until then, the file's icon).
    private(set) var thumbnails: [URL: NSImage] = [:]
    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private var changeCount = -1
    @ObservationIgnored var finish: (Choice) -> Void = { _ in }

    /// Self-test only: a private pasteboard and made-up recent files instead of yours, and an
    /// answer instead of the sheet.
    static var testPasteboard: NSPasteboard?
    static var testRecents: [URL]?
    static var testPick: ((UploadChooser) -> Choice)?

    init(site: String, filter: UploadFilter, multiple: Bool, pasteboard: NSPasteboard) {
        self.site = site
        self.filter = filter
        self.multiple = multiple
        self.pasteboard = pasteboard
    }

    var hasOffers: Bool { clipboard != nil || !recents.isEmpty }

    /// Looks at the clipboard (its types only, so macOS doesn't ask) and finds recent files, other
    /// than `excluding` (Sail's own unfinished downloads).
    func load(excluding: Set<String> = []) async {
        refreshClipboard()
        let filter = filter
        if let urls = Self.testRecents {
            recents = RecentFile.pick(urls.compactMap { RecentFile(url: $0, date: nil) }, filter: filter, excluding: excluding)
        } else {
            recents = await Task.detached(priority: .userInitiated) { RecentFile.find(filter: filter, excluding: excluding) }.value
        }
    }

    /// Something copied while the sheet is open shows up (on ⌘V, Edit › Paste, or the sheet
    /// becoming key again); types only, as above.
    func refreshClipboard() {
        guard pasteboard.changeCount != changeCount else { return }
        changeCount = pasteboard.changeCount
        clipboard = ClipboardOffer.detect(pasteboard, filter: filter)
    }

    func loadThumbnails() {
        for file in recents where !file.isDataless {
            let request = QLThumbnailGenerator.Request(fileAt: file.url, size: CGSize(width: 40, height: 40),
                                                       scale: 2, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] thumbnail, _ in
                guard let image = thumbnail?.nsImage else { return }
                Task { @MainActor in self?.thumbnails[file.url] = image }
            }
        }
    }

    /// The files to hand the page for `choice`, nil to show Finder instead (or nothing, cancelled).
    func files(for choice: Choice) -> [URL]? {
        switch choice {
        case .recent(let url): return [url]
        case .clipboard:
            refreshClipboard()
            let files = clipboard.flatMap { $0.take(from: pasteboard, filter: filter) } ?? []
            return files.isEmpty ? nil : Array(files.prefix(multiple ? files.count : 1))
        case .finder, .cancel: return nil
        }
    }

    // MARK: Asking

    /// What WebKit's upload request turns into: the chooser if there's something to offer,
    /// otherwise (or for a folder picker) the usual Finder panel.
    /// No window (a tab not on screen): Finder right away, from WebKit's own call, since a modal
    /// panel run from inside a Task would hold up everything else queued on the main thread.
    static func offer(for parameters: WKOpenPanelParameters, site: String, window: NSWindow?, enabled: Bool,
                      excluding: Set<String>, completion: @escaping @MainActor ([URL]?) -> Void) {
        let finder = { finderPanel(parameters, window: window, completion: completion) }
        guard enabled, !parameters.allowsDirectories, window != nil || testPick != nil else { return finder() }
        let chooser = UploadChooser(site: site, filter: UploadFilter(parameters), multiple: parameters.allowsMultipleSelection,
                                    pasteboard: testPasteboard ?? .general)
        Task { @MainActor in
            await chooser.load(excluding: excluding)
            guard chooser.hasOffers else { return finder() }
            if let testPick {
                let choice = testPick(chooser)
                if choice == .cancel { return completion(nil) }
                if let files = chooser.files(for: choice) { return completion(files) }
                return completion(nil)
            }
            guard let window, window.attachedSheet == nil else { return finder() }
            chooser.loadThumbnails()
            // `files` were read when you chose (inside the paste action, for ⌘V).
            UploadChooserPanel.present(chooser, on: window) { choice, files in
                switch choice {
                case .cancel: completion(nil)
                case .finder: finder()
                default:
                    if let files { completion(files) } else { finder() }
                }
            }
        }
    }

    static func finderPanel(_ parameters: WKOpenPanelParameters, window: NSWindow?,
                            completion: @escaping @MainActor ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.prompt = "Upload"
        if let window {
            panel.beginSheetModal(for: window) { response in completion(response == .OK ? panel.urls : nil) }
        } else {
            completion(panel.runModal() == .OK ? panel.urls : nil)
        }
    }
}

/// What a page's `accept` allows: extensions and types (image/* is any image). Empty: anything.
struct UploadFilter: Equatable {
    var extensions: Set<String> = []
    var types: [UTType] = []

    var acceptsAll: Bool { extensions.isEmpty && types.isEmpty }

    init(extensions: [String] = [], mimeTypes: [String] = []) {
        self.extensions = Set(extensions.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased() }
            .filter { !$0.isEmpty })
        types = mimeTypes.compactMap { mime in
            switch mime.lowercased() {
            case "image/*": .image
            case "video/*": .movie
            case "audio/*": .audio
            case "text/*": .text
            default: UTType(mimeType: mime.lowercased())
            }
        }
    }

    /// From WebKit's request (its `accept`, which the public API doesn't show).
    init(_ parameters: WKOpenPanelParameters) {
        func strings(_ key: String) -> [String] {
            parameters.responds(to: Selector((key))) ? (parameters.value(forKey: key) as? [String] ?? []) : []
        }
        self.init(extensions: strings("_acceptedFileExtensions"), mimeTypes: strings("_acceptedMIMETypes"))
    }

    func accepts(_ url: URL) -> Bool {
        if acceptsAll || extensions.contains(url.pathExtension.lowercased()) { return true }
        return UTType(filenameExtension: url.pathExtension).map(accepts) ?? false
    }

    func accepts(_ type: UTType) -> Bool {
        acceptsAll || types.contains { type.conforms(to: $0) }
            || type.tags[.filenameExtension]?.contains { extensions.contains($0.lowercased()) } == true
    }
}

/// What's on the clipboard that could be uploaded. Found from the clipboard's types alone (macOS
/// doesn't ask about that); the contents are only read when you choose it, or ⌘V (which macOS
/// counts as pasting, so it never asks).
struct ClipboardOffer: Equatable {
    enum Kind: Equatable {
        case files(Int)
        case image
        case pdf
    }
    var kind: Kind
    /// Names and a picture, when reading the clipboard won't make macOS ask (you've set Sail to
    /// Always Allow in System Settings › Privacy & Security › Paste from Other Apps).
    var names: [String] = []
    var preview: NSImage?

    static let imageTypes: [NSPasteboard.PasteboardType] = [.png, NSPasteboard.PasteboardType("public.jpeg"),
                                                            NSPasteboard.PasteboardType("public.heic"), .tiff]

    static func detect(_ pasteboard: NSPasteboard, filter: UploadFilter) -> ClipboardOffer? {
        let items = pasteboard.pasteboardItems ?? []
        let types = Set(items.flatMap(\.types))
        let readable = pasteboard.name != .general || pasteboard.accessBehavior == .alwaysAllow
        let files = items.filter { $0.types.contains(.fileURL) }.count
        var offer: ClipboardOffer
        if files > 0 {
            offer = ClipboardOffer(kind: .files(files))
            if readable {
                let urls = fileURLs(pasteboard).filter(filter.accepts)
                guard !urls.isEmpty else { return nil }
                offer.names = urls.map(\.lastPathComponent)
                offer.preview = urls.count == 1 ? NSWorkspace.shared.icon(forFile: urls[0].path) : nil
            }
        } else if imageTypes.contains(where: types.contains), filter.accepts(.png) || filter.accepts(.jpeg) {
            offer = ClipboardOffer(kind: .image)
            if readable { offer.preview = NSImage(pasteboard: pasteboard) }
        } else if types.contains(.pdf), filter.accepts(.pdf) {
            offer = ClipboardOffer(kind: .pdf)
        } else {
            return nil
        }
        return offer
    }

    private static func fileURLs(_ pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    /// Reads the clipboard: Finder's files as they are; an image or PDF saved to a file first
    /// (PNG, or JPEG if that's all the site takes).
    func take(from pasteboard: NSPasteboard, filter: UploadFilter) -> [URL]? {
        switch kind {
        case .files:
            return Self.fileURLs(pasteboard).filter(filter.accepts)
        case .pdf:
            return pasteboard.data(forType: .pdf).flatMap { Self.save($0, ext: "pdf", name: "Pasted PDF") }.map { [$0] }
        case .image:
            let jpeg = NSPasteboard.PasteboardType("public.jpeg")
            let data: Data?, ext: String
            if filter.accepts(.png), let png = pasteboard.data(forType: .png) {
                (data, ext) = (png, "png")
            } else if filter.accepts(.jpeg), let jpg = pasteboard.data(forType: jpeg) {
                (data, ext) = (jpg, "jpg")
            } else if let image = NSImage(pasteboard: pasteboard), let tiff = image.tiffRepresentation,
                      let bitmap = NSBitmapImageRep(data: tiff) {
                let png = filter.accepts(.png)
                (data, ext) = (bitmap.representation(using: png ? .png : .jpeg, properties: png ? [:] : [.compressionFactor: 0.9]),
                               png ? "png" : "jpg")
            } else {
                return nil
            }
            return data.flatMap { Self.save($0, ext: ext, name: "Pasted Image") }.map { [$0] }
        }
    }

    /// Pasted images live in a temporary folder until the page has read them; ones from earlier
    /// days are cleared out as new ones are added.
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Sail Uploads", isDirectory: true)

    private static func save(_ data: Data, ext: String, name: String) -> URL? {
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let dayAgo = Date().addingTimeInterval(-86_400)
        for old in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        where ((try? old.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) < dayAgo {
            try? manager.removeItem(at: old)
        }
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"  // like a screenshot's name
        let stamp = format.string(from: Date())
        var url = folder.appendingPathComponent("\(name) \(stamp).\(ext)")
        var n = 2
        while manager.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(stamp) \(n).\(ext)")
            n += 1
        }
        return (try? data.write(to: url)) == nil ? nil : url
    }
}

/// A file you saved lately: downloads and screenshots wherever they've since been filed (Spotlight
/// keeps where a download came from), and whatever just arrived in Downloads or on the Desktop.
struct RecentFile: Equatable, Identifiable {
    var url: URL
    var date: Date
    var isDataless: Bool

    var id: URL { url }
    var name: String { url.lastPathComponent }
    var folder: String { FileManager.default.displayName(atPath: url.deletingLastPathComponent().path) }

    static let days = 7
    static let count = 3
    /// Never offered: installers and half-finished downloads.
    private static let skipped: Set<String> = ["dmg", "pkg", "mpkg", "iso", "app", "xip", "crdownload", "download",
                                               "part", "partial", "tmp"]

    /// A regular file worth offering, with when it arrived (`date`, or when it was added to its folder).
    init?(url: URL, date: Date?) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isHiddenKey, .isPackageKey, .addedToDirectoryDateKey,
                                         .creationDateKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
              values.isHidden != true, values.isPackage != true, (values.fileSize ?? 0) > 0,
              !Self.skipped.contains(url.pathExtension.lowercased()) else { return nil }
        let path = url.path
        if path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { return nil }
        if path.contains("/Library/"), !path.contains("/Library/Mobile Documents/") { return nil }
        self.url = url
        self.date = date ?? values.addedToDirectoryDate ?? values.creationDate ?? .distantPast
        var info = stat()
        isDataless = stat(path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
    }

    /// The newest few the page takes, one per file.
    static func pick(_ files: [RecentFile], filter: UploadFilter, excluding: Set<String> = []) -> [RecentFile] {
        var seen = excluding
        return files.filter { filter.accepts($0.url) }
            .sorted { $0.date > $1.date }
            .filter { seen.insert($0.url.resolvingSymlinksInPath().path).inserted }
            .prefix(count).map { $0 }
    }

    /// Searches (off the main thread; about 0.2 s): Spotlight for downloads and screenshots added
    /// to any folder this week, plus a look in Downloads (and its folders) and on the Desktop.
    static func find(filter: UploadFilter, excluding: Set<String> = [], now: Date = Date()) -> [RecentFile] {
        let since = now.addingTimeInterval(-Double(days) * 86_400)
        var found: [RecentFile] = []
        let seconds = Int(now.timeIntervalSince(since))
        let query = "kMDItemDateAdded >= $time.now(-\(seconds)) && (kMDItemWhereFroms == \"*\" || kMDItemIsScreenCapture == 1)"
        if let search = MDQueryCreate(kCFAllocatorDefault, query as CFString, [kMDItemPath, kMDItemDateAdded] as CFArray, nil) {
            MDQuerySetSearchScope(search, [NSHomeDirectory()] as CFArray, 0)
            MDQuerySetMaxCount(search, 400)
            if MDQueryExecute(search, CFOptionFlags(kMDQuerySynchronous.rawValue)) {
                for index in 0..<MDQueryGetResultCount(search) {
                    guard let raw = MDQueryGetResultAtIndex(search, index) else { continue }
                    let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
                    guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String else { continue }
                    let added = MDItemCopyAttribute(item, kMDItemDateAdded) as? Date
                    if let file = RecentFile(url: URL(fileURLWithPath: path), date: added) { found.append(file) }
                }
            }
        }
        let manager = FileManager.default
        let downloads = manager.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let desktop = manager.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        func list(_ folder: URL) -> [URL] {
            (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.addedToDirectoryDateKey, .isDirectoryKey],
                                              options: [.skipsHiddenFiles])) ?? []
        }
        let inDownloads = list(downloads)
        let subfolders = inDownloads.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            && $0.pathExtension.isEmpty }
        for url in inDownloads + subfolders.flatMap(list) + list(desktop) {
            if let file = RecentFile(url: url, date: nil), file.date >= since { found.append(file) }
        }
        return pick(found, filter: filter, excluding: excluding)
    }
}
