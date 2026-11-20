import AppKit
import WebKit
import SwiftUI

/// Where a dragged tab lands in the sidebar.
enum DropTarget {
    /// Today section, before the tab at `index` (or at the end if `index` is past the last tab).
    case today(index: Int)
    /// Pinned section: at the root (`folder` nil) or inside a folder, before `index`.
    case pinned(folder: Folder?, index: Int)
    /// A class's sites (the section below Pinned), before `index`.
    case classSite(SchoolClass, index: Int)
}

/// Sidebar organizing: moving tabs, folders, renaming, Spaces, profiles.
/// Every change ends in `markDirty()` so it's saved.
extension Browser {

    // MARK: Moving tabs (drag and drop, pin/unpin)

    func move(_ tab: Tab, to target: DropTarget) {
        let space = self.space
        if case .classSite(let item, let index) = target {
            addTab(tab, to: item, at: index)
            return
        }
        guard let source = location(of: tab, in: space) else { return }
        var index: Int
        switch target {
        case .today(let i), .pinned(_, let i), .classSite(_, let i): index = i
        }
        // Removing from the same list first shifts later positions up by one.
        if source.sameList(as: target), source.index < index { index -= 1 }
        space.remove(tab, keepSplit: true)

        switch target {
        case .today:
            if case .schoolClass = source.list { tab.lastActive = .now }  // not archived the moment it lands
            tab.pinnedURL = nil
            space.today.insert(tab, at: min(max(index, 0), space.today.count))
        case .pinned(let folder, _):
            if tab.pinnedURL == nil { tab.pinnedURL = tab.url }
            if let folder {
                folder.items.insert(.tab(tab), at: min(max(index, 0), folder.items.count))
            } else {
                space.pinned.insert(.tab(tab), at: min(max(index, 0), space.pinned.count))
            }
        case .classSite:
            break  // handled above
        }
        markDirty()
    }

    /// The drop position just above `tab`, wherever it is.
    func dropTarget(before tab: Tab) -> DropTarget {
        guard let location = location(of: tab, in: space) else { return .today(index: space.today.count) }
        switch location.list {
        case .today: return .today(index: location.index)
        case .pinnedRoot: return .pinned(folder: nil, index: location.index)
        case .folder(let id):
            let folder = space.pinned.compactMap { node -> Folder? in
                if case .folder(let f) = node, f.id == id { f } else { nil }
            }.first
            return .pinned(folder: folder, index: location.index)
        case .schoolClass(let id):
            guard let item = space.classes.first(where: { $0.id == id }) else { return .today(index: space.today.count) }
            return .classSite(item, index: location.index)
        }
    }

    func togglePin(_ tab: Tab) {
        // A class's site isn't unpinned by a stray shortcut; "Remove from <class>" takes it out.
        if let item = homeSpace(of: tab)?.schoolClass(of: tab) {
            showToast("\(tab.displayTitle) is a \(item.name) site", symbol: item.icon)
            return
        }
        tab.isPinned ? unpin(tab) : pin(tab)
    }

    /// For pinned tabs that navigated away: go back to the pinned page.
    func returnToPinnedURL(_ tab: Tab) {
        guard let pinnedURL = tab.pinnedURL else { return }
        tab.load(pinnedURL)
        if selectedTab !== tab { select(tab) }
    }

    /// The "Clear" button above Today: archives every Today tab (restore them from the Archive).
    func clearToday() {
        let space = self.space
        let wasShowingToday = space.today.contains { $0.id == space.selectedTabID }
        for tab in space.today {
            recentlyClosed.append((tab.record, space.id))  // so ⇧⌘T brings them back too
            archive(tab, from: space)
        }
        if recentlyClosed.count > 20 { recentlyClosed.removeFirst(recentlyClosed.count - 20) }
        // Pinned tabs don't open by themselves: with Today empty, show the "No tab open" page.
        if wasShowingToday { activate(nil) }
        saveArchive()
    }

    /// ⇧⌘T: reopen the most recently closed tab, in the Space it came from. After a relaunch (or
    /// once those run out) it brings back the most recently archived tab instead.
    func reopenClosedTab() {
        guard let (record, spaceID) = recentlyClosed.popLast() else {
            if let entry = archive.last { restore(entry) }
            return
        }
        guard let target = spaces.first(where: { $0.id == spaceID }) ?? spaces.first else { return }
        // A tab removed by Clear is also in the Archive; take it out there so it isn't listed twice.
        if archive.contains(where: { $0.id == record.id }) {
            archive.removeAll { $0.id == record.id }
            saveArchive()
        }
        if target !== space { switchSpace(to: target) }
        let tab = makeTab(record: record, in: target)
        target.today.append(tab)
        extensions.controller.didOpenTab(tab)
        activate(tab)
    }

    /// ⌘1…⌘8 pick that tab in sidebar order; ⌘9 picks the last one.
    func selectTab(number: Int) {
        let tabs = space.orderedTabs
        guard !tabs.isEmpty else { return }
        let tab = number >= 9 ? tabs.last! : (tabs.indices.contains(number - 1) ? tabs[number - 1] : nil)
        if let tab { select(tab) }
    }

    /// Closes the peeked sidebar once the mouse has left it and nothing in it is in use
    /// (a rename, a drag, the downloads list, or a context menu opened near it).
    func endPeekWhenIdle() {
        Task { @MainActor in
            while sidebarPeek {
                try? await Task.sleep(for: .milliseconds(350))
                let busy = peekHovering || renamingID != nil || dropTargetID != nil || downloads.isShowingList || focusMenuOpen
                var mouseNearSidebar = false
                if let window = NSApp.mainWindow {
                    mouseNearSidebar = NSEvent.mouseLocation.x - window.frame.minX < 262
                        && window.frame.contains(NSEvent.mouseLocation)
                }
                if !busy && !mouseNearSidebar {
                    sidebarPeek = false
                }
            }
        }
    }

    /// Hides the close/minimize/zoom buttons while the sidebar is hidden (they'd sit on the page).
    func updateWindowButtons() {
        let show = sidebarVisible || sidebarPeek
        for window in NSApp.windows where window.isBrowserWindow {
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(kind)?.isHidden = !show
            }
        }
    }

    /// ⌘W: the "Close Tab" menu item wins the shortcut in every window, so route it here: other
    /// windows (Settings, History, Passwords, Archive…) close themselves.
    func closeFrontmost() {
        if linkPeek != nil, NSApp.keyWindow?.isBrowserWindow != false {
            closePeek()  // a Peek over the page closes first, never the tab under it (PLAN.md 60)
        } else if editingSpaceID != nil {
            editingSpaceID = nil  // the Space editor is a sheet on the browser window
        } else if focusSetup != nil, NSApp.keyWindow?.isBrowserWindow != false {
            focusSetup = nil  // Start Focus sheet: close it, never a tab hidden behind it
        } else if focusChallenge != nil, NSApp.keyWindow?.isBrowserWindow != false {
            return  // the challenge covers the window: no tab closes behind it (Esc is Never mind)
        } else if let key = NSApp.keyWindow, !key.isBrowserWindow,
                  let tab = allTabs.first(where: { $0.webView?.window === key }) {
            close(tab)  // a video's full-screen window (WebKit's): ⌘W closes its tab, as in Safari
        } else if let key = NSApp.keyWindow, key.sheetParent?.isBrowserWindow == true {
            key.cancelOperation(nil)  // a sheet on the browser window (upload chooser, Finder): end it, never close a tab
        } else if let key = NSApp.keyWindow, !key.isBrowserWindow, key.sheetParent == nil {
            key.performClose(nil)
        } else if let key = NSApp.keyWindow, let parent = key.sheetParent, !parent.isBrowserWindow {
            // A sheet on Settings (Add/Edit Keyword…): close the sheet, never a tab behind it.
            if keywordEditing.isOpen { keywordEditing.isOpen = false } else { parent.endSheet(key) }
        } else {
            closeSelected()
        }
    }

    /// Asks before deleting a Space, since its pinned tabs and folders can't be brought back.
    func confirmDeleteSpace(_ space: Space) {
        guard spaces.count > 1 else { return }
        let alert = NSAlert()
        alert.messageText = "Delete \"\(space.name)\"?"
        alert.informativeText = space.classes.isEmpty
            ? "Its pinned tabs, folders and Today tabs will be closed. This can't be undone."
            : "Its pinned tabs, folders, Today tabs and classes (with their times and sites) will be closed. This can't be undone."
        alert.addButton(withTitle: "Delete Space")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn {
            if editingSpaceID == space.id { editingSpaceID = nil }
            deleteSpace(space)
        }
    }

    func copyCurrentURL() {
        guard let url = selectedTab?.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        showToast("Link copied")
    }

    func showToast(_ message: String, symbol: String = "checkmark.circle.fill") {
        toastTask?.cancel()
        toastSymbol = symbol
        toast = message
        toastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }

    // MARK: Folders

    @discardableResult
    func newFolder() -> Folder {
        let folder = Folder(name: "New Folder")
        space.pinned.append(.folder(folder))
        startRename(folder)
        markDirty()
        return folder
    }

    /// Deleting a folder keeps its tabs: they move up to where the folder was.
    func deleteFolder(_ folder: Folder) {
        let space = self.space
        guard let index = space.pinned.firstIndex(where: { $0.id == folder.id }) else { return }
        space.pinned.remove(at: index)
        space.pinned.insert(contentsOf: folder.items, at: index)
        markDirty()
    }

    /// Moves a folder to `index` among the top-level Pinned items.
    func moveFolder(_ folder: Folder, to index: Int) {
        let space = self.space
        guard let from = space.pinned.firstIndex(where: { $0.id == folder.id }) else { return }
        let node = space.pinned.remove(at: from)
        let target = from < index ? index - 1 : index
        space.pinned.insert(node, at: min(max(target, 0), space.pinned.count))
        markDirty()
    }

    /// Opens a link in a new Today tab right after the tab it came from. In the background the new
    /// tab stays asleep (no memory used) until you look at it.
    func openLink(_ url: URL, from source: Tab?, inBackground: Bool) {
        guard inBackground else {
            let tab = open(url)
            noteOpenedFromLink(tab, source: source, url: url)
            return
        }
        let space = self.space
        let tab = makeTab(url: url, in: space)
        noteOpenedFromLink(tab, source: source, url: url)
        if let source, let index = space.today.firstIndex(where: { $0 === source }) {
            space.today.insert(tab, at: index + 1)
        } else {
            space.today.append(tab)
        }
        extensions.controller.didOpenTab(tab)
        markDirty()
    }

    /// A page opened a new window: a tab right after the page's own, using the web view WebKit set up.
    func openPopup(_ url: URL?, from source: Tab?, configuration: WKWebViewConfiguration,
                   inBackground: Bool) -> WKWebView? {
        let space = self.space
        let tab = makeTab(url: url ?? URL(string: "about:blank")!, in: space)
        tab.opener = source
        tab.openedAsPopupAt = .now
        noteOpenedFromLink(tab, source: source, url: url)
        if let source, let index = space.today.firstIndex(where: { $0 === source }) {
            space.today.insert(tab, at: index + 1)
        } else {
            space.today.append(tab)
        }
        let webView = tab.wakeAsPopup(configuration: configuration)
        extensions.controller.didOpenTab(tab)
        if !inBackground { activate(tab) }
        markDirty()
        return webView
    }

    // MARK: Tab actions

    /// Moves a tab to another Space's Today. It's rebuilt there, so it uses that Space's profile
    /// (cookies, logins); its back/forward history comes along.
    func move(_ tab: Tab, toSpace target: Space) {
        guard let source = spaces.first(where: { $0.allTabs.contains { $0 === tab } }), source !== target else { return }
        // A class's site stays in its class; the other Space gets its own copy.
        if source.schoolClass(of: tab) != nil, let url = tab.url {
            open(url, inSpace: target)
            return
        }
        var record = tab.record
        record.lastActive = .now
        if tab.isPinned { record.pinnedURL = nil }
        close(tab, discard: true)
        if tab.isPinned { source.remove(tab) }  // close() only unloads pinned tabs
        let moved = makeTab(record: record, in: target)
        target.today.append(moved)
        extensions.controller.didOpenTab(moved)
        showToast("Moved to \(target.name)")
        markDirty()
    }

    /// Opens a link in another Space's Today (with that Space's profile), without leaving this one.
    func open(_ url: URL, inSpace target: Space) {
        let tab = makeTab(url: url, in: target)
        target.today.append(tab)
        extensions.controller.didOpenTab(tab)
        showToast("Opened in \(target.name)")
        markDirty()
    }

    /// Moves the selected tab to Space `number` (⌃⇧1–9).
    func moveSelectedTab(toSpaceNumber number: Int) {
        guard let tab = selectedTab, spaces.indices.contains(number - 1) else { return }
        move(tab, toSpace: spaces[number - 1])
    }

    /// A copy of the tab right after it, with the same back/forward history.
    func duplicate(_ tab: Tab) {
        let space = self.space
        var record = tab.record
        record.id = UUID()
        record.customTitle = nil
        record.pinnedURL = nil
        record.lastActive = .now
        let copy = makeTab(record: record, in: space)
        if let index = space.today.firstIndex(where: { $0 === tab }) {
            space.today.insert(copy, at: index + 1)
        } else {
            space.today.insert(copy, at: 0)
        }
        extensions.controller.didOpenTab(copy)
        activate(copy)
        markDirty()
    }

    /// Today tabs below this one.
    func tabsBelow(_ tab: Tab) -> [Tab] {
        guard let index = space.today.firstIndex(where: { $0 === tab }) else { return [] }
        return Array(space.today[(index + 1)...])
    }

    func closeTabs(below tab: Tab) {
        tabsBelow(tab).forEach { close($0) }
    }

    /// Called when SwiftUI builds a tab's drag preview. SwiftUI may do that ahead of time (e.g. just
    /// from hovering), so a drag only counts once the mouse button is held and has moved a few points;
    /// drop zones for split view then show until the button is released.
    func beginTabDrag(_ tab: Tab) {
        guard dragWatchTabID != tab.id, NSEvent.pressedMouseButtons & 1 != 0 else { return }
        dragWatchTabID = tab.id
        let start = NSEvent.mouseLocation
        Task { @MainActor in
            while NSEvent.pressedMouseButtons & 1 != 0 {
                let now = NSEvent.mouseLocation
                if draggingTabID == nil, hypot(now.x - start.x, now.y - start.y) > 6 {
                    draggingTabID = tab.id
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
            try? await Task.sleep(for: .milliseconds(150))  // let the drop handler run first
            draggingTabID = nil
            dropTargetID = nil
            splitOfferTabID = nil
            dragWatchTabID = nil
        }
    }

    func toggleFolder(_ folder: Folder) {
        folder.isExpanded.toggle()
        markDirty()
    }

    /// Opens the folder holding `tab`, so its row is in the sidebar (a tab in a collapsed folder
    /// has none: once you switch away, there'd be no way back to it).
    func reveal(_ tab: Tab) {
        for node in space.pinned {
            if case .folder(let folder) = node, !folder.isExpanded, folder.items.contains(where: { $0.id == tab.id }) {
                folder.isExpanded = true
                markDirty()
            }
        }
        // A site of a class not on screen: show that class.
        // (Not when it has a row anyway, or its split is drawn elsewhere.)
        let shown = space.shownTabs
        let splitShown = space.split(containing: tab).map { space.tabs(in: $0).contains { pane in shown.contains { $0 === pane } } } ?? false
        if let item = space.schoolClass(of: tab), space.shownClassID != item.id, !shown.contains(where: { $0 === tab }), !splitShown,
           !space.classSchedule.paused {
            showClass(item)
        }
    }

    // MARK: Renaming

    /// An empty name puts the page's own title back.
    func rename(_ tab: Tab, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Confirming an automatic name unchanged keeps it automatic; anything else is yours.
        if !trimmed.isEmpty, trimmed == tab.autoTitle {
            renamingID = nil
            return
        }
        tab.customTitle = trimmed.isEmpty || trimmed == tab.title ? nil : trimmed
        tab.naming = nil
        renamingID = nil
        markDirty()
    }

    func rename(_ folder: Folder, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { folder.name = trimmed }
        renamingID = nil
        markDirty()
    }

    // MARK: Spaces and profiles

    static let spaceColors = ["#5856D6", "#30B0C7", "#34C759", "#FF9500", "#FF2D55", "#AF52DE", "#A2845E", "#8E8E93"]

    /// ⌃1…⌃9
    func switchSpace(number: Int) {
        guard spaces.indices.contains(number - 1) else { return }
        switchSpace(to: spaces[number - 1])
    }

    @discardableResult
    func newSpace() -> Space {
        let used = Set(spaces.map(\.colorHex))
        let color = Self.spaceColors.first { !used.contains($0) } ?? Self.spaceColors[spaces.count % Self.spaceColors.count]
        let space = Space(id: UUID(), name: "New Space", icon: "sparkle", colorHex: color,
                          profile: self.space.profile, archiveAfter: settings.defaultArchive)
        spaces.append(space)
        switchSpace(to: space)
        editingSpaceID = space.id
        return space
    }

    /// Closes the Space's tabs and removes it. The last Space can't be deleted.
    func deleteSpace(_ space: Space) {
        guard spaces.count > 1, let index = spaces.firstIndex(where: { $0 === space }) else { return }
        if space === self.space {
            switchSpace(to: spaces[index == 0 ? 1 : index - 1])
        }
        for tab in space.allTabs {
            tab.sleep()
            extensions.controller.didCloseTab(tab)
        }
        spaces.remove(at: index)
        markDirty()
    }

    func moveSpace(_ space: Space, by offset: Int) {
        guard let index = spaces.firstIndex(where: { $0 === space }) else { return }
        let target = index + offset
        guard spaces.indices.contains(target) else { return }
        spaces.swapAt(index, target)
        markDirty()
    }

    /// Changing a Space's profile reloads its open tabs, since cookies and logins change with it.
    func setProfile(_ profile: Profile, for space: Space) {
        guard space.profile !== profile else { return }
        space.profile = profile
        for tab in space.allTabs where tab.isAwake {
            tab.sleep()
        }
        if space === self.space { visibleTabs.forEach { $0.wake() } }
        markDirty()
    }

    /// A profile can be deleted when no Space uses it. Its cookies, logins, site data and history go too.
    func canDelete(_ profile: Profile) -> Bool {
        profiles.count > 1 && !spaces.contains { $0.profile === profile }
    }

    func deleteProfile(_ profile: Profile) {
        guard canDelete(profile) else { return }
        profiles.removeAll { $0 === profile }
        histories[profile.id]?.clear()
        histories[profile.id] = nil
        try? FileManager.default.removeItem(at: store.directory.appendingPathComponent("history-\(profile.id.uuidString).json"))
        let id = profile.id
        Task { await Self.removeDataStore(id) }
        markDirty()
    }

    /// Removes a profile's on-disk site data. WebKit refuses while the store is still in use (a
    /// page that was using it may take a moment to go away), so it tries again for a while.
    @discardableResult
    static func removeDataStore(_ id: UUID, attempts: Int = 6) async -> Bool {
        for attempt in 1...attempts {
            do {
                try await WKWebsiteDataStore.remove(forIdentifier: id)
                return true
            } catch {
                guard attempt < attempts else {
                    print("[profiles] could not remove site data \(id.uuidString): \(error.localizedDescription)")
                    return false
                }
                try? await Task.sleep(for: .seconds(Double(attempt)))  // 1 s, 2 s, 3 s…
            }
        }
        return false
    }

    /// Site data on disk that belongs to no profile: profiles deleted before removal retried, and
    /// old test runs. Only stores WebKit lists are candidates; live profiles are never included.
    nonisolated static func orphanedDataStores(_ all: [UUID], keeping live: Set<UUID>) -> [UUID] {
        all.filter { !live.contains($0) }
    }

    /// At launch, removes site data left by profiles that no longer exist. Only when this launch
    /// read state.json itself: never in test runs, on first launch, or when state.json couldn't
    /// be read (its profile list might be missing some). A store in use can't be removed and is
    /// left for next time.
    func removeOrphanedDataStores() {
        let env = ProcessInfo.processInfo.environment
        guard env["SAIL_STATE_DIR"] == nil, env["SAIL_TEST_STORE_ID"] == nil, env["SAIL_BENCH_URLS"] == nil,
              store.loadedStateFile, store.unreadableBackup == nil else { return }
        Task {
            try? await Task.sleep(for: .seconds(10))  // out of the way of launch
            let all = await WKWebsiteDataStore.allDataStoreIdentifiers
            // The current list, so a profile made in the meantime is kept.
            let orphans = Self.orphanedDataStores(all, keeping: Set(profiles.map(\.id)))
            for id in orphans {
                do {
                    try await WKWebsiteDataStore.remove(forIdentifier: id)
                    print("[profiles] removed leftover site data \(id.uuidString)")
                } catch {
                    print("[profiles] left site data \(id.uuidString): \(error.localizedDescription)")
                }
            }
        }
    }

    @discardableResult
    func newProfile(named name: String) -> Profile {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = Profile(record: ProfileRecord(id: UUID(), name: trimmed.isEmpty ? "Profile \(profiles.count + 1)" : trimmed))
        profile.setPreventsCrossSiteTracking(settings.preventCrossSiteTracking)
        profiles.append(profile)
        markDirty()
        return profile
    }

    // MARK: Helpers

    fileprivate func location(of tab: Tab, in space: Space) -> TabLocation? {
        if let i = space.today.firstIndex(where: { $0 === tab }) { return TabLocation(list: .today, index: i) }
        if let i = space.pinned.firstIndex(where: { $0.id == tab.id }) { return TabLocation(list: .pinnedRoot, index: i) }
        for node in space.pinned {
            if case .folder(let folder) = node, let i = folder.items.firstIndex(where: { $0.id == tab.id }) {
                return TabLocation(list: .folder(folder.id), index: i)
            }
        }
        for item in space.classes {
            if let i = item.tabs.firstIndex(where: { $0 === tab }) { return TabLocation(list: .schoolClass(item.id), index: i) }
        }
        return nil
    }
}

fileprivate struct TabLocation {
    enum List: Equatable {
        case today, pinnedRoot, folder(UUID), schoolClass(UUID)
    }
    let list: List
    let index: Int

    func sameList(as target: DropTarget) -> Bool {
        switch target {
        case .today: list == .today
        case .pinned(nil, _): list == .pinnedRoot
        case .pinned(let folder?, _): list == .folder(folder.id)
        case .classSite(let item, _): list == .schoolClass(item.id)
        }
    }
}
