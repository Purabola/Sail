import SwiftUI

/// Drag payload for tabs: "sail-tab:<uuid>".
enum TabDrag {
    static func payload(_ tab: Tab) -> String { "sail-tab:\(tab.id.uuidString)" }
    static func payload(_ folder: Folder) -> String { "sail-folder:\(folder.id.uuidString)" }

    @MainActor
    static func folder(from payload: String, in browser: Browser) -> Folder? {
        guard payload.hasPrefix("sail-folder:"), let id = UUID(uuidString: String(payload.dropFirst(12))) else { return nil }
        return browser.space.pinned.compactMap { node -> Folder? in
            if case .folder(let folder) = node, folder.id == id { folder } else { nil }
        }.first
    }

    @MainActor
    static func tab(from payload: String, in browser: Browser) -> Tab? {
        guard payload.hasPrefix("sail-tab:"), let id = UUID(uuidString: String(payload.dropFirst(9))) else { return nil }
        return browser.space.allTabs.first { $0.id == id }
    }
}

/// What can be dropped on the sidebar: a tab or folder being moved (its `TabDrag` text), or files
/// from Finder, which open as tabs where they're dropped. Files come first: Finder's drag also
/// carries the file's name as text.
enum SidebarDrop: Transferable {
    case text(String)
    case file(URL)

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (url: URL) in url.isFileURL ? SidebarDrop.file(url) : .text(url.absoluteString) })
        ProxyRepresentation(importing: { (text: String) in SidebarDrop.text(text) })
    }

    static func files(in items: [SidebarDrop]) -> [URL] {
        items.compactMap { if case .file(let url) = $0 { url } else { nil } }
    }

    static func text(in items: [SidebarDrop]) -> String? {
        items.lazy.compactMap { if case .text(let text) = $0 { text } else { nil } }.first
    }
}

extension View {
    /// Makes this view accept a dragged tab, or files from Finder, highlighting while one hovers over it.
    /// `offersSplit`: hovering a dragged tab here also shows targets to split it with this row's tab.
    func tabDropTarget(id: UUID, browser: Browser, offersSplit: Bool = false,
                       target: @escaping () -> DropTarget) -> some View {
        dropDestination(for: SidebarDrop.self) { items, _ in
            browser.dropTargetID = nil
            let files = SidebarDrop.files(in: items)
            if !files.isEmpty { return !browser.openFiles(files, at: target()).isEmpty }
            guard let payload = SidebarDrop.text(in: items) else { return false }
            if let tab = TabDrag.tab(from: payload, in: browser) {
                browser.move(tab, to: target())
                return true
            }
            // Folders only move among the top level of Pinned.
            if let folder = TabDrag.folder(from: payload, in: browser), case .pinned(nil, let index) = target() {
                browser.moveFolder(folder, to: index)
                return true
            }
            return false
        } isTargeted: { targeted in
            if targeted {
                browser.dropTargetID = id
                browser.splitOfferTabID = offersSplit ? id : nil
            } else if browser.dropTargetID == id { browser.dropTargetID = nil }
        }
    }
}

struct TabRow: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    let tab: Tab
    /// Where a tab dropped onto this row should go (just above it).
    let dropTarget: () -> DropTarget

    private var isSelected: Bool { tab.id == browser.space.selectedTabID }
    private var isHovering: Bool { tab.isHovered }
    /// A dragged tab can be dropped onto this one to split them (not onto itself or a tab already in a split).
    private var canOfferSplit: Bool {
        guard let dragging = browser.draggingTabID, dragging != tab.id else { return false }
        return browser.space.split(containing: tab) == nil
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Favicon(url: tab.url, isLoading: tab.isLoading, isStuck: tab.isLoadingStuck)
                // Faded while asleep, so you can see which tabs are using memory.
                .opacity(tab.isAwake ? 1 : 0.5)

            if browser.renamingID == tab.id {
                RenameField(id: tab.id) { browser.rename(tab, to: browser.renameText) }
            } else {
                Text(tab.displayTitle)
                    .font(Theme.Fonts.row)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if tab.customTitle == nil, tab.autoTitle != nil { AutoNamedMarker(tab: tab) }
            }
            HomeSpaceBadge(tab: tab)
            ClassBadge(tab: tab)
            Spacer(minLength: 0)

            if tab.isPlayingVideo && isHovering {
                RowButton(symbol: "pip.enter", help: "Picture in Picture") { tab.pictureInPicture(true) }
            }
            // Speaker on tabs that make sound or are muted (always visible, like Arc), and on hover
            // for any other tab, so a game can be muted before it makes a sound; click to mute.
            if tab.isAudible || tab.isMuted || isHovering {
                RowButton(symbol: tab.isMuted ? "speaker.slash.fill" : tab.isAudible ? "speaker.wave.2.fill" : "speaker.wave.2",
                          help: tab.isMuted ? "Unmute tab" : "Mute tab") { tab.setMuted(!tab.isMuted) }
            }
            if tab.isAwayFromPinnedURL && (isHovering || isSelected) {
                RowButton(symbol: "arrow.uturn.backward",
                          help: browser.homeSpace(of: tab)?.schoolClass(of: tab) == nil ? "Back to pinned page" : "Back to the class's page") {
                    browser.returnToPinnedURL(tab)
                }
            }
            if isHovering || isSelected {
                RowButton(symbol: tab.isPinned ? "minus" : "xmark", help: tab.isPinned ? "Unload tab" : "Close tab") {
                    browser.close(tab)
                }
            }
        }
        .padding(.horizontal, SidebarMetrics.inset)
        .frame(height: SidebarMetrics.tabHeight)
        .background {
            // The selected tab stands up as a key; the others lie flat and show a faint face on hover.
            if isSelected {
                KeySurface(raised: true)
            } else {
                RoundedRectangle(cornerRadius: Theme.Radius.key, style: .continuous)
                    .fill(isHovering ? Theme.hover : Color.clear)
            }
        }
        .animation(Theme.Motion.hover, value: isHovering)
        .animation(Theme.Motion.press, value: isSelected)
        .overlay(alignment: .top) { DropIndicator(visible: browser.dropTargetID == tab.id) }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { browser.startRename(tab) }
        .simultaneousGesture(TapGesture().onEnded {
            // A click on one of the row's buttons (e.g. − to unload) shouldn't also select the tab,
            // which would load it straight back.
            guard !HoverBackground.HoverView.isAnyHovered else { return }
            browser.select(tab)
        })
        .onHover { inside in
            if inside { browser.hoveredTabID = tab.id } else if browser.hoveredTabID == tab.id { browser.hoveredTabID = nil }
        }
        .draggable(TabDrag.payload(tab)) {
            // SwiftUI builds this preview when the drag starts, which is how Sail knows a drag began.
            let _ = DispatchQueue.main.async { browser.beginTabDrag(tab) }
            TabDragPreview(tab: tab, browser: browser)
        }
        .tabDropTarget(id: tab.id, browser: browser, offersSplit: canOfferSplit, target: dropTarget)
        .overlay(alignment: .trailing) {
            if browser.splitOfferTabID == tab.id, canOfferSplit { SplitOffer(base: tab) }
        }
        .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        Button("Rename…") { browser.startRename(tab) }
        if tab.customTitle != nil || tab.autoTitle != nil {
            Button("Use Page Title") { browser.usePageTitle(tab) }
        }
        if let item = browser.homeSpace(of: tab)?.schoolClass(of: tab) {
            Button("Remove from \(item.name)") { browser.removeFromClass(tab) }
        } else {
            Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") { browser.togglePin(tab) }
            if !browser.space.classes.isEmpty, tab.url != nil, browser.space.allTabs.contains(where: { $0 === tab }) {
                Menu("Add to Class") {
                    ForEach(browser.space.classes) { item in
                        Button { browser.addTab(tab, to: item) } label: { Label(item.name, systemImage: item.icon) }
                    }
                }
            }
        }
        if tab.isAwayFromPinnedURL {
            Button(browser.homeSpace(of: tab)?.schoolClass(of: tab) == nil ? "Back to Pinned Page" : "Back to Class Page") {
                browser.returnToPinnedURL(tab)
            }
        }
        Menu("Move to Folder") {
            ForEach(browser.space.pinned.compactMap { node -> Folder? in
                if case .folder(let folder) = node { folder } else { nil }
            }) { folder in
                Button(folder.name) { browser.move(tab, to: .pinned(folder: folder, index: folder.items.count)) }
            }
            Divider()
            Button("New Folder") {
                let folder = browser.newFolder()
                browser.move(tab, to: .pinned(folder: folder, index: 0))
            }
        }
        if browser.space.split(containing: tab) != nil {
            Button("Remove from Split View") { browser.removeFromSplit(tab) }
        } else if let current = browser.selectedTab, current !== tab,
                  (browser.currentSplit?.tabIDs.count ?? 1) < Browser.maxPanes {
            Button("Add to Split View") { browser.addToSplit(tab, alongside: current) }
        }
        Button(tab.isMuted ? "Unmute Tab" : "Mute Tab") { tab.setMuted(!tab.isMuted) }
        if tab.isPlayingVideo {
            Button("Picture in Picture") { tab.pictureInPicture(true) }
        }
        Button("Copy Link") {
            if let url = tab.url {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        }
        Divider()
        Button("Duplicate Tab") { browser.duplicate(tab) }
        if browser.spaces.count > 1 {
            Menu(browser.homeSpace(of: tab)?.schoolClass(of: tab) == nil ? "Move to Space" : "Open in Space") {
                ForEach(browser.spaces.filter { $0 !== browser.space }) { space in
                    Button { browser.move(tab, toSpace: space) } label: { Label(space.name, systemImage: space.icon) }
                }
            }
        }
        Divider()
        Button(tab.isPinned ? "Unload Tab" : "Close Tab") { browser.close(tab) }
        if !tab.isPinned, !browser.tabsBelow(tab).isEmpty {
            Button("Close Tabs Below") { browser.closeTabs(below: tab) }
        }
    }
}

struct FolderRow: View {
    @Environment(Browser.self) private var browser
    let folder: Folder

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: folder.isExpanded ? "folder" : "folder.fill")
                .font(Theme.Icons.font)
                .frame(width: SidebarMetrics.favicon)
                .foregroundStyle(Theme.textSecondary)
            if browser.renamingID == folder.id {
                RenameField(id: folder.id) { browser.rename(folder, to: browser.renameText) }
            } else {
                Text(folder.name).font(Theme.Fonts.row).foregroundStyle(Theme.text).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(Theme.Icons.small)
                .foregroundStyle(Theme.textTertiary)
                .rotationEffect(.degrees(folder.isExpanded ? 90 : 0))
        }
        .padding(.horizontal, SidebarMetrics.inset)
        .frame(height: SidebarMetrics.shortRow)
        .background { if browser.dropTargetID == folder.id { DropTargetFill(radius: Theme.Radius.key) } }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { browser.startRename(folder) }
        .onTapGesture {
            guard browser.renamingID != folder.id else { return }
            withAnimation(Theme.Motion.enter) { browser.toggleFolder(folder) }
        }
        // Dropping a tab on the folder puts it inside, at the end.
        .draggable(TabDrag.payload(folder)) {
            Label(folder.name, systemImage: "folder")
                .font(Theme.Fonts.row)
                .foregroundStyle(Theme.text)
                .padding(Theme.Spacing.s)
                .panelSurface(radius: Theme.Radius.control)
        }
        // A tab or file dropped on a folder goes inside it; a folder dropped here moves to this position.
        .dropDestination(for: SidebarDrop.self) { items, _ in
            browser.dropTargetID = nil
            let files = SidebarDrop.files(in: items)
            if !files.isEmpty {
                return !browser.openFiles(files, at: .pinned(folder: folder, index: folder.items.count)).isEmpty
            }
            guard let payload = SidebarDrop.text(in: items) else { return false }
            if let tab = TabDrag.tab(from: payload, in: browser) {
                browser.move(tab, to: .pinned(folder: folder, index: folder.items.count))
                return true
            }
            if let dragged = TabDrag.folder(from: payload, in: browser), dragged !== folder,
               let index = browser.space.pinned.firstIndex(where: { $0.id == folder.id }) {
                browser.moveFolder(dragged, to: index)
                return true
            }
            return false
        } isTargeted: { targeted in
            if targeted { browser.dropTargetID = folder.id } else if browser.dropTargetID == folder.id { browser.dropTargetID = nil }
        }
        .contextMenu {
            Button("Rename…") { browser.startRename(folder) }
            Button("Delete Folder (Keep Tabs)") { browser.deleteFolder(folder) }
        }
    }
}

/// Inline title editor. Enter saves, Escape cancels.
/// The small mark after a name Sail gave a tab opened from a link (TabNaming.swift). Its tooltip
/// says where the name came from and what the page calls itself.
struct AutoNamedMarker: View {
    let tab: Tab

    var body: some View {
        Image(systemName: "sparkle")
            .font(Theme.Icons.small)
            .imageScale(.small)
            .foregroundStyle(Theme.textSecondary)
            .help("Named by Sail from \(tab.autoTitleSource?.label ?? "the page"). The page calls itself “\(tab.title)”. Right-click → Use Page Title to go back.")
            .accessibilityLabel("Named automatically")
    }
}

struct RenameField: View {
    @Environment(Browser.self) private var browser
    @FocusState private var focused: Bool
    /// The tab or folder this field renames; it only saves if that's still the one being renamed.
    let id: UUID
    let commit: () -> Void

    var body: some View {
        TextField("Name", text: Bindable(browser).renameText)
            .textFieldStyle(.plain)
            .font(Theme.Fonts.row)
            .foregroundStyle(Theme.text)
            .focused($focused)
            .onSubmit { if browser.renamingID == id { commit() } }
            .onExitCommand { if browser.renamingID == id { browser.renamingID = nil } }
            .focusOnAppear($focused)
            .onChange(of: focused) { _, isFocused in
                // Clicking elsewhere saves, like Finder.
                if !isFocused && browser.renamingID == id { commit() }
            }
    }
}

/// Where a dragged tab will land: a thin line in the Space's colour (a mark).
struct DropIndicator: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    let visible: Bool
    var body: some View {
        Capsule()
            .fill(Theme.mark(browser.space.color, colorScheme))
            .frame(height: Theme.Spacing.xxs)
            .padding(.horizontal, Theme.Spacing.s)
            .offset(y: -1)
            .opacity(visible ? 1 : 0)
    }
}

/// A row or folder lit up as a drop target: a faint wash and an outline in the Space's colour.
struct DropTargetFill: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    var radius: CGFloat = Theme.Radius.key

    var body: some View {
        let mark = Theme.mark(browser.space.color, colorScheme)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(mark.opacity(colorScheme == .dark ? 0.16 : 0.12))
            .overlay { shape.strokeBorder(mark, lineWidth: 1) }
    }
}

struct RowButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Theme.Icons.small)
                .frame(width: SidebarMetrics.rowButton, height: SidebarMetrics.rowButton)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle(cornerRadius: Theme.Radius.small))
        .foregroundStyle(Theme.textSecondary)
        .help(help)
        .accessibilityLabel(sidebarAccessibilityName(help, symbol))
    }
}

/// The site's icon, or its first letter on a tile until the icon is known.
/// What follows the mouse while dragging a tab: just its icon, small, so the drop targets under it
/// (sidebar split targets, page edges) stay visible. The browser is passed in because a drag
/// preview is drawn outside the view tree and has no environment.
struct TabDragPreview: View {
    let tab: Tab
    let browser: Browser

    var body: some View {
        Group {
            if let image = browser.favicons.image(for: tab.url) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Text((tab.url?.host()?.replacingOccurrences(of: "www.", with: "") ?? "?").prefix(1).uppercased())
                    .font(Theme.Icons.small)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(width: SidebarMetrics.favicon, height: SidebarMetrics.favicon)
        .padding(Theme.Spacing.xs + 1)
        .panelSurface(radius: Theme.Radius.key)
    }
}

struct Favicon: View {
    @Environment(Browser.self) private var browser
    let url: URL?
    let isLoading: Bool
    /// Still loading after 10 s (Tab.isLoadingStuck): a still hourglass instead of the spinner,
    /// which would otherwise animate (and wake Sail) for as long as a page never finishes (PLAN.md §71).
    var isStuck = false

    var body: some View {
        ZStack {
            if isLoading && isStuck {
                Image(systemName: "hourglass")
                    .font(Theme.Icons.small)
                    .foregroundStyle(Theme.textSecondary)
                    .help("Still loading")
            } else if isLoading {
                ProgressView().controlSize(.mini)
            } else if let image = browser.favicons.image(for: url) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                let host = url?.host()?.replacingOccurrences(of: "www.", with: "") ?? "?"
                RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                    .fill(Theme.hairline)
                    .overlay {
                        Text(host.prefix(1).uppercased())
                            .font(Theme.Icons.small)
                            .foregroundStyle(Theme.textSecondary)
                    }
            }
        }
        .frame(width: SidebarMetrics.favicon, height: SidebarMetrics.favicon)
    }
}

/// Shown on a sidebar tab while another tab is dragged over it: drop on one of the two targets to
/// show both tabs in split view, side by side or stacked. Dropping on the rest of the row reorders.
private struct SplitOffer: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    let base: Tab

    var body: some View {
        HStack(spacing: Theme.Spacing.xxs) {
            target(.columns)
            target(.rows)
        }
        .padding(Theme.Spacing.xxs)
        .panelSurface(radius: Theme.Radius.key)
        .padding(.trailing, Theme.Spacing.xxs + 1)
        .transition(.opacity)
    }

    private func target(_ layout: SplitLayout) -> some View {
        let id = layout == .columns ? offerColumnsID : offerRowsID
        let targeted = browser.dropTargetID == id
        return HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: layout.symbol).font(Theme.Icons.font)
            if targeted { Text(layout.name).font(Theme.Fonts.caption) }
        }
        .foregroundStyle(targeted ? Theme.mark(browser.space.color, colorScheme) : Theme.textSecondary)
        .padding(.horizontal, Theme.Spacing.s + 1)
        .frame(height: Theme.Spacing.xxl + Theme.Spacing.xxs)
        // Lit in the Space's mark while the drag is over it; set into the panel otherwise.
        .background {
            if targeted { DropTargetFill(radius: Theme.Radius.control) } else { WellSurface(radius: Theme.Radius.control) }
        }
        .help(layout.name)
        .accessibilityLabel(layout.name)
        .animation(Theme.Motion.hover, value: targeted)
        .dropDestination(for: String.self) { items, _ in
            guard let payload = items.first, let tab = TabDrag.tab(from: payload, in: browser) else { return false }
            browser.addToSplit(tab, alongside: base, layout: layout)
            browser.draggingTabID = nil
            browser.splitOfferTabID = nil
            browser.dropTargetID = nil
            return true
        } isTargeted: { isOver in
            if isOver { browser.dropTargetID = id } else if browser.dropTargetID == id { browser.dropTargetID = nil }
        }
    }
}

private let offerColumnsID = UUID(uuidString: "00000000-0000-0000-0000-00000000E201")!
private let offerRowsID = UUID(uuidString: "00000000-0000-0000-0000-00000000E202")!

/// On a split pane borrowed from another Space: that Space's icon. The tab still lives there and
/// uses that Space's profile (cookies, logins); it's only shown in this split.
struct HomeSpaceBadge: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    let tab: Tab

    var body: some View {
        if !browser.space.allTabs.contains(where: { $0 === tab }),
           let home = browser.spaces.first(where: { $0.allTabs.contains { $0 === tab } }) {
            SidebarBadge(symbol: home.icon, color: Theme.mark(home.color, colorScheme))
                .help("From \(home.name) (\(home.profile.name) profile)")
                .accessibilityLabel("From \(home.name)")
        }
    }
}

/// A small icon badge after a row's title (home Space, class): the icon in its mark colour on a
/// key-coloured tile, so it reads on the desk and on the selected tab alike.
struct SidebarBadge: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(Theme.Icons.small)
            .imageScale(.small)
            .foregroundStyle(color)
            .padding(.vertical, Theme.Spacing.xxs)
            .padding(.horizontal, Theme.Spacing.xxs + 1)
            .background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
    }
}
