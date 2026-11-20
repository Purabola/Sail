import SwiftUI
import AppKit
import WebKit

// The Memory window's self-test (SAIL_MEMORY_TEST=1 alone, or part of SAIL_SELFTEST) and its
// design render (in SAIL_RENDER_FOCUS). PLAN.md section 58.

extension Browser {
    /// Opens local pages in a scratch Space, checks the rows and footprints, then sleeps the
    /// oldest N and checks the right ones went to sleep and the protected ones didn't. Local
    /// files only (no network); ~15 s. Needs the window on screen for the visibility checks.
    func runMemorySelfTest(_ check: (Bool, String) -> Void) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sail memory test \(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pages = (1...8).map { number -> URL in
            let file = folder.appendingPathComponent("page \(number).html")
            // Some memory of its own, so footprints are clearly above an empty page's.
            try? Data("<title>Memory test \(number)</title><p>page \(number)</p><script>window.keep = new Array(\(number) * 200000).fill(\(number));</script>".utf8).write(to: file)
            return file
        }

        let home = space
        let scratch = newSpace()
        editingSpaceID = nil
        switchSpace(to: scratch)
        let tabs = pages.map { open($0) }
        // Wait for every page to load (local files: quick).
        for _ in 0..<40 where tabs.contains(where: { $0.isLoading || ProcessMemory.pagePID(of: $0) == nil }) {
            try? await Task.sleep(for: .milliseconds(250))
        }
        try? await Task.sleep(for: .seconds(1))

        // Oldest first: tab 1 was used 80 min ago … tab 8 is the current one.
        for (index, tab) in tabs.enumerated() { tab.lastActive = .now.addingTimeInterval(-Double(80 - index * 10) * 60) }
        let current = tabs[7]
        select(current)
        // Protected: the oldest is "playing sound", the second oldest is a split pane on screen.
        let audible = tabs[0], splitPane = tabs[1]
        audible.isAudible = true
        addToSplit(splitPane, alongside: current)
        select(current)
        splitPane.lastActive = .now.addingTimeInterval(-70 * 60)  // the split made it "just used"
        check(visibleTabs.contains { $0 === splitPane } && visibleTabs.contains { $0 === current },
              "memory: the split with the current tab is on screen")

        // Rows and footprints.
        check(ProcessMemory.canMapTabs, "memory: WebKit still has _webProcessIdentifier (tabs map to processes)")
        let snapshot = MemorySnapshot.take(self)
        let pids = tabs.compactMap(ProcessMemory.pagePID)
        let rows = snapshot.pages.filter { page in page.tabs.contains { tab in tabs.contains { $0 === tab } } }
        check(pids.count == tabs.count && Set(pids).count == tabs.count && rows.count == tabs.count,
              "memory: each test tab has its own page process and row (\(Set(pids).count) processes, \(rows.count) rows for \(tabs.count) tabs)")
        check(rows.allSatisfy { $0.process.footprint > 5_000_000 && $0.process.kind == .page },
              "memory: every page row has a footprint (\(rows.map { ProcessMemory.format($0.process.footprint) }))")
        // The number Activity Monitor shows: proc_pid_rusage's ri_phys_footprint is task_info's
        // TASK_VM_INFO phys_footprint (compared for Sail itself, the one task we can ask directly).
        var vm = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        let rusage = ProcessMemory.footprint(of: getpid()) ?? 0
        let difference = abs(Double(rusage) - Double(vm.phys_footprint)) / max(Double(vm.phys_footprint), 1)
        check(kr == KERN_SUCCESS && difference < 0.05,
              "memory: Sail's footprint matches TASK_VM_INFO phys_footprint (\(ProcessMemory.format(rusage)) vs \(ProcessMemory.format(vm.phys_footprint)))")
        check(snapshot.app != nil && !snapshot.gpu.isEmpty && !snapshot.networking.isEmpty,
              "memory: Sail, WebKit's GPU and Networking processes are listed (gpu \(snapshot.gpu.count), networking \(snapshot.networking.count))")
        let parts = [snapshot.app?.footprint ?? 0] + (snapshot.gpu + snapshot.networking + snapshot.pages.map(\.process) + snapshot.otherPages + snapshot.helpers).map(\.footprint)
        check(snapshot.total == parts.reduce(0, +) && snapshot.total > snapshot.pagesTotal,
              "memory: the total adds up every process (\(ProcessMemory.format(snapshot.total)))")
        let row = rows.first { $0.tabs.contains { $0 === tabs[3] } }
        check(row.map { MemoryView.lastUsed($0.tabs[0], browser: self, now: .now) } == "used 50 min ago"
              && MemoryView.lastUsed(current, browser: self, now: .now) == "on screen"
              && homeSpace(of: tabs[3]) === scratch,
              "memory: a row says when its tab was last used and its Space")

        // A tab asleep: no process, "asleep, 0 MB".
        let asleepBefore = snapshot.asleep.count
        // The window, opened the way the menu does it.
        windowToOpen = MemoryMonitor.windowID
        for _ in 0..<12 where MemoryMonitor.window == nil || !memory.isRunning { try? await Task.sleep(for: .milliseconds(250)) }
        check(MemoryMonitor.window != nil && memory.isRunning, "memory: Window › Memory opens and starts refreshing (windows: \(NSApp.windows.map { "\($0.identifier?.rawValue ?? "-")/\($0.title)" }), running \(memory.isRunning))")

        // Sleep the 3 oldest: tabs 3, 4, 5 (1 is playing sound, 2 is on screen, 8 is current).
        let freedBefore = MemorySnapshot.take(self).total
        let result = await sleepOldestTabs(3)
        let expected = [tabs[2], tabs[3], tabs[4]]
        check(result.slept == expected.map(\.id) && expected.allSatisfy { !$0.isAwake },
              "memory: sleep 3 oldest puts the 3 oldest unprotected tabs to sleep (got \(result.slept.compactMap { id in tabs.firstIndex { $0.id == id }.map { $0 + 1 } }))")
        check(audible.isAwake && splitPane.isAwake && current.isAwake,
              "memory: the tab playing sound, the split pane on screen and the current tab stay awake")
        check(result.kept.contains { $0.id == audible.id && $0.reason == "playing sound" },
              "memory: the result says the tab playing sound was kept awake")
        let gone = expected.compactMap { tab in pids[tabs.firstIndex { $0 === tab }!] }.filter { kill($0, 0) == 0 }
        check(result.freed > 0 && result.stillClosing == 0 && gone.isEmpty,
              "memory: their page processes ended and the freed memory is reported (\(ProcessMemory.format(result.freed)), still running \(gone.count))")
        let after = MemorySnapshot.take(self)
        check(after.asleep.count == asleepBefore + 3 && expected.allSatisfy { tab in after.asleep.contains { $0 === tab } }
              && !after.pages.contains { page in page.tabs.contains { tab in expected.contains { $0 === tab } } },
              "memory: the slept tabs move to Asleep (0 MB) and leave the page rows")
        print("[memory] total \(ProcessMemory.format(freedBefore)) → \(ProcessMemory.format(after.total)) after sleeping 3; freed \(ProcessMemory.format(result.freed))")
        let status = MemoryMonitor.describe(result, self)
        check(status.text.hasPrefix("Put 3 tabs to sleep: freed ") && status.detail?.contains("Memory test 1 (playing sound)") == true,
              "memory: the window says what it freed and what it kept (\(status.text); \(status.detail ?? ""))")

        // Reload an unusually large page in a fresh process: a new process, same page.
        let big = tabs[5]
        let oldPID = ProcessMemory.pagePID(of: big)
        let reload = await reloadInFreshProcess(big)
        for _ in 0..<20 where big.isLoading || ProcessMemory.pagePID(of: big) == nil { try? await Task.sleep(for: .milliseconds(250)) }
        let newPID = ProcessMemory.pagePID(of: big)
        check(big.isAwake && newPID != nil && newPID != oldPID && big.url == pages[5] && reload.freed > 0,
              "memory: Reload starts the page in a fresh process and frees the old one (\(oldPID ?? 0) → \(newPID ?? 0), \(ProcessMemory.format(reload.freed)))")
        let large = MemorySnapshot(pages: [1_500, 200, 210, 190].enumerated().map { index, mb in
            MemorySnapshot.Page(process: .init(pid: pid_t(index + 1), kind: .page, name: "", footprint: UInt64(mb) * 1_000_000), tabs: [big])
        })
        check(large.isLarge(large.pages[0]) && !large.isLarge(large.pages[1]), "memory: a 1.5 GB page among 200 MB ones is marked unusually large")

        // One row's Sleep: the current tab refuses, a background one sleeps.
        let refused = await sleepTabsFreeingMemory([current])
        let single = await sleepTabsFreeingMemory([tabs[6]])
        check(current.isAwake && refused.slept.isEmpty && refused.kept.first?.reason == "on screen" && !tabs[6].isAwake && single.slept == [tabs[6].id],
              "memory: a row's Sleep sleeps a background tab and never the one on screen")

        // Sleep every background tab: everything but the protected ones.
        let all = await sleepOldestTabs(nil)
        check(!big.isAwake && audible.isAwake && splitPane.isAwake && current.isAwake && all.slept.contains(big.id),
              "memory: Sleep All Background leaves only the tabs on screen and the one playing sound")
        check(hibernator.backgroundAwakeTabs().allSatisfy { hibernator.quickReasonToKeepAwake($0) != nil },
              "memory: no background tab that could sleep is left awake")

        // The window refreshes every 2 s only while it's visible.
        if let window = MemoryMonitor.window {
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(1))
            print("[memory] window visible \(window.isVisible) mini \(window.isMiniaturized) occlusion \(window.occlusionState.rawValue) key \(window.isKeyWindow) active \(NSApp.isActive) monitorSees \(MemoryMonitor.windowIsVisible) running \(memory.isRunning) count \(memory.refreshCount)")
            // While the Mac is in use another app's window can cover it: then it mustn't refresh.
            let seen = MemoryMonitor.windowIsVisible
            let start = memory.refreshCount
            try? await Task.sleep(for: .milliseconds(4300))
            let shown = memory.refreshCount - start
            window.miniaturize(nil)
            try? await Task.sleep(for: .seconds(1))
            let hiddenStart = memory.refreshCount
            try? await Task.sleep(for: .milliseconds(4300))
            let hidden = memory.refreshCount - hiddenStart
            window.deminiaturize(nil)
            try? await Task.sleep(for: .seconds(1.5))
            let back = memory.refreshCount - hiddenStart
            let seenAfter = MemoryMonitor.windowIsVisible
            check((seen ? shown >= 2 : shown == 0) && hidden == 0 && (seenAfter ? back >= 1 : back == 0),
                  "memory: refreshes every 2 s while visible, none while minimized or covered (\(shown) \(seen ? "shown" : "covered"), \(hidden) minimized, \(back) \(seenAfter ? "after" : "after, covered"))")
            window.close()
            try? await Task.sleep(for: .milliseconds(500))
            check(!memory.isRunning, "memory: closing the window stops the refresh")
        } else {
            check(false, "memory: the window can be found to test its refresh")
        }

        audible.isAudible = false
        await runSignInSleepTest(check, folder: folder)
        switchSpace(to: home)
        deleteSpace(scratch)
    }

    /// "Signing in" keeps only a real popup and its page awake, and only for 10 minutes; a
    /// target=_blank link's tab and the page it came from sleep as usual (PLAN.md section 63).
    private func runSignInSleepTest(_ check: (Bool, String) -> Void, folder: URL) async {
        let source = folder.appendingPathComponent("signin source.html")
        let linked = folder.appendingPathComponent("signin linked.html")
        let popup = folder.appendingPathComponent("signin popup.html")
        try? Data("<title>Sign-in source</title><a id=l target=_blank href='signin%20linked.html'>link</a>".utf8).write(to: source)
        try? Data("<title>Linked page</title><p>linked</p>".utf8).write(to: linked)
        try? Data("<title>Sign-in popup</title><p>popup</p>".utf8).write(to: popup)
        let page = open(source)
        for _ in 0..<20 where page.isLoading || !page.isAwake { try? await Task.sleep(for: .milliseconds(250)) }
        try? await Task.sleep(for: .milliseconds(500))
        let before = Set(space.today.map(\.id))
        _ = try? await page.webView?.evaluateJavaScript("document.getElementById('l').click(); 1")
        try? await Task.sleep(for: .seconds(1.5))
        let linkTab = space.today.first { !before.contains($0.id) }
        _ = try? await page.webView?.evaluateJavaScript("window.open('signin%20popup.html', 'signin', 'width=500,height=600'); 1")
        try? await Task.sleep(for: .seconds(1.5))
        let popupTab = space.today.first { !before.contains($0.id) && $0 !== linkTab }
        let other = open(folder.appendingPathComponent("page 8.html"))  // all three in the background now
        try? await Task.sleep(for: .seconds(1))
        guard let linkTab, let popupTab else {
            check(false, "sign-in: a target=_blank link and window.open both open tabs (link \(linkTab != nil), popup \(popupTab != nil))")
            close(page); close(other); return
        }
        let linkOpener = try? await linkTab.webView?.callAsyncJavaScript("return window.opener != null", contentWorld: .defaultClient)
        check(linkTab.opener === page && popupTab.opener === page && (linkOpener as? Bool) == false,
              "sign-in: both tabs record the page they came from; the link's page has no window.opener (\(linkOpener.map { "\($0)" } ?? "nil"))")
        let linkReason = await hibernator.reasonToKeepAwake(linkTab)
        let popupReason = await hibernator.reasonToKeepAwake(popupTab)
        let pageReason = await hibernator.reasonToKeepAwake(page)
        check(linkReason == nil, "sign-in: a tab opened by a target=_blank link may sleep (got \(linkReason?.rawValue ?? "may sleep"))")
        check(popupReason == .signIn && pageReason == .signIn,
              "sign-in: a fresh window.open popup and its page stay awake (popup \(popupReason?.rawValue ?? "may sleep"), page \(pageReason?.rawValue ?? "may sleep"))")
        popupTab.openedAsPopupAt = .now.addingTimeInterval(-11 * 60)
        (popupTab.webView as? SailWebView)?.lastUserInput = .now.addingTimeInterval(-60)
        let typing = await hibernator.reasonToKeepAwake(page)
        check(typing == .signIn, "sign-in: an old popup you clicked in a minute ago still counts (got \(typing?.rawValue ?? "may sleep"))")
        (popupTab.webView as? SailWebView)?.lastUserInput = .now.addingTimeInterval(-11 * 60)
        let oldPopup = await hibernator.reasonToKeepAwake(popupTab)
        let oldPage = await hibernator.reasonToKeepAwake(page)
        check(oldPopup == nil && oldPage == nil,
              "sign-in: after 10 minutes the popup and its page may sleep (popup \(oldPopup?.rawValue ?? "may sleep"), page \(oldPage?.rawValue ?? "may sleep"))")
        // A popup page that doesn't answer (an alert open): kept awake, decided within about a second.
        popupTab.openedAsPopupAt = .now
        _ = try? await popupTab.webView?.evaluateJavaScript("setTimeout(() => { const end = Date.now() + 3000; while (Date.now() < end) {} }, 0); 1")
        try? await Task.sleep(for: .milliseconds(200))
        let started = Date.now
        let busy = await hibernator.reasonToKeepAwake(page)
        let took = Date.now.timeIntervalSince(started)
        check(busy == .signIn && took < 2, "sign-in: a popup page that doesn't answer counts as signing in, decided in \(String(format: "%.1f", took)) s")
        try? await Task.sleep(for: .seconds(3))
        popupTab.openedAsPopupAt = .now.addingTimeInterval(-11 * 60)
        let result = await sleepTabsFreeingMemory([page, linkTab, popupTab])
        check(result.slept.count == 3 && !page.isAwake && !linkTab.isAwake && !popupTab.isAwake,
              "sign-in: the source page, the linked tab and the old popup all go to sleep (kept: \(result.kept.map(\.reason)))")
        for tab in [page, linkTab, popupTab, other] { close(tab) }
    }

    /// The Memory window for SAIL_RENDER_FOCUS: a made-up 2.3 GB Sail with one 1 GB YouTube page.
    func renderMemory(_ render: (String, CGFloat, AnyView) -> Void) {
        let base = UInt64(1_000_000)
        let sites: [(String, String, Int, UInt64)] = [
            ("https://www.youtube.com/watch?v=sail", "Sailing the Pacific - YouTube", 95, 1_040),
            ("https://docs.google.com/document/d/1/edit", "APP1 Lab 6 Analysis - Google Docs", 0, 412),
            ("https://www.reddit.com/r/sailing/", "r/sailing", 190, 268),
            ("https://en.wikipedia.org/wiki/Sail", "Sail - Wikipedia", 22, 154),
        ]
        let scratch = newSpace()
        scratch.name = "School"
        editingSpaceID = nil
        var made: [Tab] = []
        var pages: [MemorySnapshot.Page] = []
        for (index, site) in sites.enumerated() {
            let tab = makeTab(url: URL(string: site.0)!, in: scratch)
            tab.title = site.1
            tab.lastActive = .now.addingTimeInterval(-Double(site.2) * 60)
            scratch.today.append(tab)
            made.append(tab)
            pages.append(.init(process: .init(pid: pid_t(4100 + index), kind: .page, name: "com.apple.WebKit.WebContent", footprint: site.3 * base), tabs: [tab]))
        }
        let asleep = [("https://mail.google.com/", "Inbox - Gmail", 300), ("https://www.chiefdelphi.com/", "Chief Delphi", 2900)].map { site in
            let tab = makeTab(url: URL(string: site.0)!, in: scratch)
            tab.title = site.1
            tab.lastActive = .now.addingTimeInterval(-Double(site.2) * 60)
            scratch.today.append(tab)
            return tab
        }
        let savedSpace = currentSpaceID
        currentSpaceID = scratch.id
        scratch.selectedTabID = made[1].id  // Docs is on screen
        var snapshot = MemorySnapshot()
        snapshot.app = .init(pid: 4000, kind: .app, name: "Sail", footprint: 214 * base)
        snapshot.gpu = [.init(pid: 4001, kind: .gpu, name: "com.apple.WebKit.GPU", footprint: 138 * base)]
        snapshot.networking = [.init(pid: 4002, kind: .networking, name: "com.apple.WebKit.Networking", footprint: 31 * base)]
        snapshot.helpers = [.init(pid: 4003, kind: .helper, name: "MTLCompilerService", footprint: 34 * base),
                            .init(pid: 4004, kind: .helper, name: "com.apple.SafariPlatformSupport.Helper", footprint: 14 * base)]
        snapshot.pages = pages
        snapshot.asleep = asleep
        memory.frozen = true
        memory.snapshot = snapshot
        render("memory", 480, AnyView(MemoryView()))
        // After "Sleep oldest 3": Reddit, YouTube and Wikipedia asleep.
        snapshot.pages = [pages[1]]
        snapshot.asleep = [made[3], made[0], made[2]] + asleep
        memory.snapshot = snapshot
        memory.showsAsleep = true
        memory.status = MemoryMonitor.Status(text: "Put 3 tabs to sleep: freed 1.5 GB", detail: nil)
        render("memory-after", 480, AnyView(MemoryView()))
        memory.frozen = false
        memory.snapshot = nil
        memory.status = nil
        memory.showsAsleep = false
        currentSpaceID = savedSpace
        deleteSpace(scratch)
    }
}
