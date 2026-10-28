import Foundation

struct Settings: Codable {
    /// Minutes a background tab stays loaded before it's put to sleep.
    var sleepAfterMinutes = 30
    /// Archive time given to new Spaces.
    var defaultArchive = ArchiveInterval.hours12
    var searchEngineID = SearchEngine.google.id
    /// Page zoom per site ("example.com": 1.25). Sites at 100% aren't stored.
    var zoomLevels: [String: Double] = [:]
    /// Float a playing video in picture-in-picture when you switch away from its tab (Arc does this).
    var autoPictureInPicture = true
    /// Built-in ad and tracker blocker on/off (sites can also be allowed one by one).
    var blockerEnabled = true
    /// WebKit's cross-site tracking prevention (Safari's setting of the same name). Off, like Arc
    /// and Chrome: with it on, sites embedded in other sites get no cookies, so embeds that need
    /// you signed in (Google Assignments in Schoology, Docs in an LMS…) don't work. Known trackers
    /// are still blocked by the ad and tracker blocker.
    var preventCrossSiteTracking = false
    /// Light or dark for Sail itself, and separately for web pages (sites with a dark theme use it).
    var appearance = Appearance.system
    var siteAppearance = SiteAppearance.matchSail
    /// Offer verification codes from Messages and Mail when a site asks for one.
    var verificationCodes = true
    /// Fill saved passwords in as soon as a login form appears.
    var autofillPasswords = true
    /// Sites where you chose "Never" when asked to save a password.
    var neverSavePasswordSites: Set<String> = []
    /// Sidebar width in points (drag its right edge to change it).
    var sidebarWidth: Double = 250

    var searchEngine: SearchEngine {
        SearchEngine.all.first { $0.id == searchEngineID } ?? .google
    }

    init() {}

    // Missing keys fall back to defaults, so adding a setting never breaks an existing save file.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Settings()
        sleepAfterMinutes = (try? c.decodeIfPresent(Int.self, forKey: .sleepAfterMinutes)) ?? defaults.sleepAfterMinutes
        defaultArchive = (try? c.decodeIfPresent(ArchiveInterval.self, forKey: .defaultArchive)) ?? defaults.defaultArchive
        searchEngineID = (try? c.decodeIfPresent(String.self, forKey: .searchEngineID)) ?? defaults.searchEngineID
        zoomLevels = (try? c.decodeIfPresent([String: Double].self, forKey: .zoomLevels)) ?? defaults.zoomLevels
        autoPictureInPicture = (try? c.decodeIfPresent(Bool.self, forKey: .autoPictureInPicture)) ?? defaults.autoPictureInPicture
        blockerEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .blockerEnabled)) ?? defaults.blockerEnabled
        preventCrossSiteTracking = (try? c.decodeIfPresent(Bool.self, forKey: .preventCrossSiteTracking))
            ?? defaults.preventCrossSiteTracking
        appearance = (try? c.decodeIfPresent(Appearance.self, forKey: .appearance)) ?? defaults.appearance
        siteAppearance = (try? c.decodeIfPresent(SiteAppearance.self, forKey: .siteAppearance)) ?? defaults.siteAppearance
        verificationCodes = (try? c.decodeIfPresent(Bool.self, forKey: .verificationCodes)) ?? defaults.verificationCodes
        autofillPasswords = (try? c.decodeIfPresent(Bool.self, forKey: .autofillPasswords)) ?? defaults.autofillPasswords
        neverSavePasswordSites = (try? c.decodeIfPresent(Set<String>.self, forKey: .neverSavePasswordSites)) ?? []
        sidebarWidth = (try? c.decodeIfPresent(Double.self, forKey: .sidebarWidth)) ?? defaults.sidebarWidth
    }
}

/// Saved enums decode leniently: a value this build doesn't know (written by a newer or older
/// Sail) becomes the default instead of making the whole save file unreadable.
protocol LenientEnum: RawRepresentable<String>, Decodable {
    static var fallback: Self { get }
}

extension LenientEnum {
    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? Self.fallback
    }
}

enum Appearance: String, Codable, CaseIterable, LenientEnum {
    case system, light, dark
    static let fallback = Appearance.system
    var name: String { switch self { case .system: "System"; case .light: "Light"; case .dark: "Dark" } }
}

/// What web pages are told (prefers-color-scheme). Sites without a dark theme stay as they are:
/// forcing them dark costs CPU on every page and breaks some sites.
enum SiteAppearance: String, Codable, CaseIterable, LenientEnum {
    case matchSail, light, dark
    static let fallback = SiteAppearance.matchSail
    var name: String { switch self { case .matchSail: "Match Sail"; case .light: "Light"; case .dark: "Dark" } }
}

/// How long an unopened Today tab lives before it moves to the Archive.
enum ArchiveInterval: String, Codable, CaseIterable, LenientEnum {
    case hours12, hours24, days7, days30, never
    static let fallback = ArchiveInterval.hours12

    var seconds: TimeInterval? {
        switch self {
        case .hours12: 12 * 3600
        case .hours24: 24 * 3600
        case .days7: 7 * 86400
        case .days30: 30 * 86400
        case .never: nil
        }
    }
}

/// A search engine is just two URL templates; `%s` is replaced by the query.
/// Adding Kagi later is one more entry in `all`.
struct SearchEngine {
    let id: String
    let name: String
    let searchTemplate: String
    let suggestTemplate: String

    static let google = SearchEngine(
        id: "google",
        name: "Google",
        searchTemplate: "https://www.google.com/search?q=%s",
        suggestTemplate: "https://suggestqueries.google.com/complete/search?client=firefox&q=%s")

    // Suggestion endpoints all answer ["query", ["suggestion", …]]. Kagi's needs a login, so none.
    static let all = [
        google,
        SearchEngine(id: "duckduckgo", name: "DuckDuckGo", searchTemplate: "https://duckduckgo.com/?q=%s",
                     suggestTemplate: "https://duckduckgo.com/ac/?q=%s&type=list"),
        SearchEngine(id: "bing", name: "Bing", searchTemplate: "https://www.bing.com/search?q=%s",
                     suggestTemplate: "https://api.bing.com/osjson.aspx?query=%s"),
        SearchEngine(id: "brave", name: "Brave Search", searchTemplate: "https://search.brave.com/search?q=%s",
                     suggestTemplate: "https://search.brave.com/api/suggest?q=%s"),
        SearchEngine(id: "ecosia", name: "Ecosia", searchTemplate: "https://www.ecosia.org/search?q=%s",
                     suggestTemplate: "https://ac.ecosia.org/autocomplete?q=%s&type=list"),
        SearchEngine(id: "kagi", name: "Kagi", searchTemplate: "https://kagi.com/search?q=%s", suggestTemplate: ""),
    ]

    /// Type a keyword, a space, then what to search: "yt lofi" searches YouTube.
    static let keywords: [String: (name: String, template: String)] = [
        "g": ("Google", "https://www.google.com/search?q=%s"),
        "ddg": ("DuckDuckGo", "https://duckduckgo.com/?q=%s"),
        "yt": ("YouTube", "https://www.youtube.com/results?search_query=%s"),
        "w": ("Wikipedia", "https://en.wikipedia.org/w/index.php?search=%s"),
        "gh": ("GitHub", "https://github.com/search?q=%s"),
        "maps": ("Google Maps", "https://www.google.com/maps/search/%s"),
        "amz": ("Amazon", "https://www.amazon.com/s?k=%s"),
    ]

    /// The site a keyword searches ("amz" → Amazon), with its home page for the bar's pill icon.
    static func site(forKeyword key: String) -> (name: String, home: URL?)? {
        guard let site = keywords[key.lowercased()] else { return nil }
        return (site.name, URL(string: site.template).flatMap { $0.host() }.flatMap { URL(string: "https://\($0)") })
    }

    /// "yt lofi" → (YouTube, its search URL), or nil if the text doesn't start with a keyword.
    static func keywordSearch(_ text: String) -> (name: String, url: URL)? {
        let parts = text.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let site = keywords[parts[0].lowercased()] else { return nil }
        let query = parts[1].trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, let url = SearchEngine(id: "", name: "", searchTemplate: site.template, suggestTemplate: "")
            .searchURL(for: query) else { return nil }
        return (site.name, url)
    }

    func searchURL(for query: String) -> URL? {
        fill(searchTemplate, with: query)
    }

    func suggestURL(for query: String) -> URL? {
        suggestTemplate.isEmpty ? nil : fill(suggestTemplate, with: query)
    }

    private func fill(_ template: String, with query: String) -> URL? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) else { return nil }
        return URL(string: template.replacingOccurrences(of: "%s", with: encoded))
    }
}

private extension CharacterSet {
    /// Characters safe inside a query value (so "&", "=" and "+" in a search get encoded).
    static let urlQueryValueAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=+?#")
        return set
    }()
}
