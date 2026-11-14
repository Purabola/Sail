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
        if splitPick != nil {  // ⇧⌘D again cancels
            splitPick = nil
            commandBar = nil
            return
        }
        guard canAddPane else { return }
        splitBase = selectedTab
        splitPick = selectedTab
        commandBar = .split
    }

    /// A tab was clicked while picking a split partner: back to the base tab's Space, both side by side.
    @discardableResult
    func finishSplitPick(_ tab: Tab, base: Tab) -> Bool {
        guard let home = spaces.first(where: { $0.allTabs.contains { $0 === base } }),
              spaces.contains(where: { $0.allTabs.contains { $0 === tab } }) else { return false }
        commandBar = nil
        if space !== home { switchSpace(to: home) }
        if space.split(containing: base) == nil || (space.split(containing: base)?.tabIDs.count ?? 0) < Self.maxPanes {
            addToSplit(tab, alongside: base)
        }
        return true
    }

    func cancelSplitPick() {
        splitPick = nil
        if commandBar == .split { commandBar = nil }
    }

    /// Shows `tab` next to `base`, creating a split or adding a pane to `base`'s split.
    /// A new split uses `layout`; adding to an existing split keeps its layout.
    func addToSplit(_ tab: Tab, alongside base: Tab, first: Bool = false, layout: SplitLayout = .columns) {
        guard tab !== base else { return }
        splitPick = nil
        let space = self.space
        if let existing = space.split(containing: base) {
            guard existing.tabIDs.count < Self.maxPanes, !existing.tabIDs.contains(tab.id) else { return }
            detachFromSplits(tab)
            if first { existing.tabIDs.insert(tab.id, at: 0) } else { existing.tabIDs.append(tab.id) }
        } else {
            detachFromSplits(tab)
            space.splits.append(SplitGroup(tabIDs: first ? [tab.id, base.id] : [base.id, tab.id], layout: layout))
        }
        activate(tab)
    }

    /// Takes a tab out of every split in every Space (a tab is in one split at most, but it may be
    /// another Space's). A Space that was showing it as its selected pane moves to a remaining pane.
    func detachFromSplits(_ tab: Tab) {
        for owner in spaces {
            guard let split = owner.split(containing: tab) else { continue }
            let mates = owner.tabs(in: split).filter { $0 !== tab }
            owner.removeFromSplit(tab)
            if owner.selectedTabID == tab.id, !owner.allTabs.contains(where: { $0 === tab }) {
                // It was a pane borrowed from another Space: stay on the split's other pane.
                owner.selectedTabID = mates.first?.id
            }
        }
    }

    /// Takes a pane out of its split (the tab stays in the sidebar).
    func removeFromSplit(_ tab: Tab) {
        let mates = space.split(containing: tab).map { space.tabs(in: $0).filter { $0 !== tab } } ?? []
        detachFromSplits(tab)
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

    /// Sail's shortcuts are handled before the page sees the key. When a page has keyboard focus,
    /// WebKit offers it every key first, and a page that wants ⌘S, ⌘P or ⌘D for itself (Google
    /// Docs "save", Slides' print) keeps it, so Sail's command would do nothing. Every Sail menu
    /// shortcut is claimed, as currently bound, except the ones a page does better: Find (Docs,
    /// Sheets and Slides search the document itself) and Back/Forward (⌘[ ⌘] indent in Docs; going
    /// back mid-edit would leave the page). Keys Sail doesn't use (⌘Z, ⌘B…) still go to the page.
    /// Only in the browser window, not in Settings, Archive, etc.
    static let pageKeepsShortcut: Set<ShortcutID> = [.find, .findNext, .findPrevious, .back, .forward]

    /// Whether these keys are one of Sail's menu shortcuts that a page doesn't get first.
    func claimsShortcut(_ pressed: ShortcutBinding) -> Bool {
        ShortcutID.allCases.contains { !Self.pageKeepsShortcut.contains($0) && binding($0) == pressed }
    }

    func installShortcutMonitor() {
        guard shortcutMonitor == nil else { return }
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = event.window, window.isBrowserWindow, window.attachedSheet == nil,
                  window.isMainWindow else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            previewKeyPressed()  // typing (a capital letter) isn't a shift-hover
            // Esc, ⌘W, ⌘↩ while a Peek is up (PLAN.md 60).
            if focusSetup == nil, handlePeekKey(event) { return nil }
            // Esc closes the Start Focus sheet (the challenge handles its own Esc: "Never mind").
            if event.keyCode == 53, modifiers.isEmpty, focusSetup != nil {
                focusSetup = nil
                return nil
            }
            // Esc dismisses a verification code pill.
            if event.keyCode == 53, modifiers.isEmpty, codeOffer != nil, commandBar == nil {
                dismissCode()
                return nil
            }
            // Esc stops picking a split partner (when the command bar isn't handling it).
            if event.keyCode == 53, modifiers.isEmpty, splitPick != nil, commandBar == nil {
                cancelSplitPick()
                return nil
            }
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
            // Next/previous tab and Space, with whatever keys they have now (Settings › Shortcuts).
            if !modifiers.isEmpty, let pressed = ShortcutBinding(event: event) {
                switch pressed {
                case binding(.previousTab): selectTab(offset: -1); return nil
                case binding(.nextTab): selectTab(offset: 1); return nil
                case binding(.previousSpace): switchSpace(offset: -1); return nil
                case binding(.nextSpace): switchSpace(offset: 1); return nil
                default: break
                }
                if claimsShortcut(pressed), NSApp.mainMenu?.performKeyEquivalent(with: event) == true {
                    return nil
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
