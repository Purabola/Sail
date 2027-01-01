import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        handleOpenDocuments()  // a launch from Finder sends its files before launching finishes
        handleGetURL()  // likewise the link that launched Sail
        SiteNotifications.connectNotificationCenter()  // before launching ends, so a click that launched Sail arrives
        // Self-test: the link that launches Sail arrives about here (Dev/LinkRoutingProbes.swift).
        if ProcessInfo.processInfo.environment["SAIL_LINK_ROUTING_TEST"] != nil {
            MainActor.assumeIsolated { LinkRoutingProbe.sendGetURL(LinkRoutingProbe.launchURL.absoluteString) }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // When run with `swift run` there's no .app bundle; this makes it a normal foreground app.
        NSApp.setActivationPolicy(.regular)
        // SAIL_NO_ACTIVATE=1 (test runs with `open -g`): open behind the app in use, never take focus.
        if ProcessInfo.processInfo.environment["SAIL_NO_ACTIVATE"] == nil { NSApp.activate(ignoringOtherApps: true) }
        handleOpenDocuments()
        handleGetURL()
        Self.launched?()
    }

    /// Runs once Sail has launched (set by SailApp).
    @MainActor static var launched: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        Updates.shared.mayQuitWithoutWindows()  // true, but for an update you're installing
    }

    // MARK: Files from Finder

    /// Files from Finder (Open With, the Dock icon) open as tabs (set by SailApp).
    @MainActor static var openFiles: (([URL]) -> Void)?

    /// SwiftUI answers Finder's "open documents" event itself, and drops the files: a window app
    /// has no document scene to give them to. Sail takes the event over (set again once launched,
    /// in case SwiftUI installs its own after).
    private func handleOpenDocuments() {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(openDocuments(_:withReply:)),
                                                     forEventClass: AEEventClass(kCoreEventClass),
                                                     andEventID: AEEventID(kAEOpenDocuments))
    }

    @objc private func openDocuments(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let direct = event.paramDescriptor(forKeyword: keyDirectObject) else { return }
        let items = direct.descriptorType == typeAEList
            ? (0..<direct.numberOfItems).compactMap { direct.atIndex($0 + 1) } : [direct]
        let files = items.compactMap(\.fileURLValue)
        // Finder's arrive on the main thread; an event an app sends itself, on the sender's.
        Task { @MainActor in Self.openFiles?(files) }
    }

    // MARK: Links from other apps

    /// Links from other apps (Sail as the default browser) and sail:// commands (set by SailApp).
    @MainActor static var openURL: ((URL) -> Void)?

    /// Left to SwiftUI, a link went to a scene of its choosing: the History window, not the browser
    /// window, whether Sail was launched by the link or already running, and the link was lost
    /// (PLAN.md §69). Sail takes macOS's link event over, so no window is ever picked for it.
    private func handleGetURL() {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(getURL(_:withReply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
    }

    @objc private func getURL(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: text) else { return }
        Task { @MainActor in Self.openURL?(url) }
    }
}

@main
struct SailApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // The App value is created once per launch, so a plain stored model is fine here.
    private let browser = Browser()

    init() {
        AppDelegate.openFiles = { [browser] files in
            browser.openFiles(files)
            // A minimized or closed window comes back, so the file is in front of you.
            BrowserWindow.show(activate: true)
        }
        AppDelegate.openURL = { [browser] url in Self.openLink(url, in: browser) }
        AppDelegate.launched = { [browser] in Updates.shared.start(browser) }  // the friends build only
    }

    /// A link from another app. sail://… : the voice assistant's commands (PLAN.md 65,
    /// Browser/ControlURL.swift). Web links open as a new tab in the browser window; anything else
    /// does nothing.
    @MainActor private static func openLink(_ url: URL, in browser: Browser) {
        let scheme = url.scheme?.lowercased()
        if scheme == "sail" { browser.handleControlURL(url); return }
        guard scheme == "http" || scheme == "https" else { return }
        browser.open(url)
        // A closed browser window comes back too (History or Settings kept Sail running).
        BrowserWindow.show(activate: ProcessInfo.processInfo.environment["SAIL_NO_ACTIVATE"] == nil)
    }

    var body: some Scene {
        WindowGroup(id: BrowserWindow.id) {
            BrowserView()
                .environment(browser)
                .keepsBrowserWindowOpener()
                .frame(minWidth: 800, minHeight: 500)
                // Links from other apps come through AppDelegate.openURL, files from Finder through
                // AppDelegate.openFiles: SwiftUI never picks a window for them. This stays as a
                // fallback, should SwiftUI ever take the link event back.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .presentsOnboarding(browser)  // first-run setup window (PLAN.md §68)
                .onOpenURL { url in Self.openLink(url, in: browser) }
        }
        .handlesExternalEvents(matching: [])
        // Sail restores its own tabs and Spaces. macOS's window restoration would also snapshot the
        // whole window as a full-size bitmap (~17 MB on this display) that the app keeps afterwards.
        .restorationBehavior(.disabled)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(after: .appInfo) { CheckForUpdatesItem() }
            // Items with a ShortcutID take their keys from Settings › Shortcuts (see MenuButton).
            CommandGroup(after: .windowArrangement) {
                OpenWindowButton(id: .archive, window: "archive", browser: browser)
                OpenWindowButton(id: .passwords, window: "passwords", browser: browser)
                OpenWindowButton(id: .history, window: "history", browser: browser)
                OpenWindowButton(id: .screenTime, window: "screen-time", browser: browser)
                OpenWindowButton(id: .memory, window: MemoryMonitor.windowID, browser: browser)
            }
            CommandGroup(replacing: .importExport) {
                OpenWindowButton(id: .importArc, window: "arc-import", browser: browser)
                MenuButton(.importPasswords, browser) { browser.importPasswordsFromFile() }
            }
            CommandGroup(replacing: .newItem) {
                // Not under the Start Focus sheet or the challenge: the bar would take the keys unseen.
                MenuButton(.newTab, browser) { if !browser.focusOverlayOpen { browser.commandBar = .newTab } }
                MenuButton(.openLocation, browser) { if !browser.focusOverlayOpen { browser.commandBar = .editCurrent } }
                MenuButton(.reopenClosedTab, browser) { browser.reopenClosedTab() }
                Divider()
                MenuButton(.closeTab, browser) { browser.closeFrontmost() }
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                MenuButton(.copyURL, browser) { browser.copyCurrentURL() }
                Divider()
                MenuButton(.find, browser) { if !browser.focusOverlayOpen { browser.showFind() } }
                MenuButton(.findNext, browser) { browser.find() }
                MenuButton(.findPrevious, browser) { browser.find(backwards: true) }
                MenuButton(.goToPage, browser) { if !browser.focusOverlayOpen { browser.showGoToPage() } }
            }
            CommandGroup(replacing: .printItem) {
                MenuButton(.exportPDF, browser) { browser.exportPDF() }
                MenuButton(.print, browser) { browser.printPage() }
            }
            CommandGroup(after: .toolbar) {
                MenuButton(.zoomIn, browser) { browser.zoom(step: 1) }
                MenuButton(.zoomOut, browser) { browser.zoom(step: -1) }
                MenuButton(.actualSize, browser) { browser.zoom(step: 0) }
                Divider()
                MenuButton(.toggleDarkMode, browser) { browser.toggleDarkMode() }
                Toggle("Prevent White Flashes", isOn: browser.setting(\.preventWhiteFlashes))
                MenuButton(.webInspector, browser) { browser.showWebInspector() }
                Divider()
            }
            CommandGroup(after: .help) {
                // A mail draft to the owner with Sail's version and scrubbed log (PLAN.md §67).
                // Only in a build that carries an address.
                if Edition.reportAddress != nil {
                    Button("Report a Problem…") { ProblemReport.send(browser: browser) }
                    Divider()
                }
                // Diagnostics (PLAN.md section 54): press when a full-screen video goes black.
                Button("Mark Full-Screen Problem") { FullscreenDiagnostics.shared.mark() }
                    .keyboardShortcut("m", modifiers: [.control, .option, .command])
                Button("Show Full-Screen Log") { NSWorkspace.shared.activateFileViewerSelecting([FullscreenDiagnostics.shared.logURL]) }
            }
            CommandMenu("Tabs") {
                MenuButton(.pinTab, browser) { if let tab = browser.selectedTab { browser.togglePin(tab) } }
                MenuButton(.renameTab, browser) { if let tab = browser.selectedTab, !browser.focusOverlayOpen { browser.startRename(tab) } }
                MenuButton(.newFolder, browser) { browser.newFolder() }
                Divider()
                MenuButton(.addSplit, browser) { if !browser.focusOverlayOpen { browser.startSplit() } }
                MenuButton(.removeFromSplit, browser) { if let tab = browser.selectedTab { browser.removeFromSplit(tab) } }
                MenuButton(.switchSplitLayout, browser) { browser.toggleSplitLayout() }
                Divider()
                MenuButton(.nextTab, browser) { browser.selectTab(offset: 1) }
                MenuButton(.previousTab, browser) { browser.selectTab(offset: -1) }
                ForEach(1...9, id: \.self) { number in
                    Button(number == 9 ? "Last Tab" : "Tab \(number)") { browser.selectTab(number: number) }
                        .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
                }
            }
            CommandMenu("Navigate") {
                MenuButton(.back, browser) { browser.selectedTab?.webView?.goBack() }
                MenuButton(.forward, browser) { browser.selectedTab?.webView?.goForward() }
                MenuButton(.reload, browser) { browser.selectedTab?.webView?.reload() }
                Divider()
                MenuButton(.toggleSidebar, browser) {
                    browser.sidebarVisible.toggle()
                    browser.sidebarPeek = false
                }
            }
            CommandMenu("Focus") {
                FocusMenuItems(browser: browser)
            }
            CommandMenu("Spaces") {
                MenuButton(.newSpace, browser) { browser.newSpace() }
                MenuButton(.editSpace, browser) { browser.editingSpaceID = browser.space.id }
                Divider()
                MenuButton(.nextSpace, browser) { browser.switchSpace(offset: 1) }
                MenuButton(.previousSpace, browser) { browser.switchSpace(offset: -1) }
                ForEach(1...9, id: \.self) { number in
                    Button("Space \(number)") { browser.switchSpace(number: number) }
                        .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .control)
                }
                Divider()
                ForEach(1...9, id: \.self) { number in
                    Button("Move Tab to Space \(number)") { browser.moveSelectedTab(toSpaceNumber: number) }
                        .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: [.control, .shift])
                }
            }
        }

        SwiftUI.Settings {  // the ⌘, window (qualified: Sail has its own Settings type)
            SettingsView()
                .environment(browser)
                .keepsBrowserWindowOpener()
        }

        Window("History", id: "history") {
            HistoryView()
                .environment(browser)
                .keepsBrowserWindowOpener()
        }
        .defaultSize(width: 620, height: 520)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])  // never the window a link opens (PLAN.md §69)

        Window("Screen Time", id: "screen-time") {
            ScreenTimeView()
                .environment(browser)
                .keepsBrowserWindowOpener()
        }
        .defaultSize(width: 560, height: 720)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])  // never the window a link opens (PLAN.md §69)

        // Compact: a list of pages and what they use (PLAN.md section 58).
        Window("Memory", id: MemoryMonitor.windowID) {
            MemoryView()
                .environment(browser)
                .keepsBrowserWindowOpener()
        }
        .defaultSize(width: 480, height: 600)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])  // never the window a link opens (PLAN.md §69)

        Window("Passwords", id: "passwords") {
            PasswordsView()
                .environment(browser)
                .keepsBrowserWindowOpener()
        }
        .defaultSize(width: 620, height: 480)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])  // never the window a link opens (PLAN.md §69)

        Window("Import from Arc", id: "arc-import") {
            ArcImportView()
                .environment(browser)
                .keepsBrowserWindowOpener()
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])  // never the window a link opens (PLAN.md §69)

        Window("Set Up Sail", id: Onboarding.windowID) {
            OnboardingView()
                .environment(browser)
                .keepsBrowserWindowOpener()
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])  // never the window a link opens (PLAN.md §69)

        Window("Archive", id: "archive") {
            ArchiveView()
                .environment(browser)
                .keepsBrowserWindowOpener()
        }
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])  // never the window a link opens (PLAN.md §69)
        .defaultSize(width: 560, height: 520)
    }
}

/// A menu item whose keys come from Settings › Shortcuts. Reading the binding in a view's body
/// is what makes SwiftUI update the real menu item when you change it (the commands themselves
/// don't observe the model).
struct MenuButton: View {
    let id: ShortcutID
    let browser: Browser
    var title: String?
    let action: () -> Void

    init(_ id: ShortcutID, _ browser: Browser, title: String? = nil, action: @escaping () -> Void) {
        self.id = id
        self.browser = browser
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(title ?? id.title, action: action)
            .keyboardShortcut(browser.shortcut(id))
    }
}

/// Sail › Check for Updates…, in a build that updates itself (App/Updates.swift).
private struct CheckForUpdatesItem: View {
    var body: some View {
        if Edition.hasUpdates {
            Button("Check for Updates…") { Updates.shared.check() }
                .disabled(!Updates.shared.canCheck)
        }
    }
}

/// The Focus menu. A view, so the items enable and disable as a focus starts, breaks and ends.
private struct FocusMenuItems: View {
    let browser: Browser

    var body: some View {
        let running = browser.focus != nil
        MenuButton(.startFocus, browser) { browser.openFocusSetup() }
            .disabled(running || browser.focusSetup != nil)
        MenuButton(.focusBreak, browser) { browser.requestFocusBreak() }
            .disabled(browser.focusPhase?.isFocus != true || browser.focusChallenge != nil)
        MenuButton(.endFocus, browser) { browser.requestEndFocus() }
            .disabled(!running || browser.focusChallenge != nil)
    }
}

/// A menu item that opens one of Sail's windows (menus need a view to reach `openWindow`).
private struct OpenWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    let id: ShortcutID
    let window: String
    let browser: Browser

    var body: some View {
        // The menu bar lives as long as Sail does, with or without a window: a link can always
        // bring the browser window back (BrowserWindow.show).
        let _ = BrowserWindow.keep(openWindow)
        MenuButton(id, browser) { openWindow(id: window) }
    }
}
