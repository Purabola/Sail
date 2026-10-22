import Foundation

/// Auto-archive: Today tabs you haven't opened within the Space's archive time (12 h by default)
/// move to the Archive. Pinned tabs never archive. Archived tabs are kept 30 days.
extension Browser {
    static let archiveRetention: TimeInterval = 30 * 86400

    /// Checks once at launch, then hourly (one timer; macOS may delay it to batch wakeups).
    func startArchiving() {
        archiveStaleTabs()
        archiveTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.archiveStaleTabs() }
        }
        archiveTimer?.tolerance = 300
    }

    func archiveStaleTabs(now: Date = .now) {
        let visible = visibleTabs
        var changed = false
        for space in spaces {
            guard let limit = space.archiveAfter.seconds else { continue }
            for tab in space.today where now.timeIntervalSince(tab.lastActive) > limit
                && !visible.contains(where: { $0 === tab }) {
                archive(tab, from: space)
                changed = true
            }
        }
        let cutoff = now.addingTimeInterval(-Self.archiveRetention)
        let before = archive.count
        archive.removeAll { $0.archivedAt < cutoff }
        if changed || archive.count != before { saveArchive() }
    }

    /// Removes a Today tab and records it in the Archive. Call `saveArchive()` afterwards.
    func archive(_ tab: Tab, from space: Space) {
        tab.sleep()
        archive.append(ArchiveEntry(id: tab.id, url: tab.url, title: tab.displayTitle,
                                    spaceID: space.id, archivedAt: .now))
        detachFromSplits(tab)
        space.remove(tab)
        if space.selectedTabID == tab.id { space.selectedTabID = nil }
        extensions.controller.didCloseTab(tab)
        markDirty()
    }

    /// Opens an archived tab again in its Space's Today section (or the current Space if that one is gone).
    func restore(_ entry: ArchiveEntry) {
        guard let url = entry.url else { return }
        let target = spaces.first { $0.id == entry.spaceID } ?? space
        if target !== space { switchSpace(to: target) }
        let tab = makeTab(record: TabRecord(id: UUID(), url: url, title: entry.title, lastActive: .now), in: target)
        target.today.append(tab)
        extensions.controller.didOpenTab(tab)
        activate(tab)
        archive.removeAll { $0.id == entry.id }
        saveArchive()
    }

    func deleteFromArchive(_ entry: ArchiveEntry) {
        archive.removeAll { $0.id == entry.id }
        saveArchive()
    }

    func clearArchive() {
        archive.removeAll()
        saveArchive()
    }

    /// Archive entries matching the search text, newest first.
    var filteredArchive: [ArchiveEntry] {
        let query = archiveQuery.trimmingCharacters(in: .whitespaces).lowercased()
        let entries = archive.reversed()
        guard !query.isEmpty else { return Array(entries) }
        return entries.filter {
            $0.title.lowercased().contains(query) || ($0.url?.absoluteString.lowercased().contains(query) ?? false)
        }
    }

    func saveArchive() {
        if ProcessInfo.processInfo.environment["SAIL_BENCH_URLS"] == nil {
            store.saveArchive(archive)
        }
    }
}
