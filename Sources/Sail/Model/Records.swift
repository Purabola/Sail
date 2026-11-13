import Foundation

// What Sail saves to disk: plain values only. The live objects (Tab, Space, Profile)
// convert to and from these, so saving never touches WebKit.

struct SavedState: Codable {
    var version = 1
    var profiles: [ProfileRecord]
    var spaces: [SpaceRecord]
    var currentSpaceID: UUID
    var settings: Settings
}

struct ProfileRecord: Codable {
    var id: UUID
    var name: String
}

struct SpaceRecord: Codable {
    var id: UUID
    var name: String
    var icon: String
    var colorHex: String
    var profileID: UUID
    var archiveAfter: ArchiveInterval
    var pinned: [PinnedRecord]
    var today: [TabRecord]
    var selectedTabID: UUID?
    /// Split views in this Space (optional so older save files still load).
    var splits: [SplitRecord]?
    /// Optional so older save files still load (and pick the default).
    var showsFocusStart: Bool?
    /// The Space's classes and their schedule (optional: older files have none).
    var classes: ClassesRecord?
}

struct SplitRecord: Codable {
    var id: UUID
    var tabIDs: [UUID]
    var layout: SplitLayout
}

/// Four panes can be four columns or a 2×2 grid; two or three panes are always columns.
/// How a split's panes are arranged: side by side, stacked, or (four panes) a 2×2 grid.
/// The sidebar mirrors it: side by side shows the tabs next to each other in one row.
enum SplitLayout: String, Codable, LenientEnum {
    case columns, rows, grid
    static let fallback = SplitLayout.columns

    /// A grid needs exactly four panes; otherwise it shows as columns.
    func effective(paneCount: Int) -> SplitLayout {
        self == .grid && paneCount != 4 ? .columns : self
    }

    /// The layout button cycles: side by side → stacked (→ grid with four) → side by side.
    func next(paneCount: Int) -> SplitLayout {
        switch effective(paneCount: paneCount) {
        case .columns: .rows
        case .rows: paneCount == 4 ? .grid : .columns
        case .grid: .columns
        }
    }

    var symbol: String {
        switch self {
        case .columns: "rectangle.split.2x1"
        case .rows: "rectangle.split.1x2"
        case .grid: "square.grid.2x2"
        }
    }

    var name: String {
        switch self {
        case .columns: "Side by Side"
        case .rows: "Stacked"
        case .grid: "Grid"
        }
    }
}

/// The Pinned section is a tree: tabs, and folders that hold more tabs/folders.
indirect enum PinnedRecord: Codable {
    case tab(TabRecord)
    case folder(FolderRecord)
}

struct FolderRecord: Codable {
    var id: UUID
    var name: String
    var isExpanded: Bool
    var items: [PinnedRecord]
}

struct TabRecord: Codable {
    var id: UUID
    var url: URL?
    var title: String
    var customTitle: String?
    /// For pinned tabs: the page the tab returns to ("back to pinned URL").
    var pinnedURL: URL?
    var lastActive: Date
    /// WebKit's saved back/forward history and scroll position, so a sleeping tab wakes where it was.
    var interactionState: Data?
    /// Muted by the user; stays muted after closing and reopening, and after relaunch.
    var muted: Bool?
    /// A name Sail gave the tab (TabNaming.swift), where it came from, and the page it's for.
    var autoTitle: String?
    var autoTitleSource: String?
    var autoTitleURL: String?
}

/// A tab that was archived (auto-archive or "Clear"). Kept 30 days in `archive.json`.
struct ArchiveEntry: Codable, Identifiable {
    var id: UUID
    var url: URL?
    var title: String
    var spaceID: UUID
    var archivedAt: Date
}
