import SwiftUI

/// Sidebar sizes shared by its rows (Sidebar, TabRow, ClassSection), built from the
/// Theme tokens. Rows keep their old heights so nothing moves.
enum SidebarMetrics {
    /// A row's leading and trailing inset (10 pt).
    static let inset: CGFloat = Theme.Spacing.m + Theme.Spacing.xxs
    /// A tab row, the URL bar and media rows (34 pt).
    static let tabHeight: CGFloat = Theme.Spacing.rowHeight + Theme.Spacing.xs
    /// Folder, New Tab rows (32 pt).
    static let shortRow: CGFloat = Theme.Spacing.rowHeight + Theme.Spacing.xxs
    /// The favicon's square.
    static let favicon: CGFloat = Theme.Spacing.xl
    /// A small row button (−, ✕, mute).
    static let rowButton: CGFloat = Theme.Spacing.xl + Theme.Spacing.xs
}

/// Arc's sidebar, top to bottom: window buttons + navigation, URL bar, Pinned, Today, Space bar.
struct Sidebar: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            TopBar()
            URLBar()
            ScrollView {
                VStack(spacing: Theme.Spacing.xxs) {
                    PinnedSection()
                    ClassSection()
                    TodayDivider()
                    NewTabRow()
                    TodaySection()
                }
                .padding(.bottom, Theme.Spacing.m)
                .animation(Theme.Motion.enter, value: browser.space.today.map(\.id))
                .animation(Theme.Motion.enter, value: browser.space.pinnedTabs.map(\.id))
                .animation(Theme.Motion.space, value: browser.space.classRows.map(\.id))
                .animation(Theme.Motion.space, value: browser.space.shownClassID)
            }
            .scrollIndicators(.never)
            // Switching Spaces slides the list in from the direction of the new Space.
            .id(browser.space.id)
            .transition(.asymmetric(
                insertion: Theme.Motion.slide(browser.spaceSwitchForward ? .trailing : .leading),
                removal: .opacity))
            .animation(Theme.Motion.space, value: browser.space.id)
            // Outside the list, so it stays put when Spaces slide; it pushes the list up.
            FocusSidebarCard().focusPalette()
            MediaControls()
            SpaceBar()
        }
        .animation(Theme.Motion.enter, value: browser.focus?.id)
        .animation(Theme.Motion.enter, value: browser.focusSummary?.id)
        .animation(Theme.Motion.enter, value: browser.space.showsFocusStart)
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.bottom, Theme.Spacing.m)
        // Files dropped anywhere else in the sidebar open at the end of Today (rows and folders
        // take them where they're dropped). Tabs dropped between rows stay where they were.
        .contentShape(Rectangle())
        .dropDestination(for: SidebarDrop.self) { items, _ in
            browser.dropTargetID = nil
            let files = SidebarDrop.files(in: items)
            return !files.isEmpty && !browser.openFiles(files).isEmpty
        } isTargeted: { targeted in
            // Only a drag of files Sail opens lights the end of Today (not a folder, a tab or text).
            let dragged = NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self],
                                                                options: [.urlReadingFileURLsOnly: true]) as? [URL]
            if targeted, dragged?.contains(where: Browser.canShow(file:)) == true { browser.dropTargetID = todayEndID }
            else if !targeted, browser.dropTargetID == todayEndID { browser.dropTargetID = nil }
        }
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { browser.sidebarFrame = geometry.frame(in: .global) }
                    .onChange(of: geometry.frame(in: .global)) { _, frame in browser.sidebarFrame = frame }
            }
        }
    }
}

private struct TopBar: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let tab = browser.selectedTab
        HStack(spacing: Theme.Spacing.xxs) {
            // Space for the window's close/minimize/zoom buttons (acts like a title bar).
            TitleBarArea().frame(width: 70)
            IconButton(symbol: "sidebar.left", help: browser.help("Hide Sidebar", .toggleSidebar)) {
                browser.sidebarVisible.toggle()
                browser.sidebarPeek = false
            }
            // Empty space: drag to move the window, double-click to fill the screen.
            TitleBarArea()
            ExtensionButtons()
            IconButton(symbol: "arrow.left", help: browser.help("Back", .back), disabled: !(tab?.canGoBack ?? false)) { tab?.webView?.goBack() }
            IconButton(symbol: "arrow.right", help: browser.help("Forward", .forward), disabled: !(tab?.canGoForward ?? false)) { tab?.webView?.goForward() }
            IconButton(symbol: tab?.isLoading == true ? "xmark" : "arrow.clockwise", help: browser.help("Reload", .reload), disabled: tab == nil) {
                if tab?.isLoading == true { tab?.webView?.stopLoading() } else { tab?.webView?.reload() }
            }
        }
        .frame(height: Theme.Spacing.rowHeight)
        .padding(.top, Theme.Spacing.m)
    }
}

/// Shows the current site's domain. Click to edit (opens the command bar in place, like ⌘L).
private struct URLBar: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let tab = browser.selectedTab
        HStack(spacing: Theme.Spacing.s) {
            if tab?.url?.scheme == "https" {
                Image(systemName: "lock.fill")
                    .font(Theme.Icons.small)
                    .imageScale(.small)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityLabel("Secure connection")
            }
            Text(displayHost(tab?.url) ?? "Search or Enter URL…")
                .font(Theme.Fonts.row)
                .lineLimit(1)
                .foregroundStyle(tab == nil ? Theme.textSecondary : Theme.text)
            Spacer(minLength: Theme.Spacing.xs)
            if let tab, tab.url != nil {
                LoginMenu(tab: tab)
                BlockingMenu(tab: tab)
                RowButton(symbol: "link", help: browser.help("Copy Link", .copyURL)) { browser.copyCurrentURL() }
            }
        }
        .padding(.horizontal, SidebarMetrics.inset)
        .frame(height: SidebarMetrics.tabHeight)
        .wellSurface(radius: Theme.Radius.key)
        .contentShape(Rectangle())
        .onTapGesture { browser.commandBar = .editCurrent }
    }

    private func displayHost(_ url: URL?) -> String? {
        guard let host = url?.host() else { return url?.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

private struct PinnedSection: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let space = browser.space
        ForEach(Array(space.pinned.enumerated()), id: \.element.id) { index, node in
            switch node {
            case .tab(let tab):
                SidebarTab(tab: tab) { .pinned(folder: nil, index: index) }
            case .folder(let folder):
                FolderRow(folder: folder)
                if folder.isExpanded {
                    ForEach(Array(folder.items.enumerated()), id: \.element.id) { childIndex, child in
                        if case .tab(let tab) = child {
                            SidebarTab(tab: tab) { .pinned(folder: folder, index: childIndex) }
                                .padding(.leading, Theme.Spacing.l + Theme.Spacing.xxs)
                        }
                    }
                }
            }
        }
        // Drop zone after the last pinned item; also where you right-click to add a folder.
        Color.clear
            .frame(height: space.pinned.isEmpty ? Theme.Spacing.xxl + Theme.Spacing.xs : Theme.Spacing.l + Theme.Spacing.xxs)
            .overlay {
                if space.pinned.isEmpty {
                    Text(browser.dropTargetID == pinnedEndID ? "Drop to pin" : "Drag tabs here to pin")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .overlay(alignment: .top) { DropIndicator(visible: browser.dropTargetID == pinnedEndID && !space.pinned.isEmpty) }
            .contentShape(Rectangle())
            .tabDropTarget(id: pinnedEndID, browser: browser) { .pinned(folder: nil, index: browser.space.pinned.count) }
            .contextMenu {
                Button("New Folder") { browser.newFolder() }
                Divider()
                ClassMenuItems()
            }
    }
}

/// Fixed IDs for the drop zones that aren't rows.
private let pinnedEndID = UUID(uuidString: "00000000-0000-0000-0000-00000000E001")!
let todayStartID = UUID(uuidString: "00000000-0000-0000-0000-00000000E002")!
private let todayEndID = UUID(uuidString: "00000000-0000-0000-0000-00000000E003")!

/// The line between Pinned and Today, with Arc's "Clear" button.
private struct TodayDivider: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            if !browser.space.today.isEmpty {
                Button {
                    withAnimation(Theme.Motion.enter) { browser.clearToday() }
                } label: {
                    Label("Clear", systemImage: "arrow.down")
                        .labelStyle(.titleAndIcon)
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, Theme.Spacing.s)
                        .padding(.vertical, Theme.Spacing.xxs + 1)
                }
                .buttonStyle(HoverButtonStyle(cornerRadius: Theme.Radius.control))
                .help("Close all Today tabs")
            }
        }
        .padding(.horizontal, SidebarMetrics.inset)
        .frame(height: Theme.Spacing.xl + Theme.Spacing.s)
    }
}

private struct NewTabRow: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let hovering = browser.isNewTabRowHovered
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "plus")
                .font(Theme.Icons.font)
                .frame(width: SidebarMetrics.favicon)
            Text("New Tab").font(Theme.Fonts.row)
            Spacer()
        }
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, SidebarMetrics.inset)
        .frame(height: SidebarMetrics.shortRow)
        .background(hovering ? Theme.hover : Color.clear, in: RoundedRectangle(cornerRadius: Theme.Radius.key, style: .continuous))
        .animation(Theme.Motion.hover, value: hovering)
        .overlay(alignment: .bottom) { DropIndicator(visible: browser.dropTargetID == todayStartID).offset(y: Theme.Spacing.xxs) }
        .contentShape(Rectangle())
        .onTapGesture { browser.commandBar = .newTab }
        .onHover { inside in
            if inside { browser.hoveredTabID = todayStartID } else if browser.hoveredTabID == todayStartID { browser.hoveredTabID = nil }
        }
        // Dropping a pinned tab here unpins it to the top of Today.
        .tabDropTarget(id: todayStartID, browser: browser) { .today(index: 0) }
    }
}

private struct TodaySection: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        ForEach(Array(browser.space.today.enumerated()), id: \.element.id) { index, tab in
            SidebarTab(tab: tab) { .today(index: index) }
        }
        Color.clear
            .frame(height: Theme.Spacing.xxl + Theme.Spacing.xl)
            .overlay(alignment: .top) { DropIndicator(visible: browser.dropTargetID == todayEndID) }
            .contentShape(Rectangle())
            .tabDropTarget(id: todayEndID, browser: browser) { .today(index: browser.space.today.count) }
    }
}

/// A row per tab playing (or paused) audio that you're not looking at: play/pause, mute, and
/// click to go to it. Disappears when nothing is playing.
private struct MediaControls: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let visible = browser.visibleTabs
        let playing = browser.spaces.flatMap(\.allTabs).filter { tab in
            // Not a resting site's (its Play button would get around the block).
            (tab.isAudible || tab.isMediaPaused) && !visible.contains { $0 === tab } && tab.focusBlockedURL == nil
        }
        VStack(spacing: Theme.Spacing.xs) {
            ForEach(playing.prefix(2)) { tab in
                HStack(spacing: Theme.Spacing.m) {
                    Favicon(url: tab.url, isLoading: false)
                    Text(tab.displayTitle).lineLimit(1).font(Theme.Fonts.row).foregroundStyle(Theme.text)
                    Spacer(minLength: 0)
                    RowButton(symbol: tab.isMediaPaused ? "play.fill" : "pause.fill",
                              help: tab.isMediaPaused ? "Play" : "Pause") { tab.setPaused(!tab.isMediaPaused) }
                    RowButton(symbol: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                              help: tab.isMuted ? "Unmute" : "Mute") { tab.setMuted(!tab.isMuted) }
                }
                .padding(.horizontal, SidebarMetrics.inset)
                .frame(height: SidebarMetrics.tabHeight)
                .panelSurface(radius: Theme.Radius.key, elevation: 0)
                .contentShape(Rectangle())
                .onTapGesture {
                    if let space = browser.spaces.first(where: { $0.allTabs.contains { $0 === tab } }), space !== browser.space {
                        browser.switchSpace(to: space)
                    }
                    browser.select(tab)
                }
                .transition(Theme.Motion.slide(.bottom))
            }
        }
        .animation(Theme.Motion.enter, value: playing.map(\.id))
    }
}

/// Space icons along the bottom, plus a button to add one. Right-click a Space to edit it.
private struct SpaceBar: View {
    @Environment(Browser.self) private var browser
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            IconButton(symbol: "archivebox", help: browser.help("Archive", .archive)) { openWindow(id: "archive") }
            DownloadsButton()
            Spacer(minLength: 0)
            // Scrolls sideways once the Spaces don't fit the sidebar's width.
            ViewThatFits(in: .horizontal) {
                spaceButtons
                ScrollView(.horizontal) { spaceButtons }.scrollIndicators(.never)
            }
            Spacer(minLength: 0)
            IconButton(symbol: "plus", help: "New Space") { browser.newSpace() }
        }
        .frame(height: SidebarMetrics.shortRow)
    }

    private var spaceButtons: some View {
            HStack(spacing: Theme.Spacing.xs) {
            ForEach(Array(browser.spaces.enumerated()), id: \.element.id) { index, space in
                let isCurrent = space === browser.space
                Button { browser.switchSpace(to: space) } label: {
                    Image(systemName: space.icon)
                        .font(Theme.Icons.font)
                        .foregroundStyle(isCurrent ? Theme.mark(space.color, colorScheme) : Theme.textSecondary)
                        .frame(width: Theme.Icons.button, height: Theme.Icons.button)
                        // The current Space stands up as a raised key; the others lie flat.
                        .background { KeySurface(raised: isCurrent) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.hover)
                .help("\(space.name) (⌃\(index + 1))")
                .accessibilityLabel(space.name)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .contextMenu {
                    Button("Edit Space…") { browser.editingSpaceID = space.id }
                    Button("Move Left") { browser.moveSpace(space, by: -1) }.disabled(index == 0)
                    Button("Move Right") { browser.moveSpace(space, by: 1) }.disabled(index == browser.spaces.count - 1)
                    Divider()
                    Button("Delete Space…") { browser.confirmDeleteSpace(space) }.disabled(browser.spaces.count == 1)
                }
            }
            }
    }
}

struct IconButton: View {
    let symbol: String
    var help: String = ""
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Theme.Icons.font)
                .frame(width: Theme.Icons.button, height: Theme.Icons.button)
                .contentShape(Rectangle())
        }
        .buttonStyle(.hover)
        .foregroundStyle(disabled ? Theme.textTertiary : Theme.textSecondary)
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(sidebarAccessibilityName(help, symbol))
    }
}

/// The help text without its shortcut ("Back (⌘[)" → "Back"), as an icon button's spoken name.
func sidebarAccessibilityName(_ help: String, _ fallback: String) -> String {
    let name = help.components(separatedBy: " (").first ?? help
    return name.isEmpty ? fallback : name
}

/// A tab in the sidebar. Tabs in a split view are drawn once, together, where the first one sits.
struct SidebarTab: View {
    @Environment(Browser.self) private var browser
    let tab: Tab
    let dropTarget: () -> DropTarget

    var body: some View {
        let space = browser.space
        if let split = space.split(containing: tab) {
            let members = space.tabs(in: split)
            // Drawn where the first member the sidebar shows sits (one in a collapsed folder isn't).
            let firstInSidebar = space.shownTabs.first { member in members.contains { $0 === member } }
            if firstInSidebar === tab {
                SplitGroupRow(split: split, members: members)
            }
        } else {
            TabRow(tab: tab, dropTarget: dropTarget)
        }
    }
}

/// A split view in the sidebar, drawn the way it looks on screen: side by side → the tabs sit next
/// to each other in one row; stacked → one above the other; grid → two rows of two.
private struct SplitGroupRow: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    let split: SplitGroup
    let members: [Tab]

    var body: some View {
        let isShown = browser.currentSplit === split
        let layout = split.layout.effective(paneCount: members.count)
        let mark = Theme.mark(browser.space.color, colorScheme)
        VStack(spacing: Theme.Spacing.xxs) {
            switch layout {
            case .rows:
                ForEach(members) { tab in
                    // Drops onto a pane's row go where that tab sits in its own section.
                    TabRow(tab: tab) { browser.dropTarget(before: tab) }
                }
            case .columns:
                chipRow(members, isShown: isShown)
            case .grid:
                chipRow(Array(members.prefix(2)), isShown: isShown)
                chipRow(Array(members.dropFirst(2)), isShown: isShown)
            }
            if let dragging = browser.draggingTabID, members.count < Browser.maxPanes,
               !members.contains(where: { $0.id == dragging }), let first = members.first {
                let targeted = browser.dropTargetID == split.id
                Label("Add to split", systemImage: "plus.rectangle.on.rectangle")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(targeted ? mark : Theme.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: Theme.Icons.button)
                    .background {
                        if targeted { DropTargetFill(radius: Theme.Radius.key) } else { WellSurface(radius: Theme.Radius.key) }
                    }
                    .animation(Theme.Motion.hover, value: targeted)
                    .dropDestination(for: String.self) { items, _ in
                        guard let payload = items.first, let tab = TabDrag.tab(from: payload, in: browser) else { return false }
                        browser.addToSplit(tab, alongside: first)
                        return true
                    } isTargeted: { targeted in
                        if targeted { browser.dropTargetID = split.id; browser.splitOfferTabID = nil } else if browser.dropTargetID == split.id { browser.dropTargetID = nil }
                    }
            }
        }
        .padding(layout == .rows ? Theme.Spacing.xxs + 1 : 0)
        .background {
            if layout == .rows {
                // A stacked split: its rows inside one outline, marked with the Space's colour while on screen.
                RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                    .strokeBorder(isShown ? mark : Theme.hairline, lineWidth: 1.5)
            }
        }
        .padding(.vertical, layout == .rows ? Theme.Spacing.xxs : 0)
    }

    /// Tabs next to each other, separated by thin lines, sharing one row like a single tab.
    private func chipRow(_ tabs: [Tab], isShown: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                if index > 0 {
                    Rectangle().fill(Theme.hairline).frame(width: 1, height: Theme.Spacing.xl)
                }
                SplitChip(tab: tab, isFocused: isShown && tab === browser.selectedTab)
            }
        }
        .padding(Theme.Spacing.xxs)
        .frame(height: SidebarMetrics.tabHeight + Theme.Spacing.xxs)
        .background {
            // On screen: the split stands up as one key, like a selected tab. Otherwise an outline.
            if isShown {
                KeySurface(raised: true)
            } else {
                RoundedRectangle(cornerRadius: Theme.Radius.key, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            }
        }
    }
}

/// One tab inside a side-by-side or grid split row: icon and a short title. Click to focus that
/// pane; right-click for rename, remove from split, close. Drag it like any tab.
private struct SplitChip: View {
    @Environment(Browser.self) private var browser
    let tab: Tab
    let isFocused: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Favicon(url: tab.url, isLoading: tab.isLoading, isStuck: tab.isLoadingStuck)
                .opacity(tab.isAwake ? 1 : 0.5)
            if browser.renamingID == tab.id {
                RenameField(id: tab.id) { browser.rename(tab, to: browser.renameText) }
            } else {
                Text(tab.displayTitle)
                    .font(Theme.Fonts.row)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            HomeSpaceBadge(tab: tab)
        }
        .padding(.horizontal, Theme.Spacing.s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        // The focused pane's half of the key sits a little lower (pressed in).
        .background(isFocused ? Theme.keyPressed : Color.clear,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { browser.select(tab) }
        .help(tab.displayTitle)
        .draggable(TabDrag.payload(tab)) {
            let _ = DispatchQueue.main.async { browser.beginTabDrag(tab) }
            TabDragPreview(tab: tab, browser: browser)
        }
        .onHover { inside in
            if inside { browser.hoveredTabID = tab.id } else if browser.hoveredTabID == tab.id { browser.hoveredTabID = nil }
        }
        .contextMenu {
            Button("Rename…") { browser.startRename(tab) }
            Button("Remove from Split View") { browser.removeFromSplit(tab) }
            let next = (browser.space.split(containing: tab)?.layout ?? .columns)
                .next(paneCount: browser.space.split(containing: tab)?.tabIDs.count ?? 2)
            Button("Switch to \(next.name)") {
                browser.select(tab)
                browser.toggleSplitLayout()
            }
            Divider()
            Button(tab.isPinned ? "Unload Tab" : "Close Tab") { browser.close(tab) }
        }
    }
}

/// Shield in the URL bar: turn ad/tracker blocking off for a site that breaks with it.
private struct BlockingMenu: View {
    @Environment(Browser.self) private var browser
    let tab: Tab

    var body: some View {
        let _ = browser.blockerRevision
        let allowed = browser.blocker.isAllowed(tab.url)
        let site = ContentBlocker.siteKey(tab.url) ?? "this site"
        let help = allowed ? "Ad and tracker blocking is off for \(site)" : "Ads and trackers are blocked"
        Menu {
            Button(allowed ? "Turn Blocking Back On for \(site)" : "Turn Off Blocking for \(site)") {
                browser.blocker.setAllowed(!allowed, for: tab.url)
                tab.webView?.reload()
            }
        } label: {
            Image(systemName: allowed ? "shield.slash" : "checkmark.shield")
                .font(Theme.Icons.small)
                .foregroundStyle(allowed ? Theme.warning : Theme.textSecondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(help)
        .accessibilityLabel(help)
    }
}
