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

extension View {
    /// Makes this view accept a dragged tab, highlighting while one hovers over it.
    func tabDropTarget(id: UUID, browser: Browser, target: @escaping () -> DropTarget) -> some View {
        dropDestination(for: String.self) { items, _ in
            guard let payload = items.first else { return false }
            browser.dropTargetID = nil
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
            if targeted { browser.dropTargetID = id } else if browser.dropTargetID == id { browser.dropTargetID = nil }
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
    private var isHovering: Bool { browser.hoveredTabID == tab.id }

    var body: some View {
        HStack(spacing: 8) {
            Favicon(url: tab.url, isLoading: tab.isLoading)
                // Faded while asleep, so you can see which tabs are using memory.
                .opacity(tab.isAwake ? 1 : 0.5)

            if browser.renamingID == tab.id {
                RenameField(id: tab.id) { browser.rename(tab, to: browser.renameText) }
            } else {
                Text(tab.displayTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)

            if tab.isPlayingVideo && isHovering {
                RowButton(symbol: "pip.enter", help: "Picture in Picture") { tab.pictureInPicture(true) }
            }
            // Speaker on tabs that make sound (always visible, like Arc); click to mute.
            if tab.isAudible || tab.isMuted {
                RowButton(symbol: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                          help: tab.isMuted ? "Unmute tab" : "Mute tab") { tab.setMuted(!tab.isMuted) }
            }
            if tab.isAwayFromPinnedURL && (isHovering || isSelected) {
                RowButton(symbol: "arrow.uturn.backward", help: "Back to pinned page") {
                    browser.returnToPinnedURL(tab)
                }
            }
            if isHovering || isSelected {
                RowButton(symbol: tab.isPinned ? "minus" : "xmark", help: tab.isPinned ? "Unload tab" : "Close tab") {
                    browser.close(tab)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background {
            RoundedRectangle(cornerRadius: 9)
                .fill(isSelected ? AnyShapeStyle(colorScheme == .dark ? Color.white.opacity(0.14) : Color.white)
                                 : AnyShapeStyle(.primary.opacity(isHovering ? 0.06 : 0)))
                .shadow(color: .black.opacity(isSelected ? 0.1 : 0), radius: 1.5, y: 1)
        }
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
            Text(tab.displayTitle).padding(6).background(.background, in: RoundedRectangle(cornerRadius: 6))
        }
        .tabDropTarget(id: tab.id, browser: browser, target: dropTarget)
        .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        Button("Rename…") { browser.startRename(tab) }
        Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") { browser.togglePin(tab) }
        if tab.isAwayFromPinnedURL {
            Button("Back to Pinned Page") { browser.returnToPinnedURL(tab) }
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
        if tab.isAudible || tab.isMuted {
            Button(tab.isMuted ? "Unmute Tab" : "Mute Tab") { tab.setMuted(!tab.isMuted) }
        }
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
        Button(tab.isPinned ? "Unload Tab" : "Close Tab") { browser.close(tab) }
    }
}

struct FolderRow: View {
    @Environment(Browser.self) private var browser
    let folder: Folder

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: folder.isExpanded ? "folder" : "folder.fill")
                .frame(width: 16)
                .foregroundStyle(.secondary)
            if browser.renamingID == folder.id {
                RenameField(id: folder.id) { browser.rename(folder, to: browser.renameText) }
            } else {
                Text(folder.name).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(folder.isExpanded ? 90 : 0))
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(.primary.opacity(browser.dropTargetID == folder.id ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { browser.startRename(folder) }
        .onTapGesture {
            guard browser.renamingID != folder.id else { return }
            withAnimation(.easeOut(duration: 0.15)) { browser.toggleFolder(folder) }
        }
        // Dropping a tab on the folder puts it inside, at the end.
        .draggable(TabDrag.payload(folder)) {
            Label(folder.name, systemImage: "folder").padding(6).background(.background, in: RoundedRectangle(cornerRadius: 6))
        }
        // A tab dropped on a folder goes inside it; a folder dropped here moves to this position.
        .dropDestination(for: String.self) { items, _ in
            guard let payload = items.first else { return false }
            browser.dropTargetID = nil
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
struct RenameField: View {
    @Environment(Browser.self) private var browser
    @FocusState private var focused: Bool
    /// The tab or folder this field renames; it only saves if that's still the one being renamed.
    let id: UUID
    let commit: () -> Void

    var body: some View {
        TextField("Name", text: Bindable(browser).renameText)
            .textFieldStyle(.plain)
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

struct DropIndicator: View {
    let visible: Bool
    var body: some View {
        Capsule()
            .fill(Color.accentColor)
            .frame(height: 2)
            .padding(.horizontal, 6)
            .offset(y: -1)
            .opacity(visible ? 1 : 0)
    }
}

struct RowButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle(cornerRadius: 5))
        .foregroundStyle(.secondary)
        .help(help)
    }
}

/// The site's icon, or its first letter on a tile until the icon is known.
struct Favicon: View {
    @Environment(Browser.self) private var browser
    let url: URL?
    let isLoading: Bool

    var body: some View {
        ZStack {
            if isLoading {
                ProgressView().controlSize(.mini)
            } else if let image = browser.favicons.image(for: url) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                let host = url?.host()?.replacingOccurrences(of: "www.", with: "") ?? "?"
                RoundedRectangle(cornerRadius: 4)
                    .fill(.secondary.opacity(0.25))
                    .overlay {
                        Text(host.prefix(1).uppercased()).font(.system(size: 10, weight: .bold))
                    }
            }
        }
        .frame(width: 16, height: 16)
    }
}
