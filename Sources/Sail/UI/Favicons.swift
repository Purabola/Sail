import AppKit
import WebKit
import Observation

/// Site icons, one 32×32 PNG per site in `Application Support/Sail/Favicons`.
/// All of them are loaded at launch (a few KB each); new ones are fetched after a page loads.
@MainActor @Observable
final class FaviconStore {
    private var images: [String: NSImage] = [:]
    @ObservationIgnored private var fetching: Set<String> = []
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let session = URLSession(configuration: .ephemeral)

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "png" {
            if let image = NSImage(contentsOf: file) {
                images[file.deletingPathExtension().lastPathComponent] = image
            }
        }
    }

    func image(for url: URL?) -> NSImage? {
        guard let host = Self.key(for: url) else { return nil }
        return images[host]
    }

    /// Called when a page finishes loading. Asks the page for its icon, downloads it once per site.
    func update(from webView: WKWebView) {
        guard let host = Self.key(for: webView.url), images[host] == nil, !fetching.contains(host) else { return }
        fetching.insert(host)
        Task {
            defer { fetching.remove(host) }
            let script = """
            const links = [...document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]')];
            const pick = links.find(l => l.rel.includes('apple-touch-icon'))
              || links.find(l => (l.sizes && l.sizes.value || '').match(/(32|48|64|96|128|192)/))
              || links[0];
            return pick ? pick.href : new URL('/favicon.ico', location.origin).href;
            """
            guard let href = try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient) as? String,
                  let iconURL = URL(string: href),
                  let (data, _) = try? await session.data(from: iconURL),
                  let source = NSImage(data: data), source.isValid,
                  let png = Self.resized(source, to: 32) else { return }
            try? png.write(to: directory.appendingPathComponent("\(host).png"))
            images[host] = NSImage(data: png)
        }
    }

    private static func key(for url: URL?) -> String? {
        guard let host = url?.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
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
