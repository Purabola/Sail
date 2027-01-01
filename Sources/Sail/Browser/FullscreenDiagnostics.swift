import AppKit
import WebKit
import os

/// Diagnostics for video full screen going black (PLAN.md section 54). Writes a plain-text log to
/// ~/Library/Logs/Sail/fullscreen.log (or SAIL_STATE_DIR/fullscreen.log for a test copy):
/// - every full-screen enter and exit, with where WebKit put the page;
/// - once a second while a video is full screen, and for 10 s after: the page's window and
///   Sail's other windows, and every 2 s the video itself
///   (playing, frames reaching the screen, what covers its center, YouTube's player state);
/// - everything Sail does that could touch a full-screen page: tab switches, sleep, picture in
///   picture, the page holder moving the page, a page process ending, memory pressure, app and
///   Space switches, display sleep, screen changes;
/// - Help › Mark Full-Screen Problem (⌃⌥⌘M) writes a full dump right away, with a picture of
///   Sail's own windows on screen (anything of Sail's covering the video shows up in it; the
///   video itself doesn't: WebKit's video layer isn't in window captures). Last 20 kept.
/// Off by default (the sampler and the page probe cost energy during every full-screen video;
/// performance audit, PLAN.md §71). On with `defaults write io.github.purabola.sail SailFullscreenDiagnostics
/// -bool YES`, or for the rest of the session by Help › Mark Full-Screen Problem. The page holder's
/// repair (UI/BrowserView.swift) does not depend on this log and always runs.
@MainActor
final class FullscreenDiagnostics {
    static let shared = FullscreenDiagnostics()
    static let osLog = Logger(subsystem: "io.github.purabola.sail", category: "fullscreen")

    private(set) var enabled: Bool = {
        let env = ProcessInfo.processInfo.environment
        if env["SAIL_FULLSCREEN_TEST"] != nil || env["SAIL_FULLSCREEN_EXPERIMENT"] != nil { return true }
        return UserDefaults.standard.object(forKey: "SailFullscreenDiagnostics") as? Bool ?? false
    }()
    /// Set by start(browser:) even when off, so Mark can turn logging on later.
    private weak var owner: Browser?
    private weak var browser: Browser?
    private var handle: FileHandle?
    private let directory: URL
    private var sampler: Timer?
    private var sampleCount = 0
    /// When the last video full screen ended (sampling goes on for 10 s after).
    private var lastFullscreenEnd: Date?
    private var observers: [NSObjectProtocol] = []
    private var watches: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
    private let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    private init() {
        if let state = ProcessInfo.processInfo.environment["SAIL_STATE_DIR"] {
            directory = URL(fileURLWithPath: state)
        } else {
            directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Sail")
        }
    }

    var logURL: URL { directory.appendingPathComponent("fullscreen.log") }

    // MARK: Writing

    /// One line in the log (and in the unified log, category "fullscreen").
    func note(_ text: @autoclosure () -> String) {
        guard enabled else { return }
        let line = text()
        Self.osLog.notice("\(line, privacy: .public)")
        write("\(clock.string(from: .now)) \(line)\n")
    }

    /// Only near a video full screen (during it, or within 10 s of one): for events that happen
    /// all the time otherwise (the page holder re-checking its page on every layout change).
    func noteNearFullscreen(_ text: @autoclosure () -> String) {
        guard enabled, isNearFullscreen else { return }
        note(text())
    }

    var isNearFullscreen: Bool {
        if fullscreenTabs.isEmpty == false { return true }
        if let end = lastFullscreenEnd, Date.now.timeIntervalSince(end) < 10 { return true }
        return !Self.webKitFullscreenWindows.isEmpty
    }

    private func write(_ text: String) {
        if handle == nil { open() }
        handle?.write(Data(text.utf8))
    }

    private func open() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Keep it to ~20 MB: the previous log becomes fullscreen.1.log.
        if let size = (try? FileManager.default.attributesOfItem(atPath: logURL.path)[.size]) as? Int, size > 20_000_000 {
            let old = directory.appendingPathComponent("fullscreen.1.log")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: logURL, to: old)
        }
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: logURL)
        _ = try? handle?.seekToEnd()
    }

    // MARK: Setup

    func start(browser: Browser) {
        owner = browser
        guard enabled, self.browser == nil else { return }
        self.browser = browser
        let info = ProcessInfo.processInfo
        note("=== Sail started (pid \(info.processIdentifier), macOS \(info.operatingSystemVersionString)); screens: \(Self.screens())")
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        let appEvents: [(NotificationCenter, Notification.Name, String)] = [
            (center, NSApplication.didBecomeActiveNotification, "app active"),
            (center, NSApplication.didResignActiveNotification, "app inactive"),
            (center, NSApplication.didHideNotification, "app hidden"),
            (center, NSApplication.didUnhideNotification, "app unhidden"),
            (center, NSApplication.didChangeScreenParametersNotification, "screens changed"),
            (workspace, NSWorkspace.activeSpaceDidChangeNotification, "macOS Space changed"),
            (workspace, NSWorkspace.screensDidSleepNotification, "displays asleep"),
            (workspace, NSWorkspace.screensDidWakeNotification, "displays awake"),
            (workspace, NSWorkspace.willSleepNotification, "Mac going to sleep"),
            (workspace, NSWorkspace.didWakeNotification, "Mac woke"),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, "session inactive (locked or switched user)"),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, "session active"),
            (workspace, NSWorkspace.didActivateApplicationNotification, "app in front"),
        ]
        for (nc, name, label) in appEvents {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    var text = label
                    if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                        text += ": \(app.bundleIdentifier ?? app.localizedName ?? "?")"
                    }
                    if name == NSApplication.didChangeScreenParametersNotification { text += ": \(Self.screens())" }
                    self?.note("[event] \(text)")
                }
            })
        }
        // Windows: the browser window and WebKit's full-screen windows only.
        let windowEvents: [(Notification.Name, String)] = [
            (NSWindow.didChangeOcclusionStateNotification, "occlusion"),
            (NSWindow.didBecomeKeyNotification, "became key"),
            (NSWindow.didResignKeyNotification, "resigned key"),
            (NSWindow.didEnterFullScreenNotification, "entered macOS full screen"),
            (NSWindow.didExitFullScreenNotification, "left macOS full screen"),
            (NSWindow.didChangeScreenNotification, "moved to another screen"),
            (NSWindow.willCloseNotification, "closing"),
            (NSWindow.didMiniaturizeNotification, "minimized"),
            (NSWindow.didDeminiaturizeNotification, "restored"),
        ]
        for (name, label) in windowEvents {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let window = note.object as? NSWindow,
                          window.isBrowserWindow || Self.isWebKitFullscreenWindow(window) else { return }
                    self.note("[window] \(Self.describe(window)) \(label)")
                }
            })
        }
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let level = self.pressure.data.contains(.critical) ? "critical" : "warning"
                self.note("[event] memory pressure \(level)")
            }
        }
        pressure.activate()
    }

    /// Follows one web view's full-screen state for as long as it lives.
    func watch(_ webView: WKWebView, tab: Tab) {
        guard enabled else { return }
        let id = ObjectIdentifier(webView)
        watches[id] = webView.observe(\.fullscreenState, options: [.old, .new]) { [weak self, weak tab] webView, change in
            MainActor.assumeIsolated {
                guard let self else { return }
                let old = change.oldValue.map(Self.name) ?? "?"
                self.note("[state] \(Self.host(tab)) \(old) → \(Self.name(webView.fullscreenState)) | \(Self.describe(webView))")
                switch webView.fullscreenState {
                case .enteringFullscreen, .inFullscreen: self.startSampling()
                case .notInFullscreen: self.lastFullscreenEnd = .now
                default: break
                }
            }
        }
    }

    func unwatch(_ webView: WKWebView) {
        watches[ObjectIdentifier(webView)] = nil
    }

    // MARK: Sampling

    private var fullscreenTabs: [Tab] {
        browser?.allTabs.filter { $0.webView.map { $0.fullscreenState != .notInFullscreen } ?? false } ?? []
    }

    private func startSampling() {
        guard sampler == nil else { return }
        sampleCount = 0
        sampler = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
    }

    private func sample() {
        guard isNearFullscreen else {
            sampler?.invalidate()
            sampler = nil
            note("[sample] stopped (no video full screen for 10 s)")
            return
        }
        sampleCount += 1
        let tabs = fullscreenTabs
        let windows = Self.webKitFullscreenWindows
        var line = "[sample] \(tabs.isEmpty ? "no tab in full screen" : tabs.map { "\(Self.host($0)): \(Self.describe($0.webView))" }.joined(separator: "; "))"
        line += " | WebKit full-screen windows: \(windows.isEmpty ? "none" : windows.map(Self.describe).joined(separator: ", "))"
        if let window = NSWindow.browser { line += " | browser window: \(Self.describe(window))" }
        line += " | app active \(NSApp.isActive), key \(NSApp.keyWindow.map(Self.describe) ?? "none")"
        note(line)
        if sampleCount % 2 == 1 {
            for tab in tabs { probePage(tab, label: "[page]") }
        }
    }

    /// The video as the page sees it: playing, frames presented, what covers its center.
    private func probePage(_ tab: Tab, label: String) {
        guard let webView = tab.webView else { return }
        let host = Self.host(tab)
        Task { @MainActor [weak self, weak webView] in
            guard let webView else { return }
            let reply = try? await webView.callAsyncJavaScript(Self.pageScript, contentWorld: .defaultClient)
            self?.note("\(label) \(host): \((reply as? String) ?? "no answer (page busy or gone)")")
        }
    }

    // MARK: Marks and dumps

    /// Help › Mark Full-Screen Problem: everything at once, and a screenshot.
    func mark() {
        if !enabled {
            // Logging was off: turn it on for the rest of this session, from now on.
            enabled = true
            if let owner {
                start(browser: owner)
                for tab in owner.allTabs { if let webView = tab.webView { watch(webView, tab: tab) } }
            }
            note("[MARK] diagnostics were off; on from now until Sail quits")
        }
        note("[MARK] marked by you")
        dump(reason: "marked")
    }

    private func dump(reason: String) {
        note("[dump] \(reason): screens \(Self.screens())")
        for window in NSApp.windows where window.isVisible {
            note("[dump] window \(Self.describe(window)) frame \(window.frame) level \(window.level.rawValue) behavior \(window.collectionBehavior.rawValue)")
        }
        for tab in browser?.visibleTabs ?? [] {
            note("[dump] shown tab \(Self.host(tab)): \(Self.describe(tab.webView))")
            if let webView = tab.webView { note("[dump] views: \(Self.chain(webView))") }
            probePage(tab, label: "[dump page]")
        }
        for tab in fullscreenTabs where !(browser?.visibleTabs.contains { $0 === tab } ?? false) {
            note("[dump] full-screen tab not shown in Sail: \(Self.host(tab)): \(Self.describe(tab.webView))")
            probePage(tab, label: "[dump page]")
        }
        for window in Self.webKitFullscreenWindows {
            note("[dump] full-screen window \(Self.describe(window)) content: \(Self.tree(window.contentView, depth: 0))")
        }
        saveScreenshot(reason: reason)
    }

    private func saveScreenshot(reason: String) {
        guard let image = Self.captureSailWindowsOnScreen() else {
            note("[dump] no screenshot (capture failed)")
            return
        }
        let shots = directory.appendingPathComponent("fullscreen-shots")
        try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        let stamp = clock.string(from: .now).replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: ":", with: "-")
        let file = shots.appendingPathComponent("\(stamp)-\(reason.replacingOccurrences(of: " ", with: "-")).png")
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
        note("[dump] screenshot \(file.lastPathComponent) (\(image.width)×\(image.height))")
        // Keep the last 20.
        if let files = try? FileManager.default.contentsOfDirectory(at: shots, includingPropertiesForKeys: nil).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }),
           files.count > 20 {
            files.prefix(files.count - 20).forEach { try? FileManager.default.removeItem(at: $0) }
        }
    }

    // MARK: Descriptions

    static func name(_ state: WKWebView.FullscreenState) -> String {
        switch state {
        case .notInFullscreen: "inline"
        case .enteringFullscreen: "entering"
        case .inFullscreen: "in"
        case .exitingFullscreen: "exiting"
        @unknown default: "?"
        }
    }

    static func host(_ tab: Tab?) -> String {
        guard let tab else { return "(gone)" }
        return tab.url?.host() ?? tab.url?.scheme ?? "(no page)"
    }

    static func describe(_ webView: WKWebView?) -> String {
        guard let webView else { return "asleep" }
        let window = webView.window.map(describe) ?? "no window"
        let holder = webView.superview.map { String(describing: type(of: $0)) } ?? "no superview"
        let frame = webView.frame
        var text = "\(name(webView.fullscreenState)) in \(holder) of \(window), \(Int(frame.width))×\(Int(frame.height))"
        if webView.isHiddenOrHasHiddenAncestor { text += " HIDDEN" }
        if webView.alphaValue < 1 { text += " alpha \(webView.alphaValue)" }
        if webView.layer == nil { text += " NO LAYER" }
        // WebKit's own views inside it: the layer host (WKFlippedView) and overlays like Live Text.
        text += " [" + webView.subviews.map { "\(type(of: $0)) \(Int($0.frame.width))×\(Int($0.frame.height))\($0.isHidden ? " hidden" : "")" }.joined(separator: ", ") + "]"
        if let pid = webView.value(forKey: "_webProcessIdentifier") as? Int32 { text += " pid \(pid)" }
        return text
    }

    static func describe(_ window: NSWindow) -> String {
        let kind = window.isBrowserWindow ? "browser" : String(describing: type(of: window))
        var flags: [String] = []
        if window.isVisible { flags.append("visible") } else { flags.append("NOT VISIBLE") }
        if !window.occlusionState.contains(.visible) { flags.append("occluded") }
        if !window.isOnActiveSpace { flags.append("other Space") }
        if window.isKeyWindow { flags.append("key") }
        if window.styleMask.contains(.fullScreen) { flags.append("macOS full screen") }
        if window.isMiniaturized { flags.append("minimized") }
        if window.alphaValue < 1 { flags.append("alpha \(window.alphaValue)") }
        let screen = window.screen.flatMap(\.displayID).map { "display \($0)" } ?? "no screen"
        return "\(kind)#\(window.windowNumber) (\(flags.joined(separator: ", ")), \(screen))"
    }

    static func screens() -> String {
        NSScreen.screens.map { screen in
            let edr = screen.maximumExtendedDynamicRangeColorComponentValue
            let potential = screen.maximumPotentialExtendedDynamicRangeColorComponentValue
            return "\(screen.localizedName) \(Int(screen.frame.width))×\(Int(screen.frame.height))@\(screen.backingScaleFactor)x EDR \(String(format: "%.2f", edr))/\(String(format: "%.2f", potential))"
        }.joined(separator: "; ")
    }

    static func chain(_ view: NSView) -> String {
        var parts: [String] = []
        var current: NSView? = view
        while let v = current {
            var text = "\(type(of: v)) \(Int(v.frame.width))×\(Int(v.frame.height))"
            if v.isHidden { text += " hidden" }
            if v.alphaValue < 1 { text += " alpha \(v.alphaValue)" }
            if let layer = v.layer, layer.isHidden || layer.opacity < 1 { text += " layer hidden \(layer.isHidden) opacity \(layer.opacity)" }
            parts.append(text)
            current = v.superview
        }
        return parts.joined(separator: " → ")
    }

    static func tree(_ view: NSView?, depth: Int) -> String {
        guard let view, depth < 6 else { return "" }
        var text = "\(type(of: view)) \(Int(view.frame.minX)),\(Int(view.frame.minY)) \(Int(view.frame.width))×\(Int(view.frame.height))"
        if view.isHidden { text += " hidden" }
        if view.alphaValue < 1 { text += " alpha \(view.alphaValue)" }
        let children = view.subviews.map { tree($0, depth: depth + 1) }.filter { !$0.isEmpty }
        if !children.isEmpty { text += " [" + children.joined(separator: ", ") + "]" }
        return text
    }

    // MARK: WebKit's windows and the screen

    static func isWebKitFullscreenWindow(_ window: NSWindow) -> Bool {
        let name = String(describing: type(of: window))
        return !window.isBrowserWindow && (name.hasPrefix("WebCore") || name.hasPrefix("WK")) && name.contains("FullScreen")
    }

    /// WebKit's own full-screen windows on screen.
    static var webKitFullscreenWindows: [NSWindow] {
        NSApp.windows.filter { $0.isVisible && isWebKitFullscreenWindow($0) }
    }

    /// Sail's windows as they're stacked on the main screen right now (without Screen Recording
    /// permission macOS leaves out other apps' windows; WebKit's video layer is left out too).
    static func captureSailWindowsOnScreen() -> CGImage? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
              let screen = NSScreen.screens.first else { return nil }
        // Every window on screen, at 1 pixel per point.
        let rect = CGRect(origin: .zero, size: screen.frame.size)
        return unsafeBitCast(sym, to: Capture.self)(rect, 1, 0, 1 << 4)?.takeRetainedValue()
    }

    /// Runs in Sail's own script world (the page can't see it). Reports the full-screen element,
    /// its biggest video, whether frames reach the screen in 0.5 s, what's at the video's center,
    /// and YouTube's player state classes.
    static let pageScript = """
    return await new Promise(done => {
      const fs = document.fullscreenElement || document.webkitFullscreenElement;
      const scope = fs || document;
      const videos = [...scope.querySelectorAll('video')].concat(fs && fs.tagName === 'VIDEO' ? [fs] : []);
      videos.sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight);
      const v = videos[0];
      const out = [`vis ${document.visibilityState}`, `fs ${fs ? fs.tagName + (fs.id ? '#' + fs.id : '') : 'none'}`];
      const player = document.getElementById('movie_player');
      if (player) {
        const cls = [...player.classList].filter(c => /mode|showing|ad-|playing|paused|buffering|ended|unstarted|fullscreen/.test(c));
        out.push(`yt [${cls.join(' ')}]`);
        const err = document.querySelector('.ytp-error');
        if (err && err.offsetParent) out.push(`yt error "${(err.innerText || '').slice(0, 80).replace(/\\s+/g, ' ')}"`);
      }
      if (!v) { out.push('no video'); done(out.join(' | ')); return; }
      const r = v.getBoundingClientRect();
      const s = getComputedStyle(v);
      out.push(`video ${videos.length} ${v.videoWidth}×${v.videoHeight} shown ${Math.round(r.width)}×${Math.round(r.height)} at ${Math.round(r.left)},${Math.round(r.top)}`);
      out.push(`t ${v.currentTime.toFixed(1)}/${(v.duration || 0).toFixed(0)} paused ${v.paused} ended ${v.ended} ready ${v.readyState} net ${v.networkState} err ${v.error ? v.error.code : '-'} mode ${v.webkitPresentationMode || '-'} rate ${v.playbackRate}`);
      out.push(`style display ${s.display} visibility ${s.visibility} opacity ${s.opacity}`);
      const cx = r.left + r.width / 2, cy = r.top + r.height / 2;
      const top = document.elementFromPoint(cx, cy);
      if (top) out.push(`at center ${top.tagName}${top.id ? '#' + top.id : ''}${top.className && typeof top.className === 'string' ? '.' + top.className.trim().split(/\\s+/).slice(0, 3).join('.') : ''} bg ${getComputedStyle(top).backgroundColor}`);
      let frames = 0, counting = true;
      const cb = () => { if (counting) { frames++; v.requestVideoFrameCallback(cb); } };
      if (v.requestVideoFrameCallback) v.requestVideoFrameCallback(cb);
      let paints = 0;
      const tick = () => { if (counting) { paints++; requestAnimationFrame(tick); } };
      requestAnimationFrame(tick);
      setTimeout(() => {
        counting = false;
        const q = v.getVideoPlaybackQuality ? v.getVideoPlaybackQuality() : null;
        out.push(`frames ${frames} paints ${paints} in 0.5 s`);
        if (q) out.push(`quality total ${q.totalVideoFrames} dropped ${q.droppedVideoFrames}`);
        done(out.join(' | '));
      }, 500);
    });
    """
}
