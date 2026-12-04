import Foundation
import WebKit

/// Tab histories (WebKit's back/forward list and scroll spot, often 100–300 KB a tab) live in
/// their own files, `TabHistory/<tab id>.state`, not in state.json. They were 99% of state.json
/// (8.8 MB for 48 tabs), and state.json is written a few seconds after any change (PLAN.md §71).
///
/// A file is written only when its tab's history changed: when the tab goes to sleep, every 5
/// minutes for awake tabs (Hibernator), and at quit. Read when a sleeping tab wakes. Files of tabs
/// that no longer exist are removed at launch. Older state.json files with the history inline still
/// load: those tabs write their file on the next launch.
@MainActor
final class TabHistoryStore {
    let folder: URL
    /// A hash of what each file holds now, so an unchanged history isn't written again.
    private var written: [UUID: Int] = [:]
    private let writer = DispatchQueue(label: "sail.tabhistory.writer")

    init(directory: URL) {
        folder = directory.appendingPathComponent("TabHistory", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func file(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).state") }

    private static func hash(_ data: Data) -> Int {
        var hasher = Hasher()
        data.withUnsafeBytes { hasher.combine(bytes: $0) }  // all bytes (Data's own hash looks at the start only)
        return hasher.finalize()
    }

    func load(_ id: UUID) -> Data? {
        writer.sync {}  // a write for this tab may still be on its way
        guard let data = try? Data(contentsOf: file(id)), !data.isEmpty else { return nil }
        written[id] = Self.hash(data)
        return data
    }

    /// Writes `data` for the tab unless the file already holds it. nil changes nothing.
    func save(_ id: UUID, _ data: Data?) {
        guard let data else { return }
        let hash = Self.hash(data)
        guard written[id] != hash else { return }
        written[id] = hash
        let url = file(id)
        writer.async { try? data.write(to: url, options: .atomic) }
    }

    /// Waits for pending writes (on quit).
    func flush() { writer.sync {} }

    /// Removes the files of tabs not in `ids`.
    func prune(keeping ids: Set<UUID>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension == "state" {
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent), !ids.contains(id) else { continue }
            try? FileManager.default.removeItem(at: url)
            written[id] = nil
        }
    }
}

extension Browser {
    /// Writes the histories that changed: awake tabs only (a sleeping tab's was written when it
    /// fell asleep), or every tab at quit.
    func saveTabHistories(awakeOnly: Bool) {
        for tab in allTabs where !awakeOnly || tab.isAwake {
            store.tabHistories.save(tab.id, tab.historyForSaving)
        }
        if !awakeOnly { store.tabHistories.flush() }
    }

    /// At launch, once state.json was read: drop the files of tabs that are gone.
    func pruneTabHistories() {
        guard store.loadedStateFile else { return }
        store.tabHistories.prune(keeping: Set(allTabs.map(\.id)))
    }
}
