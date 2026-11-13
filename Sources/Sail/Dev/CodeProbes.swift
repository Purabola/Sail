import Foundation
import AppKit
import SQLite3
import WebKit

// SAIL_CODES_TEST: verification codes, on made-up Messages and Mail files only. OneTimeCodes.home
// points at a temporary folder for the whole test, so the real ~/Library/Messages and ~/Library/Mail
// are never opened (and Mail isn't started).
extension Browser {
    func runCodesSelfTest(_ check: (Bool, String) -> Void) async {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("sail-codes-\(UUID())").path
        let realHome = OneTimeCodes.home
        OneTimeCodes.home = home
        defer {
            OneTimeCodes.home = realHome
            try? FileManager.default.removeItem(atPath: home)
        }
        func ms(_ block: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            block()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        }

        // 1. Messages' archived bodies (NSMutableAttributedString with a part attribute, as Messages writes).
        func archived(_ text: String) -> Data {
            NSArchiver.archivedData(withRootObject: NSMutableAttributedString(
                string: text, attributes: [NSAttributedString.Key("__kIMMessagePartAttributeName"): NSNumber(value: 0)]))
        }
        let lengths = [19, 132, 70_012].filter { n in
            let text = String(repeating: "x", count: n - 12) + " code 482913"
            return OneTimeCodes.textInAttributedBody(archived(text)) != text
        }
        check(lengths.isEmpty, "codes: archived Messages bodies of 19, 132 and 70,012 bytes are read (wrong: \(lengths))")

        let notCodes = ["Order #48213 ships soon. Sign in to track it.", "Your $1500 payment is confirmed"]
            .filter { OneTimeCodes.extract($0) != nil }
        check(notCodes.isEmpty, "codes: order numbers and amounts aren't taken for codes (wrong: \(notCodes))")

        // 2. A made-up chat.db: 100,000 old messages, then new rows that stay in the WAL (as imagent leaves them).
        try? FileManager.default.createDirectory(atPath: home + "/Library/Messages", withIntermediateDirectories: true)
        let chat = FakeChatDB(path: home + "/Library/Messages/chat.db", oldMessages: 100_000)
        defer { chat.close() }
        chat.insert(text: "Your OldSite code is 111111", body: nil, secondsAgo: 4 * 60)  // before the window
        chat.insert(text: nil, body: archived("Your Example verification code is 771204"), secondsAgo: 60)
        let inWAL = ((try? FileManager.default.attributesOfItem(atPath: chat.path + "-wal")[.size] as? Int) ?? 0) > 0
        var newest: OneTimeCodes.Found?
        if case .success(let found) = OneTimeCodes.newest(since: .now.addingTimeInterval(-OneTimeCodes.lookback)) { newest = found }
        check(inWAL && newest?.code == "771204",
              "codes: a text only in chat.db's WAL, with NULL text, is found; one from 4 minutes ago isn't (got \(newest?.code ?? "nil"), in WAL \(inWAL))")
        chat.insert(text: "\u{FFFC}", body: archived("\u{FFFC}Your code is 554433"), secondsAgo: 40)
        chat.insert(text: "", body: archived("Your Example code is 993311"), secondsAgo: 30)
        let codes: [String]
        if case .success(let found) = OneTimeCodes.messages(since: .now.addingTimeInterval(-OneTimeCodes.lookback)) { codes = found.map(\.code) } else { codes = [] }
        check(codes.contains("554433") && codes.contains("993311"),
              "codes: found when `text` is empty or only an attachment mark and the words are in attributedBody (got \(codes))")
        let since = Date.now.addingTimeInterval(-OneTimeCodes.lookback)
        let polls = (0..<5).map { _ in ms { _ = OneTimeCodes.messages(since: since) } }
        check(polls.min()! < 10, "codes: a Messages check on a 100,000-message chat.db is quick (\(polls.map { String(format: "%.1f", $0) }.joined(separator: ", ")) ms)")

        // 3. Made-up Mail: 30 recent HTML newsletters without a code (each body parsed once per watch).
        let mailCode = makeFakeMail(home: home, newsletters: 30, codeSecondsAgo: 100)
        let seen = OneTimeCodes.Seen()
        var mailFound: [String] = []
        let first = ms { if case .success(let found) = OneTimeCodes.mail(since: since, seen: seen) { mailFound = found.map(\.code) } }
        let again = ms { _ = OneTimeCodes.mail(since: since, seen: seen) }
        check(mailFound == [mailCode] && again < first / 4,
              "codes: Mail code found in a body, and each email is parsed once a watch (first check \(Int(first)) ms, next \(String(format: "%.1f", again)) ms; got \(mailFound))")

        // 4. In a page: the pill offers the newest code, a newer one replaces it, a timed-out pill
        // comes back on the next focus, and ✕ means not again.
        let saved = settings.verificationCodes
        settings.verificationCodes = true
        defer { settings.verificationCodes = saved }
        let page = open(URL(string: "https://example.com/code")!)
        try? await Task.sleep(for: .seconds(1))
        page.webView?.loadHTMLString("<input id=one autocomplete=one-time-code><input id=other>",
                                     baseURL: URL(string: "https://example.com/verify"))
        try? await Task.sleep(for: .seconds(1))
        func focus(_ id: String) async {
            _ = try? await page.webView?.callAsyncJavaScript("document.getElementById(id).focus(); return 1",
                                                             arguments: ["id": id], contentWorld: .page)
        }
        func offered(within seconds: Double, _ code: String) async -> Double? {
            let start = Date.now
            while Date.now.timeIntervalSince(start) < seconds {
                if codeOffer?.found?.code == code { return Date.now.timeIntervalSince(start) }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return nil
        }
        await focus("one")
        let shown = await offered(within: 4, "993311")
        check(shown != nil, "codes: focusing a code field offers the newest code (got \(codeOffer?.found?.code ?? "nil"))")
        chat.insert(text: "Your Example verification code is 246810", body: nil, secondsAgo: 0)
        let replaced = await offered(within: 3, "246810")
        check(replaced != nil, "codes: a code arriving while the pill is up replaces the older one (after \(replaced.map { String(format: "%.1f s", $0) } ?? "never"))")
        expireCode()
        await focus("other")
        await focus("one")
        let back = await offered(within: 4, "246810")
        check(back != nil && !usedCodes.contains("246810"), "codes: a pill that timed out unseen offers its code again on the next focus")
        dismissCode()
        check(usedCodes.contains("246810") && codeWatch == nil, "codes: ✕ stops looking and the code isn't offered again")
        close(page)
    }
}

/// A chat.db with Messages' columns that matter here, in WAL mode, kept open like imagent keeps it.
private final class FakeChatDB {
    let path: String
    private var db: OpaquePointer?

    init(path: String, oldMessages: Int) {
        self.path = path
        sqlite3_open(path, &db)
        run("PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;")
        run("""
            CREATE TABLE handle (ROWID INTEGER PRIMARY KEY AUTOINCREMENT UNIQUE, id TEXT NOT NULL, service TEXT NOT NULL);
            CREATE TABLE message (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, guid TEXT UNIQUE NOT NULL, text TEXT,
             handle_id INTEGER DEFAULT 0, attributedBody BLOB, service TEXT, date INTEGER, is_from_me INTEGER DEFAULT 0,
             payload_data BLOB);
            CREATE INDEX message_idx_handle ON message(handle_id, date);
            INSERT INTO handle (id, service) VALUES ('+15550001111', 'SMS'), ('22000', 'SMS');
            """)
        // Old messages over three years (no date index, as chat.db may have none).
        let start = Date.now.addingTimeInterval(-3 * 365 * 86_400).timeIntervalSinceReferenceDate
        run("""
            BEGIN;
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < \(oldMessages))
            INSERT INTO message (guid, text, handle_id, attributedBody, service, date, is_from_me, payload_data)
            SELECT 'old' || i, CASE WHEN i % 3 = 0 THEN 'See you at 5' END, 1 + i % 2, randomblob(150), 'iMessage',
                   CAST((\(start) + i * (3 * 365 * 86400.0 - 3600) / \(oldMessages)) * 1e9 AS INTEGER), i % 2, randomblob(400)
            FROM n;
            COMMIT;
            PRAGMA wal_checkpoint(TRUNCATE);
            """)
    }

    func insert(text: String?, body: Data?, secondsAgo: Double) {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "INSERT INTO message (guid, text, handle_id, attributedBody, service, date) VALUES (?, ?, 2, ?, 'SMS', ?)", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, UUID().uuidString, -1, transient)
        if let text { sqlite3_bind_text(statement, 2, text, -1, transient) }
        if let body { _ = body.withUnsafeBytes { sqlite3_bind_blob(statement, 3, $0.baseAddress, Int32(body.count), transient) } }
        sqlite3_bind_int64(statement, 4, Int64(Date.now.addingTimeInterval(-secondsAgo).timeIntervalSinceReferenceDate * 1e9))
        sqlite3_step(statement)
    }

    func close() { sqlite3_close(db) }

    private func run(_ sql: String) { sqlite3_exec(db, sql, nil, nil, nil) }
}

/// Mail's Envelope Index and message files: `newsletters` recent HTML emails without a code, plus one
/// whose code is only in its body. Returns that code.
private func makeFakeMail(home: String, newsletters: Int, codeSecondsAgo: Double) -> String {
    let root = home + "/Library/Mail/V10"
    try? FileManager.default.createDirectory(atPath: root + "/MailData", withIntermediateDirectories: true)
    var db: OpaquePointer?
    sqlite3_open(root + "/MailData/Envelope Index", &db)
    defer { sqlite3_close(db) }
    let now = Date.now.timeIntervalSince1970
    var sql = """
        CREATE TABLE messages (ROWID INTEGER PRIMARY KEY AUTOINCREMENT, sender INTEGER, subject INTEGER, summary INTEGER,
         date_received INTEGER, mailbox INTEGER);
        CREATE TABLE subjects (ROWID INTEGER PRIMARY KEY, subject TEXT);
        CREATE TABLE summaries (ROWID INTEGER PRIMARY KEY, summary TEXT);
        CREATE TABLE addresses (ROWID INTEGER PRIMARY KEY, address TEXT);
        CREATE TABLE mailboxes (ROWID INTEGER PRIMARY KEY, url TEXT);
        INSERT INTO mailboxes VALUES (1, 'imap://ACCOUNT/INBOX');
        INSERT INTO addresses VALUES (1, 'news@example.com');
        INSERT INTO subjects VALUES (1, 'Weekly newsletter'), (2, 'Your account');
        """
    for i in 0..<newsletters { sql += "INSERT INTO messages VALUES (\(1000 + i), 1, 1, NULL, \(Int(now) - 150 + i), 1);\n" }
    let codeID = 1000 + newsletters
    sql += "INSERT INTO messages VALUES (\(codeID), 1, 2, NULL, \(Int(now - codeSecondsAgo)), 1);"
    sqlite3_exec(db, sql, nil, nil, nil)
    let html = "<html><head><style>" + String(repeating: ".c{color:#333;padding:4px} ", count: 400) + "</style></head><body>"
        + String(repeating: "<table><tr><td style=\"font-size:14px\">Sale ends soon! Order #48213 ships 2026-11-20. Sign in to see more.</td></tr></table>\n", count: 600)
        + "</body></html>"
    func write(_ id: Int, _ body: String) {
        let message = "Subject: x\r\nContent-Type: text/html; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n"
            + body.replacingOccurrences(of: "=", with: "=3D") + "\r\n"
        let folder = root + "/ACCOUNT/INBOX.mbox/STORE/Data/" + String(id / 1000).reversed().map(String.init).joined(separator: "/") + "/Messages"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? "\(message.utf8.count)\n\(message)".write(toFile: "\(folder)/\(id).emlx", atomically: false, encoding: .utf8)
    }
    for i in 0..<newsletters { write(1000 + i, html) }
    write(codeID, "<html><p>Your verification code is</p><p style=\"font-size:24px\">864209</p></html>")
    return "864209"
}
