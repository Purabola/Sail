import AppKit

// The friends build (PLAN.md §67): SAIL_FRIENDS_EDITION_TEST=1 forces the friends edition (Edition.current),
// checks that Gmail codes, Claude in Focus (without a CLI) and sail:// commands are off,
// checks Report a Problem's scrubbing, then quits. Needs SAIL_STATE_DIR.
// Claude is only ever a stub in the state folder; no network, no Keychain.
extension Browser {
    func runFriendsEditionSelfTest(_ check: (Bool, String) -> Void) async {
        guard let state = ProcessInfo.processInfo.environment["SAIL_STATE_DIR"] else {
            check(false, "friends edition: needs SAIL_STATE_DIR (a throwaway state folder)")
            return
        }
        check(Edition.current == .friends && Edition.isFriends && !Edition.hasGmailCodes && !Edition.hasControlURLs,
              "friends edition: forced on, Gmail codes and sail:// commands off")

        // 1. Gmail codes: never a source, even with an account left in the settings.
        let account = settings.gmailAccount
        settings.gmailAccount = "someone@example.com"
        check(!gmailConnected, "friends edition: Gmail is never used for codes, even with an account saved")
        settings.gmailAccount = account

        // 2. Claude in Focus: shown only with a CLI found (a stub here).
        let oldPath = ProcessInfo.processInfo.environment["SAIL_CLAUDE_PATH"]
        setenv("SAIL_CLAUDE_PATH", (state as NSString).appendingPathComponent("no-such-claude"), 1)
        ClaudeCLI.resetCache()
        let hiddenWithout = !Edition.hasClaude
        let stub = URL(fileURLWithPath: state).appendingPathComponent("claude-stub")
        try? "#!/bin/sh\necho ok\n".write(to: stub, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        setenv("SAIL_CLAUDE_PATH", stub.path, 1)
        ClaudeCLI.resetCache()
        let shownWith = Edition.hasClaude
        if let oldPath { setenv("SAIL_CLAUDE_PATH", oldPath, 1) } else { unsetenv("SAIL_CLAUDE_PATH") }
        ClaudeCLI.resetCache()
        check(hiddenWithout && shownWith, "friends edition: Focus's Claude row is hidden without a Claude CLI, shown with one")

        // 3. sail:// does nothing.
        let before = allTabs.count
        handleControlURL(URL(string: "sail://new-tab")!)
        handleControlURL(URL(string: "sail://open?url=https%3A%2F%2Fexample.com&background=1")!)
        check(allTabs.count == before, "friends edition: sail:// commands do nothing")

        // 4. Report a Problem: details and scrubbing.
        let details = ProblemReport.details()
        check(details.contains("friends edition") && details.contains("macOS ") && details.contains("Mac "),
              "report: version, edition, macOS, model and chip (got \(details.replacingOccurrences(of: "\n", with: " | ")))")
        let dirty = [
            "[navigation] loaded https://mail.google.com/mail/u/0/?tab=rm#inbox/FMfcgz in 0.4 s",
            "[sail] activate docs.google.com (was youtube.com)",
            "token=abc123 secret: hunter2 password=\"p w\" Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.e30.x",
            "saved /Users/somebody/Downloads/report.pdf for someone@example.com",
            "code: 482913 sent from about:blank?x=1 and sail://open?url=x",
            "refresh_token 1//0gAbCdEfGhIjKlMnOpQrStUvWxYz0123456789",
            "[sail] activate neal.fun (was bsky.social); login form on 192.168.1.20 and [fe80::1:2:3:4]",
            "Authorization: Bearer ya29.a0AfH6SM short",
        ]
        let clean = dirty.map(ProblemReport.scrub).joined(separator: "\n")
        let leaks = ["google.com", "youtube.com", "FMfcgz", "abc123", "hunter2", "eyJhbG", "somebody", "someone@", "example.com",
                     "482913", "?x=1", "sail://", "0gAbCd", "tab=rm", "neal", "bsky", "192.168", "fe80", "ya29"].filter { clean.contains($0) }
        check(leaks.isEmpty, "report: log lines lose addresses, hosts, emails, home names and secrets (left: \(leaks); got: \(clean.replacingOccurrences(of: "\n", with: " | ")))")
        let plain = ProblemReport.scrub("2026-11-30 12:34:56.789 === Sail started (pid 4242, macOS Version 26.1); screens: 1")
        check(plain.contains("Sail started") && plain.contains("12:34:56.789") && plain.contains("pid 4242"),
              "report: ordinary log lines stay readable")
        let lines = ProblemReport.collectLog(fullscreenLog: URL(fileURLWithPath: state).appendingPathComponent("fullscreen.log"), limit: ProblemReport.maxLogLines)
        check(lines.count <= ProblemReport.maxLogLines + 1, "report: at most \(ProblemReport.maxLogLines) log lines (got \(lines.count))")
    }
}
