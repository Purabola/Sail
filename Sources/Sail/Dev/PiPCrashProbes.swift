import AppKit
import WebKit

// Picture in picture can't crash Sail (PLAN.md section 56): SAIL_PIP_CRASH_TEST=1, then quit.
// Rapid on/off, the crash's half-open PiP followed by the page dropping its video, and closing,
// sleeping or navigating a tab whose video is in PiP. Needs the window on screen (~25 s).

extension Browser {
    func runPiPCrashSelfTest(_ check: (Bool, String) -> Void) async {
        settings.autoPictureInPicture = false  // only the test toggles picture in picture
        NSApp.activate()
        NSWindow.browser?.makeKeyAndOrderFront(nil)
        PiPGuard.install()
        let unguarded = ProcessInfo.processInfo.environment["SAIL_PIP_NO_GUARD"] != nil
        check(PiPGuard.installed || unguarded, "picture in picture: the exit guard is installed on this WebKit")

        // A short sample video (no soundtrack), as in the main self-test: a file page's video
        // didn't load in Sail, and a live canvas stream can't go PiP.
        func playing() async -> Tab? {
            let tab = open(URL(string: "https://example.com/pip")!)
            for _ in 0..<40 where tab.isLoading || tab.webView == nil { try? await Task.sleep(for: .milliseconds(150)) }
            _ = try? await tab.webView?.callAsyncJavaScript("""
                const v = document.createElement('video');
                v.id = 'v'; v.src = 'https://interactive-examples.mdn.mozilla.net/media/cc0-videos/flower.mp4';
                v.loop = true; v.volume = 0.01; v.style.width = '480px';
                document.body.appendChild(v);
                await Promise.race([v.play(), new Promise(r => setTimeout(r, 4000))]);
                """, contentWorld: .page)
            for _ in 0..<30 where !tab.isPlayingVideo { try? await Task.sleep(for: .milliseconds(100)) }
            if !tab.isPlayingVideo {
                let state = try? await tab.webView?.evaluateJavaScript("(() => { const v = document.getElementById('v'); return [location.href, v && v.currentSrc, v && v.paused, v && v.readyState, v && v.networkState, v && v.error && v.error.code].join(' ') })()")
                print("[pip] test video not playing: \(state.map { "\($0)" } ?? "no page"); window \(NSWindow.browser != nil), page in window \(tab.webView?.window != nil), selected \(selectedTab === tab)")
            }
            return tab.isPlayingVideo ? tab : nil
        }
        func until(_ seconds: Double, _ done: () -> Bool) async {
            for _ in 0..<Int(seconds * 10) where !done() { try? await Task.sleep(for: .milliseconds(100)) }
        }
        func enter(_ tab: Tab) async -> Bool {
            for _ in 0..<2 where !tab.isInPictureInPicture {
                tab.pictureInPictureSettlesAt = nil
                tab.pictureInPicture(true)
                await until(3) { tab.isInPictureInPicture }
            }
            try? await Task.sleep(for: .milliseconds(800))  // the window finishes appearing
            return tab.isInPictureInPicture
        }

        guard let tab = await playing() else {
            check(false, "picture in picture: test video playing (needs the network)")
            return
        }

        // 1. On, off, on, off, on within 400 ms (what window and app switches did before the
        // crash): changes wait their turn, the last one wins, and WebKit's PiP is whole.
        for (index, on) in [true, false, true, false, true].enumerated() {
            if index > 0 { try? await Task.sleep(for: .milliseconds(100)) }
            tab.pictureInPicture(on)
        }
        await until(4) { tab.isInPictureInPicture && tab.pictureInPicturePending == nil }
        try? await Task.sleep(for: .milliseconds(800))
        let rapidOn = tab.isInPictureInPicture
        if !rapidOn, let webView = tab.webView {
            let mode = try? await webView.evaluateJavaScript("(() => { const v = document.getElementById('v'); return [v.webkitPresentationMode, v.paused, v.readyState, window.ready].join(' ') })()")
            print("[pip] not in PiP: can toggle \(WebKitInternals.get(webView, "_canTogglePictureInPicture").map(String.init) ?? "?"), page \(mode ?? "?")")
        }
        let healthy = PiPGuard.testHealthy()
        check(rapidOn && healthy == true,
              "picture in picture: rapid on/off/on settles on the last request with WebKit's PiP whole (in PiP \(rapidOn), presented \(healthy.map(String.init) ?? "no PiP found"))")

        // 2. The crash: WebKit's PiP half open (video view no longer presented), then the page
        // drops its video (WebKit's exit without animation). Without the guard Sail aborts here.
        let repairsBefore = PiPGuard.repairs
        let restore = PiPGuard.testMakeStale()
        let broke = restore != nil
        let stale = PiPGuard.testHealthy()
        // WebKit leaves without animation when the page can't be seen: hide the tab, then the
        // page takes its video back (as YouTube does when it swaps videos).
        let cover = open(URL(string: "about:blank")!)
        try? await Task.sleep(for: .milliseconds(600))
        let hidden = tab.webView?.window == nil
        _ = try? await tab.webView?.evaluateJavaScript("document.getElementById('v').webkitSetPresentationMode('inline'); 1")
        await until(2) { PiPGuard.repairs > repairsBefore }
        if PiPGuard.repairs == repairsBefore {
            _ = try? await tab.webView?.evaluateJavaScript("document.getElementById('v').remove(); 1")
            await until(2) { PiPGuard.repairs > repairsBefore }
        }
        print("[pip] half-open exit: page hidden \(hidden), guard stepped in \(PiPGuard.repairs - repairsBefore)×")
        await until(2) { !tab.isInPictureInPicture }
        try? await Task.sleep(for: .milliseconds(500))
        check(broke && PiPGuard.repairs > repairsBefore && !tab.isInPictureInPicture,
              "picture in picture: the page dropping its video from a half-open PiP doesn't crash Sail (made half open \(broke), presented after \(stale.map(String.init) ?? "no PiP"), guard stepped in \(PiPGuard.repairs - repairsBefore)×, still in PiP \(tab.isInPictureInPicture))")
        restore?()
        close(tab, discard: true)
        close(cover, discard: true)
        try? await Task.sleep(for: .seconds(1))

        // 3–5. Closing, sleeping and navigating a tab whose video is in picture in picture.
        for action in ["closing", "sleeping", "navigating"] {
            guard let tab = await playing() else {
                check(false, "picture in picture: \(action) — test video playing")
                continue
            }
            try? await Task.sleep(for: .seconds(1))  // the last tab's PiP finishes closing
            let entered = await enter(tab)
            if !entered, let webView = tab.webView {
                print("[pip] \(action): didn't enter (can toggle \(WebKitInternals.get(webView, "_canTogglePictureInPicture").map(String.init) ?? "?"), playing \(tab.isPlayingVideo))")
            }
            switch action {
            case "closing": close(tab, discard: true)
            case "sleeping": tab.sleep()
            default: tab.webView?.loadHTMLString("<title>after</title><p>moved on</p>", baseURL: nil)
            }
            try? await Task.sleep(for: .seconds(1.5))
            let left = !tab.isInPictureInPicture
            check(entered && left, "picture in picture: \(action) a tab whose video is in PiP ends the PiP without crashing (entered \(entered), PiP gone \(left))")
            if action != "closing" { close(tab, discard: true) }
        }
        try? await Task.sleep(for: .milliseconds(500))
    }
}
