import Foundation
import Security
import CryptoKit

/// Saved website passwords, in one encrypted file (`passwords.vault`, AES-GCM) whose key is the
/// only thing kept in the macOS Keychain. macOS asks once for Sail to use that key ("Always
/// Allow"), then never again, for any site. Passwords are decrypted in memory after first use.
///
/// Sail used to keep one Keychain item per site; each one asked separately, and items saved by
/// earlier builds asked every time. `legacyCount()` / `moveLegacyIntoVault()` bring those over.
@MainActor
final class PasswordStore {
    struct Login: Identifiable, Hashable {
        var site: String       // "example.com"
        var username: String
        var id: String { "\(site)\n\(username)" }
    }

    private struct Entry: Codable {
        var site: String
        var username: String
        var password: String
        var created: Date
        var modified: Date
        var lastUsed: Date?
    }

    private static let creatorMark = "Sail web login"  // the old per-site Keychain items
    private static let keyService = "Sail password vault"
    /// A separate keychain file, used only by the self-test so it never touches your real Keychain.
    private let keychain: SecKeychain?
    /// A throwaway store (SAIL_STATE_DIR) without that file: no Keychain at all, so a test page
    /// with a password field can't reach the real vault key (or ask macOS for it).
    private let noKeychain: Bool
    private let vaultURL: URL
    /// nil until first used (reading the key is what may ask macOS for permission, once).
    private var entries: [Entry]?
    private var key: SymmetricKey?

    init(testKeychainPath: String? = nil) {
        var opened: SecKeychain?
        if let path = testKeychainPath {
            // Deprecated API, but the only way to point Keychain calls at a separate test file.
            SecKeychainOpen(path, &opened)
        }
        keychain = opened
        noKeychain = opened == nil && ProcessInfo.processInfo.environment["SAIL_STATE_DIR"] != nil
        let directory = ProcessInfo.processInfo.environment["SAIL_STATE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Sail", isDirectory: true)
        vaultURL = directory.appendingPathComponent("passwords.vault")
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

    // MARK: The vault

    /// The folder the vaults live in (`passwords.vault`, and `cards.vault` from `CardStore`).
    var directory: URL { vaultURL.deletingLastPathComponent() }

    /// False in a throwaway store without a test keychain: nothing here may touch the real one.
    var hasVaultKeyAccess: Bool { !noKeychain }

    private func keychainQuery(_ base: [String: Any]) -> [String: Any] {
        var query = base
        if let keychain {
            query[kSecUseKeychain as String] = keychain
            query[kSecMatchSearchList as String] = [keychain]
        }
        return query
    }

    /// The vault key from the Keychain, created on first use. `CardStore` uses this same key, so
    /// cards ask macOS for nothing of their own.
    func vaultKey() -> SymmetricKey? {
        if let key { return key }
        guard !noKeychain else { return nil }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: Self.keyService,
                                   kSecAttrAccount as String: "key"]
        var read = keychainQuery(base)
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, data.count == 32 {
            key = SymmetricKey(data: data)
            return key
        }
        guard status == errSecItemNotFound else {
            print("[passwords] couldn't read the vault key (\(status))")
            return nil  // denied or locked: don't make a new key over a vault we can't open
        }
        let fresh = SymmetricKey(size: .bits256)
        var add = keychainQuery(base)
        add[kSecAttrLabel as String] = "Sail – password vault key"
        add[kSecAttrDescription as String] = "Unlocks Sail's saved website passwords"
        add[kSecValueData as String] = fresh.withUnsafeBytes { Data($0) }
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return nil }
        key = fresh
        return key
    }

    /// The decrypted vault, loaded on first use. nil if the key can't be read.
    private func load() -> [Entry]? {
        if let entries { return entries }
        guard let key = vaultKey() else { return nil }
        guard let sealed = try? Data(contentsOf: vaultURL) else {
            entries = []  // nothing saved yet
            return entries
        }
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            entries = try decoder.decode([Entry].self, from: AES.GCM.open(box, using: key))
        } catch {
            Store.setAside(vaultURL)  // never overwrite a vault that didn't open
            print("[passwords] couldn't open the vault (\(error)); kept a copy")
            entries = []
        }
        return entries
    }

    private func write() {
        guard let entries, let key else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            let sealed = try AES.GCM.seal(try encoder.encode(entries), using: key)
            guard let combined = sealed.combined else { return }
            try combined.write(to: vaultURL, options: [.atomic, .completeFileProtection])
        } catch {
            print("[passwords] save failed: \(error)")
        }
    }

    /// Reads the vault key now (setup's Saved Passwords step: macOS's one "Always Allow" prompt).
    /// False when it can't be read, and always in a throwaway store without a test keychain. The
    /// Keychain read runs off the main thread, so the browser keeps working while macOS asks.
    func openVault() async -> Bool {
        if entries != nil { return true }
        if key == nil, !noKeychain {
            var read = keychainQuery([kSecClass as String: kSecClassGenericPassword,
                                      kSecAttrService as String: Self.keyService,
                                      kSecAttrAccount as String: "key"])
            read[kSecReturnData as String] = true
            read[kSecMatchLimit as String] = kSecMatchLimitOne
            nonisolated(unsafe) let query = read
            let (status, data) = await Task.detached { () -> (OSStatus, Data?) in
                var result: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                return (status, result as? Data)
            }.value
            if status == errSecSuccess, let data, data.count == 32 {
                if key == nil { key = SymmetricKey(data: data) }
            } else if status != errSecItemNotFound {
                print("[passwords] couldn't read the vault key (\(status))")
                return false  // denied or locked: don't ask again on the main thread
            }
            // Not found: load() makes the key (adding an item asks nothing).
        }
        return load() != nil
    }

    // MARK: Reading

    /// Usernames saved for a site (no passwords), most recently used first.
    func logins(for site: String) -> [Login] {
        (load() ?? []).filter { $0.site == site }
            .sorted { ($0.lastUsed ?? $0.modified) > ($1.lastUsed ?? $1.modified) }
            .map { Login(site: $0.site, username: $0.username) }
    }

    /// Logins for a login form on `site`: those saved for that exact site first, then ones saved
    /// for the same site under another subdomain ("onshape.com" on cad.onshape.com, and back).
    func logins(near site: String) -> [Login] {
        let exact = logins(for: site)
        let domain = Self.domain(of: site)
        let related = (load() ?? []).filter { $0.site != site && Self.domain(of: $0.site) == domain }
            .sorted { ($0.lastUsed ?? $0.modified) > ($1.lastUsed ?? $1.modified) }
            .map { Login(site: $0.site, username: $0.username) }
        return exact + related
    }

    /// The registrable part of a site: "cad.onshape.com" → "onshape.com", "a.b.co.uk" → "b.co.uk".
    /// A port stays part of it (dev servers on different ports are different sites).
    static func domain(of site: String) -> String {
        let (host, port) = site.firstIndex(of: ":").map { (String(site[..<$0]), String(site[$0...])) } ?? (site, "")
        let labels = host.split(separator: ".")
        guard labels.count > 2, !labels.allSatisfy({ Int($0) != nil }) else { return site }
        let secondLevel: Set<Substring> = ["co", "com", "org", "net", "ac", "gov", "edu", "ne", "or"]
        let keep = labels[labels.count - 1].count == 2 && secondLevel.contains(labels[labels.count - 2]) ? 3 : 2
        return labels.suffix(keep).joined(separator: ".") + port
    }

    /// Every saved login (sites and usernames only), for the Passwords window.
    func allLogins() -> [Login] {
        (load() ?? []).map { Login(site: $0.site, username: $0.username) }
            .sorted { ($0.site, $0.username) < ($1.site, $1.username) }
    }

    func password(for login: Login) -> String? {
        load()?.first { $0.site == login.site && $0.username == login.username }?.password
    }

    /// Remembers that a login was just filled, so it's offered first next time.
    func markUsed(_ login: Login) {
        guard var all = load(), let index = all.firstIndex(where: { $0.site == login.site && $0.username == login.username }) else { return }
        all[index].lastUsed = .now
        entries = all
        write()
    }

    // MARK: Writing

    enum SaveResult { case added, updated, unchanged, failed }

    @discardableResult
    func save(site: String, username: String, password: String) -> SaveResult {
        guard var all = load() else { return .failed }
        let result: SaveResult
        if let index = all.firstIndex(where: { $0.site == site && $0.username == username }) {
            if all[index].password == password { return .unchanged }
            all[index].password = password
            all[index].modified = .now
            result = .updated
        } else {
            all.append(Entry(site: site, username: username, password: password, created: .now, modified: .now))
            result = .added
        }
        entries = all
        write()
        return result
    }

    func delete(_ login: Login) {
        guard var all = load() else { return }
        all.removeAll { $0.site == login.site && $0.username == login.username }
        entries = all
        write()
    }

    // MARK: Old per-site Keychain items

    private var legacyQuery: [String: Any] {
        keychainQuery([kSecClass as String: kSecClassInternetPassword,
                       kSecAttrDescription as String: Self.creatorMark])
    }

    /// How many logins are still in the old per-site Keychain items (reading names asks nothing).
    func legacyCount() -> Int {
        guard !noKeychain else { return 0 }
        var query = legacyQuery
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return 0 }
        return (result as? [[String: Any]])?.count ?? 0
    }

    /// Moves the old per-site items into the vault. macOS may ask once per item (each was saved
    /// by an older Sail); a moved item is deleted from the Keychain, one you deny stays.
    func moveLegacyIntoVault() -> (moved: Int, left: Int) {
        guard !noKeychain else { return (0, 0) }
        var query = legacyQuery
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]], load() != nil else { return (0, legacyCount()) }
        var moved = 0
        for item in items {
            guard let site = item[kSecAttrServer as String] as? String,
                  let username = item[kSecAttrAccount as String] as? String else { continue }
            var one = legacyQuery
            one[kSecAttrServer as String] = site
            one[kSecAttrAccount as String] = username
            var read = one
            read[kSecReturnData as String] = true
            read[kSecMatchLimit as String] = kSecMatchLimitOne
            var data: CFTypeRef?
            guard SecItemCopyMatching(read as CFDictionary, &data) == errSecSuccess,
                  let bytes = data as? Data, let password = String(data: bytes, encoding: .utf8) else { continue }
            if save(site: site, username: username, password: password) != .failed {
                SecItemDelete(one as CFDictionary)
                moved += 1
            }
        }
        return (moved, legacyCount())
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
