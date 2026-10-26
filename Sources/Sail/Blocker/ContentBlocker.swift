import Foundation
import WebKit

/// Built-in ad and tracker blocker (PLAN.md section 2b: network blocking + site-specific element hiding).
///
/// Filter lists (EasyList, EasyPrivacy) are downloaded, converted to WebKit's content-blocker
/// format, compiled once and cached on disk. They're recompiled only when the downloaded lists
/// change (checked at most weekly). Sites can be allowed (blocking off) individually.
///
/// INTERFACE CONTRACT: the rest of Sail only uses the members below. The implementation is
/// filled in separately (FilterConverter etc. live next to this file).
///
/// On disk, inside `directory`:
///   Lists/<name>.txt   downloaded filter lists
///   Compiled/          WebKit's compiled rule lists (read-only mapped, shared by all tabs)
///   manifest.json      last update check, HTTP validators, which compiled lists are current
///   allowlist.json     sites with blocking turned off
@MainActor
final class ContentBlocker {
    /// Compiled rule lists currently in use. Empty until the first load/compile finishes.
    private(set) var ruleLists: [WKContentRuleList] = []
    /// Global on/off.
    var isEnabled = true { didSet { if isEnabled != oldValue { onChange?() } } }
    /// Called on the main actor whenever `ruleLists` or `isEnabled` changes, so open tabs re-apply.
    var onChange: (() -> Void)?

    private let directory: URL
    private var allowedHosts: Set<String> = []

    /// What's on disk. `contentKey` is a hash of the list contents + converter version; the
    /// compiled lists are named after it, so unchanged lists are never recompiled.
    private struct Manifest: Codable {
        var lastCheck: Date?
        var validators: [String: FilterLists.Validators] = [:]
        var contentKey: String?
        /// Converter version the compiled lists were made with.
        var converterVersion: Int?
        var identifiers: [String] = []
    }

    private var manifest = Manifest()
    private let compiledStore: WKContentRuleListStore?
    private var updateTask: Task<Void, Never>?
    private let createdAt = Date()

    private var listsDirectory: URL { directory.appendingPathComponent("Lists", isDirectory: true) }
    private var manifestURL: URL { directory.appendingPathComponent("manifest.json") }
    private var allowlistURL: URL { directory.appendingPathComponent("allowlist.json") }

    init(directory: URL) {
        self.directory = directory
        let compiled = directory.appendingPathComponent("Compiled", isDirectory: true)
        for folder in [directory, directory.appendingPathComponent("Lists"), compiled] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        compiledStore = WKContentRuleListStore(url: compiled)
        if let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
           let saved = try? Self.decoder.decode(Manifest.self, from: data) {
            manifest = saved
        }
        if let data = try? Data(contentsOf: directory.appendingPathComponent("allowlist.json")),
           let hosts = try? JSONDecoder().decode([String].self, from: data) {
            allowedHosts = Set(hosts)
        }
    }

    /// Loads cached compiled lists (fast), then checks for list updates in the background.
    func start() {
        guard updateTask == nil else { return }
        updateTask = Task { [weak self] in
            await self?.loadCompiled()
            self?.isReady = true
            // Long-running sessions still pick up the weekly update; each pass is a no-op until due.
            while !Task.isCancelled {
                await self?.update()
                // Converting needs ~60 MB of short-lived strings; hand the freed pages back to
                // the system now rather than whenever malloc gets around to it.
                malloc_zone_pressure_relief(nil, 0)
                // A failed download (offline on first launch…) is retried in 15 minutes, not a day.
                let failed = self?.lastDownloadFailed ?? false
                try? await Task.sleep(for: .seconds(failed ? 15 * 60 : 24 * 60 * 60))
            }
        }
    }

    /// Cached rule lists are loaded (or there are none yet).
    private(set) var isReady = false
    private var lastDownloadFailed = false

    /// At launch: lets the first page wait (briefly) for the rules, so it isn't loaded unblocked.
    func waitUntilReady(timeout: Duration = .seconds(1)) async {
        let deadline = ContinuousClock.now + timeout
        while !isReady, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Puts the rule lists on a web view's content controller, or removes them if blocking is off
    /// or `url`'s site is allowed. Safe to call repeatedly (e.g. on every main-frame navigation).
    /// Only touches the controller when the outcome changes (blocking on or off for this site, or
    /// new lists): swapping rule lists makes WebKit re-send them to the page process, and doing
    /// that on every navigation (including mid-redirect) cost time on the load path.
    func apply(to controller: WKUserContentController, for url: URL?) {
        let wanted = isEnabled && !isAllowed(url) ? "on-\(listsGeneration)" : "off"
        if (objc_getAssociatedObject(controller, &Self.appliedKey) as? String) == wanted { return }
        controller.removeAllContentRuleLists()
        if wanted != "off" { ruleLists.forEach(controller.add) }
        let hadYouTube = (objc_getAssociatedObject(controller, &Self.appliedKey) as? String).map { $0 != "off" } ?? false
        if wanted == "off" { YouTubeAds.remove(from: controller) } else if !hadYouTube { YouTubeAds.install(on: controller) }
        objc_setAssociatedObject(controller, &Self.appliedKey, wanted, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Bumped whenever new rule lists are published.
    private var listsGeneration = 0
    nonisolated(unsafe) private static var appliedKey: UInt8 = 0

    /// Whether blocking is turned off for this URL's site (by the user).
    /// Sites with blocking turned off, for the Settings window.
    var allowedSites: [String] { allowedHosts.sorted() }

    /// Turns blocking back on for a site listed in Settings.
    func removeAllowedSite(_ site: String) {
        setAllowed(false, for: URL(string: "https://\(site)"))
    }

    /// Allowing a site covers its subdomains too ("google.com" → docs.google.com, mail.google.com).
    func isAllowed(_ url: URL?) -> Bool {
        guard var host = Self.siteKey(url) else { return false }
        while true {
            if allowedHosts.contains(host) { return true }
            guard let dot = host.firstIndex(of: ".") else { return false }
            host = String(host[host.index(after: dot)...])
        }
    }

    func setAllowed(_ allowed: Bool, for url: URL?) {
        guard let host = Self.siteKey(url) else { return }
        if allowed {
            allowedHosts.insert(host)
        } else {
            // Also drop a parent entry that covers this site ("google.com" when on mail.google.com),
            // or blocking would stay off.
            var key = host
            while true {
                allowedHosts.remove(key)
                guard let dot = key.firstIndex(of: ".") else { break }
                key = String(key[key.index(after: dot)...])
            }
        }
        if let data = try? JSONEncoder().encode(allowedHosts.sorted()) {
            try? data.write(to: allowlistURL, options: .atomic)
        }
        onChange?()
    }

    /// "www.example.com" and "example.com" count as the same site.
    static func siteKey(_ url: URL?) -> String? {
        guard let host = url?.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: Loading and updating

    /// Publishes the lists compiled on an earlier run. WebKit maps the files; nothing is parsed.
    private func loadCompiled() async {
        guard let compiledStore, !manifest.identifiers.isEmpty else { return }
        let started = Date()
        var lists: [WKContentRuleList] = []
        for identifier in manifest.identifiers {
            guard let list = try? await compiledStore.contentRuleList(forIdentifier: identifier) else {
                print("[blocker] compiled list \(identifier) missing; will rebuild")
                return
            }
            lists.append(list)
        }
        print("[blocker] loaded \(lists.count) compiled lists in \(Self.ms(since: started)), \(Self.ms(since: createdAt)) after launch (no recompile)")
        publish(lists)
    }

    /// Downloads lists if due, then recompiles only if their contents (or the converter) changed.
    private func update() async {
        let listsDirectory = listsDirectory
        let missing = FilterLists.sources.contains {
            !FileManager.default.fileExists(atPath: listsDirectory.appendingPathComponent("\($0.name).txt").path)
        }
        let due = manifest.lastCheck.map { Date().timeIntervalSince($0) > FilterLists.updateInterval } ?? true
        var listsChanged = missing
        if missing || due {
            var allDownloaded = true
            for source in FilterLists.sources {
                let file = listsDirectory.appendingPathComponent("\(source.name).txt")
                if let validators = await FilterLists.download(source, to: file, validators: manifest.validators[source.name]) {
                    // New validators mean new content; the same ones mean "not modified".
                    if validators != manifest.validators[source.name] { listsChanged = true }
                    manifest.validators[source.name] = validators
                } else {
                    allDownloaded = false
                }
            }
            // A failed check is retried on the next pass (in 15 minutes) instead of waiting a week.
            if allDownloaded { manifest.lastCheck = Date() }
            lastDownloadFailed = !allDownloaded
            saveManifest()
        }

        // Usual case: nothing new downloaded and the cached lists are loaded. Skip reading the
        // ~3.6 MB of list text: decoding it on every launch left ~20 MB in Sail's memory.
        let upToDate = !listsChanged && manifest.converterVersion == FilterConverter.version
            && !ruleLists.isEmpty && ruleLists.count == manifest.identifiers.count
        if upToDate { return }

        guard let (texts, key) = await Task.detached(operation: { FilterLists.read(from: listsDirectory) }).value
        else { return }
        if key == manifest.contentKey && ruleLists.count == manifest.identifiers.count && !ruleLists.isEmpty {
            // Same content: note the converter version so later launches skip this read.
            manifest.converterVersion = FilterConverter.version
            saveManifest()
            return
        }
        await rebuild(texts, key: key)
    }

    /// Converts and compiles the lists, swaps them in, and deletes the compiled lists they replace.
    private func rebuild(_ texts: [(name: String, text: String)], key: String) async {
        guard let compiledStore else { return }
        var started = Date()
        let output = await Task.detached(priority: .utility) { FilterConverter.convert(texts) }.value
        let ruleCount = output.lists.reduce(0) { $0 + $1.count }
        print("[blocker] converted in \(Self.ms(since: started)): \(ruleCount) rules in \(output.lists.count) lists")
        for (name, counts) in output.stats.sorted(by: { $0.key < $1.key }) {
            let skips = counts.filter { $0.key.hasPrefix("skip: ") }.sorted { $0.value > $1.value }
            let skipped = skips.map { "\($0.key.dropFirst(6)) \($0.value)" }.joined(separator: ", ")
            print("[blocker]   \(name): block \(counts["block"] ?? 0), allow \(counts["allow"] ?? 0), "
                  + "hide \(counts["hide"] ?? 0), skipped \(skips.reduce(0) { $0 + $1.value }) (\(skipped))")
        }

        started = Date()
        var lists: [WKContentRuleList] = []
        var identifiers: [String] = []
        for (index, rules) in output.lists.enumerated() {
            let identifier = "sail-\(key)-\(index)"
            guard let list = await Self.compileDroppingBadRules(rules, identifier: identifier, in: compiledStore) else {
                continue
            }
            lists.append(list)
            identifiers.append(identifier)
        }
        print("[blocker] compiled \(lists.count) lists in \(Self.ms(since: started))")
        guard !lists.isEmpty else { return }

        publish(lists)
        manifest.contentKey = key
        manifest.converterVersion = FilterConverter.version
        manifest.identifiers = identifiers
        saveManifest()

        // Anything not in use now is from an older list version (or a failed bisect probe).
        let keep = Set(identifiers)
        for identifier in await compiledStore.availableIdentifiers() ?? [] where !keep.contains(identifier) {
            try? await compiledStore.removeContentRuleList(forIdentifier: identifier)
        }
    }

    /// Compiles one list of `ContentRule.json` objects. If WebKit rejects it, bisects to find and
    /// drop the offending rules rather than losing the whole list.
    static func compileDroppingBadRules(_ rules: [String], identifier: String, in store: WKContentRuleListStore) async -> WKContentRuleList? {
        do {
            return try await compile(rules, identifier: identifier, in: store)
        } catch {
            print("[blocker] \(identifier) failed to compile (\(reason(error))); bisecting")
        }
        let kept = await compilableRules(rules, in: store, depth: 0)
        try? await store.removeContentRuleList(forIdentifier: probeIdentifier)
        print("[blocker] \(identifier): dropped \(rules.count - kept.count) of \(rules.count) rules")
        return kept.isEmpty ? nil : try? await compile(kept, identifier: identifier, in: store)
    }

    private static let probeIdentifier = "sail-bisect-probe"
    /// 2^12 pieces: about a dozen rules per piece for a 50k list, at most a few hundred compiles.
    private static let maxBisectDepth = 12

    /// The rules that survive compilation, in order (exceptions must stay after blocking rules).
    private static func compilableRules(_ rules: [String], in store: WKContentRuleListStore, depth: Int) async -> [String] {
        guard rules.count > 1, depth < maxBisectDepth else { return [] }
        let middle = rules.count / 2
        var kept: [String] = []
        for half in [Array(rules[..<middle]), Array(rules[middle...])] {
            if (try? await compile(half, identifier: probeIdentifier, in: store)) != nil {
                kept += half
            } else {
                kept += await compilableRules(half, in: store, depth: depth + 1)
            }
        }
        return kept
    }

    private static func compile(_ rules: [String], identifier: String, in store: WKContentRuleListStore) async throws -> WKContentRuleList? {
        try await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: ContentRule.list(rules))
    }

    private func publish(_ lists: [WKContentRuleList]) {
        ruleLists = lists
        listsGeneration += 1
        onChange?()
    }

    private func saveManifest() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(manifest) {
            try? data.write(to: manifestURL, options: .atomic)
        }
    }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static func ms(since date: Date) -> String {
        "\(Int(Date().timeIntervalSince(date) * 1000)) ms"
    }

    /// WebKit puts the useful message in the help anchor.
    private static func reason(_ error: Error) -> String {
        (error as NSError).userInfo["NSHelpAnchor"] as? String ?? error.localizedDescription
    }
}
