import AppKit
import WebKit
import Observation

/// Site icons, one 32×32 PNG per site in `Application Support/Sail/Favicons`.
/// Each file is read the first time a view asks for it (launch only lists the folder), and files
/// not rewritten for 180 days are deleted at launch (a site still in use fetches its icon again).
/// Each icon is observed on its own, so a new icon redraws only the views that show it (PLAN.md §71).
/// New ones are fetched after a page loads.
///
/// Some sites use a different icon per section on one host (docs.google.com: Docs, Sheets,
/// Slides, Forms). So each page's icon address is compared with the site's: when it differs, the
/// icon is also kept for that first path segment ("docs.google.com@spreadsheets.png") and used for
/// pages there. Sites with one icon still store one file.
@MainActor @Observable
final class FaviconStore {
    /// One icon, observed on its own: a new icon redraws the rows that show it, not every icon.
    @MainActor @Observable
    final class Slot {
        var image: NSImage?
        init(_ image: NSImage?) { self.image = image }
    }

    /// Icons with a file on disk (keys, "host" or "host/section"). Nothing decoded until asked for.
    @ObservationIgnored private var known: Set<String> = []
    @ObservationIgnored private var slots: [String: Slot] = [:]
    /// Where each stored icon came from, to tell whether a page's icon differs from its site's.
    @ObservationIgnored private var sources: [String: String] = [:]
    /// Site sections already checked this session (one small script per section, not per page).
    @ObservationIgnored private var checked: Set<String> = []
    @ObservationIgnored private var fetching: Set<String> = []
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let session = URLSession(configuration: .ephemeral)

    private var sourcesFile: URL { directory.appendingPathComponent("sources.json") }

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let oldest = Date.now.addingTimeInterval(-Self.keepDays * 24 * 3600)
        var pruned: [String] = []
        for file in files where file.pathExtension == "png" {
            let key = file.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "@", with: "/")
            if let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, modified < oldest {
                try? FileManager.default.removeItem(at: file)
                pruned.append(key)
            } else {
                known.insert(key)
            }
        }
        if let data = try? Data(contentsOf: sourcesFile),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            sources = saved
        }
        if !pruned.isEmpty {
            for key in pruned { sources[key] = nil }
            saveSources()
        }
    }

    /// Icon files older than this are deleted at launch.
    static let keepDays: Double = 180

    func image(for url: URL?) -> NSImage? {
        guard let host = Self.key(for: url) else { return nil }
        // Both slots are read, so a section icon that arrives later still redraws the view.
        if let section = Self.sectionKey(for: url, host: host), let image = slot(section).image { return image }
        return slot(host).image
    }

    /// The slot for `key`, created (and its file read, if there is one) on first use. Creating it
    /// changes nothing observed, so this is safe inside a view's body.
    private func slot(_ key: String) -> Slot {
        if let slot = slots[key] { return slot }
        let slot = Slot(known.contains(key) ? NSImage(contentsOf: file(for: key)) : nil)
        slots[key] = slot
        return slot
    }

    private func has(_ key: String) -> Bool { known.contains(key) }

    /// Called when a page finishes loading. Asks the page for its icon and downloads it when the
    /// site (or this section of it) doesn't have that icon yet.
    func update(from webView: WKWebView) {
        let url = webView.url
        guard let host = Self.key(for: url) else { return }
        let section = Self.sectionKey(for: url, host: host)
        let checkKey = section ?? host
        guard !checked.contains(checkKey), !fetching.contains(checkKey) else { return }
        fetching.insert(checkKey)
        Task {
            defer { fetching.remove(checkKey) }
            let script = """
            const links = [...document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]')];
            const pick = links.find(l => l.rel.includes('apple-touch-icon'))
              || links.find(l => (l.sizes && l.sizes.value || '').match(/(32|48|64|96|128|192)/))
              || links[0];
            return pick ? pick.href : new URL('/favicon.ico', location.origin).href;
            """
            guard let href = try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient) as? String else { return }
            checked.insert(checkKey)
            // Where this icon belongs: the site itself (first icon seen, or the same as the site's),
            // or just this section when it differs.
            let key: String
            if !has(host) || sources[host] == nil || sources[host] == href || section == nil {
                key = host
                if let section, has(section) { remove(section) }  // section now matches the site
            } else {
                key = section!
            }
            guard !has(key) || sources[key] != href, let iconURL = URL(string: href),
                  let (data, _) = try? await session.data(from: iconURL),
                  let source = NSImage(data: data), source.isValid,
                  let png = Self.resized(source, to: 32) else { return }
            try? png.write(to: file(for: key))
            known.insert(key)
            slot(key).image = NSImage(data: png)
            sources[key] = href
            saveSources()
        }
    }

    private func remove(_ key: String) {
        known.remove(key)
        slots[key]?.image = nil
        sources[key] = nil
        try? FileManager.default.removeItem(at: file(for: key))
        saveSources()
    }

    private func file(for key: String) -> URL {
        directory.appendingPathComponent(key.replacingOccurrences(of: "/", with: "@") + ".png")
    }

    private func saveSources() {
        if let data = try? JSONEncoder().encode(sources) { try? data.write(to: sourcesFile, options: .atomic) }
    }

    private static func key(for url: URL?) -> String? {
        guard let host = url?.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// "host/segment" for the URL's first path segment ("docs.google.com/spreadsheets").
    private static func sectionKey(for url: URL?, host: String) -> String? {
        guard let first = url?.pathComponents.dropFirst().first else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let segment = String(first.unicodeScalars.filter(allowed.contains).prefix(40))
        return segment.isEmpty ? nil : "\(host)/\(segment)"
    }

    private static func resized(_ image: NSImage, to side: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
