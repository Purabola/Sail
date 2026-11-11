import AppKit
import CoreLocation
import Network
import WebKit

// Screen sharing and location (PLAN.md section 53), against a local server whose two sites are
// http://localhost:<port> and http://127.0.0.1:<port> (both secure contexts). Everything from the
// page through WebKit to Sail's sheets and provider is real; only the macOS end is faked: mock
// screens and windows instead of capture (per test tab), and a fake position source instead of
// CoreLocation. Sheets are answered the way a click would end them. WebKit asks for these only
// for a page on screen, so those checks are skipped without a window. Part of SAIL_SELFTEST;
// alone with SAIL_SITE_PERMISSIONS_TEST=1.

extension Browser {
    func runSitePermissionsSelfTest(_ check: (Bool, String) -> Void) async {
        // The words macOS shows when a site first asks (bundle.sh), in the app that's running.
        if Bundle.main.bundleURL.pathExtension == "app" {
            let keys = ["NSScreenCaptureUsageDescription", "NSLocationUsageDescription", "NSLocationWhenInUseUsageDescription"]
            let missing = keys.filter { ((Bundle.main.object(forInfoDictionaryKey: $0) as? String) ?? "").isEmpty }
            check(missing.isEmpty, "site permissions: the app explains screen recording and location to macOS (missing: \(missing))")
        } else {
            print("[selftest] SKIP site permissions: Info.plist strings (not run from an .app)")
        }

        guard let server = try? SitePermissionServer(), let port = await server.start() else {
            check(false, "site permissions test server starts")
            return
        }
        defer { server.stop() }
        // WebKit holds these requests back for a hidden page: keep the window above everything
        // while this runs (another app may be in front).
        NSApp.activate()
        let window = NSWindow.browser
        let level = window?.level ?? .normal
        window?.level = .floating
        window?.orderFrontRegardless()
        defer { window?.level = level }

        let probe = SitePermissionProbe(browser: self, port: port)
        await probe.screenSharing(check)
        await probe.location(check)
        await probe.privateLocationCallback(check)
    }
}

/// The test's steps, on tabs it opens and closes itself.
@MainActor
private struct SitePermissionProbe {
    let browser: Browser
    let port: UInt16
    var page: URL { URL(string: "http://localhost:\(port)/page")! }
    var otherPage: URL { URL(string: "http://127.0.0.1:\(port)/page")! }
    func embed(_ allow: String) -> URL { URL(string: "http://localhost:\(port)/embed?allow=\(allow)")! }

    /// Before macOS 27 WebKit asks through its private callback, whose answer is a
    /// WKPermissionDecision number (1 grant, 2 deny): a yes/no "no" would arrive as 0, "prompt",
    /// and WebKit would ask with its own alert. WebKit 27 calls the public one, so this calls the
    /// private one directly for a frame (Sail's page scripts list frames, not the main one), once
    /// with "yes" remembered for its site and once with "no": no sheet, so no window needed.
    func privateLocationCallback(_ check: (Bool, String) -> Void) async {
        let key = "127.0.0.1 location"
        let saved = browser.mediaPermissions[key]
        let (host, frames) = await open(embed("geolocation"), frames: true)
        var numbers: [Int] = []
        if let webView = host.webView, let frame = frames.first {
            let delegate = TabDelegate()
            delegate.tab = host
            for remembered in [WKPermissionDecision.grant, .deny] {
                browser.mediaPermissions[key] = remembered
                delegate.webViewAsksForLocation(webView, origin: frame.securityOrigin, frame: frame) { numbers.append($0) }
            }
        }
        browser.close(host, discard: true)
        browser.mediaPermissions[key] = saved
        check(numbers == [WKPermissionDecision.grant.rawValue, WKPermissionDecision.deny.rawValue],
              "location: WebKit's private callback (before macOS 27) gets grant (1) or deny (2), never prompt (0) (got \(frames.isEmpty ? "no frame" : "\(numbers)"))")
    }

    /// A tab on `url`, loaded, with the 127.0.0.1 frames it embeds (if `frames`). Mock screens and
    /// windows for this tab only (never real capture), and capture without the window focused.
    func open(_ url: URL, frames: Bool = false) async -> (Tab, [WKFrameInfo]) {
        let tab = browser.open(url)
        if let preferences = tab.webView?.configuration.preferences {
            WebKitInternals.set(preferences, "_setMockCaptureDevicesEnabled:", true)
            WebKitInternals.set(preferences, "_setGetUserMediaRequiresFocus:", false)
        }
        try? await Task.sleep(for: .milliseconds(500))
        // Again, with those preferences from the start (and only this load's frames).
        tab.scriptFrames = []
        tab.webView?.load(URLRequest(url: url))
        let embedded = { Array(tab.scriptFrames.filter { $0.securityOrigin.host == "127.0.0.1" }.suffix(2)) }
        for _ in 0..<40 {
            try? await Task.sleep(for: .milliseconds(150))
            let loaded = tab.title.hasPrefix("permissions:") && tab.webView?.isLoading == false
            if loaded, !frames || embedded().count == 2 { break }
        }
        return (tab, frames ? embedded() : [])
    }

    /// Runs `js` in the page or frame without waiting (it waits for a sheet). Counts as a click.
    func run(_ js: String, _ tab: Tab, _ frame: WKFrameInfo?) {
        tab.webView?.callAsyncJavaScript(js, in: frame, in: .page) { _ in }
    }

    /// window[name] once it isn't "waiting" any more.
    func result(_ name: String, _ tab: Tab, _ frame: WKFrameInfo?, seconds: Double = 8) async -> String {
        var value = "waiting"
        for _ in 0..<Int(seconds * 5) where value == "waiting" {
            try? await Task.sleep(for: .milliseconds(200))
            value = (try? await tab.webView?.callAsyncJavaScript("return String(window[name])", arguments: ["name": name],
                                                                in: frame, contentWorld: .page)) as? String ?? "?"
        }
        return value
    }

    func sheet(_ tab: Tab, seconds: Double) async -> NSWindow? {
        for _ in 0..<Int(seconds * 5) {
            if let sheet = tab.webView?.window?.attachedSheet { return sheet }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }

    /// A sheet's words: its message, explanation and buttons.
    func words(_ sheet: NSWindow) -> String {
        func collect(_ view: NSView) -> [String] {
            let own: [String] = if let field = view as? NSTextField { [field.stringValue] }
                                else if let button = view as? NSButton { [button.title] } else { [] }
            return own + view.subviews.flatMap(collect)
        }
        return sheet.contentView.map(collect)?.filter { !$0.isEmpty }.joined(separator: " | ") ?? ""
    }

    /// Starts `js`, answers the sheet it brings up with `button` (nil: none should come up),
    /// and waits for the page's `name`. Also notes a second sheet for the same request. A sheet
    /// that shouldn't be there is ended with a third-button answer, which is Don't Allow (or no
    /// action) on every sheet here.
    func ask(_ js: String, result name: String, _ tab: Tab, _ frame: WKFrameInfo?,
             answer button: NSApplication.ModalResponse?) async -> (sheet: String?, page: String, secondSheet: Bool) {
        run(js, tab, frame)
        let first = await sheet(tab, seconds: button == nil ? 1.5 : 8)
        let text = first.map(words)
        if let first { first.sheetParent?.endSheet(first, returnCode: button ?? .alertThirdButtonReturn) }
        let page = await result(name, tab, frame)
        try? await Task.sleep(for: .milliseconds(600))
        var second = false
        if let extra = tab.webView?.window?.attachedSheet {
            second = true
            extra.sheetParent?.endSheet(extra, returnCode: .alertThirdButtonReturn)
        }
        return (text, page, second)
    }

    // MARK: Screen sharing

    static let shareScreen = """
        window.__sailScreen = 'waiting';
        navigator.mediaDevices.getDisplayMedia({ video: true }).then((stream) => {
          const track = stream.getVideoTracks()[0];
          window.__sailScreen = track.getSettings().displaySurface + ' (' + track.label + ')';
          stream.getTracks().forEach((t) => t.stop());
        }, (e) => { window.__sailScreen = e.name; });
        """

    /// What the page reports for WebKit's first mock screen.
    static let mockScreen = "monitor (Mock screen device 1)"

    func screenSharing(_ check: (Bool, String) -> Void) async {
        browser.screenSharePermissions = [:]
        defer { browser.screenSharePermissions = [:] }

        // Share Screen: the sheet names the site, and the page gets a screen.
        let (tab, _) = await open(page)
        guard tab.webView?.window != nil else {
            print("[selftest] SKIP screen sharing: Share Screen, Share Window, Don't Allow, remembered, framed site (window not on screen)")
            browser.close(tab, discard: true)
            return
        }
        let screen = await ask(Self.shareScreen, result: "__sailScreen", tab, nil, answer: .alertFirstButtonReturn)
        browser.close(tab, discard: true)
        let sheet = screen.sheet ?? ""
        check(sheet.contains("Allow localhost to see your screen?") && sheet.contains("Share Screen…")
              && sheet.contains("Share Window…") && sheet.contains("Don't Allow") && sheet.contains("Screen & System Audio Recording")
              && screen.page == Self.mockScreen && !screen.secondSheet
              && browser.screenSharePermissions["localhost screen"] == .screen,
              "screen sharing: Share Screen gives the page a screen, one sheet naming the site (sheet: \(screen.sheet ?? "none"); page: \(screen.page); second sheet: \(screen.secondSheet))")

        // Remembered: the same site again (a new page) goes straight to the screen, no sheet.
        let (again, _) = await open(page)
        let remembered = await ask(Self.shareScreen, result: "__sailScreen", again, nil, answer: nil)
        browser.close(again, discard: true)
        check(remembered.sheet == nil && remembered.page == Self.mockScreen,
              "screen sharing: a remembered Share Screen asks no second time (sheet: \(remembered.sheet ?? "none"); page: \(remembered.page))")

        // Share Window, on the other site. (WebKit's mock window says displaySurface "monitor";
        // its label tells it apart.)
        let (other, _) = await open(otherPage)
        let windowShare = await ask(Self.shareScreen, result: "__sailScreen", other, nil, answer: .alertSecondButtonReturn)
        browser.close(other, discard: true)
        check(windowShare.sheet?.contains("Allow 127.0.0.1 to see your screen?") == true && windowShare.page.contains("(Mock window device")
              && browser.screenSharePermissions["127.0.0.1 screen"] == .window,
              "screen sharing: Share Window gives the page a window (page: \(windowShare.page))")

        // Don't Allow: the page is refused, and stays refused without asking again.
        browser.screenSharePermissions["127.0.0.1 screen"] = nil
        let (refused, _) = await open(otherPage)
        let denied = await ask(Self.shareScreen, result: "__sailScreen", refused, nil, answer: .alertThirdButtonReturn)
        browser.close(refused, discard: true)
        let (refusedAgain, _) = await open(otherPage)
        let deniedAgain = await ask(Self.shareScreen, result: "__sailScreen", refusedAgain, nil, answer: nil)
        browser.close(refusedAgain, discard: true)
        check(denied.sheet != nil && denied.page == "NotAllowedError" && deniedAgain.sheet == nil && deniedAgain.page == "NotAllowedError",
              "screen sharing: Don't Allow refuses the page (NotAllowedError), and is remembered (got \(denied.page), then \(deniedAgain.page) with \(deniedAgain.sheet == nil ? "no sheet" : "a sheet"))")

        // A frame from another site (allow="display-capture") is named as that site in the page.
        let (host, frames) = await open(embed("display-capture"), frames: true)
        if let frame = frames.first {
            let framed = await ask(Self.shareScreen, result: "__sailScreen", host, frame, answer: .alertFirstButtonReturn)
            check(framed.sheet?.contains("Allow 127.0.0.1 (in localhost) to see your screen?") == true && framed.page == Self.mockScreen
                  && browser.screenSharePermissions["127.0.0.1 (in localhost) screen"] == .screen,
                  "screen sharing: a framed site is asked for as itself in the page (sheet: \(framed.sheet ?? "none"); page: \(framed.page))")
        } else {
            check(false, "screen sharing: a framed site is asked for as itself in the page (the frame didn't load)")
        }
        browser.close(host, discard: true)
    }

    // MARK: Location

    static let findMe = """
        window.__sailGeo = 'waiting';
        navigator.geolocation.getCurrentPosition((p) => {
          const c = p.coords;
          window.__sailGeo = [c.latitude, c.longitude, c.accuracy, c.altitude, c.altitudeAccuracy, c.heading, c.speed].join(' ');
        }, (e) => { window.__sailGeo = 'error ' + e.code; }, { timeout: 15000 });
        """
    /// The fake source's position, as the page prints it.
    static let fakeCoordinates = "37.4419 -122.143 25 12.5 3 90 1.5"

    func location(_ check: (Bool, String) -> Void) async {
        let fake = FakePositionSource()
        let saved = Location.shared.source
        Location.shared.source = fake
        let savedPermissions = browser.mediaPermissions
        browser.mediaPermissions = [:]
        defer {
            Location.shared.source = saved
            browser.mediaPermissions = savedPermissions
        }

        // Allow: the sheet names the site, and the page gets the fake position.
        TabDelegate.locationAskedThrough = []
        let (tab, _) = await open(page)
        guard tab.webView?.window != nil else {
            print("[selftest] SKIP location: Allow, Don't Allow, remembered, watch, high accuracy, macOS denied, framed site (window not on screen)")
            browser.close(tab, discard: true)
            return
        }
        let allowed = await ask(Self.findMe, result: "__sailGeo", tab, nil, answer: .alertFirstButtonReturn)
        browser.close(tab, discard: true)
        let sheet = allowed.sheet ?? ""
        // One request reaches Sail once, through one callback, whichever WebKit prefers (macOS 27
        // has a public one besides the private one).
        let asked = TabDelegate.locationAskedThrough
        let expected = if #available(macOS 27.0, *) { "public" } else { "private" }
        check(sheet.contains("Allow localhost to use your location?") && sheet.contains("Don't Allow")
              && allowed.page == Self.fakeCoordinates && !allowed.secondSheet && fake.starts >= 1
              && browser.mediaPermissions["localhost location"] == .grant && asked == [expected],
              "location: Allow gives the page the position (with altitude, heading, speed), one sheet naming the site (sheet: \(allowed.sheet ?? "none"); page: \(allowed.page); second sheet: \(allowed.secondSheet); WebKit asked through \(asked); source started \(fake.starts)×)")

        // Remembered: a new page on the same site isn't asked again.
        let (again, _) = await open(page)
        let remembered = await ask(Self.findMe, result: "__sailGeo", again, nil, answer: nil)
        check(remembered.sheet == nil && remembered.page == Self.fakeCoordinates,
              "location: a remembered Allow asks no second time (sheet: \(remembered.sheet ?? "none"); page: \(remembered.page))")

        // watchPosition starts the source (precise, as asked), clearWatch stops it.
        try? await Task.sleep(for: .milliseconds(500))
        let (startsBefore, stopsBefore) = (fake.starts, fake.stops)
        run("""
            window.__sailWatchCount = 0;
            window.__sailWatch = navigator.geolocation.watchPosition(() => { window.__sailWatchCount += 1; },
              (e) => { window.__sailWatchError = e.code; }, { enableHighAccuracy: true });
            """, again, nil)
        var watched = 0
        for _ in 0..<25 where watched == 0 {
            try? await Task.sleep(for: .milliseconds(200))
            watched = (try? await again.webView?.callAsyncJavaScript("return window.__sailWatchCount", contentWorld: .page)) as? Int ?? 0
        }
        let preciseWhileWatching = fake.highAccuracy
        let startedForWatch = fake.starts > startsBefore && fake.isRunning
        run("navigator.geolocation.clearWatch(window.__sailWatch)", again, nil)
        for _ in 0..<15 where fake.stops == stopsBefore { try? await Task.sleep(for: .milliseconds(200)) }
        browser.close(again, discard: true)
        check(watched >= 1 && startedForWatch && fake.stops > stopsBefore && !fake.isRunning,
              "location: watchPosition starts the position source and clearWatch stops it (positions \(watched), started \(startedForWatch), stops \(fake.stops - stopsBefore))")
        check(preciseWhileWatching && fake.accuracyChanges.contains(true),
              "location: enableHighAccuracy reaches the position source (changes: \(fake.accuracyChanges))")

        // Don't Allow: error 1 (PERMISSION_DENIED), and remembered.
        let (refused, _) = await open(otherPage)
        let denied = await ask(Self.findMe, result: "__sailGeo", refused, nil, answer: .alertSecondButtonReturn)
        browser.close(refused, discard: true)
        let (refusedAgain, _) = await open(otherPage)
        let deniedAgain = await ask(Self.findMe, result: "__sailGeo", refusedAgain, nil, answer: nil)
        browser.close(refusedAgain, discard: true)
        check(denied.sheet?.contains("Allow 127.0.0.1 to use your location?") == true && denied.page == "error 1"
              && deniedAgain.sheet == nil && deniedAgain.page == "error 1" && browser.mediaPermissions["127.0.0.1 location"] == .deny,
              "location: Don't Allow gives the page error 1, and is remembered (got \(denied.page), then \(deniedAgain.page) with \(deniedAgain.sheet == nil ? "no sheet" : "a sheet"))")

        // A frame from another site (allow="geolocation") is named as that site in the page. Two
        // such frames ask at once: one sheet answers both.
        let (host, frames) = await open(embed("geolocation"), frames: true)
        if frames.count == 2 {
            TabDelegate.locationAskedThrough = []
            run(Self.findMe, host, frames[1])
            run(Self.findMe, host, frames[0])
            let first = await self.sheet(host, seconds: 8)
            try? await Task.sleep(for: .seconds(1))  // both requests are in before the answer
            let text = first.map(words) ?? "none"
            if let first { first.sheetParent?.endSheet(first, returnCode: .alertFirstButtonReturn) }
            let pages = [await result("__sailGeo", host, frames[0]), await result("__sailGeo", host, frames[1])]
            try? await Task.sleep(for: .milliseconds(600))
            let second = host.webView?.window?.attachedSheet
            if let second { second.sheetParent?.endSheet(second, returnCode: .alertThirdButtonReturn) }
            check(text.contains("Allow 127.0.0.1 (in localhost) to use your location?") && pages == [Self.fakeCoordinates, Self.fakeCoordinates]
                  && second == nil && TabDelegate.locationAskedThrough.count == 2
                  && browser.mediaPermissions["127.0.0.1 (in localhost) location"] == .grant,
                  "location: a framed site is asked for as itself in the page, one sheet for two frames asking at once (sheet: \(text); pages: \(pages); requests: \(TabDelegate.locationAskedThrough.count); second sheet: \(second != nil))")

            // Both sites in this tab watch (both allowed by now). The frame's clearWatch leaves
            // the page's positions coming; closing the tab, still watching, stops the source.
            try? await Task.sleep(for: .milliseconds(500))
            let watch = """
                window.__sailGeoWatch = 'waiting';
                window.__sailWatchCount = 0;
                window.__sailWatch = navigator.geolocation.watchPosition(() => {
                  window.__sailGeoWatch = 'got'; window.__sailWatchCount += 1;
                }, (e) => { window.__sailGeoWatch = 'error ' + e.code; });
                """
            func pagePositions() async -> Int {
                (try? await host.webView?.callAsyncJavaScript("return window.__sailWatchCount", contentWorld: .page)) as? Int ?? -1
            }
            let stopsBefore = fake.stops
            run(watch, host, nil)
            let pageWatch = await result("__sailGeoWatch", host, nil)
            run(watch, host, frames[0])
            let frameWatch = await result("__sailGeoWatch", host, frames[0])
            run("navigator.geolocation.clearWatch(window.__sailWatch)", host, frames[0])
            try? await Task.sleep(for: .milliseconds(500))
            let before = await pagePositions()
            try? await Task.sleep(for: .milliseconds(1200))
            let after = await pagePositions()
            browser.close(host, discard: true)
            for _ in 0..<25 where fake.isRunning { try? await Task.sleep(for: .milliseconds(200)) }
            check(pageWatch == "got" && frameWatch == "got" && after > before && !fake.isRunning && fake.stops > stopsBefore,
                  "location: two sites watching in one tab: one stopping leaves the other's positions coming, closing the tab stops the source (page \(pageWatch), frame \(frameWatch); page positions after the frame's clearWatch \(before) → \(after); running after closing: \(fake.isRunning))")
        } else {
            check(false, "location: a framed site is asked for as itself in the page (\(frames.count) of 2 frames loaded)")
            browser.close(host, discard: true)
        }

        // macOS says no (Location Services off, or Sail not allowed): error 2 (POSITION_UNAVAILABLE)
        // and, once, where to turn it on.
        try? await Task.sleep(for: .milliseconds(300))
        fake.notAllowedByMacOS = true
        Location.shared.toldOwnerAboutSettings = false
        let (blocked, _) = await open(page)  // localhost: allowed above, so no permission sheet
        let macOS = await ask(Self.findMe, result: "__sailGeo", blocked, nil, answer: .alertSecondButtonReturn)
        browser.close(blocked, discard: true)
        let (blockedAgain, _) = await open(page)
        let macOSAgain = await ask(Self.findMe, result: "__sailGeo", blockedAgain, nil, answer: nil)
        browser.close(blockedAgain, discard: true)
        check(macOS.page == "error 2" && macOS.sheet?.contains("Location Services") == true && !macOS.secondSheet
              && macOSAgain.page == "error 2" && macOSAgain.sheet == nil,
              "location: macOS saying no gives the page error 2 and says once where to allow Sail (sheet: \(macOS.sheet ?? "none"); got \(macOS.page), then \(macOSAgain.page) with \(macOSAgain.sheet == nil ? "no sheet" : "a sheet"))")
    }
}

/// Stands in for CoreLocation: like it, a fixed position shortly after each start and then every
/// 0.4 s while running; or macOS's "no".
@MainActor
private final class FakePositionSource: PositionSource {
    var report: ((PositionReport) -> Void)?
    var notAllowedByMacOS = false
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var isRunning = false
    private(set) var highAccuracy = false
    private(set) var accuracyChanges: [Bool] = []
    /// Bumped by each start and stop, so an earlier run's updates end.
    private var run = 0

    func start() {
        starts += 1
        isRunning = true
        run += 1
        deliver(run, after: 0.1)
    }

    private func deliver(_ token: Int, after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isRunning, self.run == token else { return }
                if self.notAllowedByMacOS {
                    self.report?(.notAllowedByMacOS)
                    return
                }
                self.report?(.position(CLLocation(
                    coordinate: CLLocationCoordinate2D(latitude: 37.4419, longitude: -122.143), altitude: 12.5,
                    horizontalAccuracy: 25, verticalAccuracy: 3, course: 90, speed: 1.5, timestamp: .now)))
                self.deliver(token, after: 0.4)
            }
        }
    }

    func stop() {
        stops += 1
        isRunning = false
        run += 1
    }

    func setHighAccuracy(_ high: Bool) {
        accuracyChanges.append(high)
        highAccuracy = high
    }
}

/// The test's two sites on one loopback port: /page, and /embed (localhost) holding two 127.0.0.1
/// frames with the permission policy `allow`. Runs on the main queue.
final class SitePermissionServer: @unchecked Sendable {
    private let listener: NWListener
    private var ready = false

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback  // both 127.0.0.1 and ::1 (localhost)
        listener = try NWListener(using: parameters)
    }

    func start() async -> UInt16? {
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                let response = self?.respond(to: request) ?? ""
                connection.send(content: Data(response.utf8), isComplete: true,
                                completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        return await withCheckedContinuation { (done: CheckedContinuation<UInt16?, Never>) in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.ready else { return }
                switch state {
                case .ready: self.ready = true; done.resume(returning: self.listener.port?.rawValue)
                case .failed, .cancelled: self.ready = true; done.resume(returning: nil)
                default: break
                }
            }
            listener.start(queue: .main)
        }
    }

    func stop() { listener.cancel() }

    private func respond(to request: String) -> String {
        let lines = request.components(separatedBy: "\r\n")
        let target = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let host = lines.first { $0.lowercased().hasPrefix("host:") }.map { String($0.dropFirst(5)) } ?? ""
        let port = host.split(separator: ":").last.map(String.init) ?? ""
        let components = URLComponents(string: "http://x" + target)
        func page(_ html: String) -> String {
            "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
        }
        switch components?.path ?? "/" {
        case "/page":
            return page("<!doctype html><title>permissions: page</title><p>Site permissions test page</p>")
        case "/embed":
            // Only the two permission names the test uses, so nothing else reaches the attribute.
            let allow = components?.queryItems?.first { $0.name == "allow" }?.value
            let policy = ["display-capture", "geolocation"].contains(allow) ? allow! : ""
            return page("""
            <!doctype html><title>permissions: embed</title>
            <iframe src="http://127.0.0.1:\(port)/page?a" allow="\(policy)" width="300" height="150"></iframe>
            <iframe src="http://127.0.0.1:\(port)/page?b" allow="\(policy)" width="300" height="150"></iframe>
            """)
        default:
            return "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
    }
}
