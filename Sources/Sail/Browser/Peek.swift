import AppKit
import WebKit

/// Peek (PLAN.md 60), after Arc's: a link you shift-click opens in a card floating over the
/// window instead of replacing the page. It's an ordinary `Tab` that isn't in any Space: it uses
/// the current Space's profile (so you stay signed in), and nothing about it is saved, sent to
/// extensions, recorded in History or shown in the sidebar. Esc, ⌘W, a click outside it or the ×
/// closes it (its page is closed at once). Open as Tab (⌘↩ or the button) moves this very tab,
/// with its web view and back/forward history, into Today right after the tab it came from.
extension Browser {
    /// Shift-click on a link (and nothing else held): Peek, unless it's off or the link is in the
    /// Peek itself (which then just goes there, as in Arc).
    func wantsPeek(_ flags: NSEvent.ModifierFlags, from tab: Tab?) -> Bool {
        settings.peekEnabled && tab !== linkPeek
            && flags.intersection([.shift, .command, .option, .control]) == .shift
    }

    /// A link from a pinned tab to another site (Settings: off by default; Arc's default is on).
    /// Another subdomain counts as another site, as in Arc (docs.google.com from mail.google.com).
    func wantsPinnedPeek(_ url: URL, from tab: Tab?) -> Bool {
        guard settings.peekEnabled, settings.peekFromPinnedTabs, let tab, tab.isPinned, tab !== linkPeek,
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let here = tab.url?.host()?.lowercased(), let there = url.host()?.lowercased() else { return false }
        func bare(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }
        return bare(here) != bare(there)
    }

    /// Opens `url` in the Peek, replacing what it showed. The Peek closes if you switch tab or Space.
    func openPeek(_ url: URL, from source: Tab?) {
        closePeek()
        let tab = makeTab(url: url, in: space)
        tab.opener = source
        noteOpenedFromLink(tab, source: source, url: url)
        linkPeekSource = source
        hoverPreview = nil
        linkPeek = tab
        tab.wake()
        navigationLog.log("peek: opened \(logged(url), privacy: .public)")
    }

    /// A shift-clicked target=_blank link: the Peek gets the web view WebKit asked for.
    func openPeekPopup(_ url: URL?, from source: Tab?, configuration: WKWebViewConfiguration) -> WKWebView? {
        closePeek()
        let tab = makeTab(url: url ?? URL(string: "about:blank")!, in: space)
        tab.opener = source
        noteOpenedFromLink(tab, source: source, url: url)
        linkPeekSource = source
        hoverPreview = nil
        linkPeek = tab
        navigationLog.log("peek: opened a new-window link \(logged(url), privacy: .public)")
        return tab.wakeAsPopup(configuration: configuration)
    }

    /// Closes the Peek and its page (nothing is kept, not even for ⇧⌘T).
    func closePeek() {
        guard let tab = linkPeek else { return }
        linkPeek = nil
        linkPeekSource = nil
        tab.sleep()
        focusPage()
    }

    /// Open as Tab: the Peek becomes a Today tab right after the one it came from, with the same
    /// web view (nothing reloads) and its back/forward history, and is shown.
    func promotePeek() {
        guard let tab = linkPeek else { return }
        let source = linkPeekSource
        linkPeek = nil
        linkPeekSource = nil
        let space = self.space
        if let source, let index = space.today.firstIndex(where: { $0 === source }) {
            space.today.insert(tab, at: index + 1)
        } else {
            space.today.append(tab)
        }
        tab.lastActive = .now
        extensions.controller.didOpenTab(tab)
        activate(tab)
        recordVisit(tab)
        markDirty()
        navigationLog.log("peek: opened as a tab \(logged(tab.url), privacy: .public)")
    }

    /// Esc, ⌘W and ⌘↩ while the Peek is up (installShortcutMonitor). Returns true if it used the key.
    func handlePeekKey(_ event: NSEvent) -> Bool {
        guard let peek = linkPeek, commandBar == nil, renamingID == nil else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // Video full screen inside the Peek keeps Esc (WebKit leaves full screen on it).
        if event.keyCode == 53, modifiers.isEmpty, peek.webView?.fullscreenState ?? .notInFullscreen == .notInFullscreen {
            closePeek()
            return true
        }
        // ⌘↩ (either Return key), or ⌘O as in Arc.
        if modifiers == .command, [36, 76].contains(event.keyCode) || event.charactersIgnoringModifiers?.lowercased() == "o" {
            promotePeek()
            return true
        }
        if let pressed = ShortcutBinding(event: event), pressed == binding(.closeTab) {
            closePeek()
            return true
        }
        return false
    }
}
