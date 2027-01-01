import AppKit
import os

let controlLog = Logger(subsystem: "io.github.purabola.sail", category: "control")

/// `sail://` commands from outside Sail, for the owner's voice assistant (PLAN.md section 65).
/// Any app, or a page in another browser, can fire one, so there are only a few, none reads
/// anything back, and none deletes: only a Today tab can close, at most one every half second.
/// Sail's own pages can't send them at all (TabDelegate refuses the navigation).
/// Unknown, unclear or ambiguous → nothing happens, and the reason goes to the log.
enum ControlCommand: Equatable {
    case open(URL, space: String?)
    case newTab(space: String?)
    case closeTab
    case reopenTab
    case space(name: String)
    case spaceNumber(Int)
    case tab(title: String, space: String?)
    case pinned(name: String, space: String?)

    /// The command and whether it may bring Sail to the front (`background=1` says no).
    /// Close and reopen never do.
    static func parse(_ url: URL) -> (command: ControlCommand, activates: Bool)? {
        guard url.scheme?.lowercased() == "sail",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // sail://open?… has the command as the host; sail:open?… as the path.
        let name = (parts.host ?? parts.path).trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        var query: [String: String] = [:]
        for item in parts.queryItems ?? [] {
            let key = item.name.lowercased()
            guard query[key] == nil, let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { continue }
            query[key] = value
        }
        let space = query["space"]
        let background = ["1", "true", "yes"].contains(query["background"]?.lowercased() ?? "")
        let command: ControlCommand
        switch name {
        case "open":
            guard let text = query["url"], let target = URL(string: text),
                  ["http", "https"].contains(target.scheme?.lowercased() ?? ""), target.host() != nil else { return nil }
            command = .open(target, space: space)
        case "new-tab":
            command = .newTab(space: space)
        case "close-tab":
            return (.closeTab, false)
        case "reopen-tab":
            return (.reopenTab, false)
        case "space":
            if let name = query["name"] {
                command = .space(name: name)
            } else if let text = query["number"], let number = Int(text), (1...9).contains(number) {
                command = .spaceNumber(number)
            } else {
                return nil
            }
        case "tab":
            guard let title = query["title"] else { return nil }
            command = .tab(title: title, space: space)
        case "pinned":
            guard let title = query["name"] else { return nil }
            command = .pinned(name: title, space: space)
        default:
            return nil
        }
        return (command, !background)
    }

    /// Lowercased, accents dropped, anything but letters and digits a single space.
    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// How well `query` names `text`: 0 the same words, 1 every spoken word is one of its words,
    /// 2 every spoken word starts one of its words ("math" for "Mathematics"), nil not at all.
    /// Never the middle of a word: "art" doesn't name "Start".
    static func match(_ query: String, _ text: String?) -> Int? {
        guard let text else { return nil }
        let q = normalized(query), t = normalized(text)
        guard !q.isEmpty, !t.isEmpty else { return nil }
        if q == t { return 0 }
        let spoken = q.split(separator: " "), words = t.split(separator: " ")
        if spoken.allSatisfy({ words.contains($0) }) { return 1 }
        if spoken.allSatisfy({ word in words.contains { $0.hasPrefix(word) } }) { return 2 }
        return nil
    }

    /// The one best candidate, or nil when none matches or the best rank is shared (ambiguous).
    /// `inCurrent` breaks a tie: the only tied candidate in the Space you're in wins.
    static func best<T>(_ candidates: [T], rank: (T) -> Int?, inCurrent: (T) -> Bool = { _ in false }) -> T? {
        let ranked = candidates.compactMap { c in rank(c).map { (c, $0) } }
        guard let top = ranked.map(\.1).min() else { return nil }
        let tied = ranked.filter { $0.1 == top }.map(\.0)
        if tied.count == 1 { return tied[0] }
        let here = tied.filter(inCurrent)
        return here.count == 1 ? here[0] : nil
    }
}

/// When control `close-tab`s closed something (main thread only): one per half second, and at
/// most `closesPerMinute` in any minute, so a caller looping close-tab can't empty Today.
@MainActor enum ControlRate {
    static var closes: [Date] = []
    static let closeInterval: TimeInterval = 0.5
    static let closesPerMinute = 10

    /// Why a close-tab at `now` is refused, or nil.
    static func refusesClose(at now: Date) -> String? {
        closes.removeAll { now.timeIntervalSince($0) >= 60 }
        if let last = closes.last, now.timeIntervalSince(last) < closeInterval {
            return "another close-tab less than \(closeInterval) s ago"
        }
        if closes.count >= closesPerMinute { return "\(closesPerMinute) close-tabs in the last minute already" }
        return nil
    }
}

extension Browser {
    /// A `sail://` link from another app (SailApp's onOpenURL). Brings Sail forward only when the
    /// command did something and may.
    func handleControlURL(_ url: URL) {
        guard Edition.hasControlURLs else { return }  // the friends build has no voice commands (PLAN.md §67)
        // The command's name in the open; its arguments (a page address, tab names) private.
        let name = url.host() ?? url.path()
        guard let (command, activates) = ControlCommand.parse(url) else {
            controlLog.log("ignored sail://\(name, privacy: .public) (\(url.absoluteString, privacy: .private)): unknown or incomplete")
            return
        }
        if let error = perform(command) {
            controlLog.log("refused sail://\(name, privacy: .public): \(error, privacy: .public)")
            return
        }
        controlLog.log("did sail://\(name, privacy: .public)")
        guard activates, ProcessInfo.processInfo.environment["SAIL_NO_ACTIVATE"] == nil else { return }
        NSApp.activate()
        if let window = NSWindow.browser {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Carries out a command. Returns why nothing happened, or nil when it was done.
    @discardableResult
    func perform(_ command: ControlCommand, now: Date = .now) -> String? {
        // A video full screen on screen: it leaves full screen first, then the command runs (a
        // Space or tab switch during it would be put off, and an open land in the old Space).
        // close-tab handles full screen itself.
        if command != .closeTab, afterLeavingVideoFullScreen(keeping: [], then: { [weak self] in
            if let error = self?.perform(command) { controlLog.log("refused after full screen: \(error, privacy: .public)") }
        }) { return nil }
        switch command {
        case .open(let url, let spaceName):
            if let spaceName {
                guard let target = controlSpace(spaceName) else { return "no single Space called \"\(spaceName)\"" }
                if target !== space { switchSpace(to: target) }
            }
            open(url)
        case .newTab(let spaceName):
            if focusOverlayOpen { return "the focus sheet or challenge is open" }
            if let spaceName {
                guard let target = controlSpace(spaceName) else { return "no single Space called \"\(spaceName)\"" }
                if target !== space { switchSpace(to: target) }
            }
            commandBar = .newTab
        case .closeTab:
            if focusOverlayOpen { return "the focus sheet or challenge is open" }
            if let refusal = ControlRate.refusesClose(at: now) { return refusal }
            if linkPeek != nil {
                closePeek()  // like ⌘W: the Peek over the page goes first, never the tab under it
            } else {
                guard let tab = selectedTab else { return "no tab open" }
                // Only a Today tab: pinned tabs and class sites are kept for good.
                guard space.today.contains(where: { $0 === tab }) else { return "the tab is pinned (or a class site)" }
                // Also into the Archive (kept 30 days), so nothing a caller closes is lost once it
                // falls off ⇧⌘T's last 20. Reopening takes it out of the Archive again.
                if let url = tab.url {
                    archive.append(ArchiveEntry(id: tab.id, url: url, title: tab.displayTitle, spaceID: space.id, archivedAt: now))
                    saveArchive()
                }
                close(tab)
            }
            ControlRate.closes.append(now)
        case .reopenTab:
            if recentlyClosed.isEmpty && archive.isEmpty { return "nothing to reopen" }
            reopenClosedTab()
        case .space(let name):
            guard let target = controlSpace(name) else { return "no single Space called \"\(name)\"" }
            if target !== space { switchSpace(to: target) }
        case .spaceNumber(let number):
            guard spaces.indices.contains(number - 1) else { return "no Space \(number)" }
            switchSpace(number: number)
        case .tab(let title, let spaceName):
            return selectControlTab(title, spaceName: spaceName, pinnedOnly: false)
        case .pinned(let name, let spaceName):
            return selectControlTab(name, spaceName: spaceName, pinnedOnly: true)
        }
        return nil
    }

    /// The Space a spoken name means: the same words, else the only one containing them.
    func controlSpace(_ name: String) -> Space? {
        ControlCommand.best(spaces, rank: { ControlCommand.match(name, $0.name) })
    }

    /// Best match over pinned and Today tabs (one Space, or all of them): the closest match, the
    /// custom title first at the same closeness, then the page's title, then its site. A tie is ambiguous and does nothing, unless only one
    /// of the tied tabs is in the Space you're in.
    private func selectControlTab(_ words: String, spaceName: String?, pinnedOnly: Bool) -> String? {
        var searched = spaces
        if let spaceName {
            guard let target = controlSpace(spaceName) else { return "no single Space called \"\(spaceName)\"" }
            searched = [target]
        }
        let candidates = searched.flatMap { space in
            (pinnedOnly ? space.pinnedTabs : space.pinnedTabs + space.today).map { (tab: $0, space: space) }
        }
        let current = self.space
        // How well it matches comes first; at the same quality, the custom title, then the page's
        // title, then the site.
        func rank(_ c: (tab: Tab, space: Space)) -> Int? {
            let host = (c.tab.url ?? c.tab.pinnedURL)?.host()?.replacingOccurrences(of: "www.", with: "")
            let fields: [[String?]] = [[c.tab.customTitle], [c.tab.autoTitle, c.tab.title], [host]]
            return fields.enumerated().compactMap { field, texts in
                texts.compactMap { ControlCommand.match(words, $0) }.min().map { $0 * 3 + field }
            }.min()
        }
        guard !candidates.isEmpty else { return pinnedOnly ? "no pinned tabs" : "no tabs" }
        guard let pick = ControlCommand.best(candidates, rank: rank, inCurrent: { $0.space === current }) else {
            let matching = candidates.filter { rank($0) != nil }.count
            return matching == 0 ? "no tab matches \"\(words)\"" : "\"\(words)\" matches \(matching) tabs equally"
        }
        if pick.space !== space { switchSpace(to: pick.space) }
        activate(pick.tab)  // not select(): a split-pane pick in progress isn't the voice's business
        return nil
    }
}
