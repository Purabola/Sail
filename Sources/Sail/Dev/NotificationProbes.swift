import AppKit
import Network
import WebKit

// Website notifications (Browser/SiteNotifications.swift) against a local server with two sites
// on one loopback port (localhost and 127.0.0.1, both secure contexts). Everything from the page
// through WebKit to Sail's provider, sheet, Settings and click handling is real; only Notification
// Center is replaced, by a stand-in that records what it would show (so no macOS permission
// prompt and no real notification). Part of SAIL_SELFTEST; alone with SAIL_NOTIFICATIONS_TEST=1.

/// Stands in for Notification Center in the self-test.
@MainActor
final class RecordingDelivery: NotificationDelivery {
    var delivered: [SiteNotification] = []
    var removed: [String] = []
    var authorizationRequests = 0

    func requestAuthorization(done: @escaping @MainActor (Bool) -> Void) {
        authorizationRequests += 1
        done(true)
    }

    func deliver(_ notification: SiteNotification) { delivered.append(notification) }
    func remove(_ identifiers: [String]) { removed += identifiers }
}

extension Browser {
    func runNotificationSelfTest(_ check: (Bool, String) -> Void) async {
        guard let notifications = SiteNotifications.shared else {
            check(false, "website notifications are set up (WebKit's notification provider installed)")
            return
        }
        guard let server = try? NotificationTestServer(), let port = await server.start() else {
            check(false, "notification test server starts")
            return
        }
        defer { server.stop() }
        let siteA = "http://localhost:\(port)"
        let siteB = "http://127.0.0.1:\(port)"
        let saved = (sites: settings.notificationSites, delivery: notifications.delivery, focus: focus, phase: focusPhase)
        let stub = RecordingDelivery()
        notifications.delivery = stub
        for site in [siteA, siteB] where settings.notificationSites[site] != nil { notifications.forget(site) }
        let home = space
        var opened: [Tab] = []

        // WebKit refuses notifications outright in a non-persistent (private) data store, which is
        // what test runs give profiles: these tabs use a throwaway on-disk one, emptied at the end
        // and removed (WebKit's network process can hold on to it for a while: then at the next run).
        try? await WKWebsiteDataStore.remove(forIdentifier: Self.notificationTestStore)
        var store: WKWebsiteDataStore? = WKWebsiteDataStore(forIdentifier: Self.notificationTestStore)
        /// Opens a tab the way `open` does, with the Space's configuration (and Sail's provider), but
        /// the test's data store.
        func openPage(_ site: String, _ label: String) async -> Tab {
            let url = URL(string: "\(site)/page?label=\(label)")!
            let space = self.space
            let tab = Tab(url: url, browser: self) { [unowned self, unowned space] in
                let configuration = space.makeConfiguration(extensions: extensions.controller)
                blocker.apply(to: configuration.userContentController, for: url)
                if let store { configuration.websiteDataStore = store }
                return configuration
            }
            space.today.append(tab)
            extensions.controller.didOpenTab(tab)
            activate(tab)
            opened.append(tab)
            for _ in 0..<40 where tab.title != "notify \(label)" || tab.isLoading {
                try? await Task.sleep(for: .milliseconds(250))
            }
            return tab
        }
        func run(_ tab: Tab, _ script: String) async -> String {
            do {
                let result = try await tab.webView?.callAsyncJavaScript(script, contentWorld: .page)
                return result.map { "\($0)" } ?? "nil"
            } catch {
                return "error: \(error.localizedDescription)"
            }
        }
        func events(_ tab: Tab) async -> String { await run(tab, "return __events.join(',')") }
        func permission(_ tab: Tab) async -> String { await run(tab, "return Notification.permission") }
        func query(_ tab: Tab) async -> String {
            await run(tab, "return (await navigator.permissions.query({ name: 'notifications' })).state")
        }
        /// Notification.requestPermission(), left running (Sail's sheet holds it); the answer lands in __asked.
        func ask(_ tab: Tab) {
            tab.webView?.callAsyncJavaScript("""
                window.__asked = 'waiting';
                Notification.requestPermission().then((answer) => { window.__asked = answer; });
                """, in: nil, in: .page) { _ in }
        }
        func sheet(on tab: Tab, within seconds: Double) async -> NSWindow? {
            for _ in 0..<Int(seconds * 4) {
                if let sheet = tab.webView?.window?.attachedSheet { return sheet }
                try? await Task.sleep(for: .milliseconds(250))
            }
            return nil
        }
        func texts(_ view: NSView?) -> [String] {
            guard let view else { return [] }
            return ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
        }
        func until(_ seconds: Double, _ done: () -> Bool) async {
            for _ in 0..<Int(seconds * 10) where !done() { try? await Task.sleep(for: .milliseconds(100)) }
        }
        func processID(_ tab: Tab) -> Int32 {
            let selector = Selector(("_webProcessIdentifier"))
            guard let webView = tab.webView, let method = class_getInstanceMethod(type(of: webView), selector) else { return 0 }
            typealias Getter = @convention(c) (AnyObject, Selector) -> Int32
            return unsafeBitCast(method_getImplementation(method), to: Getter.self)(webView, selector)
        }

        // A site that has never asked: "default" (and the Permissions API agrees: "prompt").
        let tabA = await openPage(siteA, "a")
        let startA = (await run(tabA, "return __atLoad"), await query(tabA))
        check(startA == ("default", "prompt"),
              "website notifications: a site's permission starts at default (got \(startA.0), query \(startA.1))")

        // Notification.requestPermission() reaches Sail's sheet; Allow → granted, kept in Settings.
        if tabA.webView?.window == nil {
            print("[selftest] SKIP website notifications: requestPermission reaches Sail's sheet and Allow grants (window not on screen)")
            notifications.remember(siteA, allowed: true)  // what the sheet's Allow does
        } else {
            ask(tabA)
            let asked = await sheet(on: tabA, within: 5)
            let question = asked.map { texts($0.contentView) } ?? []
            if let asked { asked.sheetParent?.endSheet(asked, returnCode: .alertFirstButtonReturn) }
            try? await Task.sleep(for: .milliseconds(400))
            let answer = await run(tabA, "return window.__asked")
            let now = await permission(tabA)
            check(asked != nil && question.contains("Allow localhost to show notifications?") && answer == "granted"
                  && now == "granted" && settings.notificationSites[siteA] == true && stub.authorizationRequests == 1,
                  "website notifications: requestPermission reaches Sail's sheet; Allow grants, is kept, and asks macOS once (got \(asked == nil ? "no sheet" : "sheet \(question.first ?? "")"), page \(answer)/\(now), kept \(settings.notificationSites[siteA].map(String.init) ?? "nil"), macOS asked \(stub.authorizationRequests))")
        }
        let queryA = await query(tabA)
        check(queryA == "granted", "website notifications: navigator.permissions.query agrees once allowed (got \(queryA))")

        // A notification reaches Notification Center (the stand-in) with its text, site and tab.
        _ = await run(tabA, "return __send('Hello', { body: 'World', tag: 'greeting' })")
        await until(3) { !stub.delivered.isEmpty }
        try? await Task.sleep(for: .milliseconds(300))
        let hello = stub.delivered.first
        let shownEvents = await events(tabA)
        check(hello?.title == "Hello" && hello?.body == "World" && hello?.host == "localhost" && hello?.origin == siteA
              && hello?.tabID == tabA.id && hello?.identifier == "\(siteA) tag greeting" && shownEvents.contains("show:Hello"),
              "website notifications: a page's notification reaches Notification Center with its title, body, site and tab, and onshow runs (got \(hello.map { "\($0.title)/\($0.body)/\($0.host)/\($0.identifier)/tab \($0.tabID == tabA.id)" } ?? "nothing"), page \(shownEvents))")

        // A click (the same call Notification Center's click makes) brings Sail to that tab, from
        // another Space, and runs the page's onclick.
        let madeSpace = spaces.allSatisfy { $0 === home } ? newSpace() : nil  // deleted at the end
        let other = madeSpace ?? spaces.first { $0 !== home } ?? home
        editingSpaceID = nil
        switchSpace(to: other)
        let tabB = await openPage(siteB, "b")
        if let hello { notifications.clicked(hello.userInfo) }
        try? await Task.sleep(for: .milliseconds(500))
        let clickEvents = await events(tabA)
        check(space === home && selectedTab === tabA && clickEvents.contains("click:Hello"),
              "website notifications: a click switches to the tab (and Space) that sent it and runs its onclick (got \(space === home ? "home Space" : "other Space"), \(selectedTab === tabA ? "its tab" : selectedTab?.title ?? "no tab"), page \(clickEvents))")

        // The page's close() takes it out of Notification Center (and its onclose runs).
        _ = await run(tabA, "__last.close(); return 1")
        await until(2) { stub.removed.contains("\(siteA) tag greeting") }
        try? await Task.sleep(for: .milliseconds(300))
        let closeEvents = await events(tabA)
        check(stub.removed.contains("\(siteA) tag greeting") && closeEvents.contains("close:Hello"),
              "website notifications: the page's close() removes it from Notification Center and runs onclose (got removed \(stub.removed), page \(closeEvents))")

        // A new tab of the allowed site (a new page) sees "granted" as it loads; a tag sent twice is
        // one notification; closing the tab takes its notifications away.
        let tabA2 = await openPage(siteA, "a2")
        let loadA2 = await run(tabA2, "return __atLoad")
        _ = await run(tabA2, "__send('One', { tag: 'same' }); __send('Two', { tag: 'same' }); return 1")
        await until(3) { stub.delivered.count >= 3 }
        let tagged = stub.delivered.dropFirst().map(\.identifier)
        check(loadA2 == "granted" && tagged.count == 2 && Set(tagged).count == 1,
              "website notifications: a new tab of an allowed site sees granted at load (process \(processID(tabA2)) vs \(processID(tabA))), and a re-sent tag replaces its notification (got \(loadA2), \(tagged))")
        close(tabA2, discard: true)
        await until(3) { tagged.first.map(stub.removed.contains) ?? false }
        check(tagged.first.map(stub.removed.contains) == true,
              "website notifications: closing a tab takes its notifications out of Notification Center (got removed \(stub.removed))")

        // The other site: Don't Allow → denied, remembered (no second sheet), never delivered.
        showTabForNotification(tabB)
        try? await Task.sleep(for: .milliseconds(300))
        if tabB.webView?.window == nil {
            print("[selftest] SKIP website notifications: Don't Allow is remembered without a second sheet (window not on screen)")
            notifications.remember(siteB, allowed: false)
        } else {
            ask(tabB)
            let first = await sheet(on: tabB, within: 5)
            if let first { first.sheetParent?.endSheet(first, returnCode: .alertSecondButtonReturn) }
            try? await Task.sleep(for: .milliseconds(400))
            let answer = await run(tabB, "return window.__asked")
            ask(tabB)
            let second = await sheet(on: tabB, within: 1.5)
            if let second { second.sheetParent?.endSheet(second, returnCode: .alertSecondButtonReturn) }
            let again = await run(tabB, "return window.__asked")
            check(first != nil && second == nil && answer == "denied" && again == "denied" && settings.notificationSites[siteB] == false,
                  "website notifications: Don't Allow denies and is remembered, with no second sheet (got \(first == nil ? "no sheet" : "sheet"), \(answer), then \(second == nil ? "no sheet" : "a second sheet"), \(again), kept \(settings.notificationSites[siteB].map(String.init) ?? "nil"))")
        }
        // A new tab of it (a new page) is told no again without a sheet, and nothing it sends is
        // shown. (WebKit seeds new pages with allowed sites only: this one reads "default" until it asks.)
        let tabB2 = await openPage(siteB, "b2")
        let loadB2 = await run(tabB2, "return __atLoad")
        ask(tabB2)
        let third = await sheet(on: tabB2, within: 1.5)
        if let third { third.sheetParent?.endSheet(third, returnCode: .alertSecondButtonReturn) }
        let askedB2 = await run(tabB2, "return window.__asked")
        let deliveredBefore = stub.delivered.count
        _ = await run(tabB, "__send('Nope', { body: 'x' }); return 1")
        _ = await run(tabB2, "__send('Nope again', { body: 'x' }); return 1")
        try? await Task.sleep(for: .milliseconds(800))
        let deniedEvents = (await events(tabB), await events(tabB2))
        check(third == nil && askedB2 == "denied" && stub.delivered.count == deliveredBefore && !stub.delivered.contains { $0.origin == siteB },
              "website notifications: a site answered Don't Allow is told no in a new tab without a sheet, and never reaches Notification Center (got new tab \(loadB2) at load, \(third == nil ? "no sheet" : "a sheet"), \(askedB2); \(stub.delivered.count - deliveredBefore) delivered, pages \(deniedEvents.0) / \(deniedEvents.1))")

        // Removing a site in Settings: open pages and new ones see "default" (it asks again).
        notifications.forget(siteA)
        try? await Task.sleep(for: .milliseconds(300))
        let tabA3 = await openPage(siteA, "a3")
        let afterRemove = (await permission(tabA), await run(tabA3, "return __atLoad"))
        check(settings.notificationSites[siteA] == nil && afterRemove == ("default", "default"),
              "website notifications: removing a site in Settings makes open and new pages see default (got \(afterRemove.0), \(afterRemove.1))")
        close(tabA3, discard: true)  // a click on the worker's notification below should find tabA

        // Sites' answers are saved with Settings (and an old save without them still loads).
        notifications.remember(siteA, allowed: true)
        let decoded = (try? JSONEncoder().encode(settings)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
        let old = try? JSONDecoder().decode(Settings.self, from: Data("{\"sleepAfterMinutes\": 15}".utf8))
        check(decoded?.notificationSites == [siteA: true, siteB: false] && old?.notificationSites == [:] && old?.sleepAfterMinutes == 15,
              "website notifications: sites' answers survive Settings encode/decode (got \(decoded?.notificationSites ?? [:]))")

        // During focus, a resting site's notifications are dropped; after it, they show again.
        let session = FocusSession(task: "Notification test", icon: "books.vertical", start: focusClock().addingTimeInterval(-60),
                                   focusMinutes: 30, breakEvery: nil, breakMinutes: 5, blocklist: ["localhost"])
        focus = session
        focusPhase = session.phase(at: focusClock())
        let beforeFocus = stub.delivered.count
        _ = await run(tabA, "return __send('Quiet', { body: 'during focus' })")
        try? await Task.sleep(for: .milliseconds(1500))
        let duringFocus = stub.delivered.count - beforeFocus
        let quietEvents = await events(tabA)
        (focus, focusPhase) = (saved.focus, saved.phase)
        _ = await run(tabA, "return __send('Loud', { body: 'after focus' })")
        await until(3) { stub.delivered.count > beforeFocus }
        check(duringFocus == 0 && !quietEvents.contains("show:Quiet") && stub.delivered.last?.title == "Loud",
              "website notifications: a site focus is resting doesn't notify (got \(duringFocus) during focus, then \(stub.delivered.last?.title ?? "nothing"))")

        // A service worker's notification (registration.showNotification): no tab sent it; a click
        // opens a tab of its site and runs the worker's notificationclick.
        let worker = await run(tabA, """
            const registration = await navigator.serviceWorker.register('/sw.js');
            await navigator.serviceWorker.ready;
            await registration.showNotification('From worker', { body: 'sw', tag: 'worker' });
            return 'ok';
            """)
        await until(3) { stub.delivered.contains { $0.title == "From worker" } }
        let fromWorker = stub.delivered.first { $0.title == "From worker" }
        if let fromWorker {
            switchSpace(to: other)
            notifications.clicked(fromWorker.userInfo)
            await until(3) { self.space === home }
            try? await Task.sleep(for: .milliseconds(800))
        }
        let workerEvents = await events(tabA)
        check(fromWorker?.isPersistent == true && fromWorker?.tabID == nil && space === home
              && SiteNotifications.origin(of: selectedTab?.url) == siteA && workerEvents.contains("swclick:From worker"),
              "website notifications: a service worker's notification is shown, and a click opens its site and reaches the worker (got \(worker), \(fromWorker.map { "persistent \($0.isPersistent), tab \($0.tabID == nil ? "none" : "set")" } ?? "nothing shown"), page \(workerEvents))")

        // The timed sleep leaves a tab on a site allowed to notify awake (sleeping closes its page,
        // and its notifications with it); a background tab of another site still sleeps.
        let quiet = await openPage(siteB, "b3")
        switchSpace(to: other)
        tabA.lastActive = .distantPast
        quiet.lastActive = .distantPast
        hibernator.sweep()
        await until(3) { !quiet.isAwake }
        try? await Task.sleep(for: .milliseconds(500))
        let slept = (tabA.isAwake, quiet.isAwake)
        switchSpace(to: home)
        check(slept == (true, false),
              "website notifications: the timed sleep skips a tab on a site allowed to notify, not others (got allowed site \(slept.0 ? "awake" : "asleep"), other site \(slept.1 ? "awake" : "asleep"))")

        // A click after the tab that sent it went to another site shows the notification's site,
        // not that tab (here a new tab of it: no other tab is on it).
        _ = await run(tabA, "return __send('Moved', { body: 'then left', tag: 'moved' })")
        await until(3) { stub.delivered.contains { $0.title == "Moved" } }
        let moved = stub.delivered.first { $0.title == "Moved" }
        let tabsBefore = allTabs
        tabA.load(URL(string: "\(siteB)/page?label=moved")!)
        await until(5) { SiteNotifications.origin(of: tabA.url) == siteB && !tabA.isLoading }
        if let moved { notifications.clicked(moved.userInfo) }
        try? await Task.sleep(for: .milliseconds(800))
        let shown = selectedTab
        opened += allTabs.filter { tab in !tabsBefore.contains { $0 === tab } }
        check(moved != nil && shown !== tabA && SiteNotifications.origin(of: shown?.url) == siteA,
              "website notifications: a click after its tab went to another site opens the notification's site, not that tab (got \(moved == nil ? "nothing sent" : shown === tabA ? "the moved tab" : SiteNotifications.origin(of: shown?.url) ?? "no tab"))")

        // Put back what the test changed, and empty the test's data store (its service worker too).
        _ = await run(tabA, "for (const r of await navigator.serviceWorker.getRegistrations()) await r.unregister(); return 1")
        await store?.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        for tab in opened { close(tab, discard: true) }
        for site in [siteA, siteB] { notifications.forget(site) }
        for (site, allowed) in saved.sites { notifications.remember(site, allowed: allowed) }
        notifications.delivery = saved.delivery
        if space !== home { switchSpace(to: home) }
        if let madeSpace { deleteSpace(madeSpace) }
        opened = []
        store = nil
        for _ in 1...3 {
            try? await Task.sleep(for: .seconds(1))  // the closed pages (and the worker) let go of the store
            if (try? await WKWebsiteDataStore.remove(forIdentifier: Self.notificationTestStore)) != nil { break }
        }
    }

    /// The website notifications test's own on-disk data store (one fixed one, so a store a run
    /// couldn't remove is reused by the next, not left behind as another).
    static let notificationTestStore = UUID(uuidString: "5A11E0F1-7E57-4B0C-9A11-000000000001")!
}

/// The test's two sites on one loopback port: a page that records its notifications' events, and
/// a service worker. Runs on the main queue.
final class NotificationTestServer: @unchecked Sendable {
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
        let target = request.components(separatedBy: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let components = URLComponents(string: "http://x" + target)
        func reply(_ type: String, _ body: String) -> String {
            "HTTP/1.1 200 OK\r\nContent-Type: \(type); charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        }
        switch components?.path ?? "/" {
        case "/page":
            let label = components?.queryItems?.first { $0.name == "label" }?.value ?? ""
            return reply("text/html", """
            <!doctype html><title>notify \(label)</title>
            <script>
              window.__atLoad = Notification.permission;
              window.__events = [];
              window.__send = (title, options) => {
                const n = new Notification(title, options || {});
                for (const kind of ['show', 'click', 'close', 'error']) n['on' + kind] = () => __events.push(kind + ':' + title);
                window.__last = n;
                return 1;
              };
              if (navigator.serviceWorker) {
                navigator.serviceWorker.addEventListener('message', (e) => __events.push(e.data));
                navigator.serviceWorker.startMessages();
              }
            </script>
            <p>Website notifications test page</p>
            """)
        case "/sw.js":
            return reply("text/javascript", """
            self.addEventListener('install', () => self.skipWaiting());
            self.addEventListener('activate', (e) => e.waitUntil(self.clients.claim()));
            self.addEventListener('notificationclick', (e) => {
              e.waitUntil(self.clients.matchAll({ includeUncontrolled: true, type: 'window' })
                .then((all) => all.forEach((c) => c.postMessage('swclick:' + e.notification.title))));
            });
            """)
        default:
            return "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
    }
}
