import WebKit

/// Calls WebKit's internal BOOL setters that Safari uses (not public API). Each is looked up at run
/// time and skipped if missing, so a future macOS can only disable the feature, not crash Sail.
enum WebKitInternals {
    static func set(_ object: NSObject, _ setter: String, _ value: Bool) {
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        let selector = Selector((setter))
        guard let method = class_getInstanceMethod(type(of: object), selector) else { return }
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(object, selector, value)
    }

    static func set(_ object: NSObject, _ setter: String, _ value: CGFloat) {
        typealias Setter = @convention(c) (AnyObject, Selector, CGFloat) -> Void
        let selector = Selector((setter))
        guard let method = class_getInstanceMethod(type(of: object), selector) else { return }
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(object, selector, value)
    }

    /// A web view that isn't in a window yet takes its pixel density from the main display. With a
    /// 1x external display as main and the window on the Retina screen, a page that starts loading
    /// before it's attached sees devicePixelRatio 1, and Google Docs draws its text canvas at 1x
    /// (pixelated) for good. Until it's in a window, use the sharpest connected display instead;
    /// 0 hands control back to the window.
    static func setOffscreenScale(_ webView: WKWebView, inWindow: Bool) {
        let sharpest = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        set(webView, "_setOverrideDeviceScaleFactor:", inWindow ? 0 : sharpest)
    }

    static func set(_ object: NSObject, _ setter: String, _ value: UInt) {
        typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
        let selector = Selector((setter))
        guard let method = class_getInstanceMethod(type(of: object), selector) else { return }
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(object, selector, value)
    }

    static func get(_ object: NSObject, _ getter: String) -> Bool? {
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        let selector = Selector((getter))
        guard let method = class_getInstanceMethod(type(of: object), selector) else { return nil }
        return unsafeBitCast(method_getImplementation(method), to: Getter.self)(object, selector)
    }
}

/// Audio/video awareness for tabs: which tabs make sound (speaker button, and they don't sleep),
/// muting, and picture-in-picture. WebKit has no public mute or "is playing audio" API, so a small
/// script runs in every frame (in Sail's own script world, invisible to the page): it reports
/// media changes. Each frame checks in when it loads, and Sail sends mute/pause/PiP to every
/// frame itself: no postMessage, which pages would see (and Schoology's tool frame broke on).
enum Media {
    static let handlerName = "sailMedia"

    static let script = WKUserScript(source: """
    (() => {
      const frameID = Math.random().toString(36).slice(2);
      let muted = false;
      const media = () => [...document.querySelectorAll('video, audio')];

      // A video worth floating in picture in picture: playing with sound (muted autoplay is how
      // ads and GIF-style clips play) and a real size on the page. Sail's own tab mute doesn't
      // count as muted.
      const watchable = (m) => m.tagName === 'VIDEO' && !m.paused && !m.ended
        && (!m.muted || m.__sailMuted) && m.volume > 0 && m.clientWidth >= 200 && m.clientHeight >= 112;

      const report = () => {
        const list = media();
        const audible = list.some(m => !m.paused && !m.ended && !m.muted && m.volume > 0);
        const video = list.some(watchable);
        try { window.webkit.messageHandlers.\(handlerName).postMessage({ frameID, audible, video }); } catch (e) {}
      };

      const setMuted = (value) => {
        muted = value;
        for (const m of media()) {
          if (value && !m.muted) { m.muted = true; m.__sailMuted = true; }
          if (!value && m.__sailMuted) { m.muted = false; m.__sailMuted = false; }
        }
        report();
      };

      // A video coming back from picture in picture (its window's "back to tab" button or Sail).
      const modes = new WeakMap();
      document.addEventListener('webkitpresentationmodechanged', (e) => {
        const video = e.target;
        const previous = modes.get(video) || 'inline';
        modes.set(video, video.webkitPresentationMode);
        if (previous === 'picture-in-picture' && video.webkitPresentationMode === 'inline') {
          try { window.webkit.messageHandlers.\(handlerName).postMessage({ frameID, pipReturned: true }); } catch (err) {}
        }
      }, true);

      // Picture in picture for the biggest playing video in this frame; otherwise ask child frames.
      const pictureInPicture = (enter) => {
        const videos = media().filter(m => m.tagName === 'VIDEO' && (!enter || watchable(m)));
        videos.sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight);
        const video = videos[0];
        if (video && video.webkitSupportsPresentationMode && video.webkitSupportsPresentationMode('picture-in-picture')) {
          if (enter) video.webkitSetPresentationMode('picture-in-picture');
          else if (video.webkitPresentationMode === 'picture-in-picture') video.webkitSetPresentationMode('inline');
          return true;
        }
        return false;
      };

      // Pause/resume from Sail's media controls: resume only what Sail paused.
      const setPaused = (value) => {
        for (const m of media()) {
          if (value && !m.paused) { m.pause(); m.__sailPaused = true; }
          if (!value && m.__sailPaused) { m.__sailPaused = false; m.play().catch(() => {}); }
        }
      };

      for (const type of ['play', 'playing', 'pause', 'ended', 'volumechange', 'emptied']) {
        document.addEventListener(type, (event) => {
          // Newly started media in a muted tab stays muted.
          if (muted && type === 'play' && !event.target.muted) { event.target.muted = true; event.target.__sailMuted = true; }
          report();
        }, true);
      }
      // Check in, so Sail can reach this frame (and mute it now if the tab is muted).
      try { window.webkit.messageHandlers.\(handlerName).postMessage({ frameID, hello: true }); } catch (e) {}

      window.__sailSetMuted = setMuted;
      window.__sailSetPaused = setPaused;
      window.__sailPictureInPicture = pictureInPicture;
    })();
    """, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient)

    /// Link preview: reports the address of the link under the mouse, only when it changes.
    static let linkHandlerName = "sailLink"
    static let linkScript = WKUserScript(source: """
    (() => {
      let last = null;
      document.addEventListener('mouseover', (e) => {
        const link = e.target.closest && e.target.closest('a[href]');
        const href = link ? link.href : '';
        if (href !== last) {
          last = href;
          // Its text too (textContent: no layout), for naming the tab it opens.
          const text = link ? (link.textContent || link.getAttribute('aria-label') || link.title || '')
            .replace(/\\s+/g, ' ').trim().slice(0, 200) : '';
          try { window.webkit.messageHandlers.\(linkHandlerName).postMessage({ href, text }); } catch (err) {}
        }
      }, true);
      // The mouse left the page (to the sidebar, another window): no link under it any more.
      document.addEventListener('mouseout', (e) => {
        if (!e.relatedTarget && last) {
          last = '';
          try { window.webkit.messageHandlers.\(linkHandlerName).postMessage({ href: '', text: '' }); } catch (err) {}
        }
      }, true);
    })();
    """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)

    final class LinkBridge: NSObject, WKScriptMessageHandler {
        weak var tab: Tab?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let body = message.body as? [String: Any]
            let href = body?["href"] as? String ?? message.body as? String ?? ""
            let text = body?["text"] as? String
            MainActor.assumeIsolated {
                tab?.hoveredLink = href.isEmpty ? nil : href
                tab?.hoveredLinkText = href.isEmpty ? nil : text
                if let tab { tab.browser?.hoveredLinkChanged(tab) }  // the shift-hover preview (PLAN.md 60)
            }
        }
    }

    /// Receives the script's reports. Holds the tab weakly; WebKit holds this object strongly.
    final class Bridge: NSObject, WKScriptMessageHandler {
        weak var tab: Tab?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            if body["printIntent"] as? Bool == true {
                MainActor.assumeIsolated { tab?.printIntended() }
                return
            }
            guard let frameID = body["frameID"] as? String else { return }
            if body["hello"] as? Bool == true {
                let frame = message.frameInfo
                MainActor.assumeIsolated { tab?.frameCheckedIn(frame) }
                return
            }
            if body["pipReturned"] as? Bool == true {
                MainActor.assumeIsolated { if let tab { tab.browser?.pictureInPictureReturned(tab) } }
                return
            }
            let audible = body["audible"] as? Bool ?? false
            let video = body["video"] as? Bool ?? false
            MainActor.assumeIsolated { tab?.mediaChanged(frameID: frameID, audible: audible, video: video) }
        }
    }
}

/// Site fixes, kept to the one site each needs.
enum SiteQuirks {
    /// Schoology shows LTI tools (Google Assignments) in a frame it sets to height 0, then waits
    /// for the tool to ask for a height. Google's tool never asks in Sail, so the assignment
    /// loaded but was invisible. If the frame is still 0 tall after loading, give it the height
    /// Schoology's own markup asks for (at least 600px, filling the window). A later resize from
    /// the tool still wins.
    static let schoologyToolFrame = WKUserScript(source: """
    (() => {
      if (!/(^|\\.)schoology\\.com$/.test(location.hostname)) return;
      const fix = (frame) => {
        if (frame.__sailSized || frame.style.height !== '0px') return;
        frame.__sailSized = true;
        const wanted = parseInt(frame.getAttribute('height'), 10) || 600;
        const room = innerHeight - frame.getBoundingClientRect().top - 24;
        frame.style.height = Math.max(wanted, room) + 'px';
      };
      const watch = (frame) => frame.addEventListener('load', () => setTimeout(() => fix(frame), 1500));
      const look = () => document.querySelectorAll('iframe#external-tool-iframe').forEach(f => {
        if (!f.__sailWatched) { f.__sailWatched = true; watch(f); }
      });
      look();
      new MutationObserver(look).observe(document.documentElement, { childList: true, subtree: true });
    })();
    """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)

    /// Google Slides/Docs' Print button, File → Print and ⌘P: tells Sail a print was asked for, so
    /// the PDF the page then fetches gets the print sheet. (For Safari, Google sends Print the same
    /// download as Download → PDF; Sail can't tell them apart from the request.) Runs in the
    /// editor's own blank frames too: typing, ⌘P included, goes to a hidden one.
    static let googlePrintIntent = WKUserScript(source: """
    (() => {
      let top = '';
      try { top = window.top.location.hostname; } catch (e) { return; }
      if (top !== 'docs.google.com') return;
      let last = 0;
      const tell = () => {
        if (Date.now() - last < 500) return;
        last = Date.now();
        try { window.webkit.messageHandlers.\(Media.handlerName).postMessage({ printIntent: true }); } catch (e) {}
      };
      const isPrint = (target) => {
        const el = target && target.closest ? target : target && target.parentElement;
        if (!el) return false;
        const button = el.closest('[aria-label]');
        if (button && /^Print\\b/.test(button.getAttribute('aria-label')) && !/^Print settings/.test(button.getAttribute('aria-label'))) return true;
        const item = el.closest('.goog-menuitem');
        const text = item ? item.textContent.trim() : '';
        return /^Print\\b/.test(text) && !/^Print settings/.test(text);
      };
      for (const type of ['mouseup', 'click']) {
        document.addEventListener(type, (e) => { if (isPrint(e.target)) tell(); }, true);
      }
      document.addEventListener('keydown', (e) => {
        if ((e.metaKey || e.ctrlKey) && !e.shiftKey && !e.altKey && e.key.toLowerCase() === 'p') tell();
      }, true);
    })();
    """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)

    /// Schoology's standalone tool page (/external_tool/…/launch, which loads …/launch/iframe and
    /// posts into it) frames the tool without passing on the microphone, so WebKit refuses
    /// Edpuzzle's voice answers before Sail is ever asked. Its assignment page does pass them on.
    /// Every frame in a Schoology page may ask for the microphone and camera, any site: set before
    /// the tool's page loads, which is when WebKit reads it. Sail still asks you per site.
    static let schoologyFrameAllow = WKUserScript(source: """
    (() => {
      if (!/(^|\\.)schoology\\.com$/.test(location.hostname)) return;
      const wanted = ['microphone', 'camera'];
      const allow = (frame) => {
        const parts = (frame.getAttribute('allow') || '').split(';').map(s => s.trim()).filter(Boolean);
        const kept = parts.filter(p => !wanted.includes(p.split(/\\s+/)[0]));
        const value = kept.concat(wanted.map(w => w + ' *')).join('; ');
        if (frame.getAttribute('allow') !== value) frame.setAttribute('allow', value);
      };
      const look = (root) => {
        if (root.tagName === 'IFRAME') allow(root);
        if (root.querySelectorAll) root.querySelectorAll('iframe').forEach(allow);
      };
      new MutationObserver((records) => records.forEach((r) => {
        if (r.type === 'attributes') allow(r.target);
        else r.addedNodes.forEach(look);
      })).observe(document, { childList: true, subtree: true, attributes: true, attributeFilter: ['allow'] });
      look(document);
    })();
    """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)
}

extension Tab {
    func installMediaWatcher(on webView: WKWebView) {
        // Lets WebKit track the page's main media, which picture-in-picture needs (as in Safari).
        WebKitInternals.set(webView, "_setWantsMediaPlaybackControlsView:", true)
        let controller = webView.configuration.userContentController
        mediaBridge.tab = self
        controller.addUserScript(Media.script)
        controller.addUserScript(Hibernator.draftWatcher)
        controller.add(mediaBridge, contentWorld: .defaultClient, name: Media.handlerName)
        linkBridge.tab = self
        controller.addUserScript(Media.linkScript)
        controller.addUserScript(SiteQuirks.schoologyToolFrame)
        controller.addUserScript(SiteQuirks.schoologyFrameAllow)
        controller.addUserScript(SiteQuirks.googlePrintIntent)
        controller.add(linkBridge, contentWorld: .defaultClient, name: Media.linkHandlerName)
    }

    func removeMediaWatcher(from webView: WKWebView) {
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: Media.handlerName, contentWorld: .defaultClient)
        controller.removeScriptMessageHandler(forName: Media.linkHandlerName, contentWorld: .defaultClient)
        hoveredLink = nil
        controller.removeAllUserScripts()
        mediaFrames = [:]
        scriptFrames = []
        isAudible = false
        isPlayingVideo = false
        isMediaPaused = false
    }

    func mediaChanged(frameID: String, audible: Bool, video: Bool) {
        mediaFrames[frameID] = (audible, video)
        let wasAudible = isAudible
        isAudible = mediaFrames.values.contains { $0.audible }
        isPlayingVideo = mediaFrames.values.contains { $0.video }
        if isAudible != wasAudible, browser?.visibleTabs.contains(where: { $0 === self }) == true {
            browser?.screenTime?.soundChanged()
        }
    }

    /// A new page replaces all frames, so their reports no longer apply.
    func resetMedia() {
        hoveredLink = nil
        isMediaPaused = false
        mediaFrames = [:]
        isAudible = false
        isPlayingVideo = false
    }

    /// A frame's media script loaded. The main frame is always reachable; others are kept so
    /// mute/pause/PiP reach them too.
    func frameCheckedIn(_ frame: WKFrameInfo) {
        if !frame.isMainFrame { scriptFrames.append(frame) }
        if isMuted { runInFrames("window.__sailSetMuted && window.__sailSetMuted(true)", [:], only: frame) }
    }

    /// Runs a media script function in the main frame and every frame that checked in.
    private func runInFrames(_ js: String, _ arguments: [String: Any], only: WKFrameInfo? = nil) {
        guard let webView else { return }
        let frames: [WKFrameInfo?] = only.map { [$0] } ?? ([nil] + scriptFrames)
        for frame in frames {
            webView.callAsyncJavaScript(js, arguments: arguments, in: frame, in: .defaultClient) { _ in }
        }
    }

    /// Pause/resume from the sidebar's media controls. Paused tabs keep their controls row.
    func setPaused(_ paused: Bool) {
        isMediaPaused = paused
        runInFrames("window.__sailSetPaused && window.__sailSetPaused(p)", ["p": paused])
    }

    /// Mutes everything the page plays, Web Audio too (games), with WebKit's page mute as in
    /// Safari (_WKMediaAudioMuted = 1). The script also mutes media elements, so the speaker icon
    /// knows the tab is quiet.
    func setMuted(_ muted: Bool) {
        if isMuted != muted { browser?.markDirty() }
        isMuted = muted
        if let webView { WebKitInternals.set(webView, "_setPageMuted:", UInt(muted ? 1 : 0)) }
        runInFrames("window.__sailSetMuted && window.__sailSetMuted(m)", ["m": muted])
    }

    /// Shows the tab's playing video in a floating picture-in-picture window (or puts it back).
    ///
    /// Web pages may only start picture-in-picture from a click inside the page, so a request from
    /// Sail's own button is refused. Safari uses WebKit's internal toggle for this; so does Sail when
    /// it's available (not public API, so it's looked up at run time and skipped if Apple removes it),
    /// with the page script as a fallback.
    /// Ends video full screen the way Esc does: WebKit's full-screen window asks the page to
    /// leave, and WebKit animates the page back into its holder. (`closeAllMediaPresentations`
    /// takes WebKit's teardown path instead: the page didn't come back, and the browser window
    /// could stay behind WebKit's empty full-screen Space.) False when not in full screen.
    @discardableResult
    func leaveVideoFullScreen() -> Bool {
        guard let webView, webView.fullscreenState == .enteringFullscreen || webView.fullscreenState == .inFullscreen else {
            return false
        }
        FullscreenDiagnostics.shared.note("[sail] leaving video full screen for \(FullscreenDiagnostics.host(self)) (\(FullscreenDiagnostics.describe(webView)))")
        if let window = webView.window, !window.isBrowserWindow {
            window.cancelOperation(nil)
        } else {
            webView.evaluateJavaScript("document.exitFullscreen && document.exitFullscreen()", in: nil, in: .defaultClient)
        }
        return true
    }

    /// How long a picture-in-picture change takes to finish (WebKit's animation is ~0.5 s).
    static let pictureInPictureSettle: TimeInterval = 1.0

    var isInPictureInPicture: Bool {
        webView.flatMap { WebKitInternals.get($0, "_isPictureInPictureActive") } ?? false
    }

    func pictureInPicture(_ enter: Bool) {
        guard let webView else { return }
        PiPGuard.install()
        FullscreenDiagnostics.shared.note("[sail] picture in picture \(enter ? "on" : "off") for \(FullscreenDiagnostics.host(self)) (\(FullscreenDiagnostics.describe(webView)))")
        if let until = videoReturningUntil, until > .now { return }
        // One change at a time: a change asked for while the last one is still animating waits,
        // and only the latest one asked for meanwhile happens (on, off, on in 300 ms is just "on").
        if let settles = pictureInPictureSettlesAt, settles > .now {
            let waiting = pictureInPicturePending != nil
            pictureInPicturePending = enter
            FullscreenDiagnostics.shared.note("[sail] picture in picture \(enter ? "on" : "off") waits for the last change to finish")
            if !waiting {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(max(0, settles.timeIntervalSinceNow)))
                    // WebKit can take longer than the animation: wait (up to 1 s more) for it to
                    // reach what was asked last.
                    for _ in 0..<10 {
                        guard let self, let asked = self.pictureInPictureRequested, self.webView != nil else { break }
                        if self.isInPictureInPicture == asked { break }
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    guard let self, let next = self.pictureInPicturePending else { return }
                    self.pictureInPicturePending = nil
                    self.pictureInPictureSettlesAt = nil
                    self.pictureInPicture(next)
                }
            }
            return
        }
        pictureInPicturePending = nil
        if !enter { sailEndedPictureInPictureAt = .now }
        let toggle = Selector(("_togglePictureInPicture"))
        if webView.responds(to: toggle) {
            if webView.responds(to: Selector(("_updateMediaPlaybackControlsManager"))) {
                webView.perform(Selector(("_updateMediaPlaybackControlsManager")))
            }
            let active = WebKitInternals.get(webView, "_isPictureInPictureActive") ?? false
            let canToggle = WebKitInternals.get(webView, "_canTogglePictureInPicture") ?? true
            if active != enter && canToggle {
                pictureInPictureRequested = enter
                pictureInPictureSettlesAt = Date.now.addingTimeInterval(Self.pictureInPictureSettle)
                webView.perform(toggle)
                return
            }
            if active == enter { return }
        }
        pictureInPictureRequested = enter
        pictureInPictureSettlesAt = Date.now.addingTimeInterval(Self.pictureInPictureSettle)
        runInFrames("window.__sailPictureInPicture && window.__sailPictureInPicture(e)", ["e": enter])
    }
}
