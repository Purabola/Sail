import AppKit
import SQLite3
import WebKit

/// Verification codes from texts (Messages, with iPhone text forwarding) and email (Apple Mail),
/// offered in a pill above the page when a site asks for one.
///
/// Privacy: only messages from the last 10 minutes are looked at, only a code-shaped number next to
/// words like "code" or "verification" is taken, nothing is stored, nothing leaves the Mac. Reading
/// the two local databases needs Full Disk Access for Sail (System Settings → Privacy & Security).
/// Mail only fetches new mail while it runs, so Sail starts it hidden when a site asks for a code.
enum OneTimeCodes {
    struct Found: Equatable {
        let code: String
        let source: String      // "Messages" or "Mail"
        let from: String        // sender or subject, shortened
        let date: Date
    }

    enum Problem { case needsFullDiskAccess }

    // MARK: Finding the code in a message

    private static let keywords = try! NSRegularExpression(
        pattern: #"(code|verif|one[- ]?time|otp|passcode|2fa|two[- ]factor|security|sign[- ]?in|log[- ]?in|confirm|pin|token|código|code de)"#,
        options: [.caseInsensitive])
    /// 4–8 digits (also "123-456" / "123 456"), or Google's "G-123456".
    private static let candidates = try! NSRegularExpression(
        pattern: #"(?<![\w/.:-])(?:G-)?(\d{3}[- ]\d{3}|\d{4,8})(?![\w/:-]|\.\d)"#)

    /// The verification code in a message, or nil when there isn't one.
    static func extract(_ text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        let keywordMatches = keywords.matches(in: text, range: range)
        guard !keywordMatches.isEmpty else { return nil }
        let found = candidates.matches(in: text, range: range).compactMap { match -> (String, Int)? in
            guard let r = Range(match.range(at: 1), in: text) else { return nil }
            let digits = text[r].filter(\.isNumber)
            // Skip years and the like next to a date.
            if digits.count == 4, let year = Int(digits), (1900...2100).contains(year) { return nil }
            let distance = keywordMatches.map { abs($0.range.location - match.range.location) }.min() ?? .max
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
    static func newest(since: Date) -> Result<Found?, ProblemError> {
        var results: [Found] = []
        var denied = 0, tried = 0
        for reader in [messages, mail] {
            tried += 1
            switch reader(since) {
            case .success(let found): results += found
            case .failure: denied += 1
            }
        }
        if denied == tried { return .failure(ProblemError()) }
        return .success(results.max { $0.date < $1.date })
    }

    struct ProblemError: Error {}

    /// ~/Library/Messages/chat.db (texts forwarded from the iPhone, iMessages).
    private static func messages(since: Date) -> Result<[Found], ProblemError> {
        let path = NSHomeDirectory() + "/Library/Messages/chat.db"
        // Messages stores dates as nanoseconds since 2001.
        let after = Int64(since.timeIntervalSinceReferenceDate * 1_000_000_000)
        let sql = """
            SELECT m.text, m.attributedBody, m.date, h.id FROM message m
            LEFT JOIN handle h ON m.handle_id = h.ROWID
            WHERE m.is_from_me = 0 AND m.date > ? ORDER BY m.date DESC LIMIT 30
            """
        return query(path, sql, bind: after) { row in
            let text = row.text(0) ?? row.blob(1).flatMap(Self.textInAttributedBody) ?? ""
            guard let code = extract(text) else { return nil }
            let date = Date(timeIntervalSinceReferenceDate: Double(row.int(2)) / 1_000_000_000)
            return Found(code: code, source: "Messages", from: row.text(3) ?? "", date: date)
        }
    }

    /// Apple Mail's index (~/Library/Mail/V*/MailData/Envelope Index): subjects and the short
    /// summaries Mail keeps, so mail bodies aren't read.
    private static func mail(since: Date) -> Result<[Found], ProblemError> {
        let base = NSHomeDirectory() + "/Library/Mail"
        guard let versions = try? FileManager.default.contentsOfDirectory(atPath: base) else { return .failure(ProblemError()) }
        guard let version = versions.filter({ $0.hasPrefix("V") }).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }).last
        else { return .success([]) }  // Mail never set up
        let path = "\(base)/\(version)/MailData/Envelope Index"
        let sql = """
            SELECT s.subject, su.summary, m.date_received, a.address FROM messages m
            LEFT JOIN subjects s ON m.subject = s.ROWID
            LEFT JOIN summaries su ON m.summary = su.ROWID
            LEFT JOIN addresses a ON m.sender = a.ROWID
            WHERE m.date_received > ? ORDER BY m.date_received DESC LIMIT 30
            """
        return query(path, sql, bind: Int64(since.timeIntervalSince1970)) { row in
            let subject = row.text(0) ?? ""
            guard let code = extract(subject) ?? extract(subject + "\n" + (row.text(1) ?? "")) else { return nil }
            return Found(code: code, source: "Mail", from: row.text(3) ?? subject,
                         date: Date(timeIntervalSince1970: Double(row.int(2))))
        }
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

    // MARK: Mail in the background

    /// Mail only fetches while it runs: start it hidden (no window, not in front).
    static func startMailInBackground() {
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
    func codeFieldFocused(in tab: Tab, frame: WKFrameInfo) {
        guard settings.verificationCodes else { return }
        tab.codeFrame = frame
        if codeOffer?.tabID == tab.id, codeWatch != nil { return }  // already watching
        OneTimeCodes.startMailInBackground()
        let since = Date.now.addingTimeInterval(-10 * 60)
        codeWatch?.cancel()
        codeWatch = Task { @MainActor [weak self, weak tab] in
            for _ in 0..<60 {
                guard let self, let tab, !Task.isCancelled else { return }
                let result = await Task.detached { OneTimeCodes.newest(since: since) }.value
                switch result {
                case .failure:
                    codeOffer = CodeOffer(tabID: tab.id, found: nil, needsAccess: true)
                    codeWatch = nil
                    return
                case .success(let found?) where !usedCodes.contains(found.code):
                    codeOffer = CodeOffer(tabID: tab.id, found: found)
                    codeWatch = nil
                    return
                default:
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            self?.codeWatch = nil
        }
    }

    func fillCode() {
        guard let offer = codeOffer, let found = offer.found,
              let tab = allTabs.first(where: { $0.id == offer.tabID }), let webView = tab.webView else { return }
        webView.callAsyncJavaScript("return window.__sailFillCode && window.__sailFillCode(c)",
                                    arguments: ["c": found.code], in: tab.codeFrame, in: .defaultClient)
        usedCodes.insert(found.code)
        codeOffer = nil
        showToast("Code filled", symbol: "number.circle.fill")
    }

    func copyCode() {
        guard let found = codeOffer?.found else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(found.code, forType: .string)
        usedCodes.insert(found.code)
        codeOffer = nil
        showToast("Code copied", symbol: "doc.on.doc.fill")
    }

    func dismissCode() {
        if let code = codeOffer?.found?.code { usedCodes.insert(code) }
        codeOffer = nil
        codeWatch?.cancel()
        codeWatch = nil
    }

    func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
        codeOffer = nil
    }
}
