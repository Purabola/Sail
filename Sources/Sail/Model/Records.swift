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
