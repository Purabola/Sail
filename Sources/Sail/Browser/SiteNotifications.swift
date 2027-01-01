import AppKit
import WebKit
import UserNotifications
import os

/// Website notifications (Gmail, Calendar, Schoology, Slack), in the system log. Only the site is
/// logged, never a notification's text.
let notificationLog = Logger(subsystem: "io.github.purabola.sail", category: "notifications")

/// Website notifications in Notification Center.
///
/// WKWebView on macOS has no Objective-C API for a page's notifications: WebKit hands them to a
/// "notification provider" set through its C API (see WebKitC) on a process pool's notification
/// manager, and every tab's configuration has a pool of its own. Without one, `new Notification(…)`
/// showed nothing. Sail's provider:
/// - tells WebKit which sites may show notifications, from Settings. WebKit seeds every new page's
///   Notification.permission from that list (allowed sites only: one told no reads "default" until
///   it asks, and is then told no without a sheet). Gmail reads it at page load, so the answers
///   are kept on disk: forgotten at quit, Gmail would ask again on every launch;
/// - passes each notification on to Notification Center, and tells WebKit when it was shown,
///   clicked or closed, so the page's onshow, onclick and onclose run (Gmail's onclick opens the
///   message);
/// - takes a notification out of Notification Center when its page closes it, or closes.
/// A click brings Sail forward on the tab that sent it. The question itself ("Allow mail.google.com
/// to show notifications?") is a sheet, like the camera's (the TabDelegate extension below).
@MainActor
final class SiteNotifications {
    /// Set once at Browser start, before any web view exists.
    private(set) static var shared: SiteNotifications?
    /// This run of Sail. A click on a notification from before a relaunch only brings Sail forward:
    /// its tab and WebKit's notification are gone.
    nonisolated static let run = UUID().uuidString

    private weak var browser: Browser?
    /// Where notifications go: Notification Center, or the self-test's stand-in. A test copy of Sail
    /// (SAIL_STATE_DIR) and `swift run` have none: they never post to Notification Center by themselves.
    var delivery: NotificationDelivery?
    /// WebKit's notification managers that have Sail's provider, by the number their provider was
    /// given (its client info): one per process pool, and service workers' shared one.
    private var managers: [Int: WebKitC.Ref] = [:]
    private var nextManager = 1
    /// Notifications WebKit still has (shown, not closed or destroyed yet).
    private var live: [LiveKey: SiteNotification] = [:]

    /// A notification as WebKit numbers it: its manager, and its ID there.
    private struct LiveKey: Hashable { let manager: Int; let id: UInt64 }

    private init(browser: Browser) { self.browser = browser }

    /// Called once from Browser.init, before any web view exists. Service workers' notifications
    /// (registration.showNotification) go through one manager shared by every process pool; pages'
    /// go through their pool's (see `attach`). Missing WebKit functions leave notifications off
    /// (and sites are told no).
    static func install(for browser: Browser) {
        guard shared == nil, NotificationC.setProvider != nil, NotificationC.manager != nil else {
            notificationLog.error("website notifications are off: WebKit's notification API is missing")
            return
        }
        let notifications = SiteNotifications(browser: browser)
        let usesNotificationCenter = !browser.store.isTestStore && Bundle.main.bundleIdentifier != nil
            && Bundle.main.bundleURL.pathExtension == "app"
        notifications.delivery = usesNotificationCenter ? NotificationCenterDelivery() : nil
        shared = notifications
        if let worker = NotificationC.serviceWorkerManager?() { notifications.connect(worker) }
    }

    /// Gives a new tab's configuration Sail's provider, before its web view exists. Every
    /// WKWebViewConfiguration() has a process pool of its own (and so a notification manager of its
    /// own): one installed on another pool never hears from this tab's pages. A page process
    /// takes sites' answers from its pool's provider when it starts.
    func attach(to configuration: WKWebViewConfiguration) {
        // KVC: the getter is deprecated in Swift, and creates the pool the web view will use.
        guard let pool = configuration.value(forKey: "processPool") as? NSObject,
              let manager = NotificationC.manager?(OpaquePointer(Unmanaged.passUnretained(pool).toOpaque())) else { return }
        connect(manager)
    }

    private func connect(_ manager: WebKitC.Ref) {
        let number = nextManager
        nextManager += 1
        // Held until WebKit says it's done with it, so telling every manager about a site's new
        // answer never reaches one that's gone (a manager whose pool is gone ignores it).
        _ = NotificationC.retain?(manager)
        managers[number] = manager
        NotificationC.setProvider?(manager, Provider.make(for: number))
    }

    /// A process pool went away (its tab closed or slept): WebKit is done with its manager.
    fileprivate func disconnect(_ number: Int) {
        if let manager = managers.removeValue(forKey: number) { WebKitC.release?(manager) }
        live = live.filter { $0.key.manager != number }
    }

    /// Becomes Notification Center's delegate, so clicks reach Sail (also the click that launched
    /// it). From the app delegate's applicationWillFinishLaunching.
    static func connectNotificationCenter() {
        (shared?.delivery as? NotificationCenterDelivery)?.connect()
    }

    // MARK: Sites' answers

    /// The key a site's answer is kept under: its origin as WebKit writes it, "https://mail.google.com",
    /// with ":port" when it isn't the default one.
    static func origin(of origin: WKSecurityOrigin) -> String {
        // On Cocoa a WKSecurityOrigin is WebKit's WKSecurityOriginRef, so WebKit can spell it.
        let ref = OpaquePointer(Unmanaged.passUnretained(origin).toOpaque())
        if let text = WebKitC.takeString(NotificationC.originToString?(ref)), !text.isEmpty { return text }
        return "\(origin.protocol)://\(origin.host)" + (origin.port == 0 ? "" : ":\(origin.port)")
    }

    /// The same key for a page's address (to find a tab on that site).
    static func origin(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        let defaultPort = ["http": 80, "https": 443][scheme]
        let port = url.port.flatMap { $0 == defaultPort ? nil : $0 }
        return "\(scheme)://\(host)" + (port.map { ":\($0)" } ?? "")
    }

    /// How Settings names a site: just the host for an ordinary https site.
    static func displayName(_ origin: String) -> String {
        origin.hasPrefix("https://") && !origin.dropFirst(8).contains(":") ? String(origin.dropFirst(8)) : origin
    }

    /// The question a site's Notification.requestPermission() asks, answered from Settings when the
    /// site has been answered before. Only for a page in a window: otherwise no, without remembering.
    func askPermission(for origin: WKSecurityOrigin, in webView: WKWebView, decide: @escaping (Bool) -> Void) {
        let key = Self.origin(of: origin)
        if let answer = browser?.settings.notificationSites[key] {
            decide(answer)
            return
        }
        guard let window = webView.window else {
            decide(false)
            // The page would read "denied" from now on: back to "default", so it can ask again
            // while you're looking at it.
            tellWebKit(removed: [key])
            return
        }
        let alert = NSAlert()
        alert.messageText = "Allow \(origin.host) to show notifications?"
        alert.informativeText = "Sail remembers your answer for this site. You can remove it in Settings › Privacy."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn || response == .alertSecondButtonReturn else {
                    decide(false)  // the sheet went away unanswered (the window closed)
                    self?.tellWebKit(removed: [key])
                    return
                }
                let allowed = response == .alertFirstButtonReturn
                self?.remember(key, allowed: allowed)
                decide(allowed)
                if allowed { self?.askMacOS() }
            }
        }
    }

    /// Keeps a site's answer (on disk, with Settings) and tells pages already open.
    func remember(_ origin: String, allowed: Bool) {
        guard let browser else { return }
        browser.settings.notificationSites[origin] = allowed
        browser.markDirty()
        guard let ref = Self.originRef(origin) else { return }
        defer { WebKitC.release?(ref) }
        for manager in managers.values { NotificationC.didUpdatePolicy?(manager, ref, allowed) }
        notificationLog.log("\(origin, privacy: .public) \(allowed ? "allowed" : "not allowed", privacy: .public)")
    }

    /// Settings › Privacy › Remove: the site asks again next time (pages already open too).
    func forget(_ origin: String) {
        guard let browser else { return }
        browser.settings.notificationSites[origin] = nil
        browser.markDirty()
        tellWebKit(removed: [origin])
    }

    private func tellWebKit(removed origins: [String]) {
        let refs = origins.compactMap(Self.originRef)
        defer { refs.forEach { WebKitC.release?($0) } }
        withArray(refs) { array in
            for manager in managers.values { NotificationC.didRemovePolicies?(manager, array) }
        }
    }

    /// macOS's own question ("Sail would like to send you notifications"), the first time you allow
    /// a site (macOS asks only once; never at launch).
    private func askMacOS() {
        delivery?.requestAuthorization { [weak self] granted in
            guard !granted else { return }
            self?.browser?.showToast("Notifications are off for Sail in System Settings", symbol: "bell.slash.fill")
        }
    }

    /// What the provider gives WebKit for a new page process: every site's answer.
    fileprivate func permissions() -> WebKitC.Ref? {
        let sites = Array(browser?.settings.notificationSites ?? [:])
        let keys = sites.map { WebKitC.makeString($0.key) }
        let values = sites.map { NotificationC.createBoolean?($0.value) }
        defer { (keys + values).forEach { WebKitC.release?($0) } }
        return keys.withUnsafeBufferPointer { keys in
            values.withUnsafeBufferPointer { values in
                NotificationC.createDictionary?(keys.baseAddress, values.baseAddress, sites.count)
            }
        }
    }

    // MARK: Notifications from pages

    fileprivate func show(_ notification: WebKitC.Ref?, page: WebKitC.Ref?, from manager: Int) {
        guard let browser, let id = NotificationC.id?(notification) else { return }
        let origin = WebKitC.takeString(NotificationC.originToString?(NotificationC.origin?(notification))) ?? ""
        guard browser.settings.notificationSites[origin] == true else {
            notificationLog.log("not shown, \(origin, privacy: .public) isn't allowed")
            return
        }
        // During focus, resting sites stay quiet (Gmail's tab can be resting and still running).
        if browser.isBlocking(URL(string: origin)) {
            notificationLog.log("not shown during focus: \(origin, privacy: .public)")
            return
        }
        guard let delivery else {
            notificationLog.log("not shown, no Notification Center for this copy of Sail: \(origin, privacy: .public)")
            return
        }
        let tag = WebKitC.takeString(NotificationC.copyTag?(notification)) ?? ""
        let tab = page.flatMap { page in browser.allTabs.first { $0.webView.flatMap(Self.pageRef) == page } }
        let title = WebKitC.takeString(NotificationC.copyTitle?(notification)) ?? ""
        let shown = SiteNotification(
            // A tag the page sends again replaces its notification, as in other browsers.
            identifier: tag.isEmpty ? "\(origin) \(UUID().uuidString)" : "\(origin) tag \(tag)",
            origin: origin, host: URL(string: origin)?.host() ?? origin, title: title,
            body: WebKitC.takeString(NotificationC.copyBody?(notification)) ?? "", tag: tag, tabID: tab?.id,
            isPersistent: NotificationC.isPersistent?(notification) ?? false)
        live = live.filter { $0.value.identifier != shown.identifier }
        live[LiveKey(manager: manager, id: id)] = shown
        delivery.deliver(shown)
        NotificationC.didShow?(managers[manager], id)
        notificationLog.log("shown from \(origin, privacy: .public)\(tab == nil ? " (no tab)" : "", privacy: .public)")
    }

    /// The page called close() on it.
    fileprivate func cancel(_ notification: WebKitC.Ref?, from manager: Int) {
        guard let id = NotificationC.id?(notification),
              let shown = live.removeValue(forKey: LiveKey(manager: manager, id: id)) else { return }
        delivery?.remove([shown.identifier])
        close([id], from: manager)  // its onclose
    }

    /// WebKit let go of it (its page went to another page, say). It stays in Notification Center.
    fileprivate func destroyed(_ notification: WebKitC.Ref?, from manager: Int) {
        guard let id = NotificationC.id?(notification) else { return }
        live[LiveKey(manager: manager, id: id)] = nil
    }

    /// Their page closed (the tab closed or went to sleep): out of Notification Center.
    fileprivate func clear(_ ids: WebKitC.Ref?, from manager: Int) {
        let count = ids.flatMap { NotificationC.arraySize?($0) } ?? 0
        let gone = (0..<count).compactMap { index -> String? in
            guard let id = NotificationC.uint64Value?(NotificationC.arrayItem?(ids, index)) else { return nil }
            return live.removeValue(forKey: LiveKey(manager: manager, id: id))?.identifier
        }
        if !gone.isEmpty { delivery?.remove(gone) }
    }

    private func close(_ ids: [UInt64], from number: Int) {
        guard let manager = managers[number] else { return }
        let refs = ids.map { NotificationC.createUInt64?($0) }
        defer { refs.forEach { WebKitC.release?($0) } }
        withArray(refs) { NotificationC.didClose?(manager, $0) }
    }

    private func liveKey(for identifier: String?) -> LiveKey? {
        live.first { $0.value.identifier == identifier }?.key
    }

    // MARK: Clicks

    /// A click on one of Sail's notifications (from Notification Center, or the self-test): Sail
    /// comes forward on the tab that sent it (switching Space), or another tab of that site, or the
    /// site in a new tab; then the page's onclick runs.
    func clicked(_ info: [String: String]) {
        guard let browser else { return }
        NSApp.activate()
        if let window = NSWindow.browser {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        guard info["run"] == Self.run, let origin = info["origin"] else { return }  // from before a relaunch
        // The tab that sent it, while it's still on that site (it may have gone elsewhere since).
        let sender = info["tab"].flatMap(UUID.init(uuidString:)).flatMap { id in
            browser.allTabs.first { $0.id == id && SiteNotifications.origin(of: $0.url) == origin }
        }
        if let tab = sender ?? browser.tab(onSite: origin) {
            browser.showTabForNotification(tab)
        } else if let url = URL(string: origin) {
            browser.open(url)
        }
        if let key = liveKey(for: info["identifier"]), let manager = managers[key.manager] {
            NotificationC.didClick?(manager, key.id)
        }
    }

    /// Dismissed in Notification Center: the page's onclose.
    func dismissed(_ info: [String: String]) {
        guard info["run"] == Self.run, let key = liveKey(for: info["identifier"]) else { return }
        live[key] = nil
        close([key.id], from: key.manager)
    }

    // MARK: WebKit plumbing

    /// The WKPageRef WebKit's show callback names a web view by.
    static func pageRef(_ webView: WKWebView) -> WebKitC.Ref? {
        let selector = Selector(("_pageRefForTransitionToWKWebView"))
        guard let method = class_getInstanceMethod(type(of: webView), selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> WebKitC.Ref?
        return unsafeBitCast(method_getImplementation(method), to: Getter.self)(webView, selector)
    }

    /// A new WKSecurityOriginRef (+1) for an origin string.
    private static func originRef(_ origin: String) -> WebKitC.Ref? {
        guard let text = WebKitC.makeString(origin) else { return nil }
        defer { WebKitC.release?(text) }
        return NotificationC.originFromString?(text)
    }

    /// Runs `body` with a WKArrayRef of `items` (which keeps its own references to them).
    private func withArray(_ items: [WebKitC.Ref?], _ body: (WebKitC.Ref?) -> Void) {
        guard let array = items.withUnsafeBufferPointer({ NotificationC.createArray?($0.baseAddress, items.count) }) else { return }
        defer { WebKitC.release?(array) }
        body(array)
    }

    /// `navigator.permissions.query({ name: 'notifications' })` agrees with Notification.permission.
    /// WebKit answers "prompt" even for an allowed site (Sail doesn't answer WebKit's permission
    /// query callback: that one answers for every name, camera and microphone too). Only the
    /// notifications answer's state is changed; every other name is WebKit's own.
    static let permissionsQueryScript = WKUserScript(source: """
    (() => {
      const permissions = navigator.permissions;
      if (!permissions || !permissions.query || !window.Notification) return;
      const query = permissions.query;
      const states = { default: 'prompt', granted: 'granted', denied: 'denied' };
      permissions.query = function (descriptor) {
        const answer = query.apply(this, arguments);
        if (!descriptor || descriptor.name !== 'notifications') return answer;
        return answer.then((status) => {
          Object.defineProperty(status, 'state', { get: () => states[Notification.permission] || 'prompt', configurable: true });
          return status;
        });
      };
    })();
    """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
}

/// One notification as Notification Center shows it.
struct SiteNotification {
    /// Notification Center's identifier: the site and the page's tag (a re-sent tag replaces it), or unique.
    let identifier: String
    let origin: String
    let host: String
    let title: String
    let body: String
    let tag: String
    /// The tab that sent it (nil for a service worker's).
    let tabID: UUID?
    let isPersistent: Bool

    /// What a click hands back to Sail.
    var userInfo: [String: String] {
        ["identifier": identifier, "origin": origin, "tab": tabID?.uuidString ?? "", "run": SiteNotifications.run]
    }
}

/// Where Sail's website notifications go: Notification Center, or the self-test's stand-in
/// (which records them and never touches Notification Center).
@MainActor protocol NotificationDelivery: AnyObject {
    /// macOS's permission for Sail to notify; `done` says whether it's on.
    func requestAuthorization(done: @escaping @MainActor (Bool) -> Void)
    func deliver(_ notification: SiteNotification)
    func remove(_ identifiers: [String])
}

/// Website notifications in Notification Center (UserNotifications).
@MainActor
final class NotificationCenterDelivery: NSObject, NotificationDelivery, UNUserNotificationCenterDelegate {
    /// Its "dismissed" is reported to Sail (the page's onclose).
    static let category = "site"
    private var connected = false

    func connect() {
        guard !connected else { return }
        connected = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [],
                                                                 intentIdentifiers: [], options: [.customDismissAction])])
    }

    func requestAuthorization(done: @escaping @MainActor (Bool) -> Void) {
        connect()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error { notificationLog.error("macOS notification permission: \(error.localizedDescription, privacy: .public)") }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(granted) } }
        }
    }

    func deliver(_ notification: SiteNotification) {
        connect()
        let content = UNMutableNotificationContent()
        if notification.title.isEmpty {
            content.title = notification.host
        } else {
            content.title = notification.title
            content.subtitle = notification.host
        }
        content.body = notification.body
        content.threadIdentifier = notification.origin  // grouped per site
        content.categoryIdentifier = Self.category
        content.sound = .default
        content.userInfo = notification.userInfo
        let request = UNNotificationRequest(identifier: notification.identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { notificationLog.error("Notification Center refused one: \(error.localizedDescription, privacy: .public)") }
        }
    }

    func remove(_ identifiers: [String]) {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    /// Banners show while Sail is the app in front too.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo.reduce(into: [String: String]()) { info, pair in
            if let key = pair.key as? String, let value = pair.value as? String { info[key] = value }
        }
        let action = response.actionIdentifier
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if action == UNNotificationDefaultActionIdentifier {
                    SiteNotifications.shared?.clicked(info)
                } else if action == UNNotificationDismissActionIdentifier {
                    SiteNotifications.shared?.dismissed(info)
                }
            }
            completionHandler()
        }
    }
}

extension Browser {
    /// A tab on `origin`'s site, for a notification whose tab is gone: one awake in this Space first.
    func tab(onSite origin: String) -> Tab? {
        let matching = allTabs.filter { SiteNotifications.origin(of: $0.url) == origin }
        return matching.first { tab in tab.isAwake && space.allTabs.contains { $0 === tab } }
            ?? matching.first(where: \.isAwake) ?? matching.first
    }

    /// Shows the tab a notification came from, in its own Space. In another Space, it becomes that
    /// Space's tab and only the Space switch runs: switchSpace waits for a video here to leave full
    /// screen, and a select() right after it would wait too, in the old Space, and cancel the switch.
    func showTabForNotification(_ tab: Tab) {
        guard let home = spaces.first(where: { $0.allTabs.contains { $0 === tab } }) else { return }
        if visibleTabs.contains(where: { $0 === tab }) { return }
        if home !== space {
            home.selectedTabID = tab.id
            switchSpace(to: home)
        } else {
            select(tab)
        }
    }
}

// MARK: The permission question

extension TabDelegate {
    /// Notification.requestPermission() from the page (WebKit's private UI delegate callback).
    @objc(_webView:requestNotificationPermissionForSecurityOrigin:decisionHandler:)
    func webView(_ webView: WKWebView, requestNotificationPermissionFor origin: WKSecurityOrigin,
                 decisionHandler: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated {
            guard let notifications = SiteNotifications.shared else {
                decisionHandler(false)  // nothing could show them
                return
            }
            notifications.askPermission(for: origin, in: webView, decide: decisionHandler)
        }
    }
}

// MARK: WebKit's C API for notifications

private typealias Ref = WebKitC.Ref

/// Looked up at run time (WebKitC.function); any that's missing turns its feature off.
private enum NotificationC {
    typealias Copy = @convention(c) (Ref?) -> Ref?
    static let manager = WebKitC.function("WKContextGetNotificationManager", as: Copy.self)
    static let retain = WebKitC.function("WKRetain", as: (@convention(c) (Ref?) -> Ref?).self)
    static let serviceWorkerManager = WebKitC.function("WKNotificationManagerGetSharedServiceWorkerNotificationManager",
                                                       as: (@convention(c) () -> Ref?).self)
    static let setProvider = WebKitC.function("WKNotificationManagerSetProvider",
                                              as: (@convention(c) (Ref?, UnsafeRawPointer?) -> Void).self)
    static let id = WebKitC.function("WKNotificationGetID", as: (@convention(c) (Ref?) -> UInt64).self)
    static let copyTitle = WebKitC.function("WKNotificationCopyTitle", as: Copy.self)
    static let copyBody = WebKitC.function("WKNotificationCopyBody", as: Copy.self)
    static let copyTag = WebKitC.function("WKNotificationCopyTag", as: Copy.self)
    static let origin = WebKitC.function("WKNotificationGetSecurityOrigin", as: Copy.self)  // +0
    static let isPersistent = WebKitC.function("WKNotificationGetIsPersistent", as: (@convention(c) (Ref?) -> Bool).self)
    static let originToString = WebKitC.function("WKSecurityOriginCopyToString", as: Copy.self)
    static let originFromString = WebKitC.function("WKSecurityOriginCreateFromString", as: Copy.self)
    static let didShow = WebKitC.function("WKNotificationManagerProviderDidShowNotification",
                                          as: (@convention(c) (Ref?, UInt64) -> Void).self)
    static let didClick = WebKitC.function("WKNotificationManagerProviderDidClickNotification",
                                           as: (@convention(c) (Ref?, UInt64) -> Void).self)
    /// An array of WKUInt64 notification IDs.
    static let didClose = WebKitC.function("WKNotificationManagerProviderDidCloseNotifications",
                                           as: (@convention(c) (Ref?, Ref?) -> Void).self)
    static let didUpdatePolicy = WebKitC.function("WKNotificationManagerProviderDidUpdateNotificationPolicy",
                                                  as: (@convention(c) (Ref?, Ref?, Bool) -> Void).self)
    /// An array of WKSecurityOrigins.
    static let didRemovePolicies = WebKitC.function("WKNotificationManagerProviderDidRemoveNotificationPolicies",
                                                    as: (@convention(c) (Ref?, Ref?) -> Void).self)
    static let createDictionary = WebKitC.function("WKDictionaryCreate",
                                                   as: (@convention(c) (UnsafePointer<Ref?>?, UnsafePointer<Ref?>?, Int) -> Ref?).self)
    static let createBoolean = WebKitC.function("WKBooleanCreate", as: (@convention(c) (Bool) -> Ref?).self)
    static let createUInt64 = WebKitC.function("WKUInt64Create", as: (@convention(c) (UInt64) -> Ref?).self)
    static let uint64Value = WebKitC.function("WKUInt64GetValue", as: (@convention(c) (Ref?) -> UInt64).self)
    static let createArray = WebKitC.function("WKArrayCreate", as: (@convention(c) (UnsafePointer<Ref?>?, Int) -> Ref?).self)
    static let arraySize = WebKitC.function("WKArrayGetSize", as: (@convention(c) (Ref?) -> Int).self)
    static let arrayItem = WebKitC.function("WKArrayGetItemAtIndex", as: (@convention(c) (Ref?, Int) -> Ref?).self)
}

/// WKNotificationProviderV0, the callbacks WebKit calls: an Int32 version (0) at 0, the client
/// info at 8 (the manager's number in SiteNotifications), then seven function pointers from 16.
/// WebKit copies the struct when it's set; it's freed only once that manager is gone anyway.
/// WebKit calls these on the main thread.
private enum Provider {
    typealias Show = @convention(c) (Ref?, Ref?, UnsafeRawPointer?) -> Void
    typealias OneRef = @convention(c) (Ref?, UnsafeRawPointer?) -> Void
    typealias Permissions = @convention(c) (UnsafeRawPointer?) -> Ref?

    @MainActor private static var made: [Int: UnsafeMutableRawPointer] = [:]
    private static let size = 16 + 8 * 7

    @MainActor static func make(for manager: Int) -> UnsafeRawPointer {
        let provider = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        provider.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        provider.storeBytes(of: Int32(0), toByteOffset: 0, as: Int32.self)
        provider.storeBytes(of: UnsafeRawPointer(bitPattern: manager), toByteOffset: 8, as: UnsafeRawPointer?.self)
        provider.storeBytes(of: show, toByteOffset: 16, as: Show.self)
        provider.storeBytes(of: cancel, toByteOffset: 24, as: OneRef.self)
        provider.storeBytes(of: destroyed, toByteOffset: 32, as: OneRef.self)
        provider.storeBytes(of: managerAdded, toByteOffset: 40, as: OneRef.self)
        provider.storeBytes(of: managerRemoved, toByteOffset: 48, as: OneRef.self)
        provider.storeBytes(of: permissions, toByteOffset: 56, as: Permissions.self)
        provider.storeBytes(of: clear, toByteOffset: 64, as: OneRef.self)
        made[manager] = provider
        return UnsafeRawPointer(provider)
    }

    private static func number(_ info: UnsafeRawPointer?) -> Int { Int(bitPattern: info) }

    static let show: Show = { page, notification, info in
        MainActor.assumeIsolated { SiteNotifications.shared?.show(notification, page: page, from: number(info)) }
    }
    static let cancel: OneRef = { notification, info in
        MainActor.assumeIsolated { SiteNotifications.shared?.cancel(notification, from: number(info)) }
    }
    static let destroyed: OneRef = { notification, info in
        MainActor.assumeIsolated { SiteNotifications.shared?.destroyed(notification, from: number(info)) }
    }
    static let managerAdded: OneRef = { _, _ in }
    /// The manager's process pool is gone (its tab closed or slept).
    static let managerRemoved: OneRef = { _, info in
        MainActor.assumeIsolated {
            SiteNotifications.shared?.disconnect(number(info))
            made.removeValue(forKey: number(info))?.deallocate()
        }
    }
    /// +1: WebKit takes it over.
    static let permissions: Permissions = { _ in
        let dictionary = MainActor.assumeIsolated { Int(bitPattern: SiteNotifications.shared?.permissions()) }
        return OpaquePointer(bitPattern: dictionary)
    }
    static let clear: OneRef = { ids, info in
        MainActor.assumeIsolated { SiteNotifications.shared?.clear(ids, from: number(info)) }
    }
}
