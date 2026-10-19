import AppKit
import CryptoKit
import SwiftUI
import WebKit
import Observation

/// Loads web extensions and answers WebKit's questions about Sail's tabs and windows.
/// WebKit runs the extensions themselves (background scripts, content scripts, blocking rules, popups);
/// this class only tells it what the browser looks like and shows the UI it asks for.
@MainActor @Observable
final class ExtensionManager: NSObject, WKWebExtensionControllerDelegate {
    @ObservationIgnored let controller = WKWebExtensionController(configuration: .default())
    @ObservationIgnored let window = ExtensionWindow()
    @ObservationIgnored weak var browser: Browser?
    /// The toolbar button for each extension, so popups have something to point at.
    @ObservationIgnored var popupAnchors: [String: NSView] = [:]

    private(set) var contexts: [WKWebExtensionContext] = []
    /// Bumped when an extension changes its icon or badge, so the toolbar redraws.
    private(set) var actionRevision = 0

    /// Extensions are unpacked folders in `~/Library/Application Support/Sail/Extensions`.
    /// Sail ships with none; each one is a deliberate one-off.
    let folder: URL

    init(folder: URL) {
        self.folder = folder
        super.init()
    }

    func attach(to browser: Browser) {
        self.browser = browser
        window.browser = browser
        controller.delegate = self
        controller.didOpenWindow(window)
        controller.didFocusWindow(window)
    }

    func loadInstalled() async {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where folder.hasDirectoryPath {
            await load(folder)
        }
    }

    /// Extension pages (popups, dashboards, options) only get the extension APIs
    /// when they use the extension's own web view configuration.
    func configuration(for url: URL) -> WKWebViewConfiguration? {
        guard url.scheme == "webkit-extension" else { return nil }
        return controller.extensionContext(for: url)?.webViewConfiguration
    }

    func load(_ folder: URL) async {
        do {
            let ext = try await WKWebExtension(resourceBaseURL: folder)
            let context = WKWebExtensionContext(for: ext)
            // A stable identifier keeps the extension's saved settings across launches.
            context.uniqueIdentifier = folder.lastPathComponent
            // WebKit picks a random webkit-extension:// address each launch by default. Blocking rules that
            // redirect to the extension's own files embed that address, so a new one changes the rules'
            // hash and WebKit recompiles them all (122 MB for uBO Lite) on every launch. Keep it fixed.
            context.baseURL = Self.stableBaseURL(for: folder.lastPathComponent)
            // Lets you debug the extension from Safari's Develop menu.
            context.isInspectable = true

            // Proof of concept: grant everything the manifest asks for.
            // A real browser would show a permission prompt on install.
            for permission in ext.requestedPermissions {
                context.setPermissionStatus(.grantedExplicitly, for: permission)
            }
            for pattern in ext.allRequestedMatchPatterns {
                context.setPermissionStatus(.grantedExplicitly, for: pattern)
            }

            try controller.load(context)
            contexts.append(context)
            print("[extensions] loaded \(ext.displayName ?? folder.lastPathComponent) \(ext.version ?? "")")
            for error in ext.errors {
                print("[extensions]   warning: \(error.localizedDescription)")
            }
        } catch {
            print("[extensions] failed to load \(folder.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// The same webkit-extension:// address for a given extension on every launch.
    static func stableBaseURL(for name: String) -> URL {
        var bytes = Array(Insecure.SHA1.hash(data: Data(name.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50  // mark as a name-based (v5-style) UUID
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = NSUUID(uuidBytes: bytes) as UUID
        return URL(string: "webkit-extension://\(uuid.uuidString.lowercased())/")!
    }

    // MARK: WKWebExtensionControllerDelegate

    func webExtensionController(_ controller: WKWebExtensionController,
                                openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        [window]
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        window
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        guard let browser, let url = configuration.url else {
            completionHandler(nil, nil)
            return
        }
        completionHandler(browser.open(url), nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openOptionsPageFor extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        if let url = extensionContext.optionsPageURL {
            browser?.open(url)
        }
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        completionHandler(permissions, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        completionHandler(matchPatterns, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                didUpdate action: WKWebExtension.Action,
                                forExtensionContext context: WKWebExtensionContext) {
        actionRevision += 1
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        // WebKit builds the popover and its web view; we just choose where it appears.
        guard let popover = action.popupPopover, let anchor = popupAnchors[context.uniqueIdentifier] else {
            completionHandler(nil)
            return
        }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        completionHandler(nil)
    }
}

/// Sail's single window, as extensions see it through chrome.windows.
/// Only the current Space's tabs are visible to extensions.
@MainActor
final class ExtensionWindow: NSObject, WKWebExtensionWindow {
    weak var browser: Browser?

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        browser?.space.allTabs ?? []
    }

    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        browser?.selectedTab
    }

    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { .normal }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }

    func frame(for context: WKWebExtensionContext) -> CGRect {
        NSApp.mainWindow?.frame ?? .zero
    }

    func screenFrame(for context: WKWebExtensionContext) -> CGRect {
        NSApp.mainWindow?.screen?.frame ?? NSScreen.main?.frame ?? .zero
    }

    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        NSApp.activate()
        completionHandler(nil)
    }
}

/// What a tab looks like to extensions (chrome.tabs). Every method maps to something Tab already has.
extension Tab: WKWebExtensionTab {
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        browser?.extensions.window
    }

    func indexInWindow(for context: WKWebExtensionContext) -> Int {
        browser?.space.allTabs.firstIndex { $0 === self } ?? NSNotFound
    }

    func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    func title(for context: WKWebExtensionContext) -> String? { title }
    func url(for context: WKWebExtensionContext) -> URL? { url }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !isLoading }
    func isSelected(for context: WKWebExtensionContext) -> Bool { browser?.selectedTab === self }

    func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        browser?.select(self)
        completionHandler(nil)
    }

    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        load(url)
        completionHandler(nil)
    }

    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        wake()
        if fromOrigin { webView?.reloadFromOrigin() } else { webView?.reload() }
        completionHandler(nil)
    }

    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        wake()
        webView?.goBack()
        completionHandler(nil)
    }

    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        wake()
        webView?.goForward()
        completionHandler(nil)
    }

    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        browser?.close(self)
        completionHandler(nil)
    }
}

/// One toolbar button per extension: its icon, its badge (e.g. uBO's blocked count), and its popup.
struct ExtensionButtons: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let manager = browser.extensions
        let _ = manager.actionRevision
        ForEach(manager.contexts, id: \.uniqueIdentifier) { context in
            let tab = browser.selectedTab
            let action = context.action(for: tab)
            Button { context.performAction(for: tab) } label: {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: action?.icon(for: CGSize(width: 16, height: 16))
                          ?? context.webExtension.icon(for: CGSize(width: 16, height: 16))
                          ?? NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: nil)!)
                        .resizable()
                        .frame(width: 16, height: 16)
                    if let badge = action?.badgeText, !badge.isEmpty {
                        Text(badge)
                            .font(.system(size: 8, weight: .bold))
                            .padding(.horizontal, 2)
                            .background(.red, in: Capsule())
                            .foregroundStyle(.white)
                            .offset(x: 6, y: 4)
                    }
                }
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
                .background(PopupAnchor { manager.popupAnchors[context.uniqueIdentifier] = $0 })
            }
            .buttonStyle(.plain)
            .help(action?.label ?? context.webExtension.displayName ?? "Extension")
        }
    }
}

/// An invisible AppKit view behind a SwiftUI button, so NSPopover can attach to it.
struct PopupAnchor: NSViewRepresentable {
    let register: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        register(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        register(view)
    }
}
