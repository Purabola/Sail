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
    func addToSplit(_ tab: Tab, alongside base: Tab, first: Bool = false) {
        guard tab !== base else { return }
        let space = self.space
        if let existing = space.split(containing: base) {
            guard existing.tabIDs.count < Self.maxPanes, !existing.tabIDs.contains(tab.id) else { return }
            space.removeFromSplit(tab)
            if first { existing.tabIDs.insert(tab.id, at: 0) } else { existing.tabIDs.append(tab.id) }
        } else {
            space.removeFromSplit(tab)
            space.splits.append(SplitGroup(tabIDs: first ? [tab.id, base.id] : [base.id, tab.id]))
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

    /// Four panes: switch between four columns and a 2×2 grid.
    func toggleSplitLayout() {
        guard let split = currentSplit, split.tabIDs.count == 4 else { return }
        split.layout = split.layout == .grid ? .columns : .grid
        markDirty()
    }

    /// Backup for drag detection: the first mouse-drag over a tab row starts watching that tab
    /// (in case SwiftUI built the row's drag preview earlier, while just hovering).
    func installTabDragMonitor() {
        guard tabDragMonitor == nil else { return }
        tabDragMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
            if let self, draggingTabID == nil, let id = hoveredTabID, let tab = space.allTabs.first(where: { $0.id == id }) {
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
