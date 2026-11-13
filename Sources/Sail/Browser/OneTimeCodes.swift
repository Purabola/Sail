import AppKit
import SQLite3
import WebKit

/// Verification codes from texts (Messages, with iPhone text forwarding) and email (Apple Mail),
/// offered in a pill above the page when a site asks for one.
///
/// Privacy: only messages from shortly before the code field was focused are looked at, only a
/// code-shaped number next to words like "code" or "verification" is taken, nothing is stored,
/// nothing leaves the Mac. Reading the two local databases needs Full Disk Access for Sail (System
/// Settings → Privacy & Security). Mail only fetches new mail while it runs, so Sail starts it
/// hidden when a site asks for a code.
enum OneTimeCodes {
    struct Found: Equatable {
        let code: String
        let source: String      // "Messages" or "Mail"
        let from: String        // sender or subject, shortened
        let date: Date
    }

    enum Problem { case needsFullDiskAccess }

    /// How long before the field was focused a code may have arrived. Codes are delivered within
    /// seconds of asking; 10 minutes (the old window) kept offering an earlier attempt's code.
    static let lookback: TimeInterval = 3 * 60
    /// Where Messages and Mail keep their files. Only the codes self-test changes it, to made-up ones.
    nonisolated(unsafe) static var home = NSHomeDirectory()
    /// Only the newest rows are read, found by ROWID (always indexed, and new messages always get a
    /// higher one). Filtering on the date column scanned all of chat.db when it has no date index:
    /// ~50 ms a check on a 300,000-message copy, against ~0.2 ms this way.
    static let recentRows = 1000

    /// What one watch has already read, so each email is parsed once (an HTML email takes ~20 ms;
    /// re-reading 30 recent ones on every check took ~430 ms). Used by one read at a time.
    final class Seen: @unchecked Sendable {
        var mail: [Int64: Found?] = [:]
    }

    // MARK: Finding the code in a message

    private static let keywords = try! NSRegularExpression(
        pattern: #"(code|verif|one[- ]?time|otp|passcode|2fa|two[- ]factor|security|sign[- ]?in|log[- ]?in|confirm|pin|token|código|code de)"#,
        options: [.caseInsensitive])
    /// 4–8 digits (also "123-456" / "123 456"), or Google's "G-123456". Not after "#" or a currency
    /// sign: order numbers and amounts in shop emails ("Order #48213 … Sign in") aren't codes.
    private static let candidates = try! NSRegularExpression(
        pattern: #"(?<![\w/.:#$€£-])(?:G-)?(\d{3}[- ]\d{3}|\d{4,8})(?![\w/:-]|\.\d)"#)

    /// The verification code in a message, or nil when there isn't one.
    /// `near`: how many characters from a keyword the code may be (email bodies are long).
    static func extract(_ text: String, near: Int = .max) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        let keywordMatches = keywords.matches(in: text, range: range)
        guard !keywordMatches.isEmpty else { return nil }
        let found = candidates.matches(in: text, range: range).compactMap { match -> (String, Int)? in
            guard let r = Range(match.range(at: 1), in: text) else { return nil }
            let digits = text[r].filter(\.isNumber)
            // Skip years and the like next to a date.
            if digits.count == 4, let year = Int(digits), (1900...2100).contains(year) { return nil }
            let distance = keywordMatches.map { abs($0.range.location - match.range.location) }.min() ?? .max
            if distance > near { return nil }
            return (String(digits), distance)
        }
        // Six digits is by far the most common; otherwise the one closest to a keyword.
        return found.min { a, b in
            if (a.0.count == 6) != (b.0.count == 6) { return a.0.count == 6 }
            return a.1 < b.1
        }?.0
    }

    // MARK: Reading recent messages

    /// The newest code received after `since`, from Messages and Mail.
    static func newest(since: Date, seen: Seen = Seen()) -> Result<Found?, ProblemError> {
        var results: [Found] = []
        var denied = 0
        switch messages(since: since) {
        case .success(let found): results += found
        case .failure: denied += 1
        }
        switch mail(since: since, seen: seen) {
        case .success(let found): results += found
        case .failure: denied += 1
        }
        if denied == 2 { return .failure(ProblemError()) }
        return .success(results.max { $0.date < $1.date })
    }

    struct ProblemError: Error {}

    /// ~/Library/Messages/chat.db (texts forwarded from the iPhone, iMessages).
    static func messages(since: Date) -> Result<[Found], ProblemError> {
        let path = home + "/Library/Messages/chat.db"
        // Messages stores dates as nanoseconds since 2001.
        let after = Int64(since.timeIntervalSinceReferenceDate * 1_000_000_000)
        let sql = """
            SELECT m.text, m.attributedBody, m.date, h.id FROM message m
            LEFT JOIN handle h ON m.handle_id = h.ROWID
            WHERE m.ROWID > (SELECT MAX(ROWID) FROM message) - \(recentRows)
              AND m.is_from_me = 0 AND m.date > ? ORDER BY m.date DESC LIMIT 30
            """
        return query(path, sql, bind: after) { row in
            // Newer macOS often leaves `text` NULL, empty or just an attachment mark (U+FFFC) and
            // keeps the words only in attributedBody: try that whenever `text` has no code.
            let code = row.text(0).flatMap { extract($0) }
                ?? row.blob(1).flatMap(Self.textInAttributedBody).flatMap { extract($0) }
            guard let code else { return nil }
            let date = Date(timeIntervalSinceReferenceDate: Double(row.int(2)) / 1_000_000_000)
            return Found(code: code, source: "Messages", from: row.text(3) ?? "", date: date)
        }
    }

    /// Apple Mail's index (~/Library/Mail/V*/MailData/Envelope Index): subject and Mail's short
    /// summary first; most code emails only have the code in the body (and Mail often hasn't
    /// written a summary yet), so then the message file itself, for these few recent messages.
    static func mail(since: Date, seen: Seen = Seen()) -> Result<[Found], ProblemError> {
        let base = home + "/Library/Mail"
        guard let versions = try? FileManager.default.contentsOfDirectory(atPath: base) else { return .failure(ProblemError()) }
        guard let version = versions.filter({ $0.hasPrefix("V") }).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }).last
        else { return .success([]) }  // Mail never set up
        let root = "\(base)/\(version)"
        let sql = """
            SELECT s.subject, su.summary, m.date_received, a.address, m.ROWID, mb.url FROM messages m
            LEFT JOIN subjects s ON m.subject = s.ROWID
            LEFT JOIN summaries su ON m.summary = su.ROWID
            LEFT JOIN addresses a ON m.sender = a.ROWID
            LEFT JOIN mailboxes mb ON m.mailbox = mb.ROWID
            WHERE m.ROWID > (SELECT MAX(ROWID) FROM messages) - \(recentRows)
              AND m.date_received > ? ORDER BY m.date_received DESC LIMIT 30
            """
        return query("\(root)/MailData/Envelope Index", sql, bind: Int64(since.timeIntervalSince1970)) { row in
            let id = row.int(4)
            if let known = seen.mail[id] { return known }
            let subject = row.text(0) ?? ""
            let date = Date(timeIntervalSince1970: Double(row.int(2)))
            if let code = extract(subject) ?? extract(subject + "\n" + (row.text(1) ?? "")) {
                return Found(code: code, source: "Mail", from: row.text(3) ?? subject, date: date)
            }
            // Mail may list a message before its file is written: look again next time until then.
            guard let body = row.text(5).flatMap({ messageFile(root: root, mailbox: $0, id: id) })
                    .flatMap({ bodyText(ofMessageAt: $0) }) else { return nil }
            let found = extract(subject + "\n" + body, near: 60)
                .map { Found(code: $0, source: "Mail", from: row.text(3) ?? subject, date: date) }
            seen.mail[id] = found
            return found
        }
    }

    /// For SAIL_MAIL_CHECK: how much of the last day's mail Sail can read, as counts only.
    static func mailCounts() -> String {
        let base = home + "/Library/Mail"
        guard let versions = try? FileManager.default.contentsOfDirectory(atPath: base) else { return "no access to ~/Library/Mail" }
        guard let version = versions.filter({ $0.hasPrefix("V") }).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }).last
        else { return "Mail not set up" }
        let root = "\(base)/\(version)"
        var rows = 0, summaries = 0, files = 0, bodies = 0, codes = 0
        var schemes: [String: Int] = [:]
        let sql = """
            SELECT su.summary, m.ROWID, mb.url, s.subject FROM messages m
            LEFT JOIN summaries su ON m.summary = su.ROWID LEFT JOIN mailboxes mb ON m.mailbox = mb.ROWID
            LEFT JOIN subjects s ON m.subject = s.ROWID
            WHERE m.date_received > ? ORDER BY m.date_received DESC LIMIT 200
            """
        let result = query("\(root)/MailData/Envelope Index", sql, bind: Int64(Date.now.timeIntervalSince1970 - 86_400)) { row in
            rows += 1
            if row.text(0)?.isEmpty == false { summaries += 1 }
            let box = row.text(2) ?? ""
            schemes[URL(string: box)?.scheme ?? "none", default: 0] += 1
            if let path = messageFile(root: root, mailbox: box, id: row.int(1)) {
                files += 1
                if let text = bodyText(ofMessageAt: path) {
                    bodies += 1
                    if extract((row.text(3) ?? "") + "\n" + text, near: 60) != nil { codes += 1 }
                }
            }
            return nil
        }
        if case .failure = result { return "\(version): Envelope Index not readable" }
        return "\(version): \(rows) messages in the last day, \(summaries) with a summary, \(files) message files found, \(bodies) bodies read, \(codes) with a code; mailboxes \(schemes)"
    }

    /// Where Mail keeps a message: <account>/<mailbox>.mbox/<id>/Data/<thousands digits, reversed>/
    /// Messages/<rowid>.emlx (".partial.emlx" when attachments weren't downloaded).
    static func messageFile(root: String, mailbox: String, id: Int64) -> String? {
        guard let url = URL(string: mailbox), let account = url.host() else { return nil }
        let boxes = url.path().split(separator: "/").map { ($0.removingPercentEncoding ?? String($0)) + ".mbox" }
        guard !boxes.isEmpty else { return nil }
        let mbox = "\(root)/\(account)/" + boxes.joined(separator: "/")
        let digits = String(id / 1000).reversed().map(String.init)
        let folder = (["Data"] + (id >= 1000 ? digits : []) + ["Messages"]).joined(separator: "/")
        let inner = (try? FileManager.default.contentsOfDirectory(atPath: mbox)) ?? []
        for store in inner where !store.hasPrefix(".") {
            for name in ["\(id).emlx", "\(id).partial.emlx"] {
                let path = "\(mbox)/\(store)/\(folder)/\(name)"
                if FileManager.default.isReadableFile(atPath: path) { return path }
            }
        }
        return nil
    }

    /// The readable text of a message file: the plain-text part (or the HTML one with tags
    /// removed), decoded. Good enough to find a code; not a full MIME parser.
    static func bodyText(ofMessageAt path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path), data.count < 2_000_000 else { return nil }
        var raw = String(decoding: data, as: UTF8.self)
        if let newline = raw.firstIndex(of: "\n"), Int(raw[..<newline].trimmingCharacters(in: .whitespaces)) != nil {
            raw = String(raw[raw.index(after: newline)...])  // the .emlx byte-count line
        }
        return text(ofPart: raw.replacingOccurrences(of: "\r\n", with: "\n"))
    }

    /// The code in a whole email (Gmail's raw RFC 822 message): subject and Gmail's snippet first,
    /// then the body, with the same rules as Mail. Also returns who sent it.
    static func code(inMessage data: Data, snippet: String) -> (code: String?, from: String) {
        guard data.count < 2_000_000 else { return (nil, "") }
        let raw = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        let headers = (raw.range(of: "\n\n").map { String(raw[..<$0.lowerBound]) } ?? raw)
            .replacingOccurrences(of: "\n[ \t]+", with: " ", options: .regularExpression)
        func header(_ name: String) -> String {
            headers.split(separator: "\n").first { $0.lowercased().hasPrefix(name + ":") }
                .map { String($0.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces) } ?? ""
        }
        let subject = header("subject")
        let snippet = snippet.replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&amp;", with: "&")
        let code = extract(subject) ?? extract(subject + "\n" + snippet)
            ?? text(ofPart: raw).flatMap { extract(subject + "\n" + $0, near: 60) }
        return (code, header("from"))
    }

    private static func text(ofPart part: String) -> String? {
        guard let split = part.range(of: "\n\n") else { return nil }
        let headers = part[..<split.lowerBound].replacingOccurrences(of: "\n[ \t]+", with: " ", options: .regularExpression)
        let body = String(part[split.upperBound...])
        func header(_ name: String) -> String {
            headers.split(separator: "\n").first { $0.lowercased().hasPrefix(name + ":") }
                .map { String($0.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces) } ?? ""
        }
        let type = header("content-type").lowercased()
        if type.hasPrefix("multipart/"),
           let match = header("content-type").range(of: #"boundary="?([^";]+)"?"#, options: .regularExpression) {
            let boundary = header("content-type")[match].replacingOccurrences(of: #"^boundary="?|"$"#, with: "", options: .regularExpression)
            let parts = body.components(separatedBy: "--" + boundary).dropFirst()
            let texts = parts.compactMap { text(ofPart: $0.trimmingCharacters(in: .init(charactersIn: "\n"))) }
            return texts.first { !$0.isEmpty }
        }
        guard type.isEmpty || type.hasPrefix("text/") else { return nil }
        var decoded = body
        switch header("content-transfer-encoding").lowercased() {
        case "base64":
            decoded = Data(base64Encoded: body.filter { !$0.isWhitespace }).map { String(decoding: $0, as: UTF8.self) } ?? ""
        case "quoted-printable":
            decoded = quotedPrintable(body)
        default: break
        }
        if type.hasPrefix("text/html") {
            decoded = decoded
                .replacingOccurrences(of: #"(?is)<(style|script)[^>]*>.*?</\1>"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "&nbsp;", with: " ")
        }
        return decoded.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    private static func quotedPrintable(_ text: String) -> String {
        var bytes: [UInt8] = []
        let source = Array(text.replacingOccurrences(of: "=\n", with: "").utf8)
        var i = 0
        while i < source.count {
            if source[i] == UInt8(ascii: "="), i + 2 < source.count,
               let value = UInt8(String(decoding: source[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) {
                bytes.append(value)
                i += 3
            } else {
                bytes.append(source[i])
                i += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The text inside a Messages `attributedBody` (an archived NSAttributedString): the bytes
    /// after the "NSString" class marker, length-prefixed.
    static func textInAttributedBody(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        guard let marker = data.range(of: Data("NSString".utf8)) else { return nil }
        var i = marker.upperBound + 5  // class info + "+" type byte
        guard i < bytes.count else { return nil }
        var length = Int(bytes[i])
        i += 1
        if length == 0x81, i + 1 < bytes.count {  // a longer string: 2-byte little-endian length
            length = Int(bytes[i]) | Int(bytes[i + 1]) << 8
            i += 2
        } else if length == 0x82, i + 3 < bytes.count {  // over 65,535 bytes: 4-byte length
            length = (0..<4).reduce(0) { $0 | Int(bytes[i + $1]) << (8 * $1) }
            i += 4
        }
        guard length > 0, i + length <= bytes.count else { return nil }
        return String(decoding: bytes[i..<(i + length)], as: UTF8.self)
    }

    // MARK: SQLite (read-only)

    struct Row {
        let statement: OpaquePointer
        func text(_ column: Int32) -> String? { sqlite3_column_text(statement, column).map { String(cString: $0) } }
        func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
        func blob(_ column: Int32) -> Data? {
            guard let pointer = sqlite3_column_blob(statement, column) else { return nil }
            return Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, column)))
        }
    }

    private static func query(_ path: String, _ sql: String, bind value: Int64,
                              _ map: (Row) -> Found?) -> Result<[Found], ProblemError> {
        // Not readable: almost always Full Disk Access missing (macOS hides these files without it).
        guard FileManager.default.isReadableFile(atPath: path) else { return .failure(ProblemError()) }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return .failure(ProblemError())
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            sqlite3_finalize(statement)
            return .success([])  // a schema this code doesn't know: nothing, rather than an error
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, value)
        var found: [Found] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let item = map(Row(statement: statement)) { found.append(item) }
        }
        return .success(found)
    }

    /// The databases a code watch listens to: Messages', and Mail's newest Envelope Index.
    static func watchedDatabases() -> [String] {
        let mail = home + "/Library/Mail"
        let version = ((try? FileManager.default.contentsOfDirectory(atPath: mail)) ?? []).filter { $0.hasPrefix("V") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }.last
        return [home + "/Library/Messages/chat.db"] + (version.map { ["\(mail)/\($0)/MailData/Envelope Index"] } ?? [])
    }

    // MARK: Mail in the background

    /// Mail only fetches while it runs: start it hidden (no window, not in front).
    static func startMailInBackground() {
        guard home == NSHomeDirectory() else { return }  // the self-test's made-up files: leave Mail alone
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.mail").isEmpty,
              let mail = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.mail") else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        NSWorkspace.shared.openApplication(at: mail, configuration: configuration)
    }
}

/// What the code pill above the page shows.
struct CodeOffer: Equatable {
    var tabID: UUID
    var found: OneTimeCodes.Found?
    var needsAccess = false
}

extension Browser {
    /// A page's code field got focus: look for a code now and for the next two minutes.
    /// Messages and Mail are read the moment their databases change (kqueue sources on the files,
    /// well under 50 ms), with a check every 5 s in case a change is missed; Gmail, when connected,
    /// every 2 s. The watch keeps going while the pill is up, so a code that arrives after an older
    /// one (an earlier attempt's, or one typed by hand) replaces it. Nothing runs between watches.
    func codeFieldFocused(in tab: Tab, frame: WKFrameInfo) {
        guard settings.verificationCodes else { return }
        tab.codeFrame = frame
        if codeWatchTab == tab.id, codeWatch != nil { return }  // already watching this tab
        let useGmail = gmailConnected
        if !useGmail { OneTimeCodes.startMailInBackground() }  // Gmail connected: no need for Mail to fetch
        let since = Date.now.addingTimeInterval(-OneTimeCodes.lookback)
        let seen = OneTimeCodes.Seen()
        stopCodeWatch()
        let files = CodeFileWatch(databases: OneTimeCodes.watchedDatabases())
        codeFileWatch = files
        codeWatchTab = tab.id
        if useGmail { gmail.beginWatch() }
        let tabID = tab.id
        let end = Date.now.addingTimeInterval(120)
        codeWatch = Task { @MainActor [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor [weak self] in
                    while Date.now < end, !Task.isCancelled {
                        let result = await Task.detached { OneTimeCodes.newest(since: since, seen: seen) }.value
                        guard let self, !Task.isCancelled else { return }
                        switch result {
                        case .failure:
                            // No Full Disk Access. With Gmail connected, Gmail still works: say nothing.
                            if !useGmail { codeOffer = CodeOffer(tabID: tabID, found: nil, needsAccess: true) }
                            files.stop()
                            return
                        case .success(let found?):
                            offerCode(found, tabID: tabID)
                        default:
                            break
                        }
                        await files.wait(upTo: files.isWatching ? 5 : 1)
                    }
                }
                if useGmail {
                    group.addTask { @MainActor [weak self] in
                        while Date.now < end, !Task.isCancelled {
                            guard let gmail = self?.gmail else { return }
                            switch await gmail.codes(since: since) {
                            case .success(let found):
                                if let newest = found.first { self?.offerCode(newest, tabID: tabID) }
                            case .failure(let failure) where failure.signedOut:
                                gmail.status = failure.message
                                return
                            case .failure:
                                break  // offline or a hiccup: try again
                            }
                            try? await Task.sleep(for: .seconds(2))
                        }
                    }
                }
            }
            guard let self, !Task.isCancelled else { return }
            files.stop()
            if codeFileWatch === files { codeFileWatch = nil }
            codeWatch = nil
            codeWatchTab = nil
        }
    }

    /// A code from any source: shown if it's newer than the one showing and not used already.
    func offerCode(_ found: OneTimeCodes.Found, tabID: UUID) {
        guard !usedCodes.contains(found.code), codeWatchTab == tabID else { return }
        let shown = codeOffer?.tabID == tabID ? codeOffer?.found : nil
        if found.date > shown?.date ?? .distantPast { codeOffer = CodeOffer(tabID: tabID, found: found) }
    }

    func stopCodeWatch() {
        codeWatch?.cancel()
        codeWatch = nil
        codeWatchTab = nil
        codeFileWatch?.stop()  // also wakes the watch if it's waiting for a change
        codeFileWatch = nil
    }

    func fillCode() {
        guard let offer = codeOffer, let found = offer.found,
              let tab = allTabs.first(where: { $0.id == offer.tabID }), let webView = tab.webView else { return }
        webView.callAsyncJavaScript("return window.__sailFillCode && window.__sailFillCode(c)",
                                    arguments: ["c": found.code], in: tab.codeFrame, in: .defaultClient)
        usedCodes.insert(found.code)
        codeOffer = nil
        stopCodeWatch()
        showToast("Code filled", symbol: "number.circle.fill")
    }

    func copyCode() {
        guard let found = codeOffer?.found else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(found.code, forType: .string)
        usedCodes.insert(found.code)
        codeOffer = nil
        stopCodeWatch()
        showToast("Code copied", symbol: "doc.on.doc.fill")
    }

    /// ✕, Esc, or a new page (the code was most likely used): not offered again.
    func dismissCode() {
        if let code = codeOffer?.found?.code { usedCodes.insert(code) }
        codeOffer = nil
        stopCodeWatch()
    }

    /// The pill timed out unseen: hide it, but focusing the field again offers the code again
    /// (it used to count as used, so a code you didn't look at in time was gone for good).
    func expireCode() {
        codeOffer = nil
        stopCodeWatch()
    }

    func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
        codeOffer = nil
    }
}
