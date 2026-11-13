import Foundation
import AppKit
import SQLite3
import WebKit
import Network
import CryptoKit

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
                try? await Task.sleep(for: .milliseconds(10))
            }
            return nil
        }
        func seconds(_ value: Double?) -> String { value.map { String(format: "%.0f ms", $0 * 1000) } ?? "never" }
        let front = NSApp.isActive ? "" : " — Sail isn't in front; focus checks need its window"
        await focus("one")
        let shown = await offered(within: 8, "993311")
        check(shown != nil, "codes: focusing a code field offers the newest code (got \(codeOffer?.found?.code ?? "nil")\(shown == nil ? front : ""))")
        check(codeFileWatch?.isWatching == true, "codes: while looking, Sail listens for changes to the Messages and Mail databases")
        chat.insert(text: "Your Example verification code is 246810", body: nil, secondsAgo: 0)
        let replaced = await offered(within: 3, "246810")
        check(replaced != nil, "codes: a code arriving while the pill is up replaces the older one")
        check((replaced ?? 9) < 0.15, "codes: a new text is read right after it's written, not at the next timed check (after \(seconds(replaced)))")
        CodeFileWatch.ignoreEvents = true
        chat.insert(text: "Your Example verification code is 135790", body: nil, secondsAgo: 0)
        let fallback = await offered(within: 7, "135790")
        CodeFileWatch.ignoreEvents = false
        check(fallback != nil, "codes: with change events missed, the 5 s check still finds the code (after \(seconds(fallback)))")
        expireCode()
        await focus("other")
        await focus("one")
        let back = await offered(within: 4, "135790")
        check(back != nil && !usedCodes.contains("135790"), "codes: a pill that timed out unseen offers its code again on the next focus")
        dismissCode()
        check(usedCodes.contains("135790") && codeWatch == nil && codeFileWatch == nil,
              "codes: ✕ stops looking, nothing keeps running, and the code isn't offered again")

        // 5. Gmail through a local mock of Google's sign-in and Gmail API (never the real one, never the Keychain).
        guard let mock = try? MockGmail(), let port = await mock.start() else {
            check(false, "codes: the mock Gmail server starts")
            close(page)
            return
        }
        defer { mock.stop() }
        let base = URL(string: "http://127.0.0.1:\(port)")!
        let savedGmail = (gmail.endpoints, gmail.store, gmail.openURL)
        let savedSettings = (settings.gmailClientID, settings.gmailAccount)
        gmail.store = .memory()
        gmail.endpoints = .init(auth: base.appendingPathComponent("auth"), token: base.appendingPathComponent("token"),
                                revoke: base.appendingPathComponent("revoke"), api: base)
        // The "browser": follow the sign-in page's redirect back to Sail's loopback listener.
        gmail.openURL = { url in Task { _ = try? await URLSession(configuration: .ephemeral).data(from: url) } }
        defer {
            (gmail.endpoints, gmail.store, gmail.openURL) = savedGmail
            (settings.gmailClientID, settings.gmailAccount) = savedSettings
        }
        settings.gmailClientID = MockGmail.clientID
        gmail.secretDraft = MockGmail.secret
        connectGmail()
        let connectStart = Date.now
        while !gmailConnected && gmail.isConnecting && Date.now.timeIntervalSince(connectStart) < 10 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        check(gmailConnected && settings.gmailAccount == MockGmail.email && mock.pkceChecked && gmail.store.load()?.refreshToken == "rt-1",
              "codes: Connect Gmail signs in through the browser with PKCE and keeps the refresh token (status \(gmail.status ?? "none"), PKCE \(mock.pkceChecked))")
        mock.add(id: "old", code: "202020", secondsAgo: 5 * 60)  // before the window
        await focus("other")
        await focus("one")
        try? await Task.sleep(for: .seconds(2.5))
        let oldOffered = codeOffer?.found?.code == "202020"
        mock.add(id: "new", code: "717171", secondsAgo: 0)
        let fromGmail = await offered(within: 5, "717171")
        check(fromGmail != nil && codeOffer?.found?.source == "Gmail",
              "codes: a code emailed to Gmail is offered from Gmail (after \(seconds(fromGmail)); got \(codeOffer?.found?.code ?? "nil"))")
        check(!mock.queries.isEmpty && mock.queries.allSatisfy { $0.hasPrefix("after:") } && !oldOffered,
              "codes: Gmail is asked for messages after the window starts, and an older email's code isn't offered (\(mock.queries.first ?? "no query"))")
        check(gmail.refreshes >= 1, "codes: an expired Gmail access token is renewed with the refresh token (\(gmail.refreshes) renewals)")
        dismissCode()
        disconnectGmail()
        try? await Task.sleep(for: .milliseconds(300))
        check(!gmailConnected && gmail.store.load() == nil && mock.revoked, "codes: Disconnect forgets the sign-in and revokes it")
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

/// A stand-in for Google's sign-in, token and Gmail API endpoints on 127.0.0.1.
private final class MockGmail: @unchecked Sendable {
    static let clientID = "sail-test.apps.googleusercontent.com"
    static let secret = "test-secret"
    static let email = "codes-test@example.com"

    private let listener: NWListener
    private var ready = false
    private var challenge = ""
    private var messages: [(id: String, date: Date, raw: String, snippet: String)] = []
    private var accessTokens = 0
    private(set) var pkceChecked = false
    private(set) var revoked = false
    private(set) var queries: [String] = []
    private(set) var fetched: [String] = []

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func add(id: String, code: String, secondsAgo: Double) {
        let raw = "From: Example <no-reply@example.com>\r\nSubject: Your sign-in\r\nContent-Type: text/html; charset=utf-8\r\n\r\n"
            + "<p>Your verification code is</p><p><b>\(code)</b></p>\r\n"
        DispatchQueue.main.async {
            self.messages.insert((id, Date.now.addingTimeInterval(-secondsAgo), Data(raw.utf8).base64URLEncoded,
                                  "Your verification code is \(code)"), at: 0)
        }
    }

    func start() async -> UInt16? {
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            self?.read(connection, Data())
        }
        return await withCheckedContinuation { (done: CheckedContinuation<UInt16?, Never>) in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.ready else { return }
                switch state {
                case .ready: ready = true; done.resume(returning: listener.port?.rawValue)
                case .failed, .cancelled: ready = true; done.resume(returning: nil)
                default: break
                }
            }
            listener.start(queue: .main)
        }
    }

    func stop() { listener.cancel() }

    private func read(_ connection: NWConnection, _ sofar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, _ in
            guard let self else { return }
            let all = sofar + (data ?? Data())
            let text = String(decoding: all, as: UTF8.self)
            guard let split = text.range(of: "\r\n\r\n") else {
                if !done { read(connection, all) }
                return
            }
            let head = String(text[..<split.lowerBound])
            let length = head.split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
            let body = String(text[split.upperBound...])
            if body.utf8.count < length && !done { read(connection, all); return }
            let (status, extra, reply) = answer(head: head, body: body)
            let response = "HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\n\(extra)Content-Length: \(reply.utf8.count)\r\nConnection: close\r\n\r\n\(reply)"
            connection.send(content: Data(response.utf8), isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private func answer(head: String, body: String) -> (Int, String, String) {
        let line = head.split(separator: "\r\n").first.map(String.init) ?? ""
        let parts = line.split(separator: " ")
        let target = parts.count > 1 ? String(parts[1]) : "/"
        let components = URLComponents(string: target)
        let query = Dictionary((components?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let form = Dictionary((URLComponents(string: "?" + body)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let authorized = head.contains("Authorization: Bearer at-")
        func json(_ object: Any) -> String { String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self) }
        switch components?.path ?? "" {
        case "/auth":
            guard query["client_id"] == Self.clientID, query["code_challenge_method"] == "S256",
                  query["scope"] == "https://www.googleapis.com/auth/gmail.readonly", let redirect = query["redirect_uri"],
                  redirect.hasPrefix("http://127.0.0.1:") else { return (400, "", json(["error": "bad request"])) }
            challenge = query["code_challenge"] ?? ""
            return (302, "Location: \(redirect)?code=mock-code&state=\(query["state"] ?? "")\r\n", "{}")
        case "/token":
            guard form["client_id"] == Self.clientID, form["client_secret"] == Self.secret else { return (401, "", json(["error": "invalid_client"])) }
            if form["grant_type"] == "authorization_code" {
                let verifier = form["code_verifier"] ?? ""
                pkceChecked = form["code"] == "mock-code" && Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded == challenge
                guard pkceChecked else { return (400, "", json(["error": "invalid_grant"])) }
                accessTokens += 1
                // 31 s, so Sail (renewing 30 s early) renews it on its next request.
                return (200, "", json(["access_token": "at-\(accessTokens)", "expires_in": 31, "refresh_token": "rt-1"]))
            }
            guard form["grant_type"] == "refresh_token", form["refresh_token"] == "rt-1" else { return (400, "", json(["error": "invalid_grant"])) }
            accessTokens += 1
            return (200, "", json(["access_token": "at-\(accessTokens)", "expires_in": 3600]))
        case "/revoke":
            revoked = form["token"] == "rt-1"
            return (200, "", "{}")
        case "/gmail/v1/users/me/profile":
            return authorized ? (200, "", json(["emailAddress": Self.email])) : (401, "", "{}")
        case "/gmail/v1/users/me/messages":
            guard authorized else { return (401, "", "{}") }
            queries.append(query["q"] ?? "")
            return (200, "", json(["messages": messages.map { ["id": $0.id] }]))  // the window is Sail's job too
        case let path where path.hasPrefix("/gmail/v1/users/me/messages/"):
            guard authorized, query["format"] == "raw",
                  let message = messages.first(where: { $0.id == String(path.dropFirst("/gmail/v1/users/me/messages/".count)) })
            else { return (404, "", "{}") }
            fetched.append(message.id)
            return (200, "", json(["id": message.id, "internalDate": String(Int64(message.date.timeIntervalSince1970 * 1000)),
                                   "snippet": message.snippet, "raw": message.raw]))
        default:
            return (404, "", "{}")
        }
    }
}
