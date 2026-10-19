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
        // The identifier keeps this profile's logins across launches.
        dataStore = WKWebsiteDataStore(forIdentifier: record.id)
    }

    var record: ProfileRecord { ProfileRecord(id: id, name: name) }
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
    var pinned: [PinnedNode] = []
    var today: [Tab] = []
    var selectedTabID: Tab.ID?
    var splits: [SplitGroup] = []

    init(id: UUID, name: String, icon: String, colorHex: String, profile: Profile, archiveAfter: ArchiveInterval) {
        self.id = id
        self.name = name
        self.icon = icon
        self.colorHex = colorHex
        self.profile = profile
        self.archiveAfter = archiveAfter
    }

    var color: Color { Color(hex: colorHex) }

    /// Every pinned tab, including those inside folders, in sidebar order.
    var pinnedTabs: [Tab] { Self.flatten(pinned) }
    var allTabs: [Tab] { pinnedTabs + today }
    var selectedTab: Tab? { allTabs.first { $0.id == selectedTabID } }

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
        return split.tabIDs.compactMap { id in all.first { $0.id == id } }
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

    func makeConfiguration(extensions: WKWebExtensionController) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = profile.dataStore
        // Attaching the controller is what lets extensions see and act on this tab.
        config.webExtensionController = extensions
        // Without this, some sites treat WKWebView as an unknown browser and serve a degraded page.
        config.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        // Off by default in WKWebView: without it, video fullscreen buttons (e.g. YouTube) do nothing.
        config.preferences.isElementFullscreenEnabled = true
        // Also off by default in WKWebView (Safari turns it on): picture-in-picture for videos.
        WebKitInternals.set(config.preferences, "_setAllowsPictureInPictureMediaPlayback:", true)
        return config
    }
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
