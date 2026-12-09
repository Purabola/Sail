import WebKit

/// A page in a Sail window that never came to the front (a test run with `open -g`) counts as
/// hidden, and Sail's page scripts skip a hidden page's scans (Passwords.swift, `tick`). Tests
/// that need a page's card or login fields noticed say otherwise here: this tells those scripts
/// the page is visible, in Sail's own script world only, so the page itself is unaffected.
///
/// Test stores only (`SAIL_STATE_DIR`); nothing is added to your real one.
@MainActor private var visibleTestControllers: Set<ObjectIdentifier> = []

extension Browser {
    @MainActor func makeTestPagesVisible(_ tab: Tab) {
        guard ProcessInfo.processInfo.environment["SAIL_STATE_DIR"] != nil,
              let webView = tab.webView else { return }
        let controller = webView.configuration.userContentController
        guard !visibleTestControllers.contains(ObjectIdentifier(controller)) else { return }
        visibleTestControllers.insert(ObjectIdentifier(controller))
        controller.addUserScript(WKUserScript(
            source: """
            Object.defineProperty(Document.prototype, 'hidden', { configurable: true, get() { return false } });
            Object.defineProperty(Document.prototype, 'visibilityState', { configurable: true, get() { return 'visible' } });
            """,
            injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
    }
}
