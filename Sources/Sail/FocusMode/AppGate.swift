import Foundation
import AppKit

/// Focus beyond Sail (PLAN.md section 70): which apps a focus lets through, the time bank, and the
/// steps of the friction ladder. Pure: dates and bundle IDs in, decisions out. The runtime that
/// watches the front app and shows the gate is Browser+AppGate.swift.

/// How an app is treated during a focus block.
enum AppGroup: String, Codable, CaseIterable, Identifiable {
    /// Always lets through (Sail, Finder, tools for work).
    case free
    /// Messaging and mail: the bank drains at 1×.
    case soft
    /// Games, entertainment, social, video: the bank drains at 2×.
    case hard
    /// Other web browsers: blocked outright; only the appeal opens one.
    case browser

    var id: String { rawValue }

    /// Seconds of bank used per second in front.
    var rate: Double {
        switch self {
        case .free, .browser: 0
        case .soft: 1
        case .hard: 2
        }
    }

    var title: String {
        switch self {
        case .free: "Free"
        case .soft: "Soft"
        case .hard: "Hard"
        case .browser: "Browser"
        }
    }
}

/// What the gate knows about an app: enough to group it, nothing about its windows.
struct GateApp: Equatable, Hashable {
    /// Its bundle ID, or `path:<executable>` for an app without one.
    var bundleID: String
    var name: String
    /// `LSApplicationCategoryType` from its Info.plist, if any.
    var category: String?
    /// The running process, for hiding apps that have no bundle ID.
    var pid: pid_t? = nil
    /// A normal app with a Dock icon (`activationPolicy == .regular`). Menu-bar and background
    /// apps (VPN prompts, MFA popovers, clipboard tools) are never gated.
    var regular = true
    /// It can open web links (registered for https): any such app counts as a browser, so a
    /// browser missing from the list below can't pass as Free.
    var opensWeb = false
}

enum AppGate {
    /// Apps that always pass, whatever their category says.
    static let freeApps: Set<String> = [
        "io.github.purabola.sail", "com.apple.finder", "com.apple.systempreferences", "com.apple.Settings",
        "com.apple.ActivityMonitor", "com.apple.iCal", "com.apple.Notes", "com.apple.reminders",
        "com.apple.Preview", "com.apple.dt.Xcode", "com.apple.Terminal", "com.googlecode.iterm2",
        "com.microsoft.VSCode", "com.anthropic.claudefordesktop", "com.apple.iWork.Pages",
        "com.apple.iWork.Numbers", "com.apple.iWork.Keynote", "com.microsoft.Word",
        "com.microsoft.Excel", "com.microsoft.Powerpoint", "com.apple.calculator",
        "com.apple.TextEdit", "com.apple.Passwords", "com.apple.keychainaccess",
        "com.apple.loginwindow", "com.apple.dock", "com.apple.SecurityAgent",
        "com.apple.UserNotificationCenter", "com.apple.controlcenter", "com.apple.Spotlight",
        "com.apple.screencaptureui", "com.apple.ScreenSharing", "com.apple.systemuiserver",
        "com.apple.coreservices.uiagent", "com.apple.FolderActionsDispatcher",
    ]

    static let softApps: Set<String> = [
        "com.apple.MobileSMS", "com.hnc.Discord", "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp",
        "desktop.WhatsApp", "com.apple.mail", "ru.keepcoder.Telegram", "org.telegram.desktop",
        "com.apple.FaceTime", "com.microsoft.teams2", "us.zoom.xos", "com.facebook.archon",
        "org.whispersystems.signal-desktop",
    ]

    static let hardApps: Set<String> = [
        "com.valvesoftware.steam", "com.apple.Music", "com.spotify.client", "com.apple.TV",
        "com.apple.podcasts", "com.netflix.Netflix", "com.mojang.minecraftlauncher",
        "com.epicgames.EpicGamesLauncher", "com.blizzard.bnetlauncher", "com.riotgames.RiotGames.RiotClient",
        "com.apple.gamecenter", "com.apple.games", "tv.twitch.studio", "com.colliderli.iina",
        "org.videolan.vlc", "com.apple.news", "com.apple.Photos",
    ]

    static let browserApps: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome",
        "com.google.Chrome.canary", "com.google.Chrome.beta", "com.google.Chrome.dev",
        "company.thebrowser.Browser", "company.thebrowser.dia", "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly", "com.microsoft.edgemac",
        "com.brave.Browser", "com.operasoftware.Opera", "com.operasoftware.OperaGX",
        "com.kagi.kagimacOS", "app.zen-browser.zen", "com.vivaldi.Vivaldi",
        "com.duckduckgo.macos.browser", "org.chromium.Chromium", "com.naver.Whale",
        "org.torproject.torbrowser", "io.github.qutebrowser", "com.sigmaos.sigmaos.macos",
        "ai.perplexity.comet", "com.openai.atlas",
    ]

    /// The group an app falls into: your override, then known apps, then its App Store category,
    /// then soft (owner decision, §70.1: unknown apps are soft).
    static func group(for app: GateApp, overrides: [String: AppGroup] = [:]) -> AppGroup {
        if app.bundleID == "io.github.purabola.sail" { return .free }  // never gate Sail itself
        if let override = overrides[app.bundleID] { return override }
        if freeApps.contains(app.bundleID) { return .free }
        if browserApps.contains(app.bundleID) || app.opensWeb { return .browser }
        if softApps.contains(app.bundleID) { return .soft }
        if hardApps.contains(app.bundleID) { return .hard }
        // Apple's own system helpers (com.apple.*agent, …UIServer) have no category: let them by.
        if app.category == nil, app.bundleID.hasPrefix("com.apple.") { return .free }
        guard let category = app.category?.lowercased() else { return .soft }
        if category.contains("games") { return .hard }
        let hard = ["entertainment", "social-networking", "video", "music", "photography", "sports", "news", "lifestyle"]
        if hard.contains(where: category.hasSuffix) { return .hard }
        let free = ["developer-tools", "productivity", "education", "utilities", "reference",
                    "business", "graphics-design", "finance", "medical", "healthcare-fitness", "weather"]
        if free.contains(where: category.hasSuffix) { return .free }
        return .soft
    }

    /// An installed app as the gate sees it (bundle ID, name, category, whether it opens web
    /// links), for Settings' Add App and its menus. Nil for Sail or a bundle without an ID.
    static func installedApp(at url: URL) -> GateApp? {
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, id != "io.github.purabola.sail" else { return nil }
        var name = FileManager.default.displayName(atPath: url.path)
        if name.hasSuffix(".app") { name.removeLast(4) }
        let web = NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!)
            .contains { $0.standardizedFileURL == url.standardizedFileURL }
        return GateApp(bundleID: id, name: name, category: bundle.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String,
                       opensWeb: web)
    }

    static func installedApp(bundleID: String) -> GateApp? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).flatMap(installedApp(at:))
    }

    /// Coming back to the app you just left within this many seconds skips the pause.
    static let returnGrace: TimeInterval = 60
    /// The pause before a bank pass opens the app.
    static let pauseSeconds = 5
    /// Upper bounds on passes.
    static let maxAgentMinutes = 5
    static let appealMinutes = 5
}

/// One stretch of bank spending: `app` was in front from `start` to `end` (nil = still in front),
/// costing `rate` bank seconds per second.
struct BankSpan: Codable, Equatable {
    var app: String
    var start: Date
    var end: Date?
    var rate: Double

    func cost(at now: Date) -> TimeInterval {
        max(0, min(end ?? now, now).timeIntervalSince(start)) * rate
    }
}

/// A pass for one app from the agent or the appeal: the app may be in front until `end`.
struct AppPass: Codable, Equatable {
    enum Source: String, Codable { case agent, appeal }
    var app: String
    var start: Date
    var end: Date
    var source: Source

    func isValid(at now: Date) -> Bool { now >= start && now < end }
}

/// Something that happened at the gate, for the focus summary.
struct GateEvent: Codable, Equatable {
    enum Kind: String, Codable {
        case pause, ask, allowed, denied, agentFailed, appeal, browserRefused
    }
    var kind: Kind
    var app: String
    var name: String
    var at: Date
    /// What you typed for an ask, or the agent's reason for its verdict.
    var text: String?
    var minutes: Int?
}

/// The gate's part of a running focus. Saved inside `FocusSession`, so quitting and relaunching
/// keeps the bank, the passes and the log.
struct FocusGate: Codable, Equatable {
    /// Share of focus time earned into the bank, copied at the start (15 = 15 %).
    var percent: Int
    /// Bank available from the first second, counted against the share (§70.1: 2 minutes).
    var upfrontSeconds: TimeInterval = 120
    var spans: [BankSpan] = []
    var passes: [AppPass] = []
    var log: [GateEvent] = []
    /// Your groups for apps, copied at the start like the percent, so changing Settings mid-focus
    /// can't let an app through.
    var overrides: [String: AppGroup] = [:]

    init(percent: Int, upfrontSeconds: TimeInterval = 120, overrides: [String: AppGroup] = [:]) {
        self.percent = percent
        self.upfrontSeconds = upfrontSeconds
        self.overrides = overrides
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        percent = (try? c.decodeIfPresent(Int.self, forKey: .percent)) ?? 15
        upfrontSeconds = (try? c.decodeIfPresent(TimeInterval.self, forKey: .upfrontSeconds)) ?? 120
        spans = (try? c.decodeIfPresent([BankSpan].self, forKey: .spans)) ?? []
        passes = (try? c.decodeIfPresent([AppPass].self, forKey: .passes)) ?? []
        log = (try? c.decodeIfPresent([GateEvent].self, forKey: .log)) ?? []
        overrides = (try? c.decodeIfPresent([String: AppGroup].self, forKey: .overrides)) ?? [:]
    }

    private var share: Double { Double(min(max(percent, 0), 100)) / 100 }

    /// Bank earned by `now`: the upfront float or the share of focus done so far, whichever is
    /// more, never more than the share of the whole focus.
    func earned(in session: FocusSession, at now: Date) -> TimeInterval {
        let whole = Double(session.focusMinutes * 60) * share
        let soFar = session.focusDone(at: now) * share
        return min(whole, max(min(upfrontSeconds, whole), soFar))
    }

    func spent(at now: Date) -> TimeInterval {
        spans.reduce(0) { $0 + $1.cost(at: now) }
    }

    func balance(in session: FocusSession, at now: Date) -> TimeInterval {
        max(0, earned(in: session, at: now) - spent(at: now))
    }

    /// The span still open (an app with a bank pass is in front), if any.
    var openSpan: BankSpan? { spans.last.flatMap { $0.end == nil ? $0 : nil } }

    mutating func openSpan(app: String, rate: Double, at now: Date) {
        closeSpan(at: now)
        spans.append(BankSpan(app: app, start: now, end: nil, rate: rate))
    }

    mutating func closeSpan(at now: Date) {
        guard let last = spans.indices.last, spans[last].end == nil else { return }
        spans[last].end = max(now, spans[last].start)
    }

    func pass(for app: String, at now: Date) -> AppPass? {
        passes.last { $0.app == app && $0.isValid(at: now) }
    }

    /// Asks to the agent this focus, oldest first, with what it said back.
    var asks: [(reason: String, verdict: GateEvent?)] {
        var result: [(String, GateEvent?)] = []
        for (index, event) in log.enumerated() where event.kind == .ask {
            let answer = log[(index + 1)...].first { [.allowed, .denied, .agentFailed].contains($0.kind) && $0.app == event.app }
            result.append((event.text ?? "", answer))
        }
        return result
    }

    /// The most the agent may grant next: 5, then 3, 2, 1 after each yes this focus.
    var agentCeiling: Int {
        let yeses = log.filter { $0.kind == .allowed }.count
        return [5, 3, 2, 1][min(yeses, 3)]
    }

    /// "Discord 6 m from bank · 2 asks, 1 yes · 1 appeal", or nil when nothing happened.
    func summary(at now: Date) -> String? {
        var parts: [String] = []
        let spent = Int(spent(at: now) / 60)
        if !spans.isEmpty { parts.append("\(max(spent, 1)) m from the bank") }
        let asks = log.filter { $0.kind == .ask }.count
        let yes = log.filter { $0.kind == .allowed }.count
        if asks > 0 { parts.append("\(asks) ask\(asks == 1 ? "" : "s"), \(yes) yes") }
        let appeals = log.filter { $0.kind == .appeal }.count
        if appeals > 0 { parts.append("\(appeals) appeal\(appeals == 1 ? "" : "s")") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The gate's next step for an app that just came to the front (the friction ladder).
enum GateStep: Equatable {
    /// Let it through now (free app, valid pass, or coming back within the grace time).
    case pass
    /// Bank has time: a 5 s pause, then the app opens and drains the bank.
    case pause
    /// Bank empty: ask the agent.
    case ask
    /// No agent to ask (no key) or it said no: the appeal is what's left.
    case appeal
    /// A browser: refused, with the appeal as the only way through.
    case browser
}

extension FocusGate {
    /// What the gate offers for `app` (in `group`) at `now`. `lastLeft` is when you last left this
    /// app with a bank pass; `hasAgent` is whether an agent can be asked; `denied` is whether the
    /// agent already said no to this app in this showing of the gate.
    func step(for app: String, group: AppGroup, in session: FocusSession, at now: Date,
              lastLeft: (app: String, at: Date)?, hasAgent: Bool, denied: Bool = false) -> GateStep {
        if group == .free || pass(for: app, at: now) != nil { return .pass }
        if group == .browser { return .browser }
        let balance = balance(in: session, at: now)
        if balance >= 1 {
            if let lastLeft, lastLeft.app == app, now.timeIntervalSince(lastLeft.at) < AppGate.returnGrace { return .pass }
            return .pause
        }
        return hasAgent && !denied ? .ask : .appeal
    }
}
