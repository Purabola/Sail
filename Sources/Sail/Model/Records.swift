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
}

struct SplitRecord: Codable {
    var id: UUID
    var tabIDs: [UUID]
    var layout: SplitLayout
}

/// Four panes can be four columns or a 2×2 grid; two or three panes are always columns.
enum SplitLayout: String, Codable {
    case columns, grid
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
}

/// A tab that was archived (auto-archive or "Clear"). Kept 30 days in `archive.json`.
struct ArchiveEntry: Codable, Identifiable {
    var id: UUID
    var url: URL?
    var title: String
    var spaceID: UUID
    var archivedAt: Date
}
