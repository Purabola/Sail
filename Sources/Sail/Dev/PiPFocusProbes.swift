import AppKit
import WebKit

// Auto picture in picture follows whether you can see the window (PLAN.md section 55), not
// which app has the keyboard: SAIL_PIP_FOCUS_TEST=1, then quit. Needs the window on screen.

extension Browser {
    func runPiPFocusSelfTest(_ check: (Bool, String) -> Void) async {
        let page = FileManager.default.temporaryDirectory.appendingPathComponent("sail-pip-\(UUID().uuidString.prefix(8)).html")
        try? PiPFocusTestPage.html.write(to: page, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: page) }
        settings.autoPictureInPicture = true
        NSApp.activate()
        let window = NSWindow.browser
        window?.makeKeyAndOrderFront(nil)
        let tab = open(page)
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(150))
            if tab.title == "pip test" { break }
        }
        _ = try? await tab.webView?.evaluateJavaScript("document.getElementById('v').play(); 1")
        for _ in 0..<30 where !tab.isPlayingVideo { try? await Task.sleep(for: .milliseconds(100)) }
        guard tab.isPlayingVideo, let window else {
            check(false, "auto picture in picture: test video playing (playing \(tab.isPlayingVideo), window \(window != nil))")
            close(tab, discard: true)
            return
        }

        // 1. Sail stops being the active app (as when you click an app on another display), the
        // window still in plain sight: the video stays in the page.
        testActsInactive = true
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        try? await Task.sleep(for: .seconds(1.2))
        let inactive = testActsInactive
        let showing = browserWindowShowing
        let stayed = !autoPictureInPictureTabs.contains(tab.id)
        check(inactive && showing && stayed,
              "auto picture in picture: another app taking the keyboard while Sail's window is still visible leaves the video in the page (inactive \(inactive), window showing \(showing), stayed \(stayed))")

        // 2. The window goes out of sight (minimized): the video floats.
        window.miniaturize(nil)
        for _ in 0..<30 where !autoPictureInPictureTabs.contains(tab.id) { try? await Task.sleep(for: .milliseconds(100)) }
        let floated = autoPictureInPictureTabs.contains(tab.id)
        check(floated, "auto picture in picture: the window going out of sight floats the playing video (floated \(floated), showing \(browserWindowShowing))")

        // 3. It comes back (still another app in front, then Sail too): the video goes back.
        window.deminiaturize(nil)
        for _ in 0..<30 where autoPictureInPictureTabs.contains(tab.id) { try? await Task.sleep(for: .milliseconds(100)) }
        let back = !autoPictureInPictureTabs.contains(tab.id)
        testActsInactive = false
        NSApp.activate()
        check(back, "auto picture in picture: the window showing again puts the video back (back \(back))")
        try? await Task.sleep(for: .seconds(1))
        close(tab, discard: true)
    }
}

enum PiPFocusTestPage {
    static let html = """
    <!doctype html><html><head><meta charset="utf-8"><title>pip test</title>
    <style>body { margin: 0; background: #234; } video { width: 480px; height: 270px; }</style></head><body>
    <video id="v" playsinline></video>
    <script>
    const canvas = document.createElement('canvas'); canvas.width = 320; canvas.height = 180;
    const g = canvas.getContext('2d'); let hue = 0;
    (function tick() { g.fillStyle = `hsl(${hue = (hue + 3) % 360}, 80%, 50%)`; g.fillRect(0, 0, 320, 180); requestAnimationFrame(tick); })();
    const v = document.getElementById('v'); v.srcObject = canvas.captureStream(30); v.volume = 1;
    </script></body></html>
    """
}
