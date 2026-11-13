import SwiftUI
import WebKit
import Observation

/// A Profile is a separate set of cookies, logins and site data. Several Spaces can share one.
@MainActor @Observable
final class Profile: Identifiable {
    let id: UUID
    var name: String
    @ObservationIgnored let dataStore: WKWebsiteDataStore

    init(record: ProfileRecord) {
        id = record.id
        name = record.name
        // The identifier keeps this profile's logins across launches. Test runs (SAIL_STATE_DIR) get
        // throwaway site data, so they never use or change your real cookies and logins.
        let env = ProcessInfo.processInfo.environment
        if let testStore = env["SAIL_TEST_STORE_ID"].flatMap(UUID.init(uuidString:)) {
            dataStore = WKWebsiteDataStore(forIdentifier: testStore)  // a throwaway on-disk store
        } else {
            dataStore = env["SAIL_STATE_DIR"] != nil ? .nonPersistent() : WKWebsiteDataStore(forIdentifier: record.id)
        }
    }

    var record: ProfileRecord { ProfileRecord(id: id, name: name) }

    /// Settings → Prevent cross-site tracking. WebKit has it on by default and no public switch.
    func setPreventsCrossSiteTracking(_ prevent: Bool) {
        WebKitInternals.set(dataStore, "_setResourceLoadStatisticsEnabled:", prevent)
        // Third-party cookies are blocked separately, even with the above off: embeds such as
        // Google Assignments in Schoology got no Google cookies (401, blank frame). Off with it,
        // like Chrome and Arc; known trackers are still blocked by the content blocker.
        typealias Blocking = @convention(c) (AnyObject, Selector, Bool, Bool, @escaping @convention(block) () -> Void) -> Void
        let selector = Selector(("_setThirdPartyCookieBlockingMode:onlyOnSitesWithoutUserInteraction:completionHandler:"))
        if let method = class_getInstanceMethod(type(of: dataStore), selector) {
            unsafeBitCast(method_getImplementation(method), to: Blocking.self)(dataStore, selector, prevent, false, {})
        }
        dataStore.httpCookieStore.setCookiePolicy(.allow)
        // And a third layer: the store's accept policy is "only from the main document's domain" by
        // default, so a frame can't *set* a cookie for a site never visited at the top level; its
        // Set-Cookie is dropped. Sign-ins that start inside an embed keep their state that way:
        // FRCDesignApp in Onshape stores its OAuth state in a cookie as the frame leaves for
        // Onshape's sign-in, finds none on return and shows "Failed to Authenticate in Safari".
        setCookieAcceptPolicy(prevent ? .onlyFromMainDocumentDomain : .always)
    }

    /// WebKit's private cookie accept policy for this store (no public setter). Waits until the
    /// network process has it.
    func setCookieAcceptPolicyAndWait(_ policy: HTTPCookie.AcceptPolicy) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            setCookieAcceptPolicy(policy) { done.resume() }
        }
    }

    func setCookieAcceptPolicy(_ policy: HTTPCookie.AcceptPolicy, then: @escaping () -> Void = {}) {
        typealias Accept = @convention(c) (AnyObject, Selector, UInt, @escaping @convention(block) () -> Void) -> Void
        let selector = Selector(("_setCookieAcceptPolicy:completionHandler:"))
        let cookieStore = dataStore.httpCookieStore
        guard let method = class_getInstanceMethod(type(of: cookieStore), selector) else { return then() }
        unsafeBitCast(method_getImplementation(method), to: Accept.self)(cookieStore, selector, policy.rawValue, then)
    }

    var preventsCrossSiteTracking: Bool? {
        WebKitInternals.get(dataStore, "_resourceLoadStatisticsEnabled")
    }
}

/// An item in the Pinned section: a tab, or a folder of more items.
enum PinnedNode: Identifiable {
    case tab(Tab)
    case folder(Folder)

    var id: UUID {
        switch self {
        case .tab(let tab): tab.id
        case .folder(let folder): folder.id
        }
    }
}

@MainActor @Observable
final class Folder: Identifiable {
    let id: UUID
    var name: String
    var isExpanded: Bool
    var items: [PinnedNode]

    init(id: UUID = UUID(), name: String, isExpanded: Bool = true, items: [PinnedNode] = []) {
        self.id = id
        self.name = name
        self.isExpanded = isExpanded
        self.items = items
    }
}

/// Tabs shown side by side (2–4 panes). The tabs stay in their sidebar sections; the group only
/// records which ones are shown together.
@MainActor @Observable
final class SplitGroup: Identifiable {
    let id: UUID
    var tabIDs: [UUID] { didSet { if tabIDs.count != oldValue.count { columnFractions = [] } } }
    var layout: SplitLayout
    /// Pane widths as fractions of the row (empty = equal). Reset when panes are added or removed.
    var columnFractions: [Double] = []
    /// Grid layout: share of the height for the top row, and of the width for the left column.
    var rowFraction = 0.5
    var gridColumnFraction = 0.5
    /// Fractions when the current divider drag began.
    @ObservationIgnored var dragStart: [Double] = []

    init(id: UUID = UUID(), tabIDs: [UUID], layout: SplitLayout = .columns) {
        self.id = id
        self.tabIDs = tabIDs
        self.layout = layout
    }
}

/// A Space: its own pinned tabs and Today tabs, a color, and the Profile it browses as.
@MainActor @Observable
final class Space: Identifiable {
    let id: UUID
    var name: String
    var icon: String
    var colorHex: String
    var profile: Profile
    var archiveAfter: ArchiveInterval
    /// Keep a Start Focus card at the bottom of the sidebar while no focus is running.
    var showsFocusStart: Bool
    var pinned: [PinnedNode] = []
    var today: [Tab] = []
    var selectedTabID: Tab.ID? {
        // Opening a tab outside the Classes drawer packs it up again (Browser+Classes.swift).
        didSet { if selectedTabID != oldValue { packUpClassDrawer() } }
    }
    var splits: [SplitGroup] = []
    /// Classes (Browser+Classes.swift): their sites show below Pinned while the class meets.
    var classes: [SchoolClass] = []
    var classSchedule = ClassSchedule()
    /// The class the sidebar shows (set by `Browser.refreshClasses`), and one picked by hand.
    var shownClassID: UUID?
    var classOverride: ClassOverride?
    /// The Classes drawer below the class section, and which class folders in it are open. Not
    /// saved: it starts packed up.
    var classDrawerOpen = false
    var openClassFolders: Set<UUID> = []

    init(id: UUID, name: String, icon: String, colorHex: String, profile: Profile, archiveAfter: ArchiveInterval,
         showsFocusStart: Bool? = nil) {
        self.id = id
        self.name = name
        self.icon = SpaceSymbol.from(icon)
        self.colorHex = colorHex
        self.profile = profile
        self.archiveAfter = archiveAfter
        // Unset (new, or saved before the option): on for a Space called School.
        self.showsFocusStart = showsFocusStart ?? name.localizedCaseInsensitiveContains("school")
    }

    var color: Color { Color(hex: colorHex) }

    /// Every pinned tab, including those inside folders, in sidebar order.
    var pinnedTabs: [Tab] { Self.flatten(pinned) }
    var allTabs: [Tab] { pinnedTabs + classTabs + today }
    /// Tabs the sidebar actually shows, in order (not those inside collapsed folders).
    var shownTabs: [Tab] {
        func shown(_ nodes: [PinnedNode]) -> [Tab] {
            nodes.flatMap { node -> [Tab] in
                switch node {
                case .tab(let tab): [tab]
                case .folder(let folder): folder.isExpanded ? shown(folder.items) : []
                }
            }
        }
        return shown(pinned) + classRows + today
    }
    var selectedTab: Tab? {
        guard let id = selectedTabID else { return nil }
        if let own = allTabs.first(where: { $0.id == id }) { return own }
        // A pane of one of this Space's splits that lives in another Space.
        return splits.contains { $0.tabIDs.contains(id) } ? findTab(id) : nil
    }
    /// Finds a tab in any Space (set by Browser). A split can show tabs from other Spaces: they
    /// stay in their own Space, with that Space's profile (cookies, logins), and are only drawn here.
    @ObservationIgnored var findTab: (UUID) -> Tab? = { _ in nil }

    private static func flatten(_ nodes: [PinnedNode]) -> [Tab] {
        nodes.flatMap { node -> [Tab] in
            switch node {
            case .tab(let tab): [tab]
            case .folder(let folder): flatten(folder.items)
            }
        }
    }

    /// Removes a tab from wherever it is (Today, Pinned, or a folder). Returns whether it was found.
    /// Moving a tab (`keepSplit`) leaves it in its split view; closing or archiving takes it out.
    @discardableResult
    func remove(_ tab: Tab, keepSplit: Bool = false) -> Bool {
        if !keepSplit { removeFromSplit(tab) }
        if let index = today.firstIndex(where: { $0 === tab }) {
            today.remove(at: index)
            return true
        }
        if let owner = schoolClass(of: tab) {
            owner.tabs.removeAll { $0 === tab }
            return true
        }
        return Self.remove(tab, from: &pinned)
    }

    func split(containing tab: Tab) -> SplitGroup? {
        splits.first { $0.tabIDs.contains(tab.id) }
    }

    /// Takes a tab out of its split; a split left with one pane goes away.
    func removeFromSplit(_ tab: Tab) {
        guard let split = split(containing: tab) else { return }
        split.tabIDs.removeAll { $0 == tab.id }
        if split.tabIDs.count < 2 { splits.removeAll { $0 === split } }
    }

    /// The split's tabs in pane order (skipping any that no longer exist).
    func tabs(in split: SplitGroup) -> [Tab] {
        let all = allTabs
        return split.tabIDs.compactMap { id in all.first { $0.id == id } ?? findTab(id) }
    }

    private static func remove(_ tab: Tab, from nodes: inout [PinnedNode]) -> Bool {
        for index in nodes.indices {
            switch nodes[index] {
            case .tab(let candidate) where candidate === tab:
                nodes.remove(at: index)
                return true
            case .folder(let folder):
                if remove(tab, from: &folder.items) { return true }
            default:
                continue
            }
        }
        return false
    }

    /// "Version/<installed Safari> Safari/605.1.15", matching this Mac's WebKit. A fixed, outdated
    /// version makes sites take workarounds for old Safari: Google Docs drew its text at half
    /// resolution (blurry on every screen) when Sail said "Version/18.0".
    static let safariUserAgentSuffix: String = {
        let plist = URL(fileURLWithPath: "/Applications/Safari.app/Contents/Info.plist")
        let version = (NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String)
            .flatMap { $0.allSatisfy { $0.isNumber || $0 == "." } ? $0 : nil } ?? "26.0"
        return "Version/\(version) Safari/605.1.15"
    }()

    func makeConfiguration(extensions: WKWebExtensionController) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = profile.dataStore
        // Attaching the controller is what lets extensions see and act on this tab.
        config.webExtensionController = extensions
        // Without this, some sites treat WKWebView as an unknown browser and serve a degraded page.
        config.applicationNameForUserAgent = Self.safariUserAgentSuffix
        // Off by default in WKWebView: without it, video fullscreen buttons (e.g. YouTube) do nothing.
        config.preferences.isElementFullscreenEnabled = true
        // Also off by default in WKWebView (Safari turns it on): picture-in-picture for videos.
        WebKitInternals.set(config.preferences, "_setAllowsPictureInPictureMediaPlayback:", true)
        // Screen sharing (getDisplayMedia: Meet's Present, Zoom on the web). Already WebKit's
        // default; set so it stays on. Sail asks per site first (TabDelegate, Screen sharing).
        WebKitInternals.set(config.preferences, "_setScreenCaptureEnabled:", true)
        // Pages' positions (navigator.geolocation) come from Sail (Location.swift).
        Location.shared.provide(for: config)
        PiPGuard.install()  // WebKit's picture-in-picture exit can't crash Sail (PLAN.md 56)
        // Live Text on paused videos stays on: turning WebKit's TextRecognitionInVideosEnabled
        // off made it end the page's process as soon as a video paused (the page still sends
        // the analysis message). The black full screen it caused is repaired in PageHolder.
        if profile.preventsCrossSiteTracking == false {
            config.userContentController.addUserScript(Self.storageAccessScript)
        }
        // Website notifications: this configuration's own process pool gets Sail's provider.
        SiteNotifications.shared?.attach(to: config)
        config.userContentController.addUserScript(SiteNotifications.permissionsQueryScript)
        return config
    }
}

extension Space {
    /// With third-party cookies allowed, embedded frames already get their cookies, but WebKit
    /// still answers the Storage Access API with "no" and "denied". Embeds that check it first
    /// (Google Assignments in Schoology) then give up and stay blank. Answer the way Chrome and
    /// Arc do when cookies are allowed: access is there, nothing to ask for.
    static let storageAccessScript = WKUserScript(source: """
    (() => {
      if (window === window.top) return;
      const yes = () => Promise.resolve(true);
      Object.defineProperty(Document.prototype, 'hasStorageAccess', { value: yes, configurable: true, writable: true });
      Object.defineProperty(Document.prototype, 'requestStorageAccess', { value: () => Promise.resolve(), configurable: true, writable: true });
      const query = navigator.permissions && navigator.permissions.query;
      if (query) {
        navigator.permissions.query = function (descriptor) {
          if (descriptor && descriptor.name === 'storage-access')
            return Promise.resolve({ name: 'storage-access', state: 'granted', onchange: null,
                                     addEventListener() {}, removeEventListener() {} });
          return query.apply(this, arguments);
        };
      }
    })();
    """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
}

extension Color {
    /// "#RRGGBB" → Color. Invalid input gives gray.
    init(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
            self = .gray
            return
        }
        self.init(red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}

/// Space icons are SF Symbols (simple line icons, drawn in the Space's color). Spaces saved with an
/// emoji (older Sail, or imported from Arc) get the closest symbol once.
enum SpaceSymbol {
    static let choices = [
        "house", "briefcase", "graduationcap", "book", "books.vertical", "pencil", "doc.text", "folder",
        "hammer", "wrench.and.screwdriver", "cpu", "chevron.left.forwardslash.chevron.right", "terminal",
        "gamecontroller", "music.note", "film", "camera", "paintbrush", "heart", "star", "sparkle",
        "leaf", "globe", "airplane", "car", "bicycle", "cart", "creditcard", "dollarsign.circle",
        "chart.bar", "person", "person.2", "bubble.left", "envelope", "calendar", "flag", "bolt",
        "flame", "moon", "sun.max", "cloud", "atom", "flask", "testtube.2", "figure.run", "fork.knife",
        "cup.and.saucer", "tent", "mountain.2", "sailboat", "circle",
    ]

    private static let fromEmoji: [String: String] = [
        "🏠": "house", "🏡": "house", "💼": "briefcase", "🎓": "graduationcap", "📚": "books.vertical",
        "📖": "book", "✏️": "pencil", "📝": "doc.text", "📁": "folder", "🛠": "hammer", "🛠️": "hammer",
        "🔧": "wrench.and.screwdriver", "💻": "chevron.left.forwardslash.chevron.right", "🖥": "cpu",
        "🎮": "gamecontroller", "🎵": "music.note", "🎶": "music.note", "🎬": "film", "📷": "camera",
        "🎨": "paintbrush", "❤️": "heart", "⭐": "star", "⭐️": "star", "✦": "sparkle", "✨": "sparkle",
        "🌿": "leaf", "🌱": "leaf", "🌐": "globe", "🌍": "globe", "✈️": "airplane", "🚗": "car",
        "🚲": "bicycle", "🛒": "cart", "💳": "creditcard", "💰": "dollarsign.circle", "📈": "chart.bar",
        "📊": "chart.bar", "👤": "person", "👥": "person.2", "💬": "bubble.left", "✉️": "envelope",
        "📅": "calendar", "🚩": "flag", "⚡": "bolt", "⚡️": "bolt", "🔥": "flame", "🌙": "moon",
        "☀️": "sun.max", "☁️": "cloud", "⚛️": "atom", "🧪": "flask", "🏃": "figure.run", "🍴": "fork.knife",
        "☕": "cup.and.saucer", "⛺": "tent", "⛰️": "mountain.2", "⛵": "sailboat", "🤖": "cpu", "🏫": "graduationcap",
    ]

    /// A symbol name as is; an emoji (or anything else) mapped to the closest symbol.
    static func from(_ icon: String) -> String {
        if NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil { return icon }
        return fromEmoji[icon] ?? "circle"
    }
}
