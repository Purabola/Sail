import AppKit
import WebKit
import Observation

/// Site icons, one 32×32 PNG per site in `Application Support/Sail/Favicons`.
/// All of them are loaded at launch (a few KB each); new ones are fetched after a page loads.
///
/// Some sites use a different icon per section on one host (docs.google.com: Docs, Sheets,
/// Slides, Forms). So each page's icon address is compared with the site's: when it differs, the
/// icon is also kept for that first path segment ("docs.google.com@spreadsheets.png") and used for
/// pages there. Sites with one icon still store one file.
@MainActor @Observable
final class FaviconStore {
    private var images: [String: NSImage] = [:]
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
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "png" {
            if let image = NSImage(contentsOf: file) {
                images[file.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "@", with: "/")] = image
            }
        }
        if let data = try? Data(contentsOf: sourcesFile),
           let saved = try? JSONDecoder().decode([String: String].self, from: data) {
            sources = saved
        }
    }

    func image(for url: URL?) -> NSImage? {
        guard let host = Self.key(for: url) else { return nil }
        if let section = Self.sectionKey(for: url, host: host), let image = images[section] { return image }
        return images[host]
    }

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
            if images[host] == nil || sources[host] == nil || sources[host] == href || section == nil {
                key = host
                if let section, images[section] != nil { remove(section) }  // section now matches the site
            } else {
                key = section!
            }
            guard images[key] == nil || sources[key] != href, let iconURL = URL(string: href),
                  let (data, _) = try? await session.data(from: iconURL),
                  let source = NSImage(data: data), source.isValid,
                  let png = Self.resized(source, to: 32) else { return }
            try? png.write(to: file(for: key))
            images[key] = NSImage(data: png)
            sources[key] = href
            saveSources()
        }
    }

    private func remove(_ key: String) {
        images[key] = nil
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
