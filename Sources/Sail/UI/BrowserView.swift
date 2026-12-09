import SwiftUI
import WebKit

enum Layout {
    /// Corner radius of the page area (and split panes), in the same smooth "continuous" curve as
    /// macOS windows and screen corners, so the nested rounded shapes look like they belong together.
    /// On the Theme radius scale (Keys: the page is a sheet on the desk).
    static let pageCorner: CGFloat = Theme.Radius.sheet
}

struct BrowserView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var scheme

    /// The current Space's gentle tint for the whole window (Theme.swift, SpaceDye).
    /// Off gives the neutral tokens (no dye at all), so nothing is tinted.
    private var dye: SpaceDye? {
        let amount = browser.settings.spaceTint.amount
        return amount > 0 ? SpaceDye(browser.space.color, amount: amount) : nil
    }

    // Everything in the window, overlays included, reads the dye from the environment.
    var body: some View { window.environment(\.spaceDye, dye) }

    private var window: some View {
        HStack(spacing: 0) {
            if browser.sidebarVisible {
                Sidebar()
                    .frame(width: browser.settings.sidebarWidth)
                    .overlay(alignment: .trailing) { SidebarResizeHandle() }
                    .transition(Theme.Motion.reduce ? .opacity : .move(edge: .leading))
            }
            content
                .overlay(alignment: .topTrailing) {
                    if browser.isFinding { FindBar().transition(Theme.Motion.slide(.top)) }
                }
                .animation(Theme.Motion.enter, value: browser.isFinding)
                .overlay(alignment: .topTrailing) {
                    if browser.isGoingToPage { PageBar().transition(Theme.Motion.slide(.top)) }
                }
                .animation(Theme.Motion.enter, value: browser.isGoingToPage)
                .overlay { SplitDropZones() }
                .overlay(alignment: .top) { SavePasswordBar() }
                .overlay(alignment: .top) { SaveCardBar() }
                .overlay(alignment: .bottomLeading) { LinkPreview() }
                .overlay(alignment: .top) { SplitPickBanner() }
                .overlay(alignment: .top) { CodePill() }
                .animation(Theme.Motion.enter, value: browser.codeOffer)
                .animation(Theme.Motion.enter, value: browser.pendingSave)
                .animation(Theme.Motion.enter, value: browser.pendingCardSave?.id)
                .padding(EdgeInsets(top: Theme.Spacing.m, leading: browser.sidebarVisible ? 0 : Theme.Spacing.m,
                                    bottom: Theme.Spacing.m, trailing: Theme.Spacing.m))
        }
        // The desk: one flat colour with a faint wash of the Space's hue (SpaceDye; no blur, cheap
        // to draw). It fades to the next Space's dye when you switch.
        .background(Theme.desk(dye, scheme))
        .animation(Theme.Motion.space, value: dye)
        .overlay(alignment: .leading) { hiddenSidebarReveal }
        .overlay(alignment: .bottom) { Toast() }
        // Peek and the shift-hover preview (PLAN.md 60), under the command bar and Focus.
        .overlay { PeekOverlay() }
        .overlay { HoverPreviewLayer() }
        // Windows the model asks for (the command bar's "Screen Time"; only views can open them).
        .onChange(of: browser.windowToOpen) { _, id in
            guard let id else { return }
            browser.windowToOpen = nil
            openWindow(id: id)
        }
        // The thin strip above the page also acts like a title bar (drag, double-click to fill).
        .overlay(alignment: .top) { TitleBarArea().frame(height: Theme.Spacing.m) }
        .overlay {
            if browser.commandBar != nil {
                CommandBar()
                    .transition(.opacity)
            }
        }
        .animation(Theme.Motion.enter, value: browser.commandBar)
        // Focus: the Start Focus sheet, then the challenge over everything.
        .overlay {
            ZStack {
                if browser.focusSetup != nil {
                    FocusSetupOverlay().focusPalette()
                        .transition(.opacity)
                }
            }
            // Once closed, the sheet's fading copy must not catch clicks: a stalled fade-out
            // left an invisible full-window backdrop eating every click. On the container,
            // since a view being removed is frozen at its last state.
            .allowsHitTesting(browser.focusSetup != nil)
        }
        .animation(Theme.Motion.enter, value: browser.focusSetup != nil)
        // Other apps (§70): the gate for an app that came forward during a focus block.
        .overlay {
            AppGateOverlay().focusPalette()
        }
        .animation(Theme.Motion.enter, value: browser.appGate.prompt.map(ObjectIdentifier.init))
        .overlay {
            FocusChallengeOverlay().focusPalette()
                .transition(.opacity)
        }
        .animation(Theme.Motion.enter, value: browser.focusChallenge)
        .ignoresSafeArea()
        .animation(Theme.Motion.enter, value: browser.sidebarVisible)
        .animation(Theme.Motion.space, value: browser.currentSpaceID)  // Space marks fade across
        .animation(Theme.Motion.enter, value: browser.sidebarPeek)
        // Arc hides the window buttons along with the sidebar, so they don't sit on top of the page.
        .onChange(of: browser.sidebarVisible) { _, _ in browser.updateWindowButtons() }
        .onChange(of: browser.sidebarPeek) { _, _ in browser.updateWindowButtons() }
        .sheet(isPresented: Binding(
            get: { browser.editingSpaceID != nil },
            set: { if !$0 { browser.editingSpaceID = nil } }
        )) {
            if let space = browser.spaces.first(where: { $0.id == browser.editingSpaceID }) {
                SpaceEditor(space: space)
            }
        }
        // Classes (Browser+Classes.swift).
        .sheet(isPresented: Binding(
            get: { browser.classCenter.editing != nil },
            set: { if !$0, browser.classCenter.editing != nil { browser.closeClassEditor() } }
        )) {
            if let editing = browser.classCenter.editing, let space = browser.spaces.first(where: { $0.id == editing.spaceID }) {
                ClassesEditor(editing: editing, space: space)
            }
        }
        .onAppear {
            SpaceSwipe.install(for: browser)
            browser.installPaneFocusMonitor()
            browser.installTabDragMonitor()
            browser.installShortcutMonitor()
            browser.installPreviewMonitor()
        }
    }

    @ViewBuilder private var content: some View {
        if let split = browser.currentSplit {
            SplitContent(split: split)
        } else if let webView = browser.selectedTab?.webView {
            WebViewHost(webView: webView,
                        takesFocus: browser.pageMayTakeFocus && browser.selectedTab?.focusBlockedURL == nil)
                .overlay { if let tab = browser.selectedTab { LoadErrorPage(tab: tab) } }
                .overlay { if let tab = browser.selectedTab { FocusBlockedPage(tab: tab).focusPalette() } }
                .background { PageShadow(opacity: 0.15, radius: 3) }
        } else if let tab = browser.selectedTab {
            RoundedRectangle(cornerRadius: Layout.pageCorner, style: .continuous).fill(Theme.page)
                .overlay { FocusBlockedPage(tab: tab).focusPalette() }
                .background { PageShadow(opacity: 0.15, radius: 3) }
        } else {
            RoundedRectangle(cornerRadius: Layout.pageCorner, style: .continuous)
                .fill(Theme.page)
                .overlay {
                    VStack(spacing: Theme.Spacing.s) {
                        Text("No tab open").font(Theme.Fonts.heading).foregroundStyle(Theme.text)
                        Text(browser.binding(.newTab).map { "Press \($0.display) to search or open a site" }
                             ?? "Choose File › New Tab to search or open a site")
                            .font(Theme.Fonts.body)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .background { PageShadow(opacity: 0.15, radius: 3) }
        }
    }

    /// With the sidebar hidden, touching the left edge slides it in over the page until the mouse leaves.
    @ViewBuilder private var hiddenSidebarReveal: some View {
        if !browser.sidebarVisible {
            if browser.sidebarPeek {
                Sidebar()
                    .frame(width: browser.settings.sidebarWidth)
                    .background(Theme.desk(dye, scheme))
                    .clipShape(RoundedRectangle(cornerRadius: Layout.pageCorner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Layout.pageCorner, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1))
                    // The float's shadow sits on a plain shape behind it, never on the sidebar's content.
                    .background { PanelSurface(radius: Layout.pageCorner, elevation: 2) }
                    .padding(.vertical, Theme.Spacing.s)
                    .padding(.leading, Theme.Spacing.s)
                    .transition(Theme.Motion.slide(.leading))
                    .onHover { inside in
                        browser.peekHovering = inside
                        if !inside { browser.endPeekWhenIdle() }
                    }
            } else {
                // Starts below the window's top edge so reaching for the window controls doesn't trigger it.
                Color.clear
                    .frame(width: Theme.Spacing.m)
                    .padding(.top, Theme.Spacing.l)
                    .contentShape(Rectangle())
                    .onHover { if $0 { browser.sidebarPeek = true } }
            }
        }
    }
}

/// Puts a tab's WKWebView into the window, swapping it when the tab changes.
struct WebViewHost: NSViewRepresentable {
    let webView: WKWebView
    /// Give the page keyboard focus when it's swapped in (so Space, arrows etc. scroll it).
    var takesFocus = true

    func makeNSView(context: Context) -> WebViewContainer {
        WebViewContainer()
    }

    func updateNSView(_ container: WebViewContainer, context: Context) {
        container.webView = webView
        container.verifySoon()
        guard !container.holdsPage else { return }
        container.claim()
        if takesFocus {
            DispatchQueue.main.async { [weak webView] in
                guard let webView, let window = webView.window else { return }
                // Never take focus from a text field being typed in (command bar, find, rename).
                if window.firstResponder is NSText { return }
                window.makeFirstResponder(webView)
            }
        }
    }
}

/// A tab's own view around its web view, made with the web view and kept as long as it lives
/// (Tab.pageHolder). Holders on screen (WebViewContainer) come and go with SwiftUI's layout; this
/// doesn't. That matters for video full screen: WebKit moves the web view into its own window,
/// leaves a placeholder where it was, and saves that spot's layout constraints. On the way out it
/// puts the web view back in the placeholder's place and re-activates those constraints. When the
/// spot was a SwiftUI holder, a tab switch, a split or a sidebar change during full screen left
/// the page in a holder no longer on screen (a gray page that stayed gray until relaunch), and a
/// holder freed meanwhile crashed Sail (constraints to a freed view). Here the spot is always this
/// view, which is alive and wherever the tab is shown: the page comes back by itself.
final class PageHolder: NSView {
    private weak var webView: WKWebView?
    private var fullscreenWatch: NSKeyValueObservation?

    init(_ webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        attach(webView)
        // WebKit doesn't always hand the page back: after a tab switch (the holder off screen) the
        // web view came back nowhere. So once full screen is over, make sure it's here.
        fullscreenWatch = webView.observe(\.fullscreenState) { [weak self] webView, _ in
            DispatchQueue.main.async { self?.fullscreenChanged(webView) }
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func attach(_ webView: WKWebView) {
        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private var layerHostCheck: Timer?
    private var layerHostWatch: NSObjectProtocol?
    private var webViewSizeWatch: NSObjectProtocol?

    private func fullscreenChanged(_ webView: WKWebView) {
        if webView.fullscreenState == .notInFullscreen {
            layerHostCheck?.invalidate()
            layerHostCheck = nil
            layerHostWatch.map(NotificationCenter.default.removeObserver)
            layerHostWatch = nil
            webViewSizeWatch.map(NotificationCenter.default.removeObserver)
            webViewSizeWatch = nil
            reattachSoon()
        } else if layerHostCheck == nil {
            // At once when it changes size, and twice a second in case WebKit swaps the view.
            if let host = webView.subviews.first(where: { String(describing: type(of: $0)) == "WKFlippedView" }) {
                host.postsFrameChangedNotifications = true
                layerHostWatch = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: host, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.keepLayerHostFilling() }
                }
            }
            webView.postsFrameChangedNotifications = true
            webViewSizeWatch = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: webView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.keepLayerHostFilling() }
            }
            layerHostCheck = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { timer.invalidate(); return }
                    self.keepLayerHostFilling()
                }
            }
        }
    }

    /// While the page is in WebKit's full-screen window: WebKit's view that hosts the page's
    /// layers (WKFlippedView) must fill the web view. When a full-screen video paused, VisionKit's
    /// Live Text overlay went into the web view and the layer host shrank to 0×0 and stayed so:
    /// the whole full screen went black, even after playing again, until you left it (PLAN.md
    /// section 54). Put it back to size.
    ///
    /// The web view itself must fill WebKit's full-screen window too. It keeps Sail's Auto Layout
    /// setting there (no autoresizing mask) but none of the holder's constraints, so its size
    /// holds only until something makes Auto Layout solve it: then it's 0×0 and the whole full
    /// screen is black while the video plays on (the owner's mark of 2026-11-10 21:30, after a
    /// Live Text overlay had been in the page; PLAN.md section 57). Put it back to the window's size.
    private func keepLayerHostFilling() {
        guard let webView, webView.fullscreenState != .notInFullscreen else { return }
        if webView.fullscreenState == .inFullscreen,  // not during WebKit's entry animation
           let container = webView.superview, container !== self, container.window?.isBrowserWindow == false {
            let target = container.bounds
            if target.width > 1, target.height > 1,
               abs(webView.frame.width - target.width) > 1 || abs(webView.frame.height - target.height) > 1 {
                FullscreenDiagnostics.shared.note("[repair] the web view was \(Int(webView.frame.width))×\(Int(webView.frame.height)) in WebKit's \(Int(target.width))×\(Int(target.height)) full-screen window: resized")
                webView.frame = target
            }
        }
        let bounds = webView.bounds
        guard bounds.width > 1, bounds.height > 1 else { return }
        for host in webView.subviews where String(describing: type(of: host)) == "WKFlippedView" {
            if abs(host.frame.width - bounds.width) > 1 || abs(host.frame.height - bounds.height) > 1 {
                FullscreenDiagnostics.shared.note("[repair] WebKit's layer host was \(Int(host.frame.width))×\(Int(host.frame.height)) in a \(Int(bounds.width))×\(Int(bounds.height)) page: resized")
                host.frame = bounds
            }
        }
    }

    /// After WebKit has finished putting things back (it moves the page itself first).
    private func reattachSoon() {
        for delay in [0.05, 0.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.reattach() }
        }
    }

    /// The page back in here, filling it, with nothing over it (WebKit's full-screen placeholder,
    /// a snapshot of the page, would otherwise stay on top). Only outside full screen.
    func reattach() {
        guard let webView, webView.fullscreenState == .notInFullscreen else { return }
        for view in subviews where view !== webView {
            FullscreenDiagnostics.shared.noteNearFullscreen("[holder] removing \(type(of: view)) left over in the page holder")
            view.removeFromSuperview()
        }
        if webView.superview !== self {
            FullscreenDiagnostics.shared.noteNearFullscreen("[holder] putting the page back (it was in \(webView.superview.map { String(describing: type(of: $0)) } ?? "nothing"))")
            webView.removeFromSuperview()
            attach(webView)
        } else if !constraints.contains(where: { $0.isActive && ($0.firstItem === webView || $0.secondItem === webView) }) {
            webView.removeFromSuperview()
            attach(webView)
        }
        if webView.isHidden { webView.isHidden = false }
        if let window, webView.window === window { WebKitInternals.setOffscreenScale(webView, inWindow: true) }
    }
}

/// Holds a tab's page on screen. A page can only be in one place, and when the layout changes
/// (e.g. a split becomes a single tab) old and new holders briefly coexist and SwiftUI may update
/// or destroy them in any order. So: whichever holder is on screen claims its page, a holder that
/// leaves the screen or is destroyed while holding a page announces it, and an on-screen holder
/// re-checks shortly after changes that its page really is attached. The page never ends up blank.
/// What moves between holders is the tab's PageHolder, never the web view itself.
final class WebViewContainer: NSView {
    private static let released = Notification.Name("SailWebViewReleased")
    var webView: WKWebView?
    /// What goes in here: the tab's PageHolder, or the web view itself for one without.
    private var page: NSView? { (webView as? SailWebView)?.holder ?? webView }
    var holdsPage: Bool { page != nil && page?.superview === self }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Layout.pageCorner
        layer?.cornerCurve = .continuous
        // SAIL_NO_MASK: square page corners (performance experiment: does clipping cost frames?)
        layer?.masksToBounds = ProcessInfo.processInfo.environment["SAIL_NO_MASK"] == nil
        layer?.backgroundColor = Theme.Palette.page.cgColor  // behind a page that hasn't painted yet
        NotificationCenter.default.addObserver(self, selector: #selector(otherHolderLeft(_:)),
                                               name: Self.released, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        if let page, page.superview === self {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: WebViewContainer.released, object: page)
            }
        }
    }

    func claim() {
        guard let page, page.superview !== self else { return }
        // A bare web view in WebKit's full-screen window stays there: WebKit puts it back itself.
        if page === webView, webView?.fullscreenState != .notInFullscreen { return }
        // Even during video full screen: the web view is then in WebKit's window and its
        // placeholder in the PageHolder, which moves here with it. WebKit puts the page back in
        // the holder, wherever it is by then.
        FullscreenDiagnostics.shared.noteNearFullscreen("[holder] a holder on screen takes the page (\(FullscreenDiagnostics.describe(webView)))")
        subviews.forEach { $0.removeFromSuperview() }
        (page as? PageHolder)?.reattach()
        page.translatesAutoresizingMaskIntoConstraints = true
        page.autoresizingMask = [.width, .height]
        page.frame = bounds
        addSubview(page)
        if let webView, webView.superview === page || page === webView {
            WebKitInternals.setOffscreenScale(webView, inWindow: window != nil)
        }
    }

    /// After the current burst of layout changes settles, make sure our page is on screen.
    func verifySoon() {
        for delay in [0.0, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, window != nil, let page else { return }
                if page.window == nil { claim() } else if holdsPage { (page as? PageHolder)?.reattach() }
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Theme.Palette.page.cgColor
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            claim()
            if holdsPage, let webView, webView.window === window { WebKitInternals.setOffscreenScale(webView, inWindow: true) }
            verifySoon()
        } else if let page, page.superview === self {
            // Leaving the screen while holding the page: let a holder that's still on screen take it.
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.released, object: page)
            }
        }
    }

    // Keys a page doesn't use are passed up from the web view to here. That includes shortcuts like
    // ⌃1–⌃9 when the page has focus, so give Sail's menus a chance first. Anything else is
    // swallowed: letting it reach the window would make macOS beep on every key (games, etc.).
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        if !modifiers.isEmpty, NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return }
    }
    override func keyUp(with event: NSEvent) {}
    // Esc in a page arrives here as "cancel" when the page doesn't consume the key itself (games
    // often just listen for it). Passed on, it reaches the window, and a full-screen window leaves
    // full screen. So one Esc stays with the page; Esc twice in a row leaves full screen (like Arc,
    // see installShortcutMonitor). Video full screen is WebKit's own and still exits on Esc.
    override func cancelOperation(_ sender: Any?) {}

    @objc private func otherHolderLeft(_ note: Notification) {
        guard window != nil, let released = note.object as? NSView, released === page,
              released.window == nil else { return }
        claim()
    }
}

/// Two-finger horizontal swipe on the sidebar switches Spaces.
@MainActor
enum SpaceSwipe {
    private static var accumulated: CGFloat = 0
    private static var accumulatedY: CGFloat = 0
    private static var tracking = false

    static func install(for browser: Browser) {
        guard browser.swipeMonitor == nil else { return }
        browser.swipeMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak browser] event in
            guard let browser, event.hasPreciseScrollingDeltas, isOverSidebar(event, browser) else { return event }
            switch event.phase {
            case .began:
                tracking = true
                accumulated = 0
                accumulatedY = 0
            case .changed where tracking:
                accumulated += event.scrollingDeltaX
                accumulatedY += event.scrollingDeltaY
                // Far enough and clearly horizontal over the whole gesture: switch once per gesture.
                if abs(accumulated) > 70, abs(accumulated) > 2 * abs(accumulatedY) {
                    tracking = false
                    withAnimation(Theme.Motion.space) {
                        browser.switchSpace(offset: accumulated < 0 ? 1 : -1)
                    }
                    return nil
                }
            case .ended, .cancelled:
                tracking = false
            default:
                break
            }
            return event
        }
    }

    private static func isOverSidebar(_ event: NSEvent, _ browser: Browser) -> Bool {
        // Only the browser window (not the Archive window or a sheet).
        guard browser.sidebarVisible || browser.sidebarPeek, let window = event.window,
              window.isBrowserWindow, window.attachedSheet == nil,
              let height = window.contentView?.bounds.height else { return false }
        // AppKit measures from the bottom of the window, SwiftUI from the top.
        let point = CGPoint(x: event.locationInWindow.x, y: height - event.locationInWindow.y)
        return browser.sidebarFrame.contains(point)
    }
}

/// 2–4 panes with draggable gaps between them. Four panes can be columns or a 2×2 grid.
/// Drawn in SwiftUI (not NSSplitView, which reserves space for the hidden title bar).
struct SplitContent: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let split: SplitGroup
    private static let gap: CGFloat = Theme.Spacing.m
    private static let minPane: CGFloat = 120

    var body: some View {
        let tabs = browser.space.tabs(in: split)
        GeometryReader { geometry in
            let size = geometry.size
            switch split.layout.effective(paneCount: tabs.count) {
            case .grid: grid(tabs, size: size)
            case .rows: rows(tabs, size: size)
            case .columns: columns(tabs, size: size)
            }
        }
    }

    private func columns(_ tabs: [Tab], size: CGSize) -> some View {
        let available = max(size.width - Self.gap * CGFloat(tabs.count - 1), 1)
        let fractions = split.columnFractions.count == tabs.count
            ? split.columnFractions : Array(repeating: 1 / Double(tabs.count), count: tabs.count)
        return HStack(spacing: 0) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                pane(tab).frame(width: available * fractions[index])
                if index < tabs.count - 1 {
                    divider(vertical: true) { delta in
                        resizeColumns(after: index, by: delta / available, minimum: Self.minPane / available, count: tabs.count)
                    }
                }
            }
        }
    }

    /// Stacked: panes one above the other, with draggable gaps between them.
    private func rows(_ tabs: [Tab], size: CGSize) -> some View {
        let available = max(size.height - Self.gap * CGFloat(tabs.count - 1), 1)
        let fractions = split.columnFractions.count == tabs.count
            ? split.columnFractions : Array(repeating: 1 / Double(tabs.count), count: tabs.count)
        return VStack(spacing: 0) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                pane(tab).frame(height: available * fractions[index])
                if index < tabs.count - 1 {
                    divider(vertical: false) { delta in
                        resizeColumns(after: index, by: delta / available, minimum: Self.minPane / available, count: tabs.count)
                    }
                }
            }
        }
    }

    private func grid(_ tabs: [Tab], size: CGSize) -> some View {
        let width = max(size.width - Self.gap, 1)
        let height = max(size.height - Self.gap, 1)
        let left = width * split.gridColumnFraction
        let top = height * split.rowFraction
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                pane(tabs[0]).frame(width: left)
                divider(vertical: true) { split.gridColumnFraction = clamp(split.gridColumnFraction, $0 / width, width) }
                pane(tabs[1])
            }
            .frame(height: top)
            divider(vertical: false) { split.rowFraction = clamp(split.rowFraction, $0 / height, height) }
            HStack(spacing: 0) {
                pane(tabs[2]).frame(width: left)
                divider(vertical: true) { split.gridColumnFraction = clamp(split.gridColumnFraction, $0 / width, width) }
                pane(tabs[3])
            }
        }
    }

    /// Keeps both sides of a grid divider at least `minPane` points.
    private func clamp(_ fraction: Double, _ delta: Double, _ total: CGFloat) -> Double {
        let minimum = Double(Self.minPane / total)
        return min(max(fraction + delta, minimum), 1 - minimum)
    }

    /// Moves the gap between pane `index` and `index + 1`; other panes keep their size.
    private func resizeColumns(after index: Int, by delta: Double, minimum: Double, count: Int) {
        var fractions = split.dragStart.count == count ? split.dragStart
            : (split.columnFractions.count == count ? split.columnFractions : Array(repeating: 1 / Double(count), count: count))
        let pair = fractions[index] + fractions[index + 1]
        let left = min(max(fractions[index] + delta, minimum), pair - minimum)
        fractions[index] = left
        fractions[index + 1] = pair - left
        split.columnFractions = fractions
    }

    /// The gap between panes doubles as the drag handle. `onDrag` gets the total drag distance.
    private func divider(vertical: Bool, onDrag: @escaping (Double) -> Void) -> some View {
        Color.clear
            .frame(width: vertical ? Self.gap : nil, height: vertical ? nil : Self.gap)
            .contentShape(Rectangle())
            .pointerStyle(vertical ? .columnResize : .rowResize)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if split.dragStart.isEmpty {
                            // A new split has no saved sizes yet: start from equal panes, or every
                            // move would add the whole drag distance again (the divider ran ahead).
                            let count = split.tabIDs.count
                            split.dragStart = split.columnFractions.count == count ? split.columnFractions
                                : Array(repeating: 1 / Double(count), count: count)
                            split.dragStart.append(contentsOf: [split.gridColumnFraction, split.rowFraction])
                        }
                        let start = split.dragStart
                        // Grid dividers move from where they were when the drag began.
                        if !vertical {
                            split.rowFraction = start[start.count - 1]
                        } else if split.layout == .grid {
                            split.gridColumnFraction = start[start.count - 2]
                        }
                        split.dragStart = Array(start.dropLast(2))
                        onDrag(vertical ? value.translation.width : value.translation.height)
                        split.dragStart = start
                    }
                    .onEnded { _ in
                        split.dragStart = []
                        browser.markDirty()
                    }
            )
    }

    private func pane(_ tab: Tab) -> some View {
        let isFocused = tab === browser.selectedTab
        return ZStack {
            if let webView = tab.webView {
                WebViewHost(webView: webView, takesFocus: isFocused && browser.pageMayTakeFocus && tab.focusBlockedURL == nil)
                    .overlay { LoadErrorPage(tab: tab) }
                    .overlay { FocusBlockedPage(tab: tab).focusPalette() }
            } else {
                RoundedRectangle(cornerRadius: Layout.pageCorner, style: .continuous).fill(Theme.page)
                    .overlay { FocusBlockedPage(tab: tab).focusPalette() }
            }
        }
        .overlay {
            // The focused pane gets an outline: the Space's colour as a mark.
            RoundedRectangle(cornerRadius: Layout.pageCorner, style: .continuous)
                .stroke(isFocused ? Theme.mark(browser.space.color, scheme) : .clear, lineWidth: 2)
        }
        .overlay(alignment: .topTrailing) {
            if browser.hoveredPaneID == tab.id {
                HStack(spacing: Theme.Spacing.xxs) {
                    let next = split.layout.next(paneCount: split.tabIDs.count)
                    IconButton(symbol: next.symbol, help: "Switch to \(next.name)") { browser.toggleSplitLayout() }
                    IconButton(symbol: "rectangle.badge.minus", help: "Remove from Split View") {
                        browser.removeFromSplit(tab)
                    }
                }
                .padding(Theme.Spacing.xxs)
                .panelSurface(radius: Theme.Radius.panel, elevation: 1)
                .padding(Theme.Spacing.m)
                .transition(.opacity)
            }
        }
        .animation(Theme.Motion.hover, value: browser.hoveredPaneID)
        .background { PageShadow(opacity: 0.12, radius: 2) }
        // The pane's buttons (layout, remove from split) stay hidden until the pointer reaches the
        // pane's top-right corner. Tracked from the pointer's position, so nothing covers the page.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { browser.paneWidths[tab.id] = $0 }
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let point):
                let width = browser.paneWidths[tab.id] ?? 0
                let inCorner = point.x > width - Self.cornerSize.width && point.y < Self.cornerSize.height
                if inCorner { browser.hoveredPaneID = tab.id } else if browser.hoveredPaneID == tab.id { browser.hoveredPaneID = nil }
            case .ended:
                if browser.hoveredPaneID == tab.id { browser.hoveredPaneID = nil }
            }
        }
    }

    /// The top-right area of a pane that shows its buttons.
    private static let cornerSize = CGSize(width: 120, height: 60)
}

/// While a tab is being dragged, zones on the page's edges open it in split view next to what's
/// shown (as in Arc): left/right → side by side, top/bottom → stacked. With a split already on
/// screen only the edges matching its layout show, and the tab joins it. Hidden at all other
/// times, so they never block clicks.
struct SplitDropZones: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let dragging = browser.draggingTabID, let current = browser.selectedTab,
           !browser.visibleTabs.contains(where: { $0.id == dragging }), browser.canAddPane {
            let layout = browser.currentSplit?.layout
            ZStack {
                if layout != .rows {
                    HStack {
                        zone(.left, base: current)
                        Spacer()
                        zone(.right, base: current)
                    }
                }
                if layout != .columns {
                    VStack {
                        zone(.top, base: current)
                        Spacer()
                        zone(.bottom, base: current)
                    }
                    // Leave the corners to the side zones.
                    .padding(.horizontal, layout == .rows ? 0 : 140)
                }
            }
            .padding(Theme.Spacing.l)
            .transition(.opacity)
        }
    }

    enum Edge: Int {
        case left = 1, right, top, bottom
        var id: UUID { UUID(uuidString: "00000000-0000-0000-0000-00000000E10\(rawValue)")! }
        var first: Bool { self == .left || self == .top }
        var layout: SplitLayout { self == .left || self == .right ? .columns : .rows }
        var symbol: String {
            switch self {
            case .left: "rectangle.lefthalf.inset.filled"
            case .right: "rectangle.righthalf.inset.filled"
            case .top: "rectangle.tophalf.inset.filled"
            case .bottom: "rectangle.bottomhalf.inset.filled"
            }
        }
    }

    private func zone(_ edge: Edge, base: Tab) -> some View {
        let targeted = browser.dropTargetID == edge.id
        let size: CGFloat = targeted ? 180 : 120
        let vertical = edge.layout == .columns
        let mark = Theme.mark(browser.space.color, scheme)
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous)
        return shape
            .fill(Theme.panel.opacity(targeted ? 0.92 : 0.8))
            .overlay { shape.fill(mark.opacity(targeted ? 0.22 : 0.1)) }
            .overlay {
                shape.strokeBorder(mark, style: StrokeStyle(lineWidth: targeted ? 2 : 1.5, dash: [6, 5]))
            }
            .overlay {
                Label("Split", systemImage: edge.symbol)
                    .font(Theme.Fonts.rowEmphasis)
                    .foregroundStyle(Theme.text)
            }
            .frame(width: vertical ? size : nil, height: vertical ? nil : size * 0.75)
            .animation(Theme.Motion.hover, value: targeted)
            .dropDestination(for: String.self) { items, _ in
                guard let payload = items.first, let tab = TabDrag.tab(from: payload, in: browser) else { return false }
                browser.addToSplit(tab, alongside: base, first: edge.first, layout: edge.layout)
                browser.draggingTabID = nil
                return true
            } isTargeted: { isOver in
                if isOver { browser.dropTargetID = edge.id } else if browser.dropTargetID == edge.id { browser.dropTargetID = nil }
            }
    }
}

/// The address of the link under the mouse, at the bottom-left of the page (like Arc and Safari).
struct LinkPreview: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        if let link = browser.selectedTab?.hoveredLink {
            Text(link)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, Theme.Spacing.xs)
                .panelSurface(radius: Theme.Radius.key, elevation: 1)
                .frame(maxWidth: 520, alignment: .leading)
                .padding(Theme.Spacing.m)
                .allowsHitTesting(false)
        }
    }
}

/// A brief confirmation at the bottom of the window, e.g. "Link copied".
struct Toast: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            if let message = browser.toast {
                Label {
                    Text(message).foregroundStyle(Theme.text)
                } icon: {
                    Image(systemName: browser.toastSymbol)
                        .font(Theme.Icons.font)
                        .foregroundStyle(Theme.mark(browser.space.color, scheme))
                }
                    .font(Theme.Fonts.rowEmphasis)
                    .padding(.horizontal, Theme.Spacing.l + Theme.Spacing.xxs)
                    .padding(.vertical, Theme.Spacing.m)
                    .panelSurface(radius: Theme.Radius.panel, elevation: 1)
                    .padding(.bottom, Theme.Spacing.xxl)
                    .transition(Theme.Motion.slide(.bottom))
            }
        }
        .animation(Theme.Motion.enter, value: browser.toast)
        .allowsHitTesting(false)
    }
}

/// Drag the sidebar's right edge to make it wider or narrower (200–420 pt, remembered).
struct SidebarResizeHandle: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        Color.clear
            .frame(width: Theme.Spacing.s)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = browser.sidebarDragStart ?? browser.settings.sidebarWidth
                        browser.sidebarDragStart = start
                        browser.settings.sidebarWidth = min(max(start + value.translation.width, 200), 420)
                    }
                    .onEnded { _ in
                        browser.sidebarDragStart = nil
                        browser.markDirty()
                    }
            )
    }
}


/// Over a tab whose page couldn't load: what went wrong, in plain words, and Try Again.
struct LoadErrorPage: View {
    let tab: Tab

    var body: some View {
        if let error = tab.loadError {
            VStack(spacing: Theme.Spacing.l) {
                Image(systemName: error.symbol)
                    .font(Theme.Fonts.display(32))
                    .fontWeight(.light)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityHidden(true)
                Text(error.title)
                    .font(Theme.Fonts.display(20))
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center)
                Text(error.detail)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                if let url = error.url {
                    Text(url.absoluteString).font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 380)
                }
                Button("Try Again") {
                    tab.loadError = nil
                    if let url = error.url { tab.load(url) } else { tab.webView?.reload() }
                }
                .buttonStyle(.key)
                .padding(.top, Theme.Spacing.s)
            }
            .padding(Theme.Spacing.xxl + Theme.Spacing.m)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.page)
            .clipShape(RoundedRectangle(cornerRadius: Layout.pageCorner, style: .continuous))
        }
    }
}

/// While picking a split partner (⇧⌘D) with the command bar closed: what's happening, and Cancel.
struct SplitPickBanner: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let base = browser.splitPick, browser.commandBar == nil {
            HStack(spacing: Theme.Spacing.l) {
                Image(systemName: "rectangle.split.2x1")
                    .font(Theme.Icons.font)
                    .foregroundStyle(Theme.mark(browser.space.color, scheme))
                Text("Click a tab to show next to “\(base.displayTitle)” — in any Space")
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Cancel") { browser.cancelSplitPick() }
                    .buttonStyle(.key)
            }
            .font(Theme.Fonts.body)
            .padding(.leading, Theme.Spacing.l + Theme.Spacing.xxs)
            .padding(.trailing, Theme.Spacing.s)
            .padding(.vertical, Theme.Spacing.s)
            .panelSurface(radius: Theme.Radius.panel, elevation: 1)
            .padding(.top, Theme.Spacing.l)
            .frame(maxWidth: 520)
            .transition(Theme.Motion.slide(.top))
        }
    }
}

/// A verification code found in Messages or Mail, with Fill and Copy (or, without Full Disk
/// Access, how to allow it).
struct CodePill: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    /// The code itself: row size, monospaced, semibold (built from Theme.Fonts).
    private static let codeFont = Theme.Fonts.rowEmphasis.monospaced().weight(.semibold)

    var body: some View {
        if let offer = browser.codeOffer, browser.visibleTabs.contains(where: { $0.id == offer.tabID }) {
            HStack(spacing: Theme.Spacing.l) {
                if let found = offer.found {
                    Image(systemName: found.source == "Mail" ? "envelope.fill" : "message.fill")
                        .font(Theme.Icons.font)
                        .foregroundStyle(Theme.mark(browser.space.color, scheme))
                    Text(found.code)
                        .font(Self.codeFont)
                        .foregroundStyle(Theme.text)
                    Text("from \(found.source)").font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                        .help(found.from)
                    // The deep (light-mode) mark keeps white text readable in both appearances.
                    Button("Fill") { browser.fillCode() }
                        .buttonStyle(.key(prominent: Theme.markFill(browser.space.color)))
                    Button("Copy") { browser.copyCode() }
                        .buttonStyle(.key)
                } else {
                    Image(systemName: "lock.fill").font(Theme.Icons.font).foregroundStyle(Theme.textSecondary)
                    Text("Allow Sail to read verification codes from Messages and Mail")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.text)
                    Button("Open Settings") { browser.openFullDiskAccessSettings() }
                        .buttonStyle(.key)
                }
                Button { browser.dismissCode() } label: {
                    Image(systemName: "xmark")
                        .font(Theme.Icons.font)
                        .frame(width: Theme.Icons.button - Theme.Spacing.s, height: Theme.Icons.button - Theme.Spacing.s)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.hover)
                .foregroundStyle(Theme.textSecondary)
                .help("Dismiss (Esc)")
                .accessibilityLabel("Dismiss")
            }
            .padding(.leading, Theme.Spacing.l + Theme.Spacing.xxs)
            .padding(.trailing, Theme.Spacing.s)
            .padding(.vertical, Theme.Spacing.s)
            .panelSurface(radius: Theme.Radius.panel, elevation: 1)
            .padding(.top, Theme.Spacing.l)
            .transition(Theme.Motion.slide(.top))
            .help(offer.needsAccess ? "System Settings → Privacy & Security → Full Disk Access → turn on Sail" : "")
        }
    }
}

/// The page's drop shadow, drawn by a plain rounded shape behind it. A shadow modifier on the page
/// itself made macOS redraw the shadow from the page's pixels on every frame the page changed
/// (costly on busy pages and benchmarks); this one is a fixed shape that never changes.
///
/// Keys: the page is a sheet lying on the desk. In dark mode its edge catches the light (a faint
/// lit rim, brighter along the top) over a crisp contact shadow and a soft drop below; in light
/// mode a hairline rim and a soft drop. `opacity` and `radius` set the soft drop.
struct PageShadow: View {
    let opacity: Double
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: Layout.pageCorner, style: .continuous)
        shape
            .fill(Theme.page)
            // The rim sits half a point outside the page, so it shows around the page's edge.
            .overlay {
                RoundedRectangle(cornerRadius: Layout.pageCorner + 1, style: .continuous)
                    .strokeBorder(
                        LinearGradient(colors: dark ? [Color.white.opacity(0.13), Color.white.opacity(0.04)]
                                                    : [Color.black.opacity(0.07), Color.black.opacity(0.11)],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
                    .padding(-1)
            }
            .shadow(color: .black.opacity(dark ? 0.5 : 0.08), radius: 0, y: 1)
            .shadow(color: .black.opacity(dark ? min(opacity * 2.4, 0.45) : opacity * 0.8), radius: radius * 2, y: radius)
    }
}
