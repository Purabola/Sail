import AppKit
import WebKit

// Experiment (SAIL_FULLSCREEN_EXPERIMENT=1): what each suspect does to a video in full screen.
// Prints observations only; no PASS/FAIL. Local test page, then quits.

extension Browser {
    func runFullscreenExperiment() async {
        let page = FileManager.default.temporaryDirectory.appendingPathComponent("sail-fsx-\(UUID().uuidString.prefix(8)).html")
        try? FullscreenTestPage.html.write(to: page, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: page) }
        NSApp.activate()
        let window = NSWindow.browser
        window?.level = .floating
        window?.orderFrontRegardless()
        window?.makeKeyAndOrderFront(nil)
        if let address = ProcessInfo.processInfo.environment["SAIL_FSX_YOUTUBE"], let url = URL(string: address) {
            await youTubePauseExperiment(url)
            return
        }
        let tab = open(URL(string: page.absoluteString + "?x")!)
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(150))
            if tab.title.hasPrefix("fullscreen test") { break }
        }
        try? await Task.sleep(for: .seconds(1))

        func report(_ label: String) async {
            print("[fsx] \(label): \(await FullscreenExperiment.snapshot(tab, label: label))")
            fflush(stdout)
        }
        func enter(_ label: String) async -> Bool {
            let ok = await FullscreenProbe.enter(tab)
            if !ok { print("[fsx] \(label): didn't enter (\(FullscreenProbe.describe(tab)))") }
            return ok
        }
        func leave() async {
            if tab.webView?.fullscreenState != .notInFullscreen { await FullscreenProbe.exitFromPage(tab) }
            if !FullscreenProbe.fullscreenWindows.isEmpty {
                print("[fsx]   leftover full-screen windows: \(FullscreenProbe.fullscreenWindows.map { "\(type(of: $0)) #\($0.windowNumber)" })")
            }
            try? await Task.sleep(for: .milliseconds(500))
        }

        await report("inline")
        if let hold = ProcessInfo.processInfo.environment["SAIL_FSX_HOLD"].flatMap(Double.init) {
            if await enter("hold") {
                await report("hold start")
                // ⌃⌥⌘M (Mark Full-Screen Problem) as the keyboard sends it, to WebKit's window.
                try? await Task.sleep(for: .seconds(2))
                if let window = NSApp.keyWindow {
                    print("[fsx] sending ⌃⌥⌘M to \(type(of: window))")
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.control, .option, .command],
                                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                        context: nil, characters: "m", charactersIgnoringModifiers: "m", isARepeat: false, keyCode: 46) {
                            NSApp.sendEvent(event)
                        }
                    }
                }
                try? await Task.sleep(for: .seconds(hold))
                await report("hold end")
                await leave()
            }
            close(tab, discard: true)
            return
        }
        if await enter("baseline") { await report("baseline in full screen"); await leave(); await report("baseline back") }

        if await enter("re-activate") {
            activate(tab)
            try? await Task.sleep(for: .seconds(1))
            await report("after activate(same tab)")
            await leave()
        }

        if await enter("app switch") {
            NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
            try? await Task.sleep(for: .seconds(1))
            await report("after didResignActive")
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            try? await Task.sleep(for: .seconds(1))
            await report("after didBecomeActive")
            await leave()
        }

        if await enter("pip false") {
            tab.pictureInPicture(false)
            try? await Task.sleep(for: .seconds(1))
            await report("after pictureInPicture(false)")
            await leave()
        }

        if await enter("gpu kill") {
            let gpu = FullscreenExperiment.gpuProcess(tab.webView)
            print("[fsx] GPU process \(gpu)")
            if gpu > 0 { kill(gpu, SIGKILL) }
            for wait in [1, 3] {
                try? await Task.sleep(for: .seconds(wait == 1 ? 1 : 2))
                await report("GPU process killed +\(wait) s")
            }
            await leave()
            await report("after GPU kill, back")
        }

        if await enter("webcontent kill") {
            let pid = (tab.webView?.value(forKey: "_webProcessIdentifier") as? Int32) ?? 0
            print("[fsx] WebContent \(pid)")
            if pid > 0 { kill(pid, SIGKILL) }
            for wait in [1, 3, 6] {
                try? await Task.sleep(for: .seconds(wait == 1 ? 1 : wait == 3 ? 2 : 3))
                await report("WebContent killed +\(wait) s")
            }
            await leave()
            await report("after WebContent kill, back")
        }
        close(tab, discard: true)
    }
}

extension Browser {
    /// YouTube in full screen, paused and resumed: what WebKit's views inside the page do.
    /// Writes "[fsx-step] <name>" to stdout at each step so a screenshot can be taken from outside.
    func youTubePauseExperiment(_ url: URL) async {
        let video = open(url)
        for _ in 0..<80 {
            try? await Task.sleep(for: .milliseconds(250))
            if (try? await video.webView?.evaluateJavaScript("!!document.querySelector('#movie_player video') && document.querySelector('#movie_player video').readyState >= 3")) as? Bool == true { break }
        }
        _ = try? await video.webView?.evaluateJavaScript("document.querySelector('#movie_player video').play(); 1")
        try? await Task.sleep(for: .seconds(3))
        _ = try? await video.webView?.evaluateJavaScript("document.querySelector('.ytp-fullscreen-button').click(); 1")
        guard await FullscreenProbe.waitForFullscreen(video) else {
            print("[fsx] YouTube didn't enter full screen (\(FullscreenProbe.describe(video)))")
            return
        }
        func step(_ name: String, wait: Double) async {
            print("[fsx-step] \(name) \(FullscreenDiagnostics.describe(video.webView))")
            fflush(stdout)
            FullscreenDiagnostics.shared.note("[fsx-step] \(name)")
            FullscreenDiagnostics.shared.mark()
            try? await Task.sleep(for: .seconds(wait))
        }
        await step("playing", wait: 3)
        _ = try? await video.webView?.evaluateJavaScript("document.querySelector('#movie_player video').pause(); 1")
        try? await Task.sleep(for: .seconds(1))
        await step("paused 1s", wait: 3)
        await step("paused 4s", wait: 3)
        _ = try? await video.webView?.evaluateJavaScript("document.querySelector('#movie_player video').play(); 1")
        try? await Task.sleep(for: .seconds(1))
        await step("playing again 1s", wait: 3)
        await step("playing again 4s", wait: 1)
        FullscreenProbe.pressEscape()
        _ = await FullscreenProbe.waitUntilInline(video)
        await step("inline", wait: 1)
        print("[fsx] done")
    }
}

@MainActor
enum FullscreenExperiment {
    static func gpuProcess(_ webView: WKWebView?) -> pid_t {
        if let webView, webView.responds(to: Selector(("_gpuProcessIdentifier"))),
           let pid = webView.value(forKey: "_gpuProcessIdentifier") as? Int32, pid > 0 { return pid }
        // Fallback: our own WebKit GPU process.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        task.arguments = ["-P", "1", "-f", "com.apple.WebKit.GPU"]
        let pipe = Pipe()
        task.standardOutput = pipe
        try? task.run()
        task.waitUntilExit()
        let me = getpid()
        for line in String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n") {
            guard let pid = pid_t(line) else { continue }
            if responsiblePID(pid) == me { return pid }
        }
        return 0
    }

    private static func responsiblePID(_ pid: pid_t) -> pid_t {
        typealias Fn = @convention(c) (pid_t) -> pid_t
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return 0 }
        return unsafeBitCast(sym, to: Fn.self)(pid)
    }

    /// State of the page, its window and its video, and how bright the window really is on screen.
    static func snapshot(_ tab: Tab, label: String = "x") async -> String {
        guard let webView = tab.webView else { return "asleep" }
        var parts = [FullscreenProbe.describe(tab)]
        parts.append("hidden \(webView.isHiddenOrHasHiddenAncestor) alpha \(webView.alphaValue) frame \(Int(webView.frame.width))×\(Int(webView.frame.height))")
        parts.append("fs windows \(FullscreenProbe.fullscreenWindows.map { "#\($0.windowNumber) visible \($0.isVisible) onActiveSpace \($0.isOnActiveSpace)" })")
        let script = """
        return await new Promise(done => {
          const v = document.querySelector('video');
          if (!v) { done('no video'); return; }
          let frames = 0, paints = 0, counting = true;
          const cb = () => { if (counting) { frames++; v.requestVideoFrameCallback(cb); } };
          if (v.requestVideoFrameCallback) v.requestVideoFrameCallback(cb);
          const tick = () => { if (counting) { paints++; requestAnimationFrame(tick); } };
          requestAnimationFrame(tick);
          setTimeout(() => { counting = false; done(`video paused ${v.paused} ready ${v.readyState} mode ${v.webkitPresentationMode} err ${v.error ? v.error.code : '-'} frames ${frames} paints ${paints} fs ${!!document.fullscreenElement} vis ${document.visibilityState}`); }, 700);
        });
        """
        let reply = (try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient)) as? String
        parts.append(reply ?? "page doesn't answer")
        if let window = webView.window {
            parts.append("brightness \(brightness(of: window, save: label).map { String(format: "%.2f", $0) } ?? "?")")
            parts.append("screen \(brightness(of: nil, save: label + "-screen").map { String(format: "%.2f", $0) } ?? "?")")
        }
        return parts.joined(separator: " | ")
    }

    /// Mean brightness of the window's pixels on screen (0 black … 1 white), nil if not capturable.
    static func brightness(of window: NSWindow?, save: String? = nil) -> Double? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let capture = unsafeBitCast(sym, to: Capture.self)
        // kCGWindowListOptionIncludingWindow = 1 << 3, kCGWindowImageBoundsIgnoreFraming = 1 << 0, nominal res = 1 << 4
        let screenRect = NSScreen.screens.first.map { CGRect(origin: .zero, size: $0.frame.size) } ?? .null
        let made = window.map { capture(.null, 1 << 3, UInt32($0.windowNumber), (1 << 0) | (1 << 4)) } ?? capture(screenRect, 1, 0, 1 << 4)
        guard let image = made?.takeRetainedValue() else { return nil }
        if let save, let dir = ProcessInfo.processInfo.environment["SAIL_FSX_SHOTS"] {
            let rep = NSBitmapImageRep(cgImage: image)
            let name = save.replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "/", with: "_")
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        let w = 64, h = 36
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let context = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) { sum += Double(pixels[i]) + Double(pixels[i + 1]) + Double(pixels[i + 2]) }
        return sum / Double(w * h * 3 * 255)
    }
}
