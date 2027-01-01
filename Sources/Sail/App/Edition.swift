import Foundation

/// Which build this is (PLAN.md §67). `scripts/release.sh` writes `SailEdition` = `friends` into
/// the DMG build's Info.plist; `scripts/bundle.sh` writes nothing, so the owner's build is `.owner`.
/// The friends build hides and turns off what only works on the owner's Mac: Gmail codes (the owner's own Google OAuth client),
/// Claude in Focus unless a Claude CLI is found, and the `sail://` voice commands. The code stays;
/// only the entry points (menus, settings rows, startup tasks) check here.
enum Edition: String {
    case owner, friends

    /// Read once. `SAIL_FRIENDS_EDITION_TEST` forces the friends edition for its self-test.
    static let current: Edition = {
        if ProcessInfo.processInfo.environment["SAIL_FRIENDS_EDITION_TEST"] != nil { return .friends }
        return Edition(rawValue: Bundle.main.object(forInfoDictionaryKey: "SailEdition") as? String ?? "") ?? .owner
    }()

    static var isFriends: Bool { current == .friends }
    /// Settings › Passwords › Gmail, and Gmail as a code source.
    static var hasGmailCodes: Bool { !isFriends }
    /// Focus's "Use Claude" row and Claude grading: the friends build only with a Claude CLI found.
    static var hasClaude: Bool { !isFriends || ClaudeCLI.locate() != nil }
    /// `sail://` commands from the owner's voice assistant (PLAN.md 65).
    static var hasControlURLs: Bool { !isFriends }
    /// In-app updates (App/Updates.swift): the friends build only, and only with a feed and its key in Info.plist.
    static let hasUpdates = Updates.allowed(edition: current, info: Bundle.main.infoDictionary ?? [:],
                                            env: ProcessInfo.processInfo.environment)

    /// Where Help › Report a Problem… writes to: `SailReportAddress`, set by release.sh from the
    /// owner's local, uncommitted setting. nil when missing (no such item).
    static var reportAddress: String? {
        let value = (Bundle.main.object(forInfoDictionaryKey: "SailReportAddress") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.contains("@") ? value : nil
    }
}
