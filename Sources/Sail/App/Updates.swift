import AppKit
import Observation
import Sparkle

/// In-app updates for the friends build (PLAN.md §72), with Sparkle's own windows. Only a friends
/// build whose Info.plist carries a feed (`SUFeedURL`) and its key (`SUPublicEDKey`) has them: in the
/// owner's build nothing here is created, no feed is ever contacted and no update UI shows, since a
/// friends update would replace the owner's app with one missing the owner's features.
///
/// During a focus (§70) nothing prompts and nothing relaunches: a scheduled check is skipped and made
/// up when the focus ends, and "Install and Relaunch" waits for that too. Quitting mid-focus still
/// installs a prepared update (Sparkle's installer does it on any exit), while SailWatch reopens Sail:
/// `installNote` tells SailWatch to let the installer finish first.
@MainActor @Observable
final class Updates: NSObject {
    static let shared = Updates()

    // MARK: Whether this build updates itself

    /// `SAIL_UPDATE_TEST` is the one way in for a test run; it can't turn updates on in the owner's build.
    nonisolated static func allowed(edition: Edition, info: [String: Any], env: [String: String]) -> Bool {
        guard edition == .friends, let feed = (info["SUFeedURL"] as? String).flatMap(URL.init(string:)),
              let key = info["SUPublicEDKey"] as? String, !key.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        let updateTest = env["SAIL_UPDATE_TEST"] != nil
        guard feed.scheme == "https" && feed.host != nil || updateTest && feed.host == "127.0.0.1" else { return false }
        return updateTest || !isTestRun(env)
    }

    nonisolated static func isTestRun(_ env: [String: String]) -> Bool {
        env["SAIL_STATE_DIR"] != nil || env["SAIL_BENCH_URLS"] != nil
            || env.keys.contains { $0.hasPrefix("SAIL_") && $0.hasSuffix("TEST") }
    }

    /// `SAIL_UPDATE_TEST` builds the updater without starting it, so nothing is fetched;
    /// `SAIL_UPDATE_TEST=start` starts it (a hand test against a local feed).
    nonisolated static func starts(env: [String: String]) -> Bool {
        env["SAIL_UPDATE_TEST"].map { $0 == "start" } ?? true
    }

    // MARK: The updater

    @ObservationIgnored private(set) var controller: SPUStandardUpdaterController?
    @ObservationIgnored private weak var browser: Browser?
    @ObservationIgnored private var watching: [NSKeyValueObservation] = []
    private(set) var canCheck = false
    /// `start` has run, so a missing updater means "never", not "not yet" (for the self-test).
    @ObservationIgnored private(set) var asked = false

    /// Settings › General. Sparkle keeps both in the app's preferences (its own window can change them
    /// too, so they're followed); written only when changed here.
    var checksAutomatically = false {
        didSet {
            guard let updater = controller?.updater, updater.automaticallyChecksForUpdates != checksAutomatically else { return }
            updater.automaticallyChecksForUpdates = checksAutomatically
        }
    }
    var installsAutomatically = false {
        didSet {
            guard let updater = controller?.updater, updater.automaticallyDownloadsUpdates != installsAutomatically else { return }
            updater.automaticallyDownloadsUpdates = installsAutomatically
        }
    }

    /// Once, when Sail has launched. Does nothing in a build without updates.
    func start(_ browser: Browser, enabled: Bool = Edition.hasUpdates, env: [String: String] = ProcessInfo.processInfo.environment) {
        asked = true
        guard enabled, controller == nil else { return }
        attach(browser)
        removeInstallNote()  // that update is over
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        watching = [
            controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
                MainActor.assumeIsolated { self?.canCheck = updater.canCheckForUpdates }
            },
            controller.updater.observe(\.automaticallyChecksForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
                MainActor.assumeIsolated { self?.checksAutomatically = updater.automaticallyChecksForUpdates }
            },
            controller.updater.observe(\.automaticallyDownloadsUpdates, options: [.initial, .new]) { [weak self] updater, _ in
                MainActor.assumeIsolated { self?.installsAutomatically = updater.automaticallyDownloadsUpdates }
            },
        ]
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.showWaitingUpdate() }
        }
        if Self.starts(env: env) { controller.startUpdater() }
    }

    func attach(_ browser: Browser) { self.browser = browser }

    func check() { controller?.checkForUpdates(nil) }

    // MARK: Waiting for a focus to end

    @ObservationIgnored private var hold = UpdateHold()
    @ObservationIgnored private var followingFocus = false
    /// The scheduled check a focus skipped (tests put a stand-in here).
    @ObservationIgnored lazy var checkAgain: () -> Void = { [weak self] in
        guard let updater = self?.controller?.updater, updater.automaticallyChecksForUpdates, !updater.sessionInProgress else { return }
        updater.checkForUpdatesInBackground()
    }

    private var focusRunning: Bool { browser?.focus != nil }

    /// A scheduled check found an update, and its window waits until you come back to Sail. Sparkle
    /// would open it then even during a focus, so Sail does the waiting.
    @ObservationIgnored private(set) var updateWaits = false
    /// Opens the window of the update already found (tests put stand-ins in both).
    @ObservationIgnored lazy var showUpdate: () -> Void = { [weak self] in self?.controller?.updater.checkForUpdates() }
    @ObservationIgnored var sailIsActive: () -> Bool = { NSApp.isActive }

    func updateFoundWaits(_ waits: Bool) { updateWaits = waits }

    /// Sail came to the front, or a focus ended.
    func showWaitingUpdate() {
        guard updateWaits else { return }
        if focusRunning { followFocus(); return }
        guard sailIsActive() else { return }
        updateWaits = false
        showUpdate()
    }

    /// A relaunch Sparkle is about to do: true if it has to wait, and `resume` then runs once, later.
    func postponesRelaunch(_ resume: @escaping () -> Void) -> Bool {
        guard hold.postponesRelaunch(focusRunning: focusRunning, resume: resume) else { return false }
        // Sparkle's window stays up with its button spent, so say why nothing happens.
        browser?.showToast("Sail will update when your focus ends", symbol: "leaf.fill")
        followFocus()
        return true
    }

    /// Whether a check may run, or an update it found may show. Asking for one yourself always works.
    func allowsCheck(scheduled: Bool) -> Bool {
        if hold.allowsCheck(scheduled: scheduled, focusRunning: focusRunning) { return true }
        followFocus()
        return false
    }

    /// Watches the focus only while something waits for its end. The change arrives before it's made,
    /// so this looks a turn later: by then the focus is saved as over and SailWatch has been stopped.
    private func followFocus() {
        guard !followingFocus, let browser else { return }
        followingFocus = true
        withObservationTracking { _ = browser.focus } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.followingFocus = false
                let release = self.hold.focusChanged(running: self.focusRunning)
                if self.hold.isWaiting { self.followFocus() }
                switch release {
                case .nothing: break
                case .relaunch(let resume): resume()
                case .check: self.checkAgain()
                }
                self.showWaitingUpdate()
            }
        }
    }

    // MARK: Quitting

    /// Left in the state folder once an update is ready to install, holding the build it replaces.
    /// SailWatch reads it if Sail exits during a focus (Sources/SailWatch/main.swift).
    private var installNote: URL? { browser?.store.directory.appendingPathComponent("focus-watch-update") }

    func noteInstallOnQuit(build: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) {
        guard let installNote, let build else { return }
        try? build.write(to: installNote, atomically: true, encoding: .utf8)
    }

    /// Nothing will be installed after all, so SailWatch has nothing to wait for.
    func removeInstallNote() { if let installNote { try? FileManager.default.removeItem(at: installNote) } }

    @ObservationIgnored private var handlingUpdate = false
    @ObservationIgnored private var quitWhenDone = false

    /// The last window closed. Sparkle closes its update window a moment before it opens the download
    /// one; with the browser window closed, Sail would quit in between and nothing would be installed.
    func mayQuitWithoutWindows() -> Bool {
        quitWhenDone = handlingUpdate
        return !handlingUpdate
    }

    /// Sparkle is about to quit Sail. If an open sheet refuses that, closing the window still has to quit.
    func installStarts() { handlingUpdate = false }

    func handlingUpdateChanged(_ handling: Bool) {
        handlingUpdate = handling
        guard !handling, quitWhenDone else { return }
        quitWhenDone = false
        DispatchQueue.main.async {
            if !NSApp.isHidden, !NSApp.windows.contains(where: { $0.isVisible || $0.isMiniaturized }) { NSApp.terminate(nil) }
        }
    }
}

// MARK: - What Sparkle asks

extension Updates: SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    private static var waitsForFocus: NSError {
        NSError(domain: "SailUpdates", code: 1, userInfo: [NSLocalizedDescriptionKey: "Sail looks for updates again when your focus ends."])
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if !allowsCheck(scheduled: updateCheck != .updates) { throw Self.waitsForFocus }
    }

    /// The focus started while the check was running.
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate updateItem: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        if !allowsCheck(scheduled: updateCheck != .updates) { throw Self.waitsForFocus }
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        postponesRelaunch(installHandler)
    }

    func updater(_ updater: SPUUpdater, didExtractUpdate item: SUAppcastItem) { noteInstallOnQuit() }
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        // Not for a check Sail skipped itself: an update prepared earlier may still be waiting.
        if (error as NSError).domain == SUSparkleErrorDomain { removeInstallNote() }
    }
    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        if choice == .skip { removeInstallNote() }
    }
    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) { installStarts() }

    /// Nothing about the Mac goes with a request, whatever the preferences say.
    func allowedSystemProfileKeys(for updater: SPUUpdater) -> [String]? { [] }

    var supportsGentleScheduledUpdateReminders: Bool { true }
    /// At once (Sail just launched, or nobody is using the Mac) is Sparkle's; "when you come back" is Sail's.
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { immediateFocus }
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        updateFoundWaits(!handleShowingUpdate)
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        updateFoundWaits(false)
        handlingUpdateChanged(true)
    }
    func standardUserDriverWillFinishUpdateSession() {
        updateFoundWaits(false)
        handlingUpdateChanged(false)
    }
}

/// What waits for a focus to end: a relaunch, or a scheduled check. Plain values, so tests need no Sparkle.
struct UpdateHold {
    enum Release { case nothing, relaunch(() -> Void), check }

    private var relaunch: (() -> Void)?
    private var skippedCheck = false
    var isWaiting: Bool { relaunch != nil || skippedCheck }

    mutating func postponesRelaunch(focusRunning: Bool, resume: @escaping () -> Void) -> Bool {
        if focusRunning { relaunch = resume }
        return focusRunning
    }

    mutating func allowsCheck(scheduled: Bool, focusRunning: Bool) -> Bool {
        guard scheduled, focusRunning else { return true }
        skippedCheck = true
        return false
    }

    /// Hands back what waited, once. A relaunch wins: the new Sail checks for itself.
    mutating func focusChanged(running: Bool) -> Release {
        guard !running else { return .nothing }
        defer { self = UpdateHold() }
        if let relaunch { return .relaunch(relaunch) }
        return skippedCheck ? .check : .nothing
    }
}
