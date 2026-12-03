import SwiftUI
import AppKit

/// Brings the browser window up for a link or a file from another app (PLAN.md §69): fronts it,
/// brings it back from the Dock, or opens a new one when you closed it and another Sail window
/// (History, Settings, Passwords…) kept Sail running. Before, the tab opened with no window to
/// show it.
enum BrowserWindow {
    /// The browser window's scene (the WindowGroup in SailApp).
    static let id = "browser"

    /// Opens a new browser window. Only views can reach SwiftUI's `openWindow`, so the Window menu's
    /// items and every Sail window leave one here (`keep`, `keepsBrowserWindowOpener`).
    @MainActor static private(set) var open: (() -> Void)?

    @MainActor static func keep(_ openWindow: OpenWindowAction) {
        open = { openWindow(id: id) }
    }

    /// `activate` false (SAIL_NO_ACTIVATE): a closed window still comes back, nothing is brought forward.
    @MainActor static func show(activate: Bool) {
        if activate {
            NSApp.activate()
            if NSApp.isHidden { NSApp.unhide(nil) }
        }
        if let window = NSWindow.browser, window.isVisible || window.isMiniaturized {
            guard activate else { return }
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            open?()  // the new window shows the selected tab, the one just opened
        }
    }
}

private struct BrowserWindowOpener: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { BrowserWindow.keep(openWindow) }
    }
}

extension View {
    /// Leaves a way to open the browser window for code outside views (BrowserWindow.show).
    func keepsBrowserWindowOpener() -> some View { modifier(BrowserWindowOpener()) }
}
