import Foundation

/// One-off import from Arc (see ArcImport.swift for reading Arc's data).
extension Browser {
    /// What the import will do with Sail's current Spaces: replace them if they hold no tabs yet
    /// (a fresh install), otherwise keep them and add Arc's alongside.
    var arcImportReplacesSpaces: Bool { spaces.allSatisfy { $0.allTabs.isEmpty && $0.classes.isEmpty } }

    /// Creates a Sail Space for each Arc Space. Returns how many Spaces and tabs were added.
    @discardableResult
    func importFromArc(_ plan: ArcImport) -> (spaces: Int, tabs: Int) {
        guard !plan.spaces.isEmpty else { return (0, 0) }
        let replacing = arcImportReplacesSpaces

        // Arc's default profile becomes Sail's first profile; other Arc profiles become new ones.
        var profileFor: [String: Profile] = ["default": profiles[0]]
        for key in Set(plan.spaces.map(\.profileKey)).sorted() where key != "default" {
            profileFor[key] = newProfile(named: "Arc \(key)")
        }

        var created: [Space] = []
        var tabCount = 0
        var topAppsPlaced = Set<String>()
        for arcSpace in plan.spaces {
            let space = Space(id: UUID(), name: arcSpace.name, icon: arcSpace.icon, colorHex: arcSpace.colorHex,
                              profile: profileFor[arcSpace.profileKey] ?? profiles[0], archiveAfter: settings.defaultArchive)
            var made: [UUID: Tab] = [:]
            func make(_ arcTab: ArcImport.Tab, pinned: Bool) -> Tab {
                // Imported tabs start asleep and count as just used, so auto-archive doesn't
                // sweep Today away on the first day.
                let record = TabRecord(id: UUID(), url: arcTab.url, title: arcTab.title, customTitle: arcTab.customTitle,
                                       pinnedURL: pinned ? arcTab.url : nil, lastActive: .now, interactionState: nil)
                let tab = makeTab(record: record, in: space)
                made[arcTab.id] = tab
                tabCount += 1
                return tab
            }

            // Arc's favorites (Top Apps) go to the top of Pinned, in the first Space of that profile.
            if !topAppsPlaced.contains(arcSpace.profileKey), let top = plan.topApps[arcSpace.profileKey], !top.isEmpty {
                topAppsPlaced.insert(arcSpace.profileKey)
                space.pinned += top.map { .tab(make($0, pinned: true)) }
            }
            for node in arcSpace.pinned {
                switch node {
                case .tab(let arcTab):
                    space.pinned.append(.tab(make(arcTab, pinned: true)))
                case .folder(let name, let tabs):
                    space.pinned.append(.folder(Folder(name: name, items: tabs.map { .tab(make($0, pinned: true)) })))
                }
            }
            space.today = arcSpace.today.map { make($0, pinned: false) }
            space.splits = arcSpace.splits.compactMap { group in
                let ids = group.compactMap { made[$0.id]?.id }
                return ids.count >= 2 ? SplitGroup(tabIDs: ids) : nil
            }
            space.selectedTabID = space.today.first?.id ?? space.pinnedTabs.first?.id
            created.append(space)
        }

        if replacing {
            spaces = created
            currentSpaceID = created[0].id
            visibleTabs.forEach { $0.wake() }
        } else {
            spaces += created
            switchSpace(to: created[0])
        }
        saveNow()
        return (created.count, tabCount)
    }
}
