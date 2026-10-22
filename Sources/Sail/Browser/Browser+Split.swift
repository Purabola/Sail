import AppKit
import WebKit

/// Split view: 2–4 tabs side by side. The selected tab is the focused pane.
extension Browser {
    static let maxPanes = 4

    var currentSplit: SplitGroup? {
        selectedTab.flatMap { space.split(containing: $0) }
    }

    var canAddPane: Bool {
        selectedTab != nil && (currentSplit?.tabIDs.count ?? 1) < Self.maxPanes
    }

    /// ⇧⌘D: pick or search a page for a new pane next to the current one.
    func startSplit() {
        guard canAddPane else { return }
        splitBase = selectedTab
        commandBar = .split
    }

    /// Shows `tab` next to `base`, creating a split or adding a pane to `base`'s split.
    /// A new split uses `layout`; adding to an existing split keeps its layout.
    func addToSplit(_ tab: Tab, alongside base: Tab, first: Bool = false, layout: SplitLayout = .columns) {
        guard tab !== base else { return }
        let space = self.space
        if let existing = space.split(containing: base) {
            guard existing.tabIDs.count < Self.maxPanes, !existing.tabIDs.contains(tab.id) else { return }
            space.removeFromSplit(tab)
            if first { existing.tabIDs.insert(tab.id, at: 0) } else { existing.tabIDs.append(tab.id) }
        } else {
            space.removeFromSplit(tab)
            space.splits.append(SplitGroup(tabIDs: first ? [tab.id, base.id] : [base.id, tab.id], layout: layout))
        }
        activate(tab)
    }

    /// Takes a pane out of its split (the tab stays in the sidebar).
    func removeFromSplit(_ tab: Tab) {
        let mates = space.split(containing: tab).map { space.tabs(in: $0).filter { $0 !== tab } } ?? []
        space.removeFromSplit(tab)
        // If the focused pane left, focus a remaining pane so the rest of the split stays on screen.
        if tab === selectedTab, let next = mates.first { activate(next) }
        markDirty()
    }

    /// Cycles side by side → stacked (→ grid with four panes).
    func toggleSplitLayout() {
        guard let split = currentSplit else { return }
        split.layout = split.layout.next(paneCount: split.tabIDs.count)
        markDirty()
    }

    /// Sail's Space and tab switching shortcuts are handled before the page sees the key. When a
    /// page has keyboard focus, WebKit offers it every key first and is meant to hand back the ones
    /// the page doesn't use, but sometimes it keeps them, so ⌃2 etc. would randomly do nothing.
    /// Only these navigation shortcuts are claimed; everything else (⌘Z, ⌘B in Google Docs…) still
    /// goes to the page first. Only in the browser window, not in Settings, Archive, etc.
    func installShortcutMonitor() {
        guard shortcutMonitor == nil else { return }
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = event.window, window.isBrowserWindow, window.attachedSheet == nil,
                  window.isMainWindow else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            // Esc twice in a row leaves full screen (like Arc). One Esc stays with the page.
            if event.keyCode == 53, modifiers.isEmpty, !event.isARepeat, window.styleMask.contains(.fullScreen) {
                let now = event.timestamp
                if now - lastEscapeTime < 0.5 {
                    lastEscapeTime = 0
                    window.toggleFullScreen(nil)
                    return nil
                }
                lastEscapeTime = now
            }
            let key = event.charactersIgnoringModifiers ?? ""
            if let number = Int(key), (1...9).contains(number) {
                if modifiers == .control { switchSpace(number: number); return nil }
                if modifiers == .command { selectTab(number: number); return nil }
            }
            if modifiers == [.command, .option] {
                switch event.specialKey {
                case .upArrow: selectTab(offset: -1); return nil
                case .downArrow: selectTab(offset: 1); return nil
                case .leftArrow: switchSpace(offset: -1); return nil
                case .rightArrow: switchSpace(offset: 1); return nil
                default: break
                }
            }
            return event
        }
    }

    /// Backup for drag detection: the first mouse-drag over a tab row starts watching that tab
    /// (in case SwiftUI built the row's drag preview earlier, while just hovering).
    func installTabDragMonitor() {
        guard tabDragMonitor == nil else { return }
        tabDragMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
            // Only a drag that starts on a tab row in the sidebar: not selecting text in the rename
            // field or the page while a stale hover is left over.
            if let self, draggingTabID == nil, renamingID == nil, sidebarVisible || sidebarPeek,
               let window = event.window, window.isBrowserWindow, let height = window.contentView?.bounds.height,
               sidebarFrame.contains(CGPoint(x: event.locationInWindow.x, y: height - event.locationInWindow.y)),
               let id = hoveredTabID, let tab = space.allTabs.first(where: { $0.id == id }) {
                beginTabDrag(tab)
            }
            return event
        }
    }

    /// Clicking inside a pane focuses it (makes it the selected tab), so ⌘L, ⌘W etc. act on it.
    func installPaneFocusMonitor() {
        guard paneFocusMonitor == nil else { return }
        paneFocusMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, currentSplit != nil,
                  let contentView = event.window?.contentView,
                  let hit = contentView.hitTest(contentView.convert(event.locationInWindow, from: nil)) else { return event }
            var view: NSView? = hit
            while let current = view, !(current is WKWebView) { view = current.superview }
            if let webView = view as? WKWebView,
               let tab = visibleTabs.first(where: { $0.webView === webView }), tab !== selectedTab {
                select(tab)
            }
            return event
        }
    }
}
