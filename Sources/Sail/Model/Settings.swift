import Foundation

struct Settings: Codable {
    /// Minutes a background tab stays loaded before it's put to sleep.
    var sleepAfterMinutes = 30
    /// Archive time given to new Spaces.
    var defaultArchive = ArchiveInterval.hours12
    var searchEngineID = SearchEngine.google.id
    /// Page zoom per site ("example.com": 1.25). Sites at 100% aren't stored.
    var zoomLevels: [String: Double] = [:]
    /// Website notifications: each site's answer to "Allow … to show notifications?", by origin
    /// ("https://mail.google.com", with ":port" when not the default). Kept on disk, unlike camera
    /// and microphone answers: pages read it at load (SiteNotifications.swift).
    var notificationSites: [String: Bool] = [:]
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
    /// In dark website mode, wait briefly for a bright loading screen to clear.
    var preventWhiteFlashes = true
    /// How strongly the current Space's colour tints the browser window (PLAN.md §66).
    var spaceTint = SpaceTint.medium
    /// Your own colours for Sail's palette (Settings › General › Colours); empty = Sail's own.
    var palette = CustomPalette()
    /// Offer verification codes from Messages and Mail when a site asks for one.
    var verificationCodes = true
    /// Your own Google Cloud OAuth client ID ("Desktop app") for Gmail codes; its secret and the
    /// sign-in are kept in the Keychain, not here.
    var gmailClientID = ""
    /// The connected Gmail address ("" when not connected). Saying "connected" without a Keychain
    /// read means Sail doesn't touch the Keychain at launch.
    var gmailAccount = ""
    /// Fill saved passwords in as soon as a login form appears.
    var autofillPasswords = true
    /// Sites where you chose "Never" when asked to save a password.
    var neverSavePasswordSites: Set<String> = []
    /// Fill in and offer to save payment cards (each fill still asks for Touch ID).
    var saveAndFillCards = true
    /// Sites where you chose "Never for This Site" when asked to save a card.
    var neverSaveCardSites: Set<String> = []
    /// Sidebar width in points (drag its right edge to change it).
    var sidebarWidth: Double = 250
    /// Site-search keywords you added or changed, and built-in ones you deleted. Only the
    /// differences are stored, so keywords added to Sail later still reach existing users.
    var customKeywords: [String: KeywordSite] = [:]
    var removedKeywords: Set<String> = []
    /// Menu shortcuts you changed, keyed by `ShortcutID` raw value. The live copy is
    /// `Browser.shortcutOverrides` (menus must not observe all of `settings`); this one is for saving.
    var shortcutOverrides: [String: ShortcutOverride] = [:]
    /// Focus (Settings › Focus): what a new focus starts with. Starting one remembers its choices
    /// here, so the next one starts the same way. `focusBreakEvery` 0 = no breaks.
    var focusMinutes = 45
    var focusBreakEvery = 0
    var focusBreakMinutes = 5
    var focusLastTask = ""
    var focusLastIcon = FocusStyle.icons[0]
    /// Length of an unplanned break (taken after the challenge).
    var focusUnplannedBreakMinutes = 5
    /// Sites that rest during focus.
    var focusBlocklist = FocusSession.defaultBlocklist
    /// Sites switched off in the Start Focus sheet: still offered there, unchecked, next time.
    var focusOfferedSites: [String] = []
    /// Let Claude (if installed) write and grade the challenge's written answer.
    var focusUseClaude = true
    /// Where the floating timer sits while Sail isn't the app in front.
    var focusPanelCorner = FocusPanelCorner.topRight
    /// Other apps during focus (PLAN.md section 70): gate them, and the share of focus time earned
    /// into the bank. Your group for an app (bundle ID → group) wins over Sail's guess; apps the
    /// gate has met are remembered by name so Settings can list them.
    var focusGateApps = true
    var focusGatePercent = 15
    var focusAppGroups: [String: AppGroup] = [:]
    var focusSeenApps: [String: String] = [:]
    /// Screen Time (Settings › Privacy): count active time per day. After this many minutes with
    /// no input (and no sound playing in front), the time since your last input is taken back out.
    var screenTimeEnabled = true
    var screenTimeIdleMinutes = 5
    /// Upload buttons offer the clipboard and your latest files before Finder (UploadChooser).
    var uploadSuggestions = true
    /// Name tabs opened from links after what they show, when the page's title says nothing
    /// (PLAN.md 59), and whether a local model may read the page when the rules find nothing.
    /// `tabNamingModel`: the model's id ("" = Sail picks, see LocalModel).
    var tabAutoNaming = true
    var tabNamingUsesModel = true
    var tabNamingModel = ""
    /// Peek (PLAN.md 60): shift-click a link to open it in a card floating over the page. And the
    /// shift-hover preview: a few facts and bullets about a link's page, near the mouse
    /// (`linkPreviewUsesModel`: the bullets come from the local model; off = only the page's own data).
    var peekEnabled = true
    /// Arc's other Peek: links from a pinned tab to another site. Off here: it changes what a
    /// plain click does, which the owner didn't ask for.
    var peekFromPinnedTabs = false
    var linkPreviews = true
    var linkPreviewUsesModel = true
    /// Which program runs that local model: "auto" (the Rapid-MLX gateway if it has the model, else
    /// Ollama), "gateway" or "ollama" (LocalModel.Engine).
    var localModelEngine = "auto"
    /// The first-launch welcome has been seen. A save file from before it existed counts as seen
    /// (decoded as true), so only a brand-new install shows it.
    var onboardingDone = false

    /// Settings offers 3, 5 and 10 minutes; a hand-edited save file can't make one passed
    /// challenge a break of hours.
    static func clampUnplannedBreak(_ minutes: Int) -> Int { min(max(minutes, 1), 15) }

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
        notificationSites = (try? c.decodeIfPresent([String: Bool].self, forKey: .notificationSites)) ?? defaults.notificationSites
        autoPictureInPicture = (try? c.decodeIfPresent(Bool.self, forKey: .autoPictureInPicture)) ?? defaults.autoPictureInPicture
        blockerEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .blockerEnabled)) ?? defaults.blockerEnabled
        preventCrossSiteTracking = (try? c.decodeIfPresent(Bool.self, forKey: .preventCrossSiteTracking))
            ?? defaults.preventCrossSiteTracking
        appearance = (try? c.decodeIfPresent(Appearance.self, forKey: .appearance)) ?? defaults.appearance
        siteAppearance = (try? c.decodeIfPresent(SiteAppearance.self, forKey: .siteAppearance)) ?? defaults.siteAppearance
        preventWhiteFlashes = (try? c.decodeIfPresent(Bool.self, forKey: .preventWhiteFlashes))
            ?? defaults.preventWhiteFlashes
        spaceTint = (try? c.decodeIfPresent(SpaceTint.self, forKey: .spaceTint)) ?? defaults.spaceTint
        palette = (try? c.decodeIfPresent(CustomPalette.self, forKey: .palette)) ?? defaults.palette
        verificationCodes = (try? c.decodeIfPresent(Bool.self, forKey: .verificationCodes)) ?? defaults.verificationCodes
        autofillPasswords = (try? c.decodeIfPresent(Bool.self, forKey: .autofillPasswords)) ?? defaults.autofillPasswords
        gmailClientID = (try? c.decodeIfPresent(String.self, forKey: .gmailClientID)) ?? ""
        gmailAccount = (try? c.decodeIfPresent(String.self, forKey: .gmailAccount)) ?? ""
        neverSavePasswordSites = (try? c.decodeIfPresent(Set<String>.self, forKey: .neverSavePasswordSites)) ?? []
        saveAndFillCards = (try? c.decodeIfPresent(Bool.self, forKey: .saveAndFillCards)) ?? defaults.saveAndFillCards
        neverSaveCardSites = (try? c.decodeIfPresent(Set<String>.self, forKey: .neverSaveCardSites)) ?? defaults.neverSaveCardSites
        sidebarWidth = (try? c.decodeIfPresent(Double.self, forKey: .sidebarWidth)) ?? defaults.sidebarWidth
        customKeywords = (try? c.decodeIfPresent([String: Lenient<KeywordSite>].self, forKey: .customKeywords))?
            .compactMapValues(\.value) ?? defaults.customKeywords
        removedKeywords = (try? c.decodeIfPresent(Set<String>.self, forKey: .removedKeywords)) ?? defaults.removedKeywords
        // Only commands that still exist and can be changed, and not a "change" back to the default
        // keys (either would leave Restore All Defaults on with nothing visibly changed).
        shortcutOverrides = ((try? c.decodeIfPresent([String: Lenient<ShortcutOverride>].self, forKey: .shortcutOverrides))?
            .compactMapValues(\.value) ?? defaults.shortcutOverrides)
            .filter { key, change in
                guard let id = ShortcutID(rawValue: key), id.isRebindable else { return false }
                return change != id.defaultBinding.map(ShortcutOverride.keys)
            }
        focusMinutes = (try? c.decodeIfPresent(Int.self, forKey: .focusMinutes)) ?? defaults.focusMinutes
        focusBreakEvery = (try? c.decodeIfPresent(Int.self, forKey: .focusBreakEvery)) ?? defaults.focusBreakEvery
        focusBreakMinutes = (try? c.decodeIfPresent(Int.self, forKey: .focusBreakMinutes)) ?? defaults.focusBreakMinutes
        focusLastTask = (try? c.decodeIfPresent(String.self, forKey: .focusLastTask)) ?? defaults.focusLastTask
        focusLastIcon = FocusStyle.symbol((try? c.decodeIfPresent(String.self, forKey: .focusLastIcon)) ?? nil)
        focusUnplannedBreakMinutes = Self.clampUnplannedBreak((try? c.decodeIfPresent(Int.self, forKey: .focusUnplannedBreakMinutes))
            ?? defaults.focusUnplannedBreakMinutes)
        focusBlocklist = (try? c.decodeIfPresent([String].self, forKey: .focusBlocklist)) ?? defaults.focusBlocklist
        focusOfferedSites = (try? c.decodeIfPresent([String].self, forKey: .focusOfferedSites)) ?? defaults.focusOfferedSites
        focusUseClaude = (try? c.decodeIfPresent(Bool.self, forKey: .focusUseClaude)) ?? defaults.focusUseClaude
        focusPanelCorner = (try? c.decodeIfPresent(FocusPanelCorner.self, forKey: .focusPanelCorner)) ?? defaults.focusPanelCorner
        focusGateApps = (try? c.decodeIfPresent(Bool.self, forKey: .focusGateApps)) ?? defaults.focusGateApps
        focusGatePercent = min(max((try? c.decodeIfPresent(Int.self, forKey: .focusGatePercent)) ?? defaults.focusGatePercent, 0), 50)
        focusAppGroups = (try? c.decodeIfPresent([String: AppGroup].self, forKey: .focusAppGroups)) ?? defaults.focusAppGroups
        focusSeenApps = (try? c.decodeIfPresent([String: String].self, forKey: .focusSeenApps)) ?? defaults.focusSeenApps
        screenTimeEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .screenTimeEnabled)) ?? defaults.screenTimeEnabled
        screenTimeIdleMinutes = min(max((try? c.decodeIfPresent(Int.self, forKey: .screenTimeIdleMinutes))
            ?? defaults.screenTimeIdleMinutes, 1), 30)
        uploadSuggestions = (try? c.decodeIfPresent(Bool.self, forKey: .uploadSuggestions)) ?? defaults.uploadSuggestions
        tabAutoNaming = (try? c.decodeIfPresent(Bool.self, forKey: .tabAutoNaming)) ?? defaults.tabAutoNaming
        tabNamingUsesModel = (try? c.decodeIfPresent(Bool.self, forKey: .tabNamingUsesModel)) ?? defaults.tabNamingUsesModel
        tabNamingModel = (try? c.decodeIfPresent(String.self, forKey: .tabNamingModel)) ?? defaults.tabNamingModel
        peekEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .peekEnabled)) ?? defaults.peekEnabled
        peekFromPinnedTabs = (try? c.decodeIfPresent(Bool.self, forKey: .peekFromPinnedTabs)) ?? defaults.peekFromPinnedTabs
        linkPreviews = (try? c.decodeIfPresent(Bool.self, forKey: .linkPreviews)) ?? defaults.linkPreviews
        linkPreviewUsesModel = (try? c.decodeIfPresent(Bool.self, forKey: .linkPreviewUsesModel)) ?? defaults.linkPreviewUsesModel
        localModelEngine = (try? c.decodeIfPresent(String.self, forKey: .localModelEngine))
            .flatMap { $0 == "auto" || LocalModel.Engine(rawValue: $0) != nil ? $0 : nil } ?? defaults.localModelEngine
        onboardingDone = (try? c.decodeIfPresent(Bool.self, forKey: .onboardingDone)) ?? true
    }

    /// The keywords in effect: the built-in ones you kept, plus yours (yours win).
    var keywords: [String: KeywordSite] {
        SearchEngine.defaultKeywords.filter { !removedKeywords.contains($0.key) }
            .merging(customKeywords) { _, custom in custom }
    }

    /// Adds, changes (`site`) or deletes (nil) a keyword. A built-in keyword set back to its
    /// built-in site stops being stored, so it keeps following Sail's default.
    mutating func setKeyword(_ key: String, to site: KeywordSite?) {
        let key = key.lowercased()
        if let site {
            removedKeywords.remove(key)
            customKeywords[key] = SearchEngine.defaultKeywords[key] == site ? nil : site
        } else {
            customKeywords[key] = nil
            if SearchEngine.defaultKeywords[key] != nil { removedKeywords.insert(key) }
        }
    }

    mutating func restoreDefaultKeywords() {
        customKeywords = [:]
        removedKeywords = []
    }
}

/// Decodes a value, or nil if it's malformed, so one bad entry in a saved dictionary drops only
/// that entry instead of the whole dictionary.
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

/// A site you can search by typing its keyword and a space ("yt lofi"). `template` holds `%s`
/// where the search goes.
struct KeywordSite: Codable, Hashable {
    var name: String
    var template: String

    /// The site's home page, for its icon.
    var home: URL? {
        URL(string: template.replacingOccurrences(of: "%s", with: "x")).flatMap { $0.host() }
            .flatMap { URL(string: "https://\($0)") }
    }

    /// Why a keyword can't be saved, or nil if it can. `existing` is every keyword in use other
    /// than the one being edited.
    static func problem(keyword: String, name: String, template: String, existing: Set<String>) -> String? {
        let key = keyword.trimmingCharacters(in: .whitespaces)
        if key.isEmpty { return "Type a keyword." }
        if key.contains(where: \.isWhitespace) { return "A keyword can't contain spaces." }
        if key != key.lowercased() { return "Use lowercase letters for the keyword." }
        if !key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) {
            return "Use letters and numbers only."
        }
        if existing.contains(key) { return "“\(key)” is already a keyword." }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Type the site's name." }
        let template = template.trimmingCharacters(in: .whitespaces)
        guard template.contains("%s") else { return "Put %s in the URL where the search goes." }
        guard let url = URL(string: template.replacingOccurrences(of: "%s", with: "x")),
              url.scheme == "https" || url.scheme == "http", url.host()?.isEmpty == false else {
            return "The URL must start with https:// or http://."
        }
        return nil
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

/// How much of the current Space's colour the browser window's chrome takes (Theme.swift, SpaceDye).
enum SpaceTint: String, Codable, CaseIterable, LenientEnum {
    case off, soft, medium, strong
    static let fallback = SpaceTint.medium
    var name: String { switch self { case .off: "Off"; case .soft: "Soft"; case .medium: "Medium"; case .strong: "Strong" } }
    /// Multiplies the dye's saturation; 0 is the plain neutral desk.
    var amount: Double { switch self { case .off: 0; case .soft: 0.5; case .medium: 1; case .strong: 1.7 } }
}

/// A screen corner for the floating focus timer.
enum FocusPanelCorner: String, Codable, CaseIterable, LenientEnum {
    case topLeft, topRight, bottomLeft, bottomRight
    static let fallback = FocusPanelCorner.topRight
    var name: String {
        switch self {
        case .topLeft: "Top Left"
        case .topRight: "Top Right"
        case .bottomLeft: "Bottom Left"
        case .bottomRight: "Bottom Right"
        }
    }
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

    /// Type a keyword, a space, then what to search: "yt lofi" searches YouTube. These are the
    /// built-in ones; `Settings.keywords` is the table in effect (yours included).
    static let defaultKeywords: [String: KeywordSite] = [
        "g": KeywordSite(name: "Google", template: "https://www.google.com/search?q=%s"),
        "ddg": KeywordSite(name: "DuckDuckGo", template: "https://duckduckgo.com/?q=%s"),
        "yt": KeywordSite(name: "YouTube", template: "https://www.youtube.com/results?search_query=%s"),
        "w": KeywordSite(name: "Wikipedia", template: "https://en.wikipedia.org/w/index.php?search=%s"),
        "gh": KeywordSite(name: "GitHub", template: "https://github.com/search?q=%s"),
        "maps": KeywordSite(name: "Google Maps", template: "https://www.google.com/maps/search/%s"),
        "amz": KeywordSite(name: "Amazon", template: "https://www.amazon.com/s?k=%s"),
    ]

    /// The site a keyword searches ("amz" → Amazon), with its home page for the bar's pill icon.
    static func site(forKeyword key: String, in keywords: [String: KeywordSite]) -> (name: String, home: URL?)? {
        guard let site = keywords[key.lowercased()] else { return nil }
        return (site.name, site.home)
    }

    /// "yt lofi" → (YouTube, its search URL), or nil if the text doesn't start with a keyword.
    static func keywordSearch(_ text: String, in keywords: [String: KeywordSite]) -> (name: String, url: URL)? {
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
