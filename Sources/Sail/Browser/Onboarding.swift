import AppKit
import CoreLocation
import UserNotifications

/// First-run setup (PLAN.md §68): a small window of five steps, each skippable, shown once on a
/// brand-new install and again from Settings › General › Run Setup Again…. It is a plain window
/// beside the browser, never a sheet or a modal: the browser works the whole time.
enum Onboarding {
    static let windowID = "onboarding"
    /// Model download size for the step's button (registry.ollama.ai manifest, Nov 2026: 7.2 GB).
    static let modelDownloadSize = "about 7 GB"
    static let ollamaDownloadPage = URL(string: "https://ollama.com/download")!
    /// Shown at most once per launch by itself (the browser window can appear again).
    @MainActor static var presentedThisLaunch = false

    /// Whether the window opens by itself at launch. `SAIL_ONBOARDING=1` forces it, `=0` never.
    /// A throwaway state folder (SAIL_STATE_DIR: self-tests, the Redesign copy) or a benchmark
    /// never gets it unasked, so a test's window isn't covered by a setup window.
    static func shouldShow(settings: Settings, env: [String: String]) -> Bool {
        if let forced = env["SAIL_ONBOARDING"] { return forced == "1" }
        if env["SAIL_STATE_DIR"] != nil || env["SAIL_BENCH_URLS"] != nil { return false }
        return !settings.onboardingDone
    }

    /// Opened once: it never comes back by itself, whether it was finished, skipped or closed.
    @MainActor static func markDone(_ browser: Browser) {
        guard !browser.settings.onboardingDone else { return }
        browser.settings.onboardingDone = true
        browser.markDirty()
    }

    /// Whether Ollama on `base` already has `model` (GET /api/tags; a name without a tag means ":latest").
    static func ollamaHasModel(_ model: String = LocalModel.ollamaModel, at base: URL) async -> Bool {
        var request = URLRequest(url: base.appendingPathComponent("api/tags"))
        request.timeoutInterval = 2
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]  // straight to this Mac, never through a proxy
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else { return false }
        func full(_ name: String) -> String { name.contains(":") ? name : name + ":latest" }
        return models.contains { ($0["name"] as? String ?? $0["model"] as? String).map(full) == full(model) }
    }
}

/// The setup window's steps, in order.
enum OnboardingStep: Int, CaseIterable {
    case welcome, defaultBrowser, permissions, keychain, localModel

    var title: String {
        switch self {
        case .welcome: "Welcome to Sail"
        case .defaultBrowser: "Default Browser"
        case .permissions: "Permissions"
        case .keychain: "Saved Passwords"
        case .localModel: "Local Model (Optional)"
        }
    }
}

/// The setup window's state and steps, without any UI, so the self-test can drive it
/// (Dev/OnboardingProbes.swift). Everything that reaches macOS goes through `actions`, which the
/// test replaces.
@MainActor @Observable
final class OnboardingModel {
    /// What the steps do outside Sail. `live(browser:)` is the real thing.
    struct Actions {
        var arcDataExists: () -> Bool = { false }
        var openArcImport: () -> Void = {}
        var isDefaultBrowser: () -> Bool = { false }
        /// Asks macOS to make Sail the default for http and https; returns whether it now is, and an error.
        var makeDefaultBrowser: () async -> (isDefault: Bool, error: String?) = { (false, nil) }
        var requestNotifications: () async -> Bool = { false }
        var requestLocation: () async -> Bool = { false }
        /// Reads the password vault key once (macOS asks "Always Allow" here). True when it opened.
        var unlockKeychain: () async -> Bool = { false }
        var openURL: (URL) -> Void = { _ in }
        // The local model (LocalModel.shared in the live actions).
        var resolveEngine: () async -> LocalModel.Engine? = { nil }
        /// The `localModelEngine` setting: "auto", "gateway" or "ollama".
        var engineSetting: () -> String = { "auto" }
        /// Whether this Mac can run Sail's Ollama model (Apple silicon).
        var canRunOllamaModel: () -> Bool = { true }
        var detectOllama: () async -> LocalModel.OllamaPresence = { .missing }
        var ollamaHasModel: () async -> Bool = { false }
        var pullModel: () async -> Void = {}
        var cancelPull: () -> Void = {}
        var pullState: () -> LocalModel.PullState = { .idle }
    }

    /// The setup window's model (SwiftUI's `@State` isn't available in this toolchain).
    static let shared = OnboardingModel()

    var actions = Actions()
    /// Closes the window (set by the view). Called by finish().
    var onFinish: () -> Void = {}

    private(set) var step: OnboardingStep = .welcome
    private(set) var finished = false
    /// Steps passed with Skip (for the test; nothing else reads it).
    private(set) var skipped: Set<OnboardingStep> = []

    // Per-step results (nil = not tried yet).
    private(set) var defaultBrowserResult: String?
    private(set) var defaultBrowserNow = false
    private(set) var notificationsResult: String?
    private(set) var locationResult: String?
    private(set) var keychainResult: String?
    private(set) var keychainOK: Bool?
    private(set) var busy = false

    enum ModelStatus: Equatable {
        case unknown, checking
        /// A local model is ready: which engine has it.
        case ready(LocalModel.Engine)
        case ollamaMissing, ollamaNotRunning
        /// Ollama runs but doesn't have Sail's model yet: offer the download.
        case needsDownload
        /// Engine is set to the gateway, and it isn't answering with the model.
        case gatewayUnavailable
        /// An Intel Mac: Sail's Ollama model can't run here.
        case unsupportedMac
    }
    private(set) var modelStatus: ModelStatus = .unknown

    /// Back to the first step with nothing tried (the window opening again).
    func reset() {
        step = .welcome
        finished = false
        skipped = []
        defaultBrowserResult = nil
        defaultBrowserNow = false
        notificationsResult = nil
        locationResult = nil
        keychainResult = nil
        keychainOK = nil
        busy = false
        modelStatus = .unknown
    }

    var isLast: Bool { step == OnboardingStep.allCases.last }
    var number: Int { step.rawValue + 1 }

    // MARK: Moving between steps

    func next() {
        guard let following = OnboardingStep(rawValue: step.rawValue + 1) else { finish(); return }
        step = following
    }

    func skip() {
        skipped.insert(step)
        next()
    }

    func back() {
        if let previous = OnboardingStep(rawValue: step.rawValue - 1) { step = previous }
    }

    /// Done, Skip Setup, or the window's close button: never blocks the browser.
    func finish() {
        guard !finished else { return }
        finished = true
        onFinish()
    }

    // MARK: Steps

    func makeDefaultBrowser() async {
        busy = true
        defer { busy = false }
        let (isDefault, error) = await actions.makeDefaultBrowser()
        defaultBrowserNow = isDefault
        defaultBrowserResult = isDefault ? "Sail is now your default browser."
            : "macOS kept your current browser\(error.map { " (\($0))" } ?? ""). You can change it later in Settings › General."
    }

    func requestNotifications() async {
        let granted = await actions.requestNotifications()
        notificationsResult = granted ? "Notifications allowed."
            : "Not allowed. You can turn them on later in System Settings › Notifications › Sail."
    }

    func requestLocation() async {
        let granted = await actions.requestLocation()
        locationResult = granted ? "Location allowed. Each site still asks you first."
            : "Not allowed. You can turn it on later in System Settings › Privacy & Security › Location Services."
    }

    func unlockKeychain() async {
        busy = true
        defer { busy = false }
        let ok = await actions.unlockKeychain()
        keychainOK = ok
        keychainResult = ok ? "The password vault is unlocked. macOS won't ask again."
            : "The vault key couldn't be read. Sail will ask again the first time it fills a password."
    }

    /// Looks for a model: whatever engine the setting allows first, then Ollama and Sail's model.
    func checkLocalModel() async {
        modelStatus = .checking
        let engine = await actions.resolveEngine()
        // Left mid-check (Back, Done): check again next time rather than show a half answer.
        if Task.isCancelled { modelStatus = .unknown; return }
        if let engine {
            modelStatus = .ready(engine)
            return
        }
        // Engine set to the gateway: Sail never asks Ollama, so don't offer it.
        if actions.engineSetting() == LocalModel.Engine.gateway.rawValue { modelStatus = .gatewayUnavailable; return }
        let presence = await actions.detectOllama()
        if Task.isCancelled { modelStatus = .unknown; return }
        switch presence {
        case .missing: modelStatus = actions.canRunOllamaModel() ? .ollamaMissing : .unsupportedMac
        case .installedNotRunning: modelStatus = actions.canRunOllamaModel() ? .ollamaNotRunning : .unsupportedMac
        case .running:
            let has = await actions.ollamaHasModel()
            if Task.isCancelled { modelStatus = .unknown; return }
            modelStatus = has ? .ready(.ollama) : actions.canRunOllamaModel() ? .needsDownload : .unsupportedMac
        }
    }

    /// Downloads Sail's model into Ollama, then checks again (a finished download makes it ready).
    func downloadModel() async {
        await actions.pullModel()
        if actions.pullState() == .done { await checkLocalModel() }
    }

    func cancelDownload() { actions.cancelPull() }
}

extension OnboardingModel.Actions {
    /// The real actions. `openWindow` opens one of Sail's windows (the Arc import).
    @MainActor static func live(browser: Browser, openWindow: @escaping (String) -> Void) -> Self {
        let model = LocalModel.shared
        var actions = Self()
        actions.arcDataExists = { FileManager.default.fileExists(atPath: ArcImport.defaultLocation.path) }
        actions.openArcImport = { openWindow("arc-import") }
        actions.isDefaultBrowser = { browser.isDefaultBrowser }
        actions.makeDefaultBrowser = {
            let app = Bundle.main.bundleURL
            var failure: String?
            for scheme in ["http", "https"] {
                do {
                    try await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme)
                } catch {
                    failure = error.localizedDescription
                }
            }
            browser.defaultBrowserRevision += 1
            return (browser.isDefaultBrowser, browser.isDefaultBrowser ? nil : failure)
        }
        actions.requestNotifications = {
            // No bundle (`swift run`): UserNotifications would crash.
            guard Bundle.main.bundleIdentifier != nil else { return false }
            return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        }
        actions.requestLocation = { await OnboardingLocationAsker.shared.ask() }
        actions.unlockKeychain = { await browser.passwords.openVault() }
        actions.openURL = { url in browser.open(url) }
        actions.resolveEngine = { await model.resolveEngine(setting: browser.settings.localModelEngine) }
        actions.engineSetting = { browser.settings.localModelEngine }
        actions.canRunOllamaModel = { LocalModel.isAppleSilicon }
        actions.detectOllama = { await model.detectOllama() }
        actions.ollamaHasModel = { await Onboarding.ollamaHasModel(at: model.ollamaURL) }
        actions.pullModel = { await model.pullOllamaModel() }
        actions.cancelPull = { model.cancelPull() }
        actions.pullState = { model.pull }
        return actions
    }
}

/// Asks macOS once for location permission and waits for the answer (Location.swift makes its own
/// manager later, when a page first asks).
@MainActor
final class OnboardingLocationAsker: NSObject, CLLocationManagerDelegate {
    static let shared = OnboardingLocationAsker()
    private var manager: CLLocationManager?
    private var waiting: CheckedContinuation<CLAuthorizationStatus, Never>?

    func ask() async -> Bool {
        let manager = self.manager ?? CLLocationManager()
        self.manager = manager
        manager.delegate = self
        var status = manager.authorizationStatus
        // Location Services off for the whole Mac: macOS shows no prompt and never answers.
        // (Apple: don't ask this on the main thread.)
        let enabled = await Task.detached { CLLocationManager.locationServicesEnabled() }.value
        guard enabled else { return false }
        if status == .notDetermined, waiting == nil {
            status = await withCheckedContinuation { continuation in
                waiting = continuation
                manager.requestWhenInUseAuthorization()
            }
        }
        return status != .notDetermined && status != .denied && status != .restricted
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            guard manager.authorizationStatus != .notDetermined, let waiting else { return }
            self.waiting = nil
            waiting.resume(returning: manager.authorizationStatus)
        }
    }
}
