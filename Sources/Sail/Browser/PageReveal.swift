import AppKit
import WebKit

/// A new tab starts covered. For later loads leave the old page up until the
/// replacement commits. Only the visible HTML document needs a brightness check.
@MainActor
final class PageReveal {
    // _WKRenderingProgressEvents: first visually nonempty layout, first
    // significant paint and first paint. A bare FirstLayout (bit 0) is too early.
    static let paintEvents: UInt = (1 << 1) | (1 << 2) | (1 << 6)

    private weak var view: SailWebView?
    private var generation = 0
    private enum Phase { case initial, firstPaintOnly, waitingForPaint, sampling, visible }
    private var phase = Phase.visible
    private var navigation: WKNavigation?
    private var slowSplash = false
    private var hasBackdrop = false
    private var originalBackground: CGColor?
    var guarding: Bool { phase != .visible }

    init(_ view: SailWebView) { self.view = view }

    private var enabled: Bool {
        guard let view, view.tab?.browser?.settings.preventWhiteFlashes != false else { return false }
        let appearance = view.appearance ?? NSApp.effectiveAppearance
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private var onScreen: Bool {
        guard let view else { return false }
        guard let tab = view.tab else { return !view.bounds.isEmpty }
        guard let browser = tab.browser else { return false }
        return tab.webView === view && (browser.visibleTabs.contains { $0 === tab } || browser.linkPeek === tab)
    }

    private func cover(_ view: SailWebView) {
        if !hasBackdrop, let holder = view.holder {
            hasBackdrop = true
            holder.wantsLayer = true
            originalBackground = holder.layer?.backgroundColor
            NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
                holder.layer?.backgroundColor = Theme.Palette.page.cgColor
            }
        }
        view.alphaValue = 0
    }

    func created() {
        guard let view else { return }
        WebKitInternals.set(view, "_setObservedRenderingProgressEvents:", Self.paintEvents)
        phase = .initial
        if enabled { cover(view) } else { view.alphaValue = 0 }
        // Some popups are filled by their opener and never commit. Never leave
        // those hidden. A pending request with no document can stay covered.
        after(2) { gate in
            if gate.view?.isLoading == false || !gate.enabled { gate.show() }
        }
        after(5) { $0.show() }
    }

    /// A slow request can stop or turn into a download after the initial timer.
    func stoppedLoading() {
        guard phase == .initial else { return }
        after(0.1) { gate in
            if gate.view?.isLoading == false { gate.show() }
        }
    }

    static func hasLateSplash(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "instagram.com" || host.hasSuffix(".instagram.com")
    }

    func committed(_ navigation: WKNavigation?, mime: String?, history: Bool) {
        guard let view else { return }
        // Don't replace WebKit's swipe snapshot or blank a restored live page.
        guard view.fullscreenState == .notInFullscreen, !history || phase == .initial else {
            show()
            return
        }
        let html = mime?.isEmpty != false || mime == "text/html" || mime == "application/xhtml+xml"
        let checkFrame = enabled && html && onScreen
        guard checkFrame || phase == .initial else { show(); return }

        generation += 1
        self.navigation = navigation
        slowSplash = Self.hasLateSplash(view.url?.host())
        if checkFrame {
            phase = .waitingForPaint
            cover(view)
            // If WebKit skips its private paint signal, sample anyway. In
            // particular, never wait for a slow subresource to finish loading.
            after(0.45) { $0.progress() }
        } else {
            // A new PDF, background tab or light page still waits for first paint.
            phase = .firstPaintOnly
            after(2) { $0.show() }
        }
    }

    func progress(finished: WKNavigation? = nil) {
        guard finished == nil || finished === navigation else { return }
        if phase == .firstPaintOnly { show(); return }
        guard phase == .waitingForPaint else { return }
        phase = .sampling
        // Only Instagram gets the longer window. Its splash can come after
        // an initially dark frame. Confirm it once before trusting that frame.
        after(slowSplash ? 0.460 : 0.220) { $0.show() }
        after(0.016) { $0.sample(index: 0) }
    }

    func failed(_ failed: WKNavigation?) {
        if navigation == nil || failed === navigation { show() }
    }

    /// Timers and snapshots from a previous document must never uncover this one.
    func show() {
        guard guarding else { return }
        generation += 1
        navigation = nil
        phase = .visible
        if hasBackdrop {
            view?.holder?.layer?.backgroundColor = originalBackground
            originalBackground = nil
            hasBackdrop = false
        }
        view?.alphaValue = 1
    }

    private func after(_ seconds: Double, _ action: @escaping @MainActor (PageReveal) -> Void) {
        let ticket = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.generation == ticket else { return }
            action(self)
        }
    }

    private func sample(index: Int) {
        guard let view, enabled, onScreen, view.fullscreenState == .notInFullscreen else { show(); return }
        if view.bounds.isEmpty {
            if index == 0 { after(0.040) { $0.sample(index: 1) } }
            return
        }
        let ticket = generation
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 16
        config.afterScreenUpdates = true
        view.takeSnapshot(with: config) { [weak self] image, _ in
            guard let self, self.generation == ticket else { return }
            let bright = image.map(Self.nearlyWhite) ?? true
            if self.slowSplash && index == 0 {
                self.after(0.070) { $0.sample(index: 1) }
            } else if !bright {
                self.show()
            } else if self.slowSplash && index < 4 {
                self.after(0.095) { $0.sample(index: index + 1) }
            } else if index == 0 {
                self.after(0.155) { $0.sample(index: 1) }
            }
            // Still bright? The fixed deadline releases genuinely light pages.
        }
    }

    /// A small logo or gray placeholder can sit on a bright loading screen.
    /// Only the decision survives this callback. No image is saved or logged.
    static func nearlyWhite(_ image: NSImage) -> Bool {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8,
                                     bytesPerRow: 64, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                        CGBitmapInfo.byteOrder32Big.rawValue),
              let data = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return true }
        bitmap.draw(cg, in: CGRect(x: 0, y: 0, width: 16, height: 12))
        var white = 0
        for i in stride(from: 0, to: 16 * 12 * 4, by: 4) {
            if min(data[i], data[i + 1], data[i + 2]) >= 220 || data[i + 3] < 128 { white += 1 }
        }
        return white >= 144
    }
}
