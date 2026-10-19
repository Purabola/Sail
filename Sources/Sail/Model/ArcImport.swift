import Foundation

/// Reads Arc's sidebar (`~/Library/Application Support/Arc/StorableSidebar.json`) into a plain plan
/// that Sail can preview and then import. Read-only: Arc's files are never changed.
///
/// Arc's format (as of 2026): `sidebar.containers[1]` holds `spaces` and `items`, each a flat list
/// alternating an ID string and an object. A Space names its "pinned" and "unpinned" containers;
/// every item has a `parentID`, ordered `childrenIds`, and `data` saying what it is: `tab`, `list`
/// (a folder), `splitView`, `easel`, or `itemContainer` (a Space's pinned/unpinned list, or Top Apps).
struct ArcImport {
    struct Tab {
        /// Lets split views point at the same tabs once they're created in Sail.
        var id = UUID()
        var url: URL
        var title: String
        var customTitle: String?
    }

    enum Pinned {
        case tab(Tab)
        case folder(name: String, tabs: [Tab])
    }

    struct Space {
        var name: String
        var icon: String
        var colorHex: String
        /// "default", or the Arc profile's folder name (e.g. "Profile 1").
        var profileKey: String
        var pinned: [Pinned] = []
        var today: [Tab] = []
        /// Each split view's tabs (the same tabs also appear in `pinned` or `today`).
        var splits: [[Tab]] = []
    }

    var spaces: [Space] = []
    /// Arc's favorites ("Top Apps"), per profile key.
    var topApps: [String: [Tab]] = [:]
    /// Things Sail doesn't have, counted for the preview.
    var skippedEasels = 0

    static var defaultLocation: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Arc/StorableSidebar.json")
    }

    enum Failure: LocalizedError {
        case notFound, unreadable
        var errorDescription: String? {
            switch self {
            case .notFound: "Couldn't find Arc's data. Is Arc installed on this Mac?"
            case .unreadable: "Arc's data is in a format Sail doesn't recognise."
            }
        }
    }

    static func load(from url: URL = defaultLocation) throws -> ArcImport {
        guard let data = try? Data(contentsOf: url) else { throw Failure.notFound }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sidebar = root["sidebar"] as? [String: Any],
              let containers = sidebar["containers"] as? [[String: Any]],
              let main = containers.first(where: { $0["spaces"] != nil && $0["items"] != nil }),
              let spaceList = main["spaces"] as? [Any],
              let itemList = main["items"] as? [Any] else { throw Failure.unreadable }

        let items = Dictionary(itemList.compactMap { $0 as? [String: Any] }.compactMap { item -> (String, [String: Any])? in
            guard let id = item["id"] as? String else { return nil }
            return (id, item)
        }, uniquingKeysWith: { first, _ in first })

        var result = ArcImport()

        func children(of id: String) -> [[String: Any]] {
            ((items[id]?["childrenIds"] as? [String]) ?? []).compactMap { items[$0] }
        }

        func tab(from item: [String: Any]) -> Tab? {
            guard let data = item["data"] as? [String: Any], let tab = data["tab"] as? [String: Any],
                  let link = tab["savedURL"] as? String, let url = URL(string: link) else { return nil }
            let saved = (tab["savedTitle"] as? String) ?? url.host() ?? link
            let shown = (item["title"] as? String)?.trimmingCharacters(in: .whitespaces)
            return Tab(url: url, title: saved, customTitle: (shown?.isEmpty == false && shown != saved) ? shown : nil)
        }

        func kind(_ item: [String: Any]) -> String {
            (item["data"] as? [String: Any])?.keys.first ?? ""
        }

        /// Tabs in a split view (Sail shows up to 4 panes).
        func splitTabs(_ item: [String: Any]) -> [Tab] {
            Array(children(of: item["id"] as? String ?? "").compactMap(tab(from:)).prefix(4))
        }

        for case let space as [String: Any] in spaceList {
            let ids = space["containerIDs"] as? [Any] ?? []
            func container(_ label: String) -> String? {
                guard let index = ids.firstIndex(where: { ($0 as? String) == label }), index + 1 < ids.count else { return nil }
                return ids[index + 1] as? String
            }
            let info = space["customInfo"] as? [String: Any] ?? [:]
            var imported = Space(name: (space["title"] as? String) ?? "Arc Space",
                                 icon: icon(from: info["iconType"] as? [String: Any]),
                                 colorHex: color(from: info),
                                 profileKey: profileKey(space["profile"]))

            for item in container("pinned").map(children(of:)) ?? [] {
                switch kind(item) {
                case "tab":
                    if let tab = tab(from: item) { imported.pinned.append(.tab(tab)) }
                case "list":
                    // Sail folders are one level deep: nested folders' tabs move up into this folder.
                    imported.pinned.append(.folder(name: (item["title"] as? String) ?? "Folder",
                                                   tabs: flattenedTabs(item, children: children, tab: tab, kind: kind)))
                case "splitView":
                    let tabs = splitTabs(item)
                    imported.pinned += tabs.map(Pinned.tab)
                    if tabs.count >= 2 { imported.splits.append(tabs) }
                case "easel":
                    result.skippedEasels += 1
                default:
                    break
                }
            }
            for item in container("unpinned").map(children(of:)) ?? [] {
                switch kind(item) {
                case "tab":
                    if let tab = tab(from: item) { imported.today.append(tab) }
                case "list":
                    imported.today += flattenedTabs(item, children: children, tab: tab, kind: kind)
                case "splitView":
                    let tabs = splitTabs(item)
                    imported.today += tabs
                    if tabs.count >= 2 { imported.splits.append(tabs) }
                case "easel":
                    result.skippedEasels += 1
                default:
                    break
                }
            }
            result.spaces.append(imported)
        }

        // Top Apps containers: one per profile.
        for item in items.values {
            guard let data = item["data"] as? [String: Any], let box = data["itemContainer"] as? [String: Any],
                  let type = box["containerType"] as? [String: Any], let top = type["topApps"] as? [String: Any] else { continue }
            let key = profileKey(top["_0"])
            result.topApps[key, default: []] += children(of: item["id"] as? String ?? "").compactMap(tab(from:))
        }
        return result
    }

    // MARK: Helpers

    private static func flattenedTabs(_ folder: [String: Any], children: (String) -> [[String: Any]],
                                      tab: ([String: Any]) -> Tab?, kind: ([String: Any]) -> String) -> [Tab] {
        children(folder["id"] as? String ?? "").flatMap { child -> [Tab] in
            switch kind(child) {
            case "tab": tab(child).map { [$0] } ?? []
            case "list", "splitView": flattenedTabs(child, children: children, tab: tab, kind: kind)
            default: []
            }
        }
    }

    /// `{"default": true}` → "default"; `{"custom": {"_0": {"directoryBasename": "Profile 1"}}}` → "Profile 1".
    private static func profileKey(_ value: Any?) -> String {
        guard let profile = value as? [String: Any] else { return "default" }
        if let custom = profile["custom"] as? [String: Any], let inner = custom["_0"] as? [String: Any],
           let name = inner["directoryBasename"] as? String {
            return name
        }
        return "default"
    }

    /// Arc stores either an emoji or the name of one of its own icons; Sail shows an emoji.
    private static func icon(from type: [String: Any]?) -> String {
        if let emoji = (type?["emoji_v2"] ?? type?["emoji"]) as? String, !emoji.isEmpty { return emoji }
        let names: [String: String] = [
            "construction": "🚧", "book": "📚", "sunny": "☀️", "star": "⭐️", "heart": "❤️", "house": "🏠",
            "home": "🏠", "briefcase": "💼", "work": "💼", "planet": "🪐", "music": "🎵", "code": "💻",
            "terminal": "💻", "school": "🎓", "graduation": "🎓", "game": "🎮", "gamecontroller": "🎮",
            "leaf": "🌿", "moon": "🌙", "flame": "🔥", "fire": "🔥", "camera": "📷", "cart": "🛒",
            "globe": "🌐", "sparkles": "✨", "bolt": "⚡️", "lightning": "⚡️", "rocket": "🚀", "flag": "🚩",
            "pencil": "✏️", "paintbrush": "🎨", "palette": "🎨", "money": "💰", "dollar": "💰", "coffee": "☕️",
            "plane": "✈️", "airplane": "✈️", "car": "🚗", "bike": "🚲", "dumbbell": "🏋️", "robot": "🤖",
            "film": "🎬", "tv": "📺", "chat": "💬", "mail": "✉️", "calendar": "📅", "folder": "📁",
            "cloud": "☁️", "snowflake": "❄️", "umbrella": "☂️", "flower": "🌸", "tree": "🌳", "paw": "🐾",
            "bulb": "💡", "lightbulb": "💡", "atom": "⚛️", "science": "🔬", "wrench": "🔧", "hammer": "🔨",
        ]
        if let name = type?["icon"] as? String {
            if let emoji = names[name.lowercased()] { return emoji }
            if let match = names.first(where: { name.lowercased().contains($0.key) }) { return match.value }
        }
        return "✦"
    }

    /// The Space's theme colour (Arc's mid-tone), as "#RRGGBB". Arc uses extended sRGB, so clamp.
    private static func color(from info: [String: Any]) -> String {
        guard let theme = info["windowTheme"] as? [String: Any],
              let palette = theme["primaryColorPalette"] as? [String: Any],
              let mid = (palette["midTone"] ?? palette["shaded"]) as? [String: Any] else { return "#5856D6" }
        func channel(_ key: String) -> Int {
            let value = (mid[key] as? Double) ?? 0.5
            return Int((min(max(value, 0), 1) * 255).rounded())
        }
        return String(format: "#%02X%02X%02X", channel("red"), channel("green"), channel("blue"))
    }
}
