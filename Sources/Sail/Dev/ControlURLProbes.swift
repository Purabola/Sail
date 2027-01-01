import AppKit
import WebKit

// sail:// control URLs (PLAN.md 65): SAIL_CONTROL_URL_TEST=1, then quit. Parsed URLs go straight to
// the dispatcher inside this test copy; nothing here ever runs `open sail://…` (that would reach the
// Sail you're using). Tabs point at a closed local port or a local file: no network.
extension Browser {
    func runControlURLSelfTest(_ check: (Bool, String) -> Void) async {
        // It adds Spaces and tabs and saves them: only ever on a throwaway state folder.
        guard ProcessInfo.processInfo.environment["SAIL_STATE_DIR"] != nil else {
            check(false, "control URL: needs SAIL_STATE_DIR (a throwaway state folder)")
            return
        }
        // 1. Parsing: names and keys in any case, http(s) only, nothing unknown.
        func parse(_ text: String) -> (command: ControlCommand, activates: Bool)? { URL(string: text).flatMap(ControlCommand.parse) }
        let site = URL(string: "https://example.com/a?b=1&c=2")!
        let opened = parse("sail://open?url=https%3A%2F%2Fexample.com%2Fa%3Fb%3D1%26c%3D2")
        let shouted = parse("SAIL://OPEN?URL=https://example.com/a%3Fb%3D1%26c%3D2&Space=Work&BACKGROUND=1")
        check(opened?.command == .open(site, space: nil) && opened?.activates == true
              && shouted?.command == .open(site, space: "Work") && shouted?.activates == false
              && parse("sail:open?url=http://example.com")?.command == .open(URL(string: "http://example.com")!, space: nil),
              "control URL: open parses (encoded url, any case, sail:open form, background=1 stays behind) (got \(String(describing: opened)), \(String(describing: shouted)))")
        let refusedOpens = ["sail://open?url=file:///etc/hosts", "sail://open?url=javascript:alert(1)", "sail://open?url=ftp://example.com/x",
                            "sail://open?url=data:text/html,hi", "sail://open?url=sail://close-tab", "sail://open", "sail://open?url=https://"]
        check(refusedOpens.allSatisfy { parse($0) == nil },
              "control URL: open takes http and https only (accepted: \(refusedOpens.filter { parse($0) != nil }))")
        let closeQuiet = parse("sail://close-tab?background=0"), reopenQuiet = parse("sail://Reopen-Tab")
        check(closeQuiet?.command == .closeTab && closeQuiet?.activates == false
              && reopenQuiet?.command == .reopenTab && reopenQuiet?.activates == false
              && parse("sail://new-tab?space=School")?.command == .newTab(space: "School"),
              "control URL: close-tab and reopen-tab never bring Sail forward; new-tab parses")
        let unknown = ["sail://delete-history", "sail://run-js?code=1", "sail://passwords", "sail://settings", "sail://",
                       "sail://space", "sail://space?number=0", "sail://space?number=10", "sail://space?number=two",
                       "sail://tab", "sail://tab?title=", "sail://pinned?title=x", "https://open?url=https://example.com"]
        check(unknown.allSatisfy { parse($0) == nil }
              && parse("sail://space?number=3")?.command == .spaceNumber(3) && parse("sail://space?name=Work")?.command == .space(name: "Work")
              && parse("sail://tab?title=Math%20HW&space=school")?.command == .tab(title: "Math HW", space: "school")
              && parse("sail://pinned?name=gmail")?.command == .pinned(name: "gmail", space: nil),
              "control URL: unknown commands and missing or bad arguments do nothing (accepted: \(unknown.filter { parse($0) != nil }))")

        // 2. The dispatcher, on Spaces and tabs made for the test.
        let profile = space.profile
        func makeSpace(_ name: String) -> Space {
            let made = Space(id: UUID(), name: name, icon: "sparkle", colorHex: "#888888", profile: profile, archiveAfter: settings.defaultArchive)
            spaces.append(made)
            return made
        }
        func tab(_ title: String, custom: String? = nil, in target: Space, pinned: Bool = false) -> Tab {
            let url = URL(string: "http://127.0.0.1:9/\(UUID().uuidString.prefix(6))")!
            let made = makeTab(url: url, in: target)
            made.title = title
            made.customTitle = custom
            if pinned { made.pinnedURL = url; target.pinned.append(.tab(made)) } else { target.today.append(made) }
            return made
        }
        let alpha = makeSpace("Alpha School"), beta = makeSpace("Beta Work")
        _ = makeSpace("Gamma One"); _ = makeSpace("Gamma Two")
        let math = tab("Course page", custom: "Math Homework", in: alpha, pinned: true)
        let alphaToday = tab("x", custom: "Reading List", in: alpha)
        let betaReading = tab("x", custom: "Reading List", in: beta)
        let shared1 = tab("x", custom: "Shared Notes", in: beta), shared2 = tab("x", custom: "Shared Notes", in: beta)
        let plainCalendar = tab("Calendar", in: beta)
        let customCalendar = tab("Something else", custom: "Calendar", in: beta)
        let catalog = tab("x", custom: "Catalog", in: beta), catVideos = tab("Cat videos", in: beta)
        _ = (shared1, shared2, plainCalendar, catalog, tab("x", custom: "Start Here", in: beta))
        check(ControlCommand.match("art", "Start Here") == nil && ControlCommand.match("math", "Mathematics") == 2
              && ControlCommand.match("unit four", "Unit Four Review") == 1 && ControlCommand.match("Café", "cafe") == 0,
              "control URL: names match by whole words, then word starts, never the middle of a word")

        let s1 = perform(.space(name: "beta WORK")), atBeta = space === beta
        let s2 = perform(.space(name: "alpha")), atAlpha = space === alpha
        let s3 = perform(.space(name: "gamma")), stillAlpha = space === alpha
        let s4 = perform(.spaceNumber(spaces.count + 1))
        check(s1 == nil && atBeta && s2 == nil && atAlpha && s3 != nil && stillAlpha && s4 != nil,
              "control URL: space by name (any case, the only Space containing the words); ambiguous or missing does nothing (\(String(describing: s3)), \(String(describing: s4)))")
        if let index = spaces.firstIndex(where: { $0 === beta }) {
            let s5 = perform(.spaceNumber(index + 1))
            check(s5 == nil && space === beta, "control URL: space by number")
        }

        let t1 = perform(.tab(title: "math homework", space: nil))
        check(t1 == nil && space === alpha && selectedTab === math && math.isAwake,
              "control URL: tab finds a pinned tab by its custom title in another Space, switches there and wakes it (\(String(describing: t1)))")
        let t2 = perform(.tab(title: "shared notes", space: "beta"))
        check(t2 != nil && space === alpha && selectedTab === math,
              "control URL: an ambiguous tab name does nothing (\(String(describing: t2)))")
        let t3 = perform(.tab(title: "reading list", space: nil))
        check(t3 == nil && selectedTab === alphaToday,
              "control URL: a name shared across Spaces picks the one in the Space you're in (\(String(describing: t3)))")
        let t4 = perform(.tab(title: "Reading list", space: "Beta"))
        check(t4 == nil && space === beta && selectedTab === betaReading, "control URL: tab with space= looks only there")
        let t5 = perform(.tab(title: "calendar", space: nil))
        check(t5 == nil && selectedTab === customCalendar,
              "control URL: a custom title beats a page title (picked \(selectedTab?.displayTitle ?? "none"))")
        let t8 = perform(.tab(title: "cat", space: nil)), t9 = perform(.tab(title: "art", space: "beta"))
        check(t8 == nil && selectedTab === catVideos && t9 != nil,
              "control URL: a whole-word page title beats a custom title that only starts with the word; \"art\" doesn't find \"Start Here\" (picked \(selectedTab?.displayTitle ?? "none"))")
        let p1 = perform(.pinned(name: "reading list", space: nil))
        let p2 = perform(.pinned(name: "homework", space: "alpha"))
        check(p1 != nil && p2 == nil && selectedTab === math,
              "control URL: pinned looks only at pinned tabs (\(String(describing: p1)))")
        let t6 = perform(.tab(title: "nothing like this", space: nil)), t7 = perform(.tab(title: "notes", space: "nowhere"))
        check(t6 != nil && t7 != nil && selectedTab === math, "control URL: no match, or an unknown Space, does nothing")

        // Close: never a pinned tab; at most one every half second; reopen brings it back.
        let pinnedClose = perform(.closeTab, now: .now)
        check(pinnedClose != nil && alpha.pinnedTabs.contains { $0 === math } && math.isAwake && selectedTab === math,
              "control URL: close-tab never closes (or unloads) a pinned tab (\(String(describing: pinnedClose)))")
        perform(.space(name: "beta"))
        let victim = tab("x", custom: "Close Me", in: beta), victim2 = tab("x", custom: "Close Me Too", in: beta)
        perform(.tab(title: "close me", space: nil))
        let start = Date.now.addingTimeInterval(10)  // past any close earlier in this run
        let c1 = perform(.closeTab, now: start)
        let gone1 = !beta.today.contains { $0 === victim }
        perform(.tab(title: "close me too", space: nil))
        let c2 = perform(.closeTab, now: start.addingTimeInterval(0.2))
        let kept = beta.today.contains { $0 === victim2 }
        let c3 = perform(.closeTab, now: start.addingTimeInterval(0.7))
        let gone2 = !beta.today.contains { $0 === victim2 }
        let archived = archive.contains { $0.id == victim.id } && archive.contains { $0.id == victim2.id }
        check(c1 == nil && gone1 && c2 != nil && kept && c3 == nil && gone2 && archived,
              "control URL: close-tab closes the Today tab (into the Archive too), then refuses another within 0.5 s (\(String(describing: c2)), archived \(archived))")
        let before = beta.today.count
        let r1 = perform(.reopenTab)
        check(r1 == nil && beta.today.count == before + 1 && selectedTab?.customTitle == "Close Me Too" && !archive.contains { $0.id == victim2.id },
              "control URL: reopen-tab brings back the last closed tab (and takes it out of the Archive)")
        // At most 10 a minute, however slowly they come.
        let burst = (0..<10).map { tab("x", custom: "Burst \($0)", in: beta) }
        var results: [String?] = []
        for (i, victim) in burst.enumerated() {
            activate(victim)
            results.append(perform(.closeTab, now: start.addingTimeInterval(1.4 + Double(i) * 0.7)))
        }
        let refusedAt = results.firstIndex { $0 != nil }
        activate(burst[9])
        let later = perform(.closeTab, now: start.addingTimeInterval(61))
        check(refusedAt == 8 && beta.today.contains { $0 === burst[8] } && later == nil && !beta.today.contains { $0 === burst[9] },
              "control URL: no more than 10 close-tabs in a minute (the 9th after the first two refused: \(String(describing: refusedAt)); allowed again a minute later \(later == nil))")

        // Open and new tab.
        perform(.space(name: "alpha"))
        let o1 = perform(.open(URL(string: "http://127.0.0.1:9/opened")!, space: "beta"))
        check(o1 == nil && space === beta && selectedTab?.url?.path() == "/opened" && beta.today.contains { $0 === selectedTab },
              "control URL: open with space= opens the page there")
        let o2 = perform(.open(URL(string: "http://127.0.0.1:9/x")!, space: "gamma"))
        check(o2 != nil && space === beta, "control URL: open into an ambiguous Space does nothing")
        let n1 = perform(.newTab(space: "alpha"))
        check(n1 == nil && space === alpha && commandBar == .newTab, "control URL: new-tab opens the new-tab bar in that Space")
        commandBar = nil

        // An unknown URL through the app's own entry point changes nothing.
        let tabCount = allTabs.count, here = space
        handleControlURL(URL(string: "sail://delete-everything")!)
        handleControlURL(URL(string: "sail://open?url=file:///etc/hosts")!)
        check(allTabs.count == tabCount && space === here, "control URL: unknown or refused URLs from outside change nothing")

        // 3. A page can't send them: sail:// from inside Sail's web views is refused (not handed to
        // macOS, which would send it right back).
        let page = FileManager.default.temporaryDirectory.appendingPathComponent("sail-control-\(UUID().uuidString.prefix(8)).html")
        try? ControlURLTestPage.html.write(to: page, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: page) }
        TabDelegate.refusedControlURLs = []
        let hostile = open(page)
        let countWithPage = allTabs.count
        func refusedKinds() -> Set<String> { Set(TabDelegate.refusedControlURLs.compactMap { $0.host() }) }
        let wanted: Set<String> = ["reopen-tab", "new-tab", "close-tab"]  // link click, iframe, location
        for _ in 0..<50 where !wanted.isSubset(of: refusedKinds()) { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(500))
        let kinds = refusedKinds()
        // The list is filled by the refusal itself (TabDelegate.openInApp), so without it this fails
        // even with no window to show an "Open in…" prompt (a background launch has none).
        let inWindow = hostile.webView?.window != nil
        let noSheet = NSWindow.browser?.attachedSheet == nil
        check(wanted.isSubset(of: kinds) && allTabs.contains { $0 === hostile } && allTabs.count == countWithPage
              && selectedTab === hostile && hostile.url?.isFileURL == true && noSheet && commandBar == nil,
              "control URL: a page's sail:// link click, iframe and location change are each refused and do nothing (refused \(kinds.sorted()), in a window \(inWindow), no app prompt \(noSheet))")
        close(hostile, discard: true)
    }
}

enum ControlURLTestPage {
    static let html = """
    <!doctype html><html><head><meta charset="utf-8"><title>control test</title></head><body>
    <a id="l" href="sail://reopen-tab">reopen</a>
    <iframe src="sail://new-tab"></iframe>
    <script>
    setTimeout(() => { document.getElementById('l').click(); }, 100);
    setTimeout(() => { location.href = 'sail://close-tab'; }, 300);
    setTimeout(() => { window.open('sail://open?url=https://example.com'); }, 500);
    </script></body></html>
    """
}
