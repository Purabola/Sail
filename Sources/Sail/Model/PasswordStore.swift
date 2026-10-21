import Foundation
import Security

/// Saved website passwords, kept in the macOS Keychain (encrypted, unlocked by your Mac login).
/// Sail never writes passwords to its own files. Each login is a Keychain "internet password" item
/// for one site + username, labelled "Sail – <site>" so it's easy to recognise in Keychain Access.
///
/// Passwords are only read from the Keychain when needed (filling a form, copying one), never kept
/// in memory as a list.
@MainActor
final class PasswordStore {
    struct Login: Identifiable, Hashable {
        var site: String       // "example.com"
        var username: String
        var id: String { "\(site)\n\(username)" }
    }

    private static let creatorMark = "Sail web login"
    /// A separate keychain file, used only by the self-test so it never touches your real Keychain.
    private let keychain: SecKeychain?

    init(testKeychainPath: String? = nil) {
        var opened: SecKeychain?
        if let path = testKeychainPath {
            // Deprecated API, but the only way to point Keychain calls at a separate test file.
            SecKeychainOpen(path, &opened)
        }
        keychain = opened
    }

    /// "https://www.example.com/login" → "example.com". Logins match by site, so www and the bare
    /// domain share passwords.
    static func site(for url: URL?) -> String? {
        guard let host = url?.host()?.lowercased(), !host.isEmpty else { return nil }
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        // A non-standard port is a different site (each localhost dev server has its own logins).
        if let port = url?.port, port != 443, port != 80 { return "\(site):\(port)" }
        return site
    }

    /// Passwords are only filled into and saved from https pages (a plain-http page would send
    /// them unencrypted), except local dev servers, which never leave this Mac.
    static func allowsPasswords(scheme: String, host: String) -> Bool {
        scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased()))
    }

    private func baseQuery() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassInternetPassword,
            kSecAttrDescription as String: Self.creatorMark,
        ]
        if let keychain {
            query[kSecUseKeychain as String] = keychain
            query[kSecMatchSearchList as String] = [keychain]
        }
        return query
    }

    // MARK: Reading

    /// Usernames saved for a site (no passwords).
    func logins(for site: String) -> [Login] {
        var query = baseQuery()
        query[kSecAttrServer as String] = site
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            (item[kSecAttrAccount as String] as? String).map { Login(site: site, username: $0) }
        }
        .sorted { $0.username < $1.username }
    }

    /// Every saved login (sites and usernames only), for the Passwords window.
    func allLogins() -> [Login] {
        var query = baseQuery()
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let site = item[kSecAttrServer as String] as? String,
                  let username = item[kSecAttrAccount as String] as? String else { return nil }
            return Login(site: site, username: username)
        }
        .sorted { ($0.site, $0.username) < ($1.site, $1.username) }
    }

    func password(for login: Login) -> String? {
        var query = baseQuery()
        query[kSecAttrServer as String] = login.site
        query[kSecAttrAccount as String] = login.username
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: Writing

    enum SaveResult { case added, updated, unchanged, failed }

    @discardableResult
    func save(site: String, username: String, password: String) -> SaveResult {
        let login = Login(site: site, username: username)
        if let existing = self.password(for: login) {
            if existing == password { return .unchanged }
            var query = baseQuery()
            query[kSecAttrServer as String] = site
            query[kSecAttrAccount as String] = username
            let update = [kSecValueData as String: Data(password.utf8)]
            return SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecSuccess ? .updated : .failed
        }
        var item = baseQuery()
        item[kSecAttrServer as String] = site
        item[kSecAttrAccount as String] = username
        item[kSecAttrProtocol as String] = kSecAttrProtocolHTTPS
        item[kSecAttrLabel as String] = "Sail – \(site)"
        item[kSecValueData as String] = Data(password.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess ? .added : .failed
    }

    func delete(_ login: Login) {
        var query = baseQuery()
        query[kSecAttrServer as String] = login.site
        query[kSecAttrAccount as String] = login.username
        SecItemDelete(query as CFDictionary)
    }

    // MARK: Importing (Arc, Chrome, Safari, Bitwarden… CSV exports)

    struct ImportSummary {
        var added = 0, updated = 0, unchanged = 0, skipped = 0
    }

    /// Imports a passwords CSV. Columns are found by their header names, so exports from Arc
    /// (name,url,username,password,note), Chrome, Safari and others all work.
    func importCSV(at url: URL) throws -> ImportSummary {
        let text = try String(contentsOf: url, encoding: .utf8)
        let rows = CSV.parse(text)
        guard let header = rows.first?.map({ $0.lowercased().trimmingCharacters(in: .whitespaces) }) else {
            return ImportSummary()
        }
        func column(_ names: [String]) -> Int? { header.firstIndex { names.contains($0) } }
        guard let urlColumn = column(["url", "website", "login_uri", "uri", "origin"]),
              let userColumn = column(["username", "login_username", "user", "login", "email"]),
              let passwordColumn = column(["password", "login_password"]) else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey:
                "This file doesn't look like a passwords export (it needs url, username and password columns)."])
        }
        var summary = ImportSummary()
        for row in rows.dropFirst() {
            guard row.count > max(urlColumn, userColumn, passwordColumn) else { summary.skipped += 1; continue }
            let address = row[urlColumn].trimmingCharacters(in: .whitespaces)
            let link = address.contains("://") ? URL(string: address) : URL(string: "https://" + address)
            let password = row[passwordColumn]
            guard let site = Self.site(for: link), !password.isEmpty else { summary.skipped += 1; continue }
            switch save(site: site, username: row[userColumn], password: password) {
            case .added: summary.added += 1
            case .updated: summary.updated += 1
            case .unchanged: summary.unchanged += 1
            case .failed: summary.skipped += 1
            }
        }
        return summary
    }
}

/// A small RFC 4180 CSV reader: quoted fields, doubled quotes, commas and line breaks inside quotes.
enum CSV {
    static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var characters = text.makeIterator()
        var pending: Character? = nil
        while let c = pending ?? characters.next() {
            pending = nil
            if inQuotes {
                if c == "\"" {
                    let next = characters.next()
                    if next == "\"" { field.append("\"") } else { inQuotes = false; pending = next }
                } else {
                    field.append(c)
                }
                continue
            }
            switch c {
            case "\"": inQuotes = true
            case ",": row.append(field); field = ""
            case "\n", "\r\n", "\r":
                row.append(field); field = ""
                if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }
                row = []
            default: field.append(c)
            }
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }
}
