import AppKit
import WebKit

// Video full screen (PLAN.md section 52). A local page puts a player <div> holding a <video> into
// full screen with the Fullscreen API, the way YouTube's button does, and each check makes sure
// the page comes back whole afterwards: in the browser window, in an on-screen holder, laid out
// at the holder's size, painting, and able to go full screen again. Part of SAIL_SELFTEST; alone
// with SAIL_FULLSCREEN_TEST=1. Needs a real window in front (launch with `open`, not `open -g`).

extension Browser {
    func runFullscreenSelfTest(_ check: (Bool, String) -> Void) async {
        let page = FileManager.default.temporaryDirectory.appendingPathComponent("sail-fullscreen-\(UUID().uuidString.prefix(8)).html")
        try? FullscreenTestPage.html.write(to: page, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: page) }
        // A page covered by other windows is hidden, and WebKit refuses full screen to a hidden
        // page: keep the window above everything while this runs (another app may be in front).
        NSApp.activate()
        let window = NSWindow.browser
        let level = window?.level ?? .normal
        window?.level = .floating
        window?.orderFrontRegardless()
        window?.makeKeyAndOrderFront(nil)
        defer { window?.level = level }
        let verbose = ProcessInfo.processInfo.environment["SAIL_FULLSCREEN_VERBOSE"] != nil
        // Why the app stops, if it does (a window closing, AppKit terminating).
        var watchers: [NSObjectProtocol] = []
        if verbose {
            let center = NotificationCenter.default
            watchers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
                let closing = note.object.map { String(describing: type(of: $0)) } ?? "?"
                print("[fullscreen] window closing: \(closing); visible: \(NSApp.windows.filter(\.isVisible).map { "\(type(of: $0))" })")
            })
            watchers.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                // A Quit Apple Event says who sent it.
                var sender = "not an Apple Event"
                if let event = NSAppleEventManager.shared().currentAppleEvent {
                    let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value ?? 0
                    let app = NSRunningApplication(processIdentifier: pid)
                    sender = "Apple Event from pid \(pid) \(app?.bundleIdentifier ?? "?") \(app?.executableURL?.path ?? "")"
                }
                print("[fullscreen] app terminating (\(sender)):\n" + Thread.callStackSymbols.prefix(12).joined(separator: "\n"))
                fflush(stdout)
            })
            atexit { print("[fullscreen] process exiting"); fflush(stdout) }
            NSAppleEventManager.shared().setEventHandler(QuitLogger.shared, andSelector: #selector(QuitLogger.quit(_:reply:)),
                                                         forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))
        }
        defer { watchers.forEach(NotificationCenter.default.removeObserver) }

        func open(_ name: String) async -> Tab {
            let tab = self.open(URL(string: page.absoluteString + "?\(name)")!)
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(150))
                if tab.title.hasPrefix("fullscreen test") { break }
            }
            return tab
        }

        // 1. Enter and leave five times in a row (the page's own exit, as YouTube's button does).
        let tab = await open("loop")
        var loops = 0
        var loopProblem = ""
        for round in 1...5 {
            guard await FullscreenProbe.enter(tab) else { loopProblem = "round \(round): didn't enter (\(FullscreenProbe.describe(tab)))"; break }
            await FullscreenProbe.exitFromPage(tab)
            if let problem = await FullscreenProbe.problem(tab, browser: self) { loopProblem = "round \(round): \(problem)"; break }
            loops += 1
        }
        check(loops == 5, "video full screen: enter and leave 5 times, page back whole each time (\(loops)/5\(loopProblem.isEmpty ? "" : "; \(loopProblem)"))")

        // 2. Esc leaves full screen (WebKit's own window gets the key) and the page recovers.
        if await FullscreenProbe.enter(tab) {
            FullscreenProbe.pressEscape()
            let left = await FullscreenProbe.waitUntilInline(tab)
            let problem = await FullscreenProbe.problem(tab, browser: self)
            check(left && problem == nil, "video full screen: Esc leaves it and the page is back whole (\(problem ?? (left ? "ok" : "still full screen")))")
        } else {
            check(false, "video full screen: Esc leaves it (didn't enter: \(FullscreenProbe.describe(tab)))")
        }

        // 3. Switching tab during full screen: full screen ends, the other tab shows, and coming
        // back the page is whole and can go full screen again.
        let other = await open("other")
        select(tab)
        try? await Task.sleep(for: .milliseconds(600))
        if await FullscreenProbe.enter(tab) {
            FullscreenProbe.focusFullscreenWindow()
            select(other)  // a tab switch (⌃Tab, ⌘1…9 and clicks all end in activate)
            try? await Task.sleep(for: .milliseconds(400))
            let left = await FullscreenProbe.waitUntilInline(tab)
            let otherProblem = await FullscreenProbe.problem(other, browser: self)
            let noLeftover = await FullscreenProbe.waitForNoFullscreenWindow()
            select(tab)
            try? await Task.sleep(for: .milliseconds(800))
            let problem = await FullscreenProbe.problem(tab, browser: self)
            let again = await FullscreenProbe.enter(tab)
            if again { await FullscreenProbe.exitFromPage(tab) }
            let afterAgain = await FullscreenProbe.problem(tab, browser: self)
            check(left && otherProblem == nil && noLeftover && problem == nil && again && afterAgain == nil,
                  "video full screen: a tab switch ends it, the other tab shows, and the page is whole when you come back (left \(left), other \(otherProblem ?? "ok"), no leftover window \(noLeftover), back \(problem ?? "ok"), again \(again) \(afterAgain ?? ""))")
        } else {
            check(false, "video full screen: a tab switch ends it (didn't enter: \(FullscreenProbe.describe(tab)))")
        }

        // 4. ⌘W during full screen closes the tab (not WebKit's full-screen window), leaves no
        // full-screen window behind, and the tab reopened with ⇧⌘T is whole.
        let closing = await open("close")
        if await FullscreenProbe.enter(closing) {
            FullscreenProbe.focusFullscreenWindow()
            if verbose { print("[fullscreen] ⌘W: key window \(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none"), active \(NSApp.isActive), closable \(NSApp.keyWindow?.styleMask.contains(.closable) ?? false)") }
            closeFrontmost()  // what the Close Tab menu item (⌘W) does
            for _ in 0..<40 where space.today.contains(where: { $0 === closing }) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(500))
            let closed = !space.today.contains { $0 === closing }
            let noLeftover = await FullscreenProbe.waitForNoFullscreenWindow()
            let shown = selectedTab
            let shownProblem: String? = if let shown { await FullscreenProbe.problem(shown, browser: self) } else { "no tab shown" }
            reopenClosedTab()
            try? await Task.sleep(for: .seconds(2))
            let reopened = selectedTab
            let reopenedProblem: String? = if let reopened { await FullscreenProbe.problem(reopened, browser: self) } else { "nothing reopened" }
            let again = if let reopened { await FullscreenProbe.enter(reopened) } else { false }
            if again, let reopened { await FullscreenProbe.exitFromPage(reopened) }
            check(closed && noLeftover && shownProblem == nil && reopenedProblem == nil && again,
                  "video full screen: ⌘W closes the tab, no full-screen window is left, the next tab and the reopened one are whole (closed \(closed), no leftover \(noLeftover), next \(shownProblem ?? "ok"), reopened \(reopenedProblem ?? "ok"), again \(again))")
            if let reopened { close(reopened, discard: true) }
        } else {
            check(false, "video full screen: ⌘W closes the tab (didn't enter: \(FullscreenProbe.describe(closing)))")
            close(closing, discard: true)
        }

        // 5. A tab put to sleep while full screen (memory pressure after you switched away, or
        // Unload): no full-screen window is left, and it wakes whole.
        select(tab)
        try? await Task.sleep(for: .milliseconds(600))
        if await FullscreenProbe.enter(tab) {
            tab.sleep()
            let noLeftover = await FullscreenProbe.waitForNoFullscreenWindow()
            let windowShowsSomething = NSWindow.browser?.isVisible == true
            tab.wake()
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(150))
                if tab.title.hasPrefix("fullscreen test"), tab.webView?.window != nil { break }
            }
            try? await Task.sleep(for: .milliseconds(800))
            let problem = await FullscreenProbe.problem(tab, browser: self)
            let again = await FullscreenProbe.enter(tab)
            if again { await FullscreenProbe.exitFromPage(tab) }
            check(noLeftover && windowShowsSomething && problem == nil && again,
                  "video full screen: sleeping the tab ends it with no window left, and it wakes whole (no leftover \(noLeftover), woken \(problem ?? "ok"), again \(again))")
        } else {
            check(false, "video full screen: sleeping the tab during it (didn't enter: \(FullscreenProbe.describe(tab)))")
        }

        // 6. The layout changing under full screen (the sidebar hidden, then the tab joining a
        // split, which swaps the view holding it): the page comes back to the holder on screen.
        if await FullscreenProbe.enter(tab) {
            sidebarVisible.toggle()
            try? await Task.sleep(for: .milliseconds(300))
            addToSplit(other, alongside: tab)
            try? await Task.sleep(for: .milliseconds(500))
            await FullscreenProbe.exitFromPage(tab)
            try? await Task.sleep(for: .milliseconds(400))
            let problem = await FullscreenProbe.problem(tab, browser: self)
            let otherProblem = await FullscreenProbe.problem(other, browser: self)
            sidebarVisible.toggle()
            check(problem == nil && otherProblem == nil,
                  "video full screen: the sidebar and a split changing meanwhile, both panes are whole afterwards (\(problem ?? "ok"), other \(otherProblem ?? "ok"))")
        } else {
            check(false, "video full screen: layout changes during it (didn't enter: \(FullscreenProbe.describe(tab)))")
        }

        // 7. In a split pane: enter, leave, and the split ending during full screen.
        if currentSplit != nil {
            select(tab)
            try? await Task.sleep(for: .milliseconds(400))
            let entered = await FullscreenProbe.enter(tab)
            if entered { await FullscreenProbe.exitFromPage(tab) }
            let paneProblem = await FullscreenProbe.problem(tab, browser: self)
            let enteredAgain = await FullscreenProbe.enter(tab)
            if enteredAgain {
                detachFromSplits(other)  // the split ends: the view holding the page is replaced
                try? await Task.sleep(for: .milliseconds(500))
                await FullscreenProbe.exitFromPage(tab)
                try? await Task.sleep(for: .milliseconds(400))
            }
            let unsplitProblem = await FullscreenProbe.problem(tab, browser: self)
            check(entered && paneProblem == nil && enteredAgain && unsplitProblem == nil,
                  "video full screen: in a split pane, and with the split ending meanwhile, the page is whole after (\(entered) \(paneProblem ?? "ok"), \(enteredAgain) \(unsplitProblem ?? "ok"))")
        } else {
            check(false, "video full screen: in a split pane (no split)")
        }

        // 8. With the browser window itself in full screen (its own Space): video full screen on
        // top, out again, and the window still full screen with the page whole.
        if let window {
            select(tab)
            // A window at floating level doesn't take full screen: back to normal for this one.
            window.level = level
            for _ in 1...2 where !window.styleMask.contains(.fullScreen) {
                window.makeKeyAndOrderFront(nil)
                window.toggleFullScreen(nil)
                for _ in 0..<60 where !window.styleMask.contains(.fullScreen) { try? await Task.sleep(for: .milliseconds(100)) }
            }
            try? await Task.sleep(for: .seconds(1))
            let windowFull = window.styleMask.contains(.fullScreen)
            if !windowFull, verbose {
                print("[fullscreen] window didn't go full screen: app active \(NSApp.isActive), key \(window.isKeyWindow), main \(window.isMainWindow), level \(window.level.rawValue), behavior \(window.collectionBehavior.rawValue), occlusion visible \(window.occlusionState.contains(.visible)), sheet \(window.attachedSheet != nil)")
            }
            var rounds = 0
            var problem: String?
            for _ in 1...2 {
                guard await FullscreenProbe.enter(tab) else { problem = "didn't enter: \(FullscreenProbe.describe(tab))"; break }
                if rounds == 0 { await FullscreenProbe.exitFromPage(tab) } else {
                    FullscreenProbe.pressEscape()
                    _ = await FullscreenProbe.waitUntilInline(tab)
                }
                if let p = await FullscreenProbe.problem(tab, browser: self) { problem = p; break }
                rounds += 1
            }
            let stillFull = window.styleMask.contains(.fullScreen)
            if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            for _ in 0..<60 where window.styleMask.contains(.fullScreen) { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(1))
            window.level = .floating
            let afterWindow = await FullscreenProbe.problem(tab, browser: self)
            check(windowFull && rounds == 2 && stillFull && afterWindow == nil,
                  "video full screen inside a full-screen window: twice (page exit, Esc), window stays full screen, page whole after leaving it too (window \(windowFull), \(rounds)/2 \(problem ?? ""), still \(stillFull), after \(afterWindow ?? "ok"))")
        }

        // 9. WebKit's layer host collapsing to 0×0 during full screen (VisionKit's Live Text
        // overlay on a paused video did it, and full screen stayed black): it's put back to size.
        select(tab)
        try? await Task.sleep(for: .milliseconds(600))
        if await FullscreenProbe.enter(tab), let webView = tab.webView,
           let host = FullscreenProbe.layerHost(webView) {
            host.frame = .zero
            try? await Task.sleep(for: .milliseconds(100))
            let soon = host.frame.size
            try? await Task.sleep(for: .milliseconds(700))
            let filled = FullscreenProbe.layerHostFills(webView)
            await FullscreenProbe.exitFromPage(tab)
            let problem = await FullscreenProbe.problem(tab, browser: self)
            check(filled && soon.width > 1 && problem == nil,
                  "video full screen: WebKit's layer host collapsing to 0×0 is put back to size at once (after 0.1 s \(Int(soon.width))×\(Int(soon.height)), filled \(filled), after \(problem ?? "ok"))")
        } else {
            check(false, "video full screen: layer host repair (didn't enter or no layer host: \(FullscreenProbe.describe(tab)))")
        }

        // 9b. The web view itself collapsing to 0×0 in WebKit's full-screen window (it has no
        // constraints there; an overlay pinned to it with Auto Layout, as Live Text's is, plus a
        // layout pass did it, and the whole full screen was black): it's put back to the window's size.
        try? await Task.sleep(for: .milliseconds(600))
        if await FullscreenProbe.enter(tab), let webView = tab.webView, let container = webView.superview {
            let overlay = NSView()
            overlay.translatesAutoresizingMaskIntoConstraints = false
            webView.addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.leadingAnchor.constraint(equalTo: webView.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: webView.trailingAnchor),
                overlay.topAnchor.constraint(equalTo: webView.topAnchor),
                overlay.bottomAnchor.constraint(equalTo: webView.bottomAnchor),
            ])
            webView.frame = .zero
            try? await Task.sleep(for: .milliseconds(100))
            let soon = webView.frame.size
            container.needsLayout = true
            container.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(700))
            let filled = abs(webView.frame.width - container.bounds.width) < 2 && abs(webView.frame.height - container.bounds.height) < 2
                && FullscreenProbe.layerHostFills(webView)
            overlay.removeFromSuperview()
            await FullscreenProbe.exitFromPage(tab)
            let problem = await FullscreenProbe.problem(tab, browser: self)
            check(filled && soon.width > 1 && problem == nil,
                  "video full screen: the web view collapsing to 0×0 in WebKit's window is put back to size at once (after 0.1 s \(Int(soon.width))×\(Int(soon.height)), filled \(filled), after \(problem ?? "ok"))")
        } else {
            check(false, "video full screen: web view size repair (didn't enter: \(FullscreenProbe.describe(tab)))")
        }

        // 10. The page's process ending during full screen (a crash, or macOS ending it for
        // memory, which shows as a black page): WebKit ends full screen, no full-screen window is
        // left, Sail reloads the page, and it's whole and can go full screen again.
        select(tab)
        try? await Task.sleep(for: .milliseconds(600))
        if await FullscreenProbe.enter(tab), let pid = tab.webView?.value(forKey: "_webProcessIdentifier") as? Int32, pid > 0 {
            kill(pid, SIGKILL)
            let left = await FullscreenProbe.waitUntilInline(tab)
            let noLeftover = await FullscreenProbe.waitForNoFullscreenWindow()
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(150))
                if let newPID = tab.webView?.value(forKey: "_webProcessIdentifier") as? Int32, newPID > 0, newPID != pid,
                   tab.title.hasPrefix("fullscreen test"), tab.webView?.isLoading == false { break }
            }
            try? await Task.sleep(for: .milliseconds(800))
            let problem = await FullscreenProbe.problem(tab, browser: self)
            let again = await FullscreenProbe.enter(tab)
            if again { await FullscreenProbe.exitFromPage(tab) }
            check(left && noLeftover && problem == nil && again,
                  "video full screen: the page's process ending during it leaves no full-screen window and the page reloads whole (left \(left), no leftover \(noLeftover), reloaded \(problem ?? "ok"), again \(again))")
        } else {
            check(false, "video full screen: the page's process ending during it (didn't enter: \(FullscreenProbe.describe(tab)))")
        }

        close(other, discard: true)
        close(tab, discard: true)

        // YouTube itself (SAIL_FULLSCREEN_YOUTUBE=<watch url>; network, so not in the full
        // self-test): its own full-screen button, in and out three times, then a tab switch.
        if let address = ProcessInfo.processInfo.environment["SAIL_FULLSCREEN_YOUTUBE"], let url = URL(string: address) {
            let video = self.open(url)
            let blank = await open("blank")
            select(video)
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(250))
                if (try? await video.webView?.evaluateJavaScript("!!document.querySelector('#movie_player video')")) as? Bool == true { break }
            }
            try? await Task.sleep(for: .seconds(3))
            let button = "document.querySelector('.ytp-fullscreen-button').click(); 1"
            // In with YouTube's button each time; out with the button, Esc, then a tab switch.
            var rounds = 0
            var problem: String?
            for round in 1...3 {
                _ = try? await video.webView?.evaluateJavaScript(button)
                guard await FullscreenProbe.waitForFullscreen(video) else { problem = "round \(round): didn't enter (\(FullscreenProbe.describe(video)))"; break }
                switch round {
                case 1: _ = try? await video.webView?.evaluateJavaScript(button)
                case 2: FullscreenProbe.pressEscape()
                default:
                    // Paused in full screen (Live Text's overlay goes in) and played again: the
                    // page's layers must still fill the screen (they collapsed to 0×0: black).
                    _ = try? await video.webView?.evaluateJavaScript("document.querySelector('#movie_player video').pause(); 1")
                    try? await Task.sleep(for: .seconds(2))
                    let pausedOK = video.webView.map(FullscreenProbe.layerHostFills) ?? false
                    _ = try? await video.webView?.evaluateJavaScript("document.querySelector('#movie_player video').play(); 1")
                    try? await Task.sleep(for: .seconds(2))
                    let playingOK = video.webView.map(FullscreenProbe.layerHostFills) ?? false
                    if !pausedOK || !playingOK { problem = "round 3: page layers don't fill the screen (paused \(pausedOK), playing again \(playingOK))" }
                    FullscreenProbe.focusFullscreenWindow()
                    select(blank)  // a tab switch (⌃Tab, ⌘1…9 and clicks all end in activate)
                }
                if problem != nil { break }
                _ = await FullscreenProbe.waitUntilInline(video)
                if round == 3 {
                    guard await FullscreenProbe.waitForNoFullscreenWindow(), selectedTab === blank else {
                        problem = "round 3: the switch didn't end full screen (\(FullscreenProbe.describe(video)))"; break
                    }
                    select(video)
                    try? await Task.sleep(for: .seconds(1))
                }
                if let p = await FullscreenProbe.problem(video, browser: self) { problem = "round \(round): \(p)"; break }
                rounds += 1
                try? await Task.sleep(for: .seconds(1))
            }
            check(rounds == 3, "YouTube full screen with its own button: out by the button, Esc, and a tab switch, the video page whole each time (\(rounds)/3 \(problem ?? ""))")
            close(blank, discard: true)
            close(video, discard: true)
        }
    }
}

@MainActor
enum FullscreenProbe {
    /// The player <div> goes full screen from a script Sail runs (WebKit treats it as a click).
    static func enter(_ tab: Tab) async -> Bool {
        guard let webView = tab.webView else { return false }
        _ = try? await webView.evaluateJavaScript("window.__enter && window.__enter(); 1")
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(100))
            if webView.fullscreenState == .inFullscreen { break }
        }
        guard webView.fullscreenState == .inFullscreen else {
            if ProcessInfo.processInfo.environment["SAIL_FULLSCREEN_VERBOSE"] != nil {
                let result = (try? await webView.evaluateJavaScript("[window.__enterResult, document.visibilityState, document.hasFocus()].join(' ')")) as? String
                let window = webView.window
                print("[fullscreen] enter failed: \(result ?? "?"); app active \(NSApp.isActive), window key \(window?.isKeyWindow ?? false), occlusion visible \(window?.occlusionState.contains(.visible) ?? false), windows \(NSApp.windows.filter(\.isVisible).map { "\(type(of: $0))" })")
            }
            return false
        }
        try? await Task.sleep(for: .milliseconds(500))  // the page settles in full screen
        let inside = (try? await webView.evaluateJavaScript("!!document.fullscreenElement")) as? Bool
        return inside == true
    }

    static func waitForFullscreen(_ tab: Tab) async -> Bool {
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(100))
            if tab.webView?.fullscreenState == .inFullscreen { break }
        }
        try? await Task.sleep(for: .milliseconds(500))
        return tab.webView?.fullscreenState == .inFullscreen
    }

    static func exitFromPage(_ tab: Tab) async {
        guard let webView = tab.webView else { return }
        _ = try? await webView.evaluateJavaScript("document.exitFullscreen && document.exitFullscreen(); 1")
        _ = await waitUntilInline(tab)
    }

    /// Back in the page: WebKit reports it's done and the page has had a moment to lay out.
    static func waitUntilInline(_ tab: Tab) async -> Bool {
        for _ in 0..<80 {
            guard let webView = tab.webView else { return true }
            if webView.fullscreenState == .notInFullscreen { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(700))
        return tab.webView.map { $0.fullscreenState == .notInFullscreen } ?? true
    }

    /// WebKit's full-screen window takes the keys, as it does once you've clicked the video.
    static func focusFullscreenWindow() {
        fullscreenWindows.first?.makeKeyAndOrderFront(nil)
    }

    /// Esc, as the keyboard sends it, to WebKit's full-screen window.
    static func pressEscape() {
        focusFullscreenWindow()
        guard let window = NSApp.keyWindow else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
                NSApp.sendEvent(event)
            }
        }
    }

    /// WebKit's own full-screen windows still on screen (not AppKit's NSToolbarFullScreenWindow,
    /// which comes with the browser window's own full screen).
    static var fullscreenWindows: [NSWindow] {
        NSApp.windows.filter { window in
            let name = String(describing: type(of: window))
            return !window.isBrowserWindow && window.isVisible && (name.hasPrefix("WebCore") || name.hasPrefix("WK")) && name.contains("FullScreen")
        }
    }

    /// WebKit's view that hosts the page's layers.
    static func layerHost(_ webView: WKWebView) -> NSView? {
        webView.subviews.first { String(describing: type(of: $0)) == "WKFlippedView" }
    }

    static func layerHostFills(_ webView: WKWebView) -> Bool {
        guard let host = layerHost(webView) else { return false }
        return abs(host.frame.width - webView.bounds.width) < 2 && abs(host.frame.height - webView.bounds.height) < 2
    }

    static func waitForNoFullscreenWindow() async -> Bool {
        for _ in 0..<50 {
            if fullscreenWindows.isEmpty { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return fullscreenWindows.isEmpty
    }

    static func describe(_ tab: Tab) -> String {
        guard let webView = tab.webView else { return "asleep" }
        let state = switch webView.fullscreenState {
        case .notInFullscreen: "inline"
        case .enteringFullscreen: "entering"
        case .inFullscreen: "in"
        case .exitingFullscreen: "exiting"
        @unknown default: "?"
        }
        let window = webView.window.map { $0.isBrowserWindow ? "browser window" : String(describing: type(of: $0)) } ?? "no window"
        let holder = webView.superview.map { String(describing: type(of: $0)) } ?? "no superview"
        let outer = webView.superview?.superview.map { String(describing: type(of: $0)) } ?? "nothing"
        return "\(state), \(window), in \(holder) in \(outer)"
    }

    /// Why the page isn't back whole, or nil when it is: in the browser window, in an on-screen
    /// holder that fills, laid out at that size, visible to the page, painting, out of full screen.
    static func problem(_ tab: Tab, browser: Browser) async -> String? {
        guard let webView = tab.webView else { return "asleep" }
        guard webView.fullscreenState == .notInFullscreen else { return "still full screen (\(describe(tab)))" }
        guard let window = webView.window, window.isBrowserWindow else { return "not in the browser window (\(describe(tab)))" }
        guard let pageHolder = tab.pageHolder, webView.superview === pageHolder,
              let holder = pageHolder.superview as? WebViewContainer, holder.webView === webView, holder.holdsPage
        else { return "not in its holder (\(describe(tab)))" }
        guard abs(pageHolder.frame.width - holder.bounds.width) < 2, abs(pageHolder.frame.height - holder.bounds.height) < 2 else {
            return "page holder is \(Int(pageHolder.frame.width))×\(Int(pageHolder.frame.height)) in a \(Int(holder.bounds.width))×\(Int(holder.bounds.height)) holder"
        }
        let bounds = holder.bounds.size
        guard bounds.width > 50, bounds.height > 50 else { return "holder is \(Int(bounds.width))×\(Int(bounds.height))" }
        guard abs(webView.frame.width - bounds.width) < 2, abs(webView.frame.height - bounds.height) < 2, webView.frame.origin == .zero else {
            return "page is \(Int(webView.frame.width))×\(Int(webView.frame.height)) at \(webView.frame.origin) in a \(Int(bounds.width))×\(Int(bounds.height)) holder"
        }
        guard !webView.isHidden, webView.alphaValue > 0.9 else { return "page hidden (alpha \(webView.alphaValue))" }
        if !FullscreenProbe.fullscreenWindows.isEmpty { return "a full-screen window is still on screen" }
        let script = """
        return await new Promise(done => {
          let frames = 0, counting = true;
          const tick = () => { if (counting) { frames++; requestAnimationFrame(tick); } };
          requestAnimationFrame(tick);
          setTimeout(() => { counting = false; done([document.visibilityState, frames, innerWidth, innerHeight, !!document.fullscreenElement].join(' ')); }, 500);
        });
        """
        guard let reply = (try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient)) as? String else { return "page doesn't answer" }
        let parts = reply.split(separator: " ").map(String.init)
        guard parts.count == 5 else { return "odd reply \(reply)" }
        if parts[0] != "visible" {
            if ProcessInfo.processInfo.environment["SAIL_FULLSCREEN_VERBOSE"] != nil {
                var chain: [String] = []
                var view: NSView? = webView
                while let v = view { chain.append("\(type(of: v)) hidden \(v.isHidden) alpha \(v.alphaValue) \(v.frame) layer \(v.layer.map { "\($0.isHidden) \($0.opacity)" } ?? "-")"); view = v.superview }
                print("[fullscreen] hidden page: \(chain.joined(separator: " → "))")
                print("[fullscreen] window visible \(window.isVisible) occlusion \(window.occlusionState.contains(.visible)) key \(window.isKeyWindow) hiddenAncestor \(webView.isHiddenOrHasHiddenAncestor)")
                print("[fullscreen] windows: \(NSApp.windows.map { "\(type(of: $0)) visible \($0.isVisible)" })")
                for wait in [1, 2, 4] {
                    try? await Task.sleep(for: .seconds(wait))
                    let state = (try? await webView.evaluateJavaScript("document.visibilityState")) as? String
                    print("[fullscreen] after +\(wait) s: \(state ?? "?")")
                }
            }
            return "page is \(parts[0])"
        }
        if (Int(parts[1]) ?? 0) < 5 { return "page not painting (\(parts[1]) frames in 0.5 s)" }
        if abs((Double(parts[2]) ?? 0) - bounds.width) > 2 || abs((Double(parts[3]) ?? 0) - bounds.height) > 2 {
            return "page laid out at \(parts[2])×\(parts[3]) in a \(Int(bounds.width))×\(Int(bounds.height)) holder"
        }
        if parts[4] == "true" { return "page still thinks it's full screen" }
        return nil
    }
}

enum FullscreenTestPage {
    static let html = """
    <!doctype html><html><head><meta charset="utf-8"><title>fullscreen test</title><style>
    html, body { margin: 0; height: 100%; background: #b03a2e; }
    #player { width: 480px; height: 270px; background: #000; }
    #player:fullscreen { width: 100%; height: 100%; }
    video { width: 100%; height: 100%; display: block; }
    </style></head><body>
    <div id="player"><video id="v" muted autoplay playsinline></video></div>
    <script>
    const canvas = document.createElement('canvas'); canvas.width = 320; canvas.height = 180;
    const g = canvas.getContext('2d'); let hue = 0;
    (function tick() { g.fillStyle = `hsl(${hue = (hue + 3) % 360}, 80%, 50%)`; g.fillRect(0, 0, 320, 180); requestAnimationFrame(tick); })();
    const video = document.getElementById('v'); video.srcObject = canvas.captureStream(30); video.play().catch(() => {});
    window.__enter = () => { window.__enterResult = 'pending'; document.getElementById('player').requestFullscreen().then(() => window.__enterResult = 'ok', e => window.__enterResult = 'refused:' + e.name); };
    </script></body></html>
    """
}

/// Development: who sends Sail a Quit Apple Event during the full-screen test (the test app was
/// quit from outside several times). Logs the sender, then quits as usual.
final class QuitLogger: NSObject {
    static let shared = QuitLogger()
    @objc func quit(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value ?? 0
        let app = NSRunningApplication(processIdentifier: pid)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-o", "pid=,ppid=,command=", "-p", String(pid)]
        let pipe = Pipe()
        task.standardOutput = pipe
        try? task.run()
        task.waitUntilExit()
        let line = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        print("[fullscreen] Quit Apple Event from pid \(pid) \(app?.bundleIdentifier ?? "?"): \(line)")
        fflush(stdout)
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}
