import SwiftUI
import PDFKit
import WebKit
import Observation

enum CommandBarMode {
    case newTab
    case editCurrent
    /// Choosing a page for a new split-view pane (⇧⌘D).
    case split
}

@MainActor @Observable
final class Browser {
    var profiles: [Profile] = []
    var spaces: [Space] = [] {
        didSet { for space in spaces { space.findTab = { [unowned self] id in allTabs.first { $0.id == id } } } }
    }
    var currentSpaceID: Space.ID
    var settings: Settings
    /// Your changed menu shortcuts (see Shortcuts.swift). Kept apart from `settings` because the
    /// menus read it: the sidebar drag writes `settings` every frame and would rebuild every menu.
    /// Saved through `settings.shortcutOverrides` in `snapshot()`.
    var shortcutOverrides: [String: ShortcutOverride] = [:]
    /// Settings › Shortcuts and Settings › Search page state (this toolchain has no `@State`).
    let shortcutRecorder = ShortcutRecorder()
    let keywordEditing = KeywordEditing()
    var sidebarVisible = true {
        // Rows vanish without telling SwiftUI the mouse left them; don't keep a stale hover.
    }
    var commandBar: CommandBarMode? = nil {
        didSet {
            guard commandBar != oldValue else { return }
            if commandBar == nil {
                splitBase = nil
                focusPage()
            }
            commandModel.reset(text: commandBar == .editCurrent ? (selectedTab?.url?.absoluteString ?? "") : "")
        }
    }
    /// The sidebar row under the pointer. Not observed: rows read `Tab.isHovered` (and the New Tab
    /// row `isNewTabRowHovered`), so a hover redraws only the old and the new row (PLAN.md §71).
    @ObservationIgnored var hoveredTabID: Tab.ID? {
        didSet {
            guard oldValue != hoveredTabID else { return }
            hoveredTab?.isHovered = false
            hoveredTab = hoveredTabID.flatMap { id in space.allTabs.first { $0.id == id } }
            hoveredTab?.isHovered = true
            let newTabRow = hoveredTabID == todayStartID
            if isNewTabRowHovered != newTabRow { isNewTabRowHovered = newTabRow }
        }
    }
    @ObservationIgnored private weak var hoveredTab: Tab?
    var isNewTabRowHovered = false
    /// Tab or folder whose title is being edited inline in the sidebar.
    var renamingID: UUID? = nil {
        didSet { if renamingID == nil && oldValue != nil { focusPage() } }
    }
    /// Space whose editor sheet is open.
    var editingSpaceID: Space.ID?

    /// Archived tabs, newest last (see Browser+Archive.swift), and the Archive window's search text.
    var archive: [ArchiveEntry] = []
    var archiveQuery = ""
    /// Names found for pages opened from links, by address (nil: nothing better than the page's
    /// title), so a page is named once per session (TabNaming.swift).
    @ObservationIgnored var tabNameCache: [String: (title: String, source: TabNaming.Source)?] = [:]
    @ObservationIgnored var archiveTimer: Timer?

    /// Last closed Today tabs, newest last, for ⇧⌘T. Kept in memory only.
    @ObservationIgnored var recentlyClosed: [(record: TabRecord, spaceID: Space.ID)] = []

    @ObservationIgnored let store = Store()
    let favicons: FaviconStore
    @ObservationIgnored let blocker: ContentBlocker
    /// Bumped when blocking settings change, so the shield button redraws.
    var blockerRevision = 0
    /// Text in the inline rename field, and the row a dragged tab is hovering over.
    var renameText = ""
    var dropTargetID: UUID?
    var hoveredPaneID: UUID?
    /// Split pane widths, for showing a pane's buttons only in its top-right corner.
    @ObservationIgnored var paneWidths: [UUID: CGFloat] = [:]
    /// The tab being dragged, if any (drop zones for split view show only during a drag).
    var draggingTabID: UUID?
    /// The sidebar tab showing Side by Side / Stacked targets for the dragged tab. Stays set
    /// while the mouse is over those targets (moving onto them un-targets the row itself).
    var splitOfferTabID: UUID?
    /// Self-test only: catches print requests instead of showing the print sheet.
    @ObservationIgnored var printRequestHook: ((Tab) -> Void)?
    /// Self-test only: catches a page's PDF print (Slides) instead of showing the print sheet.
    @ObservationIgnored var printPDFHook: ((Tab, PDFDocument) -> Void)?
    /// When Esc was last pressed in a full-screen window (two in a row leave full screen).
    @ObservationIgnored var lastEscapeTime: TimeInterval = 0
    /// The icon in the toast pill ("Link copied" ✓, "Auto-filled" 🔑).
    var toastSymbol = "checkmark.circle.fill"
    /// Bumped after asking to become the default browser, so Settings re-checks.
    var defaultBrowserRevision = 0
    /// A verification code found in Messages or Mail, offered above the page.
    var codeOffer: CodeOffer? {
        didSet {
            // A code is only worth showing briefly: gone after a minute (or when it's 10 minutes old).
            codeExpiry?.cancel()
            guard let offer = codeOffer else { return }
            let age = offer.found.map { Date.now.timeIntervalSince($0.date) } ?? 0
            let shown = max(5, min(60, 600 - age))
            codeExpiry = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(shown))
                guard !Task.isCancelled, self?.codeOffer == offer else { return }
                self?.expireCode()
            }
        }
    }
    @ObservationIgnored var codeExpiry: Task<Void, Never>?
    @ObservationIgnored var codeWatch: Task<Void, Never>?
    /// The tab the running code watch is for.
    @ObservationIgnored var codeWatchTab: UUID?
    /// Listens for Messages/Mail database changes while a code watch runs (CodeFileWatch.swift).
    @ObservationIgnored var codeFileWatch: CodeFileWatch?
    /// Codes from Gmail through Google's API, when connected in Settings › Passwords (GmailCodes.swift).
    let gmail = GmailCodes()
    /// Codes already filled, copied or dismissed (not offered again this session).
    @ObservationIgnored var usedCodes: Set<String> = []
    /// Tabs whose video Sail floated in picture-in-picture (put back when you return).
    @ObservationIgnored var autoPictureInPictureTabs: Set<UUID> = []
    /// A tab or Space switch waiting for a video to leave full screen (afterLeavingVideoFullScreen).
    @ObservationIgnored var switchAfterFullScreen: UUID?
    @ObservationIgnored var switchAfterFullScreenOverride = false
    /// Tabs closing once their video has left full screen (close).
    @ObservationIgnored var closingAfterFullScreen: Set<UUID> = []
    /// Saved passwords (macOS Keychain). The self-test points it at a throwaway keychain file.
    @ObservationIgnored let passwords = PasswordStore(
        testKeychainPath: ProcessInfo.processInfo.environment["SAIL_TEST_KEYCHAIN"])
    /// A sign-in waiting for "Save password?" in the bar above the page.
    var pendingSave: Passwords.PendingSave?
    var passwordsRevision = 0
    @ObservationIgnored var loginsCache: [String: [PasswordStore.Login]] = [:]
    @ObservationIgnored var passwordsUnlockedAt: Date?
    /// Saved payment cards, in their own vault sealed with the password vault's key (CardStore).
    @ObservationIgnored let cards: CardStore
    /// A card from a payment form waiting for "Save card?" in the bar above the page.
    var pendingCardSave: Cards.PendingSave?
    var cardsRevision = 0
    /// Self-test only: answers the card authentication instead of Touch ID (throwaway stores only).
    @ObservationIgnored var cardAuthOverride: (() -> Bool)?
    var passwordsQuery = ""
    /// A short confirmation shown at the bottom of the window ("Link copied").
    var toast: String?
    /// History window: search text, and a counter bumped when entries are removed.
    var historyQuery = ""
    var historyRevision = 0
    @ObservationIgnored var toastTask: Task<Void, Never>?
    @ObservationIgnored var sidebarDragStart: Double?
    /// Camera/microphone answers per "site kind", for this run of Sail only.
    @ObservationIgnored var mediaPermissions: [String: WKPermissionDecision] = [:]
    /// Screen-sharing answers per "site screen" (which picker, or Don't Allow), for this run only.
    @ObservationIgnored var screenSharePermissions: [String: TabDelegate.ScreenShareAnswer] = [:]
    /// Import from Arc: the parsed plan (preview), or an error, or the result.
    var arcImportPlan: ArcImport?
    var arcImportError: String?
    var arcImportResult: String?
    @ObservationIgnored var spaceSwitchForward = true
    @ObservationIgnored var dragWatchTabID: UUID?
    @ObservationIgnored var tabDragMonitor: Any?
    @ObservationIgnored var shortcutMonitor: Any?
    let downloads: Downloads
    /// self-test's own files instead.
    /// The Attach Doc picker's search (Spotlight on the Drive folders; the self-test's own files).
    /// The self-test drives the sheet's model without putting the window's sheet up.
    /// Find in page (⌘F).
    var isFinding = false
    var findText = ""
    var findFoundMatch = true
    /// Bumped by ⌘F so an already-open find bar takes focus again.
    var findFocusRequest = 0
    /// Go to Page (⌥⌘G) in a PDF: the typed page and the PDF's page count once it's known.
    var isGoingToPage = false
    var pageText = ""
    var pdfPageCount: Int?
    var pageFocusRequest = 0
    /// The typed number isn't a page of this PDF.
    var pageInvalid = false
    @ObservationIgnored var histories: [UUID: History] = [:]
    @ObservationIgnored var historyCache: (query: String, profile: UUID, results: [History.Entry])?
    /// Sidebar shown temporarily because the mouse touched the left edge while it's hidden.
    var sidebarPeek = false
    @ObservationIgnored var peekHovering = false
    let commandModel = CommandBarModel()
    @ObservationIgnored var sidebarFrame: CGRect = .zero
    @ObservationIgnored var swipeMonitor: Any?
    @ObservationIgnored var paneFocusMonitor: Any?
    /// The tab a new split pane goes next to (set by ⇧⌘D).
    @ObservationIgnored var splitBase: Tab?
    /// ⇧⌘D: the tab waiting for a split partner. Lasts after the command bar closes, so you can
    /// switch Space and click a tab in the sidebar instead of typing its name.
    var splitPick: Tab?
    @ObservationIgnored let extensions: ExtensionManager
    @ObservationIgnored private(set) var hibernator: Hibernator!
    /// A window to open ("screen-time"), for code without a view's `openWindow`. BrowserView opens it.
    var windowToOpen: String?
    /// The Screen Time window: the day shown ("2026-10-28"; nil = today), and every site or the top 8.
    var screenTimeDay: String?
    var screenTimeAllSites = false
    /// Bumped when Screen Time is cleared or replaced, so an open window redraws at once.
    var screenTimeRevision = 0
    /// Window › Memory's processes and actions (UI/MemoryView.swift).
    @ObservationIgnored let memory = MemoryMonitor()
    /// Active time per day, site and Space (Window › Screen Time).
    @ObservationIgnored private(set) var screenTime: ScreenTimeTracker!

    // Focus (see Browser+Focus.swift).
    /// The focus running now, if any. Saved in focus.json the moment it changes.
    var focus: FocusSession?
    /// Where the running focus is (a focus block, a break…). Written only when that changes, not
    /// every second: views count down from `focusNow`.
    var focusPhase: FocusPhase?
    /// The "Start Focus" sheet, while it's open.
    var focusSetup: FocusDraft? {
        didSet { if focusSetup == nil, oldValue != nil { focusPage() } }  // closed: the page gets the keys back
    }
    /// The challenge standing between you and an unplanned break or ending early, while it's open.
    var focusChallenge: FocusChallengeKind? {
        didSet { if focusChallenge != oldValue { focusChallengeChanged() } }
    }
    /// The run through that challenge (its progress), a fresh one each time it opens. Kept here
    /// because this toolchain has no `@State`.
    var focusGauntlet: FocusGauntlet?
    @ObservationIgnored var focusChallengeKeys: FocusChallengeKeys?
    /// A finished focus, shown as a card in the sidebar until dismissed.
    var focusSummary: FocusLog.Entry?
    /// Finished focuses (focus-log.json), for "Today: 1 h 40 m focused".
    var focusLog: [FocusLog.Entry] = []
    @ObservationIgnored var focusTimer: Timer?
    /// Ticks since focus.json was last checked against the running focus.
    @ObservationIgnored var focusFileCheck = 0
    /// The focus clock, set by focusTick once a second while a focus runs. The sidebar card and
    /// the floating pill redraw from this one value instead of timers of their own (PLAN.md §71).
    var focusNow: Date = .now
    /// "Now" for focus. Tests move it; `SAIL_FOCUS_NOW_OFFSET=<seconds>` shifts it for a whole run.
    @ObservationIgnored var focusClock: () -> Date = { Date.now }
    @ObservationIgnored var focusPanel: FocusPanel?
    /// Other apps during focus: the gate, the bank and the watcher (Browser+AppGate.swift, §70).
    let appGate = AppGateController()
    /// The focus card's ••• menu is open (the peeked sidebar stays out meanwhile).
    @ObservationIgnored var focusMenuOpen = false
    @ObservationIgnored var focusSoundsEnabled = true
    /// Settings › Focus "add a site" field (this toolchain has no `@State`).
    let focusSiteField = FocusSiteField()
    /// Classes: what each Space shows now, the timer to the next change, the editor (Browser+Classes.swift).
    let classCenter = ClassCenter()
    /// Peek (PLAN.md 60): a shift-clicked link opens in this temporary tab, floating over the page.
    /// It's in no Space, never saved and never in the sidebar; Open as Tab moves this very tab
    /// (its web view and history) into Today.
    var linkPeek: Tab?
    @ObservationIgnored weak var linkPeekSource: Tab?
    /// The shift-hover preview card (PLAN.md 60; Browser/LinkPreviews.swift).
    var hoverPreview: HoverPreview?
    @ObservationIgnored let previewer = LinkPreviewer()

    init() {
        let env = ProcessInfo.processInfo.environment
        let isBenchmark = env["SAIL_BENCH_URLS"] != nil
        cards = CardStore(passwords: passwords)
        let saved = isBenchmark ? nil : store.load()
        var state = saved ?? Self.defaultState()
        // A state file that couldn't be read is an existing user's: no first-run setup (PLAN.md §68).
        if saved == nil, store.unreadableBackup != nil { state.settings.onboardingDone = true }

        settings = state.settings
        ThemeStore.shared.palette = state.settings.palette  // your colours (PLAN.md §66)
        shortcutOverrides = state.settings.shortcutOverrides
        // A test store downloads into its own folder, never ~/Downloads (where the download sorter is).
        let testDownloads = store.directory.appendingPathComponent("Downloads", isDirectory: true)
        if store.isTestStore { try? FileManager.default.createDirectory(at: testDownloads, withIntermediateDirectories: true) }
        downloads = Downloads(file: isBenchmark ? nil : store.directory.appendingPathComponent("downloads.json"),
                              folder: store.isTestStore ? testDownloads : nil,
                              clipboardFolder: store.isTestStore ? store.directory.appendingPathComponent("Clipboard", isDirectory: true) : nil)
        favicons = FaviconStore(directory: store.directory.appendingPathComponent("Favicons", isDirectory: true))
        blocker = ContentBlocker(directory: store.directory.appendingPathComponent("Blocker", isDirectory: true))
        blocker.isEnabled = env["SAIL_NO_BLOCKER"] == nil && state.settings.blockerEnabled
        currentSpaceID = state.currentSpaceID
        extensions = ExtensionManager(folder: store.directory.appendingPathComponent("Extensions", isDirectory: true))
        extensions.attach(to: self)
        SiteNotifications.install(for: self)  // website notifications, before any web view exists
        restore(state)
        pruneTabHistories()
        // Before restoring the focus: one that ended while Sail was closed gets its summary.
        screenTime = ScreenTimeTracker(browser: self, log: isBenchmark ? ScreenTimeLog() : store.loadScreenTime())
        if isBenchmark { screenTime.savesToDisk = false }
        // Before any tab wakes, so a restored tab on a resting site never loads.
        if !isBenchmark { restoreFocus(env) }
        startClasses()
        hibernator = Hibernator(browser: self)
        archive = isBenchmark ? [] : store.loadArchive()
        startArchiving()
        removeOrphanedDataStores()
        commandModel.engine = { [unowned self] in settings.searchEngine }
        commandModel.keywords = { [unowned self] in settings.keywords }
        downloads.onCopied = { [unowned self] name, ok in  // download to clipboard (PLAN.md 64)
            showToast(ok ? "Copied \(name)" : "Couldn't copy \(name)", symbol: ok ? "doc.on.clipboard" : "exclamationmark.triangle.fill")
        }
        DispatchQueue.main.async { [weak self] in
            self?.applyAppearance()  // NSApp exists by then
            self?.screenTime.start()
            // One browser window: no "Show Tab Bar" / "+" making a second window that would fight
            // the first over the same pages.
            NSWindow.allowsAutomaticWindowTabbing = false
            if let backup = self?.store.unreadableBackup { Self.reportUnreadableState(backup) }
        }
        blocker.onChange = { [unowned self] in
            FullscreenDiagnostics.shared.noteNearFullscreen("[sail] content blocker rules changed; re-applying to every tab")
            blockerRevision += 1
            for tab in allTabs {
                if let webView = tab.webView {
                    blocker.apply(to: webView.configuration.userContentController, for: tab.url)
                }
            }
        }
        blocker.start()

        watchAppSwitches()
        if !isBenchmark { FullscreenDiagnostics.shared.start(browser: self) }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }

        // Only what you were looking at loads at launch; everything else stays asleep. It waits
        // (up to a second, usually ~0.1 s) for the ad blocker's rules so it doesn't load unblocked.
        Task {
            await blocker.waitUntilReady()
            visibleTabs.forEach { $0.wake() }
            if env["SAIL_NO_EXTENSIONS"] == nil {
                await extensions.loadInstalled()
            }
            if let start = env["SAIL_START_URL"].flatMap(URL.init(string:)) {
                open(start)
            }
            runDevHooks(env)
        }
        // Focus always takes the School Space's colours (FocusStyle.swift, PLAN.md §66).
        FocusStyle.schoolColor = { [weak self] in self?.focusPaletteSpace?.color }
        FocusStyle.tintAmount = { [weak self] in self?.settings.spaceTint.amount ?? 1 }
        // The "Sail Redesign" side-by-side copy (PLAN.md §66, scripts/bundle-redesign.sh) never reads
        // the real Keychain's Gmail sign-in or the Messages and Mail databases.
        if Bundle.main.bundleIdentifier == "com.example.sail.redesign" {
            gmail.store = .memory()
            OneTimeCodes.home = store.directory.path
        }
    }

    var space: Space { spaces.first { $0.id == currentSpaceID } ?? spaces[0] }
    var selectedTab: Tab? { space.selectedTab }
    var allTabs: [Tab] { spaces.flatMap(\.allTabs) }
    /// Tabs on screen right now: the selected tab, or every pane of its split. These never sleep.
    /// False while one of Sail's own text fields is in use, so a page doesn't steal its focus.
    var pageMayTakeFocus: Bool {
        commandBar == nil && renamingID == nil && !isFinding && !isGoingToPage && focusSetup == nil && focusChallenge == nil
    }

    var visibleTabs: [Tab] {
        guard let tab = selectedTab else { return [] }
        guard let split = space.split(containing: tab) else { return [tab] }
        return space.tabs(in: split)
    }

    // MARK: Tabs

    @discardableResult
    func open(_ url: URL) -> Tab {
        let space = self.space
        let tab = makeTab(url: url, in: space)
        space.today.append(tab)
        extensions.controller.didOpenTab(tab)
        activate(tab)
        return tab
    }

    /// Every tab switch goes through here: the old tab starts its sleep countdown,
    /// the new one wakes, and extensions hear about it (chrome.tabs.onActivated).
    func activate(_ tab: Tab?) {
        FullscreenDiagnostics.shared.noteNearFullscreen("[sail] activate \(tab.map { FullscreenDiagnostics.host($0) } ?? "no tab") (was \(selectedTab.map { FullscreenDiagnostics.host($0) } ?? "none"))")
        let showing = tab.map { tab in space.split(containing: tab).map { space.tabs(in: $0) } ?? [tab] } ?? []
        if afterLeavingVideoFullScreen(keeping: showing, then: { [weak self, weak tab] in
            guard let self, tab == nil || self.space.allTabs.contains(where: { $0 === tab }) else { return }
            self.activate(tab)
        }) { return }
        let previous = selectedTab
        if tab !== previous {
            if linkPeek != nil { closePeek() }  // the Peek belongs to the page it was opened over
            hoverPreview = nil
        }
        if isFinding && tab !== previous { closeFind() }
        if isGoingToPage && tab !== previous { closeGoToPage() }
        if settings.autoPictureInPicture, let previous, tab !== previous,
           !(tab.map { space.split(containing: $0)?.tabIDs.contains(previous.id) ?? false } ?? false) {
            floatPlayingVideos([previous])
        }
        if let tab, tab.isPlayingVideo { tab.pictureInPicture(false) }
        // Every pane you were looking at was in use until now, not just the focused one
        // (otherwise the other panes of a split fall asleep, or archive, as soon as you leave).
        visibleTabs.forEach { $0.lastActive = .now; $0.lastShown = .now }
        space.selectedTabID = tab?.id
        if let tab {
            tab.wake()
            tab.lastActive = .now
            // Showing a split shows all of its panes.
            for pane in visibleTabs where pane !== tab {
                pane.wake()
                pane.lastActive = .now
            }
            if tab !== previous {
                extensions.controller.didActivateTab(tab, previousActiveTab: previous)
            }
            focusPage()
        }
        screenTime?.update()
        markDirty()
    }

    func select(_ tab: Tab) {
        if let base = splitPick {
            splitPick = nil
            if tab !== base, finishSplitPick(tab, base: base) { return }
        }
        activate(tab)
    }

    func submit(_ input: String) {
        guard let url = resolve(input) else { return }
        // A local file Sail can't show (a .docx, a folder) opens no tab; the toast says why.
        // A missing one is left to WebKit's error page.
        if url.isFileURL, FileManager.default.fileExists(atPath: url.path), !Self.canLoad(file: url) {
            openFiles([url])
            commandBar = nil
            return
        }
        let tab: Tab
        if commandBar == .editCurrent, let current = selectedTab {
            current.load(url)
            tab = current
        } else if commandBar == .split, let base = splitBase {
            tab = open(url)
            addToSplit(tab, alongside: base)
        } else {
            tab = open(url)
        }
        // A typed domain without "https://": retry over http if https can't connect.
        if url.scheme == "https", !input.contains("://") { tab.httpFallbackHost = url.host() }
        commandBar = nil
    }

    /// Closing a Today tab removes it. Closing a pinned tab only puts it to sleep (Arc behavior).
    /// `discard`: the page closed itself (a finished sign-in popup, a link that was only a
    /// download), so it isn't offered by ⇧⌘T. Works for a tab in any Space.
    func close(_ tab: Tab, discard: Bool = false) {
        if tab === linkPeek { closePeek(); return }
        guard let space = spaces.first(where: { $0.allTabs.contains { $0 === tab } }) else { return }
        // A video in full screen (⌘W in it): sound stops now, full screen ends the way Esc ends
        // it, and the tab closes once WebKit has put the page back (2 s at most).
        if let webView = tab.webView, webView.fullscreenState != .notInFullscreen, !closingAfterFullScreen.contains(tab.id) {
            closingAfterFullScreen.insert(tab.id)
            webView.pauseAllMediaPlayback()
            tab.leaveVideoFullScreen()
            Task { @MainActor [weak self, weak tab] in
                for _ in 0..<40 where tab?.webView?.fullscreenState ?? .notInFullscreen != .notInFullscreen {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, let tab else { return }
                self.close(tab, discard: discard)
                self.closingAfterFullScreen.remove(tab.id)
            }
            return
        }
        let isCurrentSpace = space === self.space
        let wasSelected = space.selectedTabID == tab.id
        let splitMates = space.split(containing: tab).map { space.tabs(in: $0).filter { $0 !== tab } } ?? []

        tab.sleep()
        detachFromSplits(tab)
        if hoveredTabID == tab.id { hoveredTabID = nil }
        if !tab.isPinned {
            if !discard {
                recentlyClosed.append((tab.record, space.id))
                if recentlyClosed.count > 20 { recentlyClosed.removeFirst() }
            }
            space.remove(tab)
            extensions.controller.didCloseTab(tab)
        }

        if wasSelected {
            // A closed popup returns you to the page that opened it.
            let opener = tab.opener.flatMap { opener in space.allTabs.first { $0 === opener } }
            let next = splitMates.first ?? opener ?? nextTabAfterClosing(in: space, closing: tab)
            if isCurrentSpace { activate(next) } else { space.selectedTabID = next?.id }
        }
        markDirty()
    }

    /// What to show after closing the tab you were looking at: the tab you were on before it (the
    /// most recently shown one in this Space). Sleeping pinned tabs never open by themselves; with
    /// no other tab, the empty "No tab open" page. Tabs opened in the background and never looked
    /// at don't count as "last on".
    private func nextTabAfterClosing(in space: Space, closing: Tab) -> Tab? {
        let candidates = (space.today + (space.pinnedTabs + space.classRows).filter(\.isAwake)).filter { $0 !== closing }
        if let shown = candidates.filter({ $0.lastShown != nil }).max(by: { $0.lastShown! < $1.lastShown! }) {
            return shown
        }
        return space.today.filter { $0 !== closing }.max { $0.lastActive < $1.lastActive }
    }

    func closeSelected() {
        if let tab = selectedTab { close(tab) }
    }

    func pin(_ tab: Tab) {
        guard !tab.isPinned, space.remove(tab, keepSplit: true) else { return }
        tab.pinnedURL = tab.url
        space.pinned.append(.tab(tab))
        markDirty()
    }

    func unpin(_ tab: Tab) {
        guard tab.isPinned, space.remove(tab, keepSplit: true) else { return }
        tab.pinnedURL = nil
        space.today.insert(tab, at: 0)
        markDirty()
    }

    func selectTab(offset: Int) {
        let tabs = space.orderedTabs
        guard !tabs.isEmpty else { return }
        let current = tabs.firstIndex { $0.id == space.selectedTabID } ?? 0
        activate(tabs[(current + offset + tabs.count) % tabs.count])
    }

    // MARK: Spaces

    func switchSpace(offset: Int) {
        guard let current = spaces.firstIndex(where: { $0.id == currentSpaceID }) else { return }
        switchSpace(to: spaces[(current + offset + spaces.count) % spaces.count])
    }

    func switchSpace(to newSpace: Space) {
        FullscreenDiagnostics.shared.noteNearFullscreen("[sail] switch Space to \(newSpace.name)")
        if afterLeavingVideoFullScreen(keeping: [], then: { [weak self, weak newSpace] in
            guard let self, let newSpace, self.spaces.contains(where: { $0 === newSpace }) else { return }
            self.switchSpace(to: newSpace)
        }) { return }
        let previous = selectedTab
        closePeek()
        hoverPreview = nil
        if isFinding { closeFind() }
        if isGoingToPage { closeGoToPage() }
        if settings.autoPictureInPicture { floatPlayingVideos(visibleTabs) }  // leaving them behind
        visibleTabs.forEach { $0.lastActive = .now; $0.lastShown = .now }
        // Which way the tab list slides: toward the new Space's position in the Space bar.
        let from = spaces.firstIndex { $0.id == currentSpaceID } ?? 0
        let to = spaces.firstIndex { $0 === newSpace } ?? 0
        spaceSwitchForward = to >= from
        currentSpaceID = newSpace.id
        if let tab = selectedTab {
            visibleTabs.forEach { $0.wake(); $0.lastActive = .now }
            visibleTabs.filter(\.isPlayingVideo).forEach { $0.pictureInPicture(false) }
            extensions.controller.didActivateTab(tab, previousActiveTab: previous)
        }
        screenTime?.update()
        markDirty()
    }

    /// Auto picture-in-picture (Settings): playing videos you stop seeing float in a small window,
    /// whether you switch tab, Space or app. Not for a video that's full screen (it stays put).
    func floatPlayingVideos(_ tabs: [Tab], playing: Set<UUID>? = nil) {
        // Not a resting site's video: picture in picture would be a way around the block.
        // `playing`: the tabs that were playing a moment ago (a hidden page can stop reporting it).
        for tab in tabs where (playing?.contains(tab.id) ?? tab.isPlayingVideo) && tab.focusBlockedURL == nil
            && tab.webView?.fullscreenState == .notInFullscreen {
            tab.pictureInPicture(true)
            autoPictureInPictureTabs.insert(tab.id)
        }
    }

    /// A tab or Space switch (from the keyboard or a menu) while a video on screen is full
    /// screen: full screen ends first, and the switch happens once WebKit has put the page back
    /// (or after 2 s). Switching at once left WebKit returning the page to a spot no longer on
    /// screen: the page came back nowhere, and the window could stay behind WebKit's empty
    /// full-screen Space. Returns false when no video on screen is full screen (switch now).
    /// Only the latest switch asked for meanwhile happens.
    func afterLeavingVideoFullScreen(keeping showing: [Tab], then: @escaping () -> Void) -> Bool {
        guard !switchAfterFullScreenOverride else { return false }
        let fullscreen = visibleTabs.filter { tab in
            !showing.contains { $0 === tab } && tab.webView.map { $0.fullscreenState != .notInFullscreen } == true
        }
        guard !fullscreen.isEmpty else {
            switchAfterFullScreen = nil  // this switch replaces one still waiting
            return false
        }
        let token = UUID()
        switchAfterFullScreen = token
        for tab in fullscreen { tab.leaveVideoFullScreen() }
        Task { @MainActor [weak self] in
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(50))
                if fullscreen.allSatisfy({ $0.webView.map { $0.fullscreenState == .notInFullscreen } ?? true }) { break }
            }
            try? await Task.sleep(for: .milliseconds(100))  // WebKit finishes putting the page back
            guard let self, self.switchAfterFullScreen == token else { return }
            self.switchAfterFullScreen = nil
            // Still full screen after 2 s: switch anyway (the holder puts the page back later).
            for tab in fullscreen where tab.webView.map({ $0.fullscreenState != .notInFullscreen }) == true {
                print("[fullscreen] \(tab.url?.host() ?? "a page") still full screen after 2 s; switching anyway")
            }
            self.switchAfterFullScreenOverride = true
            defer { self.switchAfterFullScreenOverride = false }
            then()
        }
        return true
    }

    /// The PiP window's "back to tab" button: show that tab (in its Space), with the video in place.
    /// Not when Sail put the video back itself (you came back to the tab or to Sail).
    func pictureInPictureReturned(_ tab: Tab) {
        autoPictureInPictureTabs.remove(tab.id)
        if let ended = tab.sailEndedPictureInPictureAt, Date.now.timeIntervalSince(ended) < 2 { return }
        showTabForReturningVideo(tab)
    }

    /// Brings Sail forward on the tab whose video is leaving picture in picture.
    func showTabForReturningVideo(_ tab: Tab) {
        autoPictureInPictureTabs.remove(tab.id)
        tab.videoReturningUntil = Date.now.addingTimeInterval(2)
        guard let home = spaces.first(where: { $0.allTabs.contains { $0 === tab } }) else { return }
        NSApp.activate()
        if visibleTabs.contains(where: { $0 === tab }) { return }
        if home !== space { switchSpace(to: home) }
        select(tab)
    }

    /// The browser window can be seen: on screen, in the current Space, not minimized, and not
    /// entirely covered by other windows.
    var browserWindowShowing: Bool {
        guard let window = NSWindow.browser else { return false }
        return window.isVisible && !window.isMiniaturized && window.isOnActiveSpace && window.occlusionState.contains(.visible)
    }

    /// Videos float when you can no longer see Sail's window (another app covers it, it's
    /// minimized, or you went to another Space), not merely because another app took the
    /// keyboard: clicking an app on another display leaves the video where it is (PLAN.md 55).
    /// They come back into the page when the window shows again or Sail comes back in front
    /// (only the ones Sail floated, not one you put in picture-in-picture yourself).
    /// Self-test only: act as if another app were in front (macOS won't deactivate Sail on request).
    @ObservationIgnored var testActsInactive = false
    private var appIsActive: Bool { NSApp.isActive && !testActsInactive }

    private func floatIfWindowHidden(playing: Set<UUID>? = nil) {
        guard settings.autoPictureInPicture, !appIsActive, !browserWindowShowing else { return }
        floatPlayingVideos(visibleTabs, playing: playing)
    }

    private func returnFloatedVideos() {
        for tab in visibleTabs where autoPictureInPictureTabs.contains(tab.id) { tab.pictureInPicture(false) }
        autoPictureInPictureTabs.removeAll()
    }

    private func watchAppSwitches() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateFocusPanel(appIsActive: false)
                // The other app's window comes forward a moment after it takes the keyboard.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.floatIfWindowHidden() }
            }
        }
        center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, (note.object as? NSWindow)?.isBrowserWindow == true else { return }
                if self.browserWindowShowing {
                    self.returnFloatedVideos()
                } else {
                    // Occlusion flickers while windows move (and while another app's window comes
                    // forward): float only if the window is still hidden a moment later, so a
                    // flicker doesn't flip picture in picture on and off (PLAN.md 56).
                    let playing = Set(self.visibleTabs.filter(\.isPlayingVideo).map(\.id))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.floatIfWindowHidden(playing: playing) }
                }
            }
        }
        for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, (note.object as? NSWindow)?.isBrowserWindow == true else { return }
                    self.updateFocusPanel(appIsActive: NSApp.isActive)
                }
            }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateFocusPanel(appIsActive: true)
                self.returnFloatedVideos()
            }
        }
    }

    /// The save file (and its previous copy) couldn't be read, so Sail started fresh. Say so,
    /// and where the old file is, instead of quietly showing empty Spaces.
    private static func reportUnreadableState(_ backup: URL) {
        let alert = NSAlert()
        alert.messageText = "Sail couldn't read its saved tabs"
        alert.informativeText = "Sail started with empty Spaces. The unreadable file was kept as \(backup.lastPathComponent)."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Show File")
        if alert.runModal() == .alertSecondButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([backup])
        }
    }

    // MARK: Search

    /// Turns what the user typed into a URL: an address, or a search.
    func resolve(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if var address = Self.address(from: text) {
            // A typed domain goes to the host you actually visit ("youtube.com" → www.youtube.com).
            if !text.contains("://"), address.scheme == "https", let host = address.host(),
               case let preferred = history(for: space.profile).preferredHost(for: host), preferred != host,
               var parts = URLComponents(url: address, resolvingAgainstBaseURL: false) {
                parts.host = preferred
                address = parts.url ?? address
            }
            return address
        }
        return SearchEngine.keywordSearch(text, in: settings.keywords)?.url ?? settings.searchEngine.searchURL(for: text)
    }

    /// What the user typed, if it's an address rather than a search:
    /// - a full URL ("https://…", "about:blank"), or a file that exists, as a path ("/Users/…",
    ///   "~/…", spaces and quotes allowed) or file:// URL (see `localFile(from:)`);
    /// - local addresses over http, like other browsers: localhost, IP addresses, "name:port";
    /// - other domains over https ("example.com/page"); if https can't connect, the tab retries
    ///   with http once (see `Tab.httpFallbackHost`).
    nonisolated static func address(from text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let file = localFile(from: text) { return file }
        guard !text.contains(" ") else { return nil }
        if text.contains("://") { return URL(string: text) }
        if text.lowercased().hasPrefix("about:") { return URL(string: text) }
        if text.hasPrefix("/") || text.hasPrefix("~/") { return nil }  // no such file: a search
        let hostAndPort = String(text.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        var host = hostAndPort.lowercased()
        var hasPort = false
        if host.hasPrefix("[") {
            return URL(string: "http://" + text)  // IPv6
        }
        if let colon = host.lastIndex(of: ":") {
            guard Int(host[host.index(after: colon)...]) != nil else { return nil }  // "note:this" is a search
            host = String(host[..<colon])
            hasPort = true
        }
        let isIPv4 = host.split(separator: ".").count == 4 && host.split(separator: ".").allSatisfy { UInt8($0) != nil }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || isIPv4
            || (hasPort && !host.isEmpty && !host.contains(".")) {
            return URL(string: "http://" + text)
        }
        // A domain: a dot, and a top-level part made of letters ("example.com", not "3.14").
        guard host.contains("."), let tld = host.split(separator: ".").last,
              tld.count >= 2, tld.allSatisfy(\.isLetter) else { return nil }
        return URL(string: "https://" + text)
    }

    // MARK: Saving

    func markDirty() {
        store.scheduleSave { [unowned self] in snapshot() }
    }

    func saveNow() {
        store.saveNow(snapshot())
        saveTabHistories(awakeOnly: false)
        if let focus { store.ensureFocusSaved(focus) }  // even if focus.json was deleted or edited meanwhile
        histories.values.forEach { $0.saveNow() }
        History.flush()
    }

    func snapshot() -> SavedState {
        var settings = settings
        settings.shortcutOverrides = shortcutOverrides
        return SavedState(
            profiles: profiles.map(\.record),
            spaces: spaces.map { space in
                SpaceRecord(id: space.id, name: space.name, icon: space.icon, colorHex: space.colorHex,
                            profileID: space.profile.id, archiveAfter: space.archiveAfter,
                            pinned: space.pinned.map(Self.record(for:)), today: space.today.map { $0.record(history: false) },
                            selectedTabID: space.selectedTabID,
                            splits: space.splits.map { SplitRecord(id: $0.id, tabIDs: $0.tabIDs, layout: $0.layout) },
                            showsFocusStart: space.showsFocusStart, classes: classesRecord(for: space))
            },
            currentSpaceID: currentSpaceID,
            settings: settings)
    }

    private static func record(for node: PinnedNode) -> PinnedRecord {
        switch node {
        case .tab(let tab):
            .tab(tab.record(history: false))  // histories have their own files (TabHistories.swift)
        case .folder(let folder):
            .folder(FolderRecord(id: folder.id, name: folder.name, isExpanded: folder.isExpanded,
                                 items: folder.items.map(record(for:))))
        }
    }

    private func restore(_ state: SavedState) {
        profiles = state.profiles.map(Profile.init(record:))
        for profile in profiles { profile.setPreventsCrossSiteTracking(state.settings.preventCrossSiteTracking) }
        spaces = state.spaces.compactMap { record in
            guard let profile = profiles.first(where: { $0.id == record.profileID }) ?? profiles.first else { return nil }
            let space = Space(id: record.id, name: record.name, icon: record.icon, colorHex: record.colorHex,
                              profile: profile, archiveAfter: record.archiveAfter,
                              showsFocusStart: record.showsFocusStart)
            space.pinned = record.pinned.map { node(from: $0, in: space) }
            space.today = record.today.map { makeTab(record: $0, in: space) }
            restoreClasses(record.classes, in: space)
            space.selectedTabID = record.selectedTabID
            space.splits = (record.splits ?? []).map { SplitGroup(id: $0.id, tabIDs: $0.tabIDs, layout: $0.layout) }
            return space
        }
        // Splits can hold tabs from other Spaces, so check them once every Space is back.
        let ids = Set(allTabs.map(\.id))
        for space in spaces {
            for split in space.splits { split.tabIDs = split.tabIDs.filter(ids.contains) }
            space.splits.removeAll { $0.tabIDs.count < 2 }
        }
        if spaces.isEmpty {
            restore(Self.defaultState())
            return
        }
        if !spaces.contains(where: { $0.id == currentSpaceID }) {
            currentSpaceID = spaces[0].id
        }
    }

    private func node(from record: PinnedRecord, in space: Space) -> PinnedNode {
        switch record {
        case .tab(let tab):
            .tab(makeTab(record: tab, in: space))
        case .folder(let folder):
            .folder(Folder(id: folder.id, name: folder.name, isExpanded: folder.isExpanded,
                           items: folder.items.map { node(from: $0, in: space) }))
        }
    }

    func makeTab(record: TabRecord, in space: Space) -> Tab {
        Tab(record: record, browser: self) { [unowned self, unowned space] in
            configuration(for: space, url: record.url)
        }
    }

    func makeTab(url: URL, in space: Space) -> Tab {
        Tab(url: url, browser: self) { [unowned self, unowned space] in
            configuration(for: space, url: url)
        }
    }

    /// Extension pages need the extension's own configuration; everything else uses the Space's profile.
    private func configuration(for space: Space, url: URL?) -> WKWebViewConfiguration {
        if let url, let extensionPage = extensions.configuration(for: url) { return extensionPage }
        let config = space.makeConfiguration(extensions: extensions.controller)
        blocker.apply(to: config.userContentController, for: url)
        return config
    }

    /// First launch: two profiles, one Space each. The profile IDs match the proof of concept's
    /// Spaces so their saved logins carry over.
    private static func defaultState() -> SavedState {
        let personal = ProfileRecord(id: UUID(uuidString: "6A1B1C2D-0000-4000-8000-000000000001")!, name: "Personal")
        let work = ProfileRecord(id: UUID(uuidString: "6A1B1C2D-0000-4000-8000-000000000002")!, name: "Work")
        let settings = Settings()
        let spaces = [
            SpaceRecord(id: UUID(), name: "Personal", icon: "house", colorHex: "#5856D6", profileID: personal.id,
                        archiveAfter: settings.defaultArchive, pinned: [], today: []),
            SpaceRecord(id: UUID(), name: "Work", icon: "briefcase", colorHex: "#30B0C7", profileID: work.id,
                        archiveAfter: settings.defaultArchive, pinned: [], today: []),
        ]
        return SavedState(profiles: [personal, work], spaces: spaces, currentSpaceID: spaces[0].id, settings: settings)
    }
}
