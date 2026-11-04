import Foundation
import UniformTypeIdentifiers

/// Local files in tabs: PDFs, pictures, web pages, text, audio and video, which WebKit shows
/// itself. They come from the address bar (a path or file:// URL), drops on the sidebar, and
/// Finder (Open With, the Dock icon). Other kinds would only be downloaded again, so they're refused.
extension Browser {
    /// What Sail opens. scripts/bundle.sh registers the same list for Finder's Open With
    /// (the self-test checks that they match).
    nonisolated static let viewableTypes: [UTType] = [
        .pdf, .html, .svg, .png, .jpeg, .gif, .webP, .heic, .heif, .bmp, .tiff, .ico,
        UTType("public.avif") ?? .image,
        .plainText, .json,
        .mpeg4Movie, .quickTimeMovie, .mp3, .mpeg4Audio, .wav,
    ]

    /// Whether `url` is a file (not a folder) of a kind Sail shows. A symlink or Finder alias counts
    /// as what it points to.
    nonisolated static func canShow(file url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let url = (try? URL(resolvingAliasFileAt: url)) ?? url
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentTypeKey]),
              values.isDirectory != true else { return false }
        let type = values.contentType ?? UTType(filenameExtension: url.pathExtension) ?? .data
        // An .m3u playlist is text, but WebKit would try to play it as a stream.
        guard !type.conforms(to: .playlist) else { return false }
        return viewableTypes.contains { type.conforms(to: $0) }
    }

    /// Besides those, what a local page may link to and WebKit shows as it is: text of any kind
    /// (CSS, YAML, source code…), XML, web archives, other audio and video. Not RTF, which WebKit
    /// would show as its raw markup, nor playlists. Used for navigations and typed paths; drops and
    /// Finder stick to `viewableTypes`.
    nonisolated static func canLoad(file url: URL) -> Bool {
        if canShow(file: url) { return true }
        let url = (try? URL(resolvingAliasFileAt: url)) ?? url
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentTypeKey]),
              values.isDirectory != true, let type = values.contentType,
              ![UTType.rtf, .rtfd, .flatRTFD, .playlist].contains(where: { type.conforms(to: $0) }) else { return false }
        return [UTType.text, .xml, .webArchive, .audiovisualContent].contains { type.conforms(to: $0) }
    }

    /// A local file typed or pasted in the address bar, if it exists: a path ("/…" or "~/…"), with
    /// spaces, in quotes (Finder's Copy as Pathname in some apps), or with Terminal's backslash
    /// escapes ("a\ b.pdf"); or a file:// URL, also with plain spaces.
    nonisolated static func localFile(from text: String) -> URL? {
        var text = text
        if text.count >= 2, let quote = text.first, quote == "'" || quote == "\"", text.last == quote {
            text = String(text.dropFirst().dropLast())
        }
        var path: String
        var fragment: String?
        if text.lowercased().hasPrefix("file://") {
            if let url = URL(string: text), url.isFileURL, FileManager.default.fileExists(atPath: url.path) {
                return url
            }
            path = String(text.dropFirst(7))
            if path.lowercased().hasPrefix("localhost/") { path.removeFirst(9) }
            if let hash = path.firstIndex(of: "#") {
                fragment = String(path[path.index(after: hash)...])
                path = String(path[..<hash])
            }
            path = path.removingPercentEncoding ?? path
        } else if text.hasPrefix("/") || text.hasPrefix("~/") {
            path = (text as NSString).expandingTildeInPath
        } else {
            return nil
        }
        guard path.hasPrefix("/") else { return nil }
        let unescaped = path.replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
        guard let found = [path, unescaped].first(where: { FileManager.default.fileExists(atPath: $0) }) else { return nil }
        // A symlink or Finder alias opens what it points to (and gets read access to its folder).
        let url = (try? URL(resolvingAliasFileAt: URL(fileURLWithPath: found))) ?? URL(fileURLWithPath: found)
        guard let fragment, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.fragment = fragment  // "#page=3"
        return parts.url ?? url
    }

    /// Opens local files as tabs, at `target` (the end of Today if nil), the last one selected.
    /// A file already open in this Space is shown (moved to `target` if given, and reloaded in case
    /// it changed) rather than opened twice. Symlinks and aliases open what they point to. Returns
    /// the tabs; kinds Sail can't show are skipped, with a toast.
    @discardableResult
    func openFiles(_ urls: [URL], at target: DropTarget? = nil) -> [Tab] {
        var position = target
        var tabs: [Tab] = []
        var refused: [String] = []
        for url in urls.map({ ((try? URL(resolvingAliasFileAt: $0)) ?? $0).standardizedFileURL }) {
            guard Self.canShow(file: url) else {
                refused.append(url.lastPathComponent)
                continue
            }
            let tab: Tab
            if let open = space.allTabs.first(where: { $0.url?.isFileURL == true && $0.url?.standardizedFileURL.path == url.path }) {
                tab = open
                if let position { move(open, to: position) }
                let awake = open.webView != nil  // an asleep tab loads it fresh as it wakes
                select(open)
                if awake, Self.isEvicted(url) {
                    open.load(url)  // downloaded first
                } else if awake {
                    open.webView?.reload()
                }
            } else {
                tab = open(url)
                if let position { move(tab, to: position) }
            }
            // Dropped on a collapsed folder, or already open in one: the folder opens to show it.
            reveal(tab)
            // The next file goes just below this one.
            if position != nil {
                switch dropTarget(before: tab) {
                case .today(let index): position = .today(index: index + 1)
                case .pinned(let folder, let index): position = .pinned(folder: folder, index: index + 1)
                case .classSite(let item, let index): position = .classSite(item, index: index + 1)
                }
            }
            tabs.append(tab)
        }
        if !refused.isEmpty {
            let what = refused.count == 1 ? refused[0] : "\(refused.count) files"
            showToast("Sail can't show \(what)", symbol: "exclamationmark.triangle.fill")
        }
        return tabs
    }

    /// Files iCloud has moved off this Mac (Optimize Mac Storage) are only placeholders until
    /// something reads them.
    nonisolated static func isEvicted(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && info.st_flags & 0x4000_0000 != 0  // SF_DATALESS
    }

    /// Reads the start of an evicted file so iCloud downloads it (the read waits until it's here).
    /// The page's own process isn't left to do it.
    nonisolated static func download(_ url: URL) async {
        await Task.detached(priority: .userInitiated) {
            let handle = try? FileHandle(forReadingFrom: url)
            _ = try? handle?.read(upToCount: 1)
            try? handle?.close()
        }.value
    }
}
