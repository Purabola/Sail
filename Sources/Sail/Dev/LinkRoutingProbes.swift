import AppKit

// Links from other apps (PLAN.md §69): SAIL_LINK_ROUTING_TEST=1, then quit. Needs SAIL_STATE_DIR.
// macOS's "open this link" event (kAEGetURL) is sent to this process only, by its pid: never
// `open <url>`, which would reach the Sail you're using. Links point at a closed local port: no network.
enum LinkRoutingProbe {
    /// Sent while launching, where macOS sends the link that launched Sail.
    static let launchURL = URL(string: "http://127.0.0.1:9/link-routing-at-launch")!

    /// The same event macOS sends when you click a link in another app, addressed to this process.
    @MainActor static func sendGetURL(_ text: String) {
        let target = NSAppleEventDescriptor(processIdentifier: ProcessInfo.processInfo.processIdentifier)
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
                                           targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string: text), forKeyword: keyDirectObject)
        _ = try? event.sendEvent(options: [.noReply], timeout: 2)
    }

    /// A Sail window other than the browser window is up (History, the bug this guards against).
    @MainActor static var otherWindows: [String] {
        NSApp.windows.filter { $0.isVisible && $0.canBecomeMain && !$0.isBrowserWindow }.map { $0.title.isEmpty ? "untitled" : $0.title }
    }
}

extension Browser {
    func runLinkRoutingSelfTest(_ check: (Bool, String) -> Void) async {
        guard ProcessInfo.processInfo.environment["SAIL_STATE_DIR"] != nil else {
            check(false, "link routing: needs SAIL_STATE_DIR (a throwaway state folder)")
            return
        }
        func allTabs() -> [Tab] { spaces.flatMap(\.allTabs) }
        func tabCount(_ url: URL) -> Int { allTabs().filter { $0.url == url || $0.pinnedURL == url }.count }

        // 1. The link that launched Sail (sent from applicationWillFinishLaunching).
        try? await Task.sleep(for: .milliseconds(800))
        check(tabCount(LinkRoutingProbe.launchURL) == 1 && selectedTab?.url == LinkRoutingProbe.launchURL,
              "link routing: the link that launched Sail opens as the selected tab (tabs with it: \(tabCount(LinkRoutingProbe.launchURL)), selected: \(selectedTab?.url?.absoluteString ?? "none"))")
        check(LinkRoutingProbe.otherWindows.isEmpty,
              "link routing: the launch link opens no other window, History included (others: \(LinkRoutingProbe.otherWindows))")
        // A background launch (`open -g`) can come up without the browser window (as in FocusProbes);
        // with plain `open` it must be there and showing.
        if NSWindow.browser == nil {
            print("[selftest] info: no browser window (background launch): its visibility at launch not checked")
        } else {
            check(NSWindow.browser?.isVisible == true, "link routing: the browser window is up after a launch by a link")
        }

        // 2. Links while Sail is running, twice (the report: every link went to History until it was toggled).
        for round in 1...2 {
            let url = URL(string: "http://127.0.0.1:9/link-routing-running-\(round)")!
            LinkRoutingProbe.sendGetURL(url.absoluteString)
            try? await Task.sleep(for: .milliseconds(600))
            check(tabCount(url) == 1 && selectedTab?.url == url && LinkRoutingProbe.otherWindows.isEmpty,
                  "link routing: link \(round) while running opens as the selected tab, no other window (tabs with it: \(tabCount(url)), selected: \(selectedTab?.url?.absoluteString ?? "none"), others: \(LinkRoutingProbe.otherWindows))")
        }

        // 3. Only web links: anything else in the event opens nothing.
        let before = allTabs().count
        for text in ["file:///etc/hosts", "javascript:alert(1)", "ftp://127.0.0.1/x", "not a url", ""] {
            LinkRoutingProbe.sendGetURL(text)
        }
        try? await Task.sleep(for: .milliseconds(600))
        check(allTabs().count == before && LinkRoutingProbe.otherWindows.isEmpty,
              "link routing: file, javascript, ftp and junk links open nothing (tabs \(before) → \(allTabs().count), others: \(LinkRoutingProbe.otherWindows))")
    }
}
