import AppKit
import Testing
import WebKit
@testable import Sail

/// No window, Browser, profile or network requests. Base URLs select the
/// appropriate timing policy for documents supplied entirely in memory.
@MainActor
@Suite(.serialized)
struct PageRevealTests {
    private func makeView() -> SailWebView {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = SailWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: config)
        view.appearance = NSAppearance(named: .darkAqua)
        view.pageReveal.created()
        return view
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test func preferencesAndHosts() throws {
        var settings = try JSONDecoder().decode(Settings.self, from: Data("{}".utf8))
        #expect(settings.preventWhiteFlashes)
        settings.preventWhiteFlashes = false
        let saved = try JSONEncoder().encode(settings)
        let restored = try JSONDecoder().decode(Settings.self, from: saved)
        #expect(!restored.preventWhiteFlashes)
        #expect(PageReveal.hasLateSplash("instagram.com"))
        #expect(PageReveal.hasLateSplash("WWW.Instagram.com"))
        #expect(!PageReveal.hasLateSplash("notinstagram.com"))
        #expect(!PageReveal.hasLateSplash("instagram.com.example.org"))
        #expect(!PageReveal.hasLateSplash(nil))
    }

    @Test func cancellationAndBypasses() async {
        let view = makeView()
        let delegate = TabDelegate()
        let gate = view.pageReveal
        gate.progress()
        #expect(view.alphaValue == 0)
        delegate.webView(view, didFailProvisionalNavigation: nil, withError: URLError(.cancelled))
        #expect(await waitUntil { !gate.guarding })
        #expect(view.alphaValue == 1)

        gate.committed(nil, mime: "text/html", history: true)
        #expect(!gate.guarding)
        gate.committed(nil, mime: "text/html", history: false)
        #expect(gate.guarding)
        #expect(view.hitTest(NSPoint(x: 10, y: 20)) == nil)
        gate.failed(nil)
        #expect(!gate.guarding)
        let pdf = makeView()
        pdf.pageReveal.committed(nil, mime: "application/pdf", history: false)
        #expect(pdf.alphaValue == 0)
        delegate.webView(pdf, renderingProgressDidChange: 1) // layout only
        #expect(pdf.alphaValue == 0)
        delegate.webView(pdf, renderingProgressDidChange: 1 << 6)
        #expect(pdf.alphaValue == 1)
        view.appearance = NSAppearance(named: .aqua)
        gate.committed(nil, mime: "text/html", history: false)
        #expect(!gate.guarding)
    }

    @Test func delayedSplashAndReusedView() async throws {
        let view = makeView()
        let delegate = TabDelegate()
        view.navigationDelegate = delegate
        defer { view.navigationDelegate = nil }
        var commits = 0
        delegate.didCommit = { _ in commits += 1 }
        func load(_ html: String, instagram: Bool = false) async throws {
            let count = commits
            let base = URL(string: instagram ? "https://www.instagram.com/" : "https://example.invalid/")
            view.loadHTMLString("<!doctype html>" + html, baseURL: base)
            try #require(await waitUntil { commits > count })
            #expect(view.pageReveal.guarding)
        }

        try await load("<style>html{background:#161616}</style>Dark")
        try #require(await waitUntil { !view.pageReveal.guarding })
        #expect(view.alphaValue == 1)
        // The first frame is dark. A bright splash follows, then dark CSS
        // arrives after the original 220 ms release time.
        try await load("""
            <style>html{background:#161616}</style><body>Test<script>
            setTimeout(()=>document.documentElement.style.background='#eee',45)
            setTimeout(()=>document.documentElement.style.background='#161616',330)
            </script>
            """, instagram: true)
        #expect(PageReveal.hasLateSplash(view.url?.host()))
        try await Task.sleep(for: .milliseconds(260))
        #expect(view.alphaValue == 0)
        let color = try await view.evaluateJavaScript("document.documentElement.style.backgroundColor") as? String
        #expect(color == "rgb(238, 238, 238)")
        try #require(await waitUntil { !view.pageReveal.guarding })
        let final = try await view.evaluateJavaScript("document.documentElement.style.backgroundColor") as? String
        #expect(final == "rgb(22, 22, 22)")

        try await load("<body>Light")
        try await Task.sleep(for: .milliseconds(110))
        try await load("<body>Light again")
        try await Task.sleep(for: .milliseconds(145))
        #expect(view.pageReveal.guarding) // old deadline already passed
        try #require(await waitUntil { !view.pageReveal.guarding })
        #expect(view.alphaValue == 1)

        try await load("<body>Light")
        view.appearance = NSAppearance(named: .aqua)
        #expect(await waitUntil { !view.pageReveal.guarding })
        #expect(!NSApp.isActive)
    }
}
