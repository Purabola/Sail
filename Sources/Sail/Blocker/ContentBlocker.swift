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
@MainActor
final class ContentBlocker {
    /// Compiled rule lists currently in use. Empty until the first load/compile finishes.
    private(set) var ruleLists: [WKContentRuleList] = []
    /// Global on/off.
    var isEnabled = true
    /// Called on the main actor whenever `ruleLists` or `isEnabled` changes, so open tabs re-apply.
    var onChange: (() -> Void)?

    private let directory: URL
    private var allowedHosts: Set<String> = []

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// Loads cached compiled lists (fast), then checks for list updates in the background.
    func start() {
        // Implemented separately.
    }

    /// Puts the rule lists on a web view's content controller, or removes them if blocking is off
    /// or `url`'s site is allowed. Safe to call repeatedly (e.g. on every main-frame navigation).
    func apply(to controller: WKUserContentController, for url: URL?) {
        controller.removeAllContentRuleLists()
        guard isEnabled, !isAllowed(url) else { return }
        ruleLists.forEach(controller.add)
    }

    /// Whether blocking is turned off for this URL's site (by the user).
    func isAllowed(_ url: URL?) -> Bool {
        guard let host = Self.siteKey(url) else { return false }
        return allowedHosts.contains(host)
    }

    func setAllowed(_ allowed: Bool, for url: URL?) {
        guard let host = Self.siteKey(url) else { return }
        if allowed { allowedHosts.insert(host) } else { allowedHosts.remove(host) }
        onChange?()
    }

    /// "www.example.com" and "example.com" count as the same site.
    static func siteKey(_ url: URL?) -> String? {
        guard let host = url?.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
