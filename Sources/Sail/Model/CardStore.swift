import Foundation
import CryptoKit

/// Saved payment cards, in one encrypted file (`cards.vault`, AES-GCM) beside `passwords.vault`.
///
/// The file holds the JSON `{"version": 1, "cards": [...]}` sealed with the password vault's key,
/// so there is no second Keychain item and no second "Always Allow" prompt. Cards are decrypted
/// in memory after first use and never written anywhere else. A file that doesn't open is copied
/// aside (`Store.setAside`) and treated as empty, never silently lost.
@MainActor
final class CardStore {
    enum Brand: String, Codable, CaseIterable {
        case visa, mastercard, amex, discover, jcb, diners, unionPay, other

        /// The brand from the number's leading digits.
        static func of(_ number: String) -> Brand {
            let digits = CardStore.digits(number)
            guard let first = digits.first else { return .other }
            if first == "4" { return .visa }
            let two = Int(digits.prefix(2)) ?? 0
            let three = Int(digits.prefix(3)) ?? 0
            let four = Int(digits.prefix(4)) ?? 0
            if two == 34 || two == 37 { return .amex }
            if (51...55).contains(two) || (2221...2720).contains(four) { return .mastercard }
            if (3528...3589).contains(four) { return .jcb }
            if (300...305).contains(three) || two == 36 || two == 38 { return .diners }
            if four == 6011 || two == 65 || (644...649).contains(three) { return .discover }
            if two == 62 { return .unionPay }
            return .other
        }

        var displayName: String {
            switch self {
            case .visa: "Visa"
            case .mastercard: "Mastercard"
            case .amex: "American Express"
            case .discover: "Discover"
            case .jcb: "JCB"
            case .diners: "Diners Club"
            case .unionPay: "UnionPay"
            case .other: "Card"
            }
        }
    }

    struct Card: Codable, Identifiable, Hashable {
        var id: UUID
        var nickname: String
        var holder: String
        /// Digits only (no spaces or dashes).
        var number: String
        var expMonth: Int   // 1-12
        var expYear: Int    // four digits
        var cvv: String
        var created: Date
        var modified: Date
        var lastUsed: Date?

        var brand: Brand { Brand.of(number) }

        var last4: String { String(number.suffix(4)) }

        /// "Visa •••• 4242", or "Arjun's Visa · Visa •••• 4242" once it has a nickname.
        var label: String {
            let base = "\(brand.displayName) •••• \(last4)"
            let nickname = nickname.trimmingCharacters(in: .whitespaces)
            return nickname.isEmpty ? base : "\(nickname) · \(base)"
        }

        /// "04/29"
        var expiryText: String { String(format: "%02d/%02d", expMonth, expYear % 100) }
    }

    /// What card lists show: no number, no CVV.
    struct Summary: Identifiable, Hashable {
        let id: UUID
        let nickname: String
        let holder: String
        let brand: Brand
        let last4: String
        let expMonth: Int
        let expYear: Int
        let label: String
        let expiryText: String
    }

    enum SaveResult { case added, updated, unchanged, failed }

    /// The decrypted file's JSON. `version` is 1; a file this build can't read is set aside.
    private struct Vault: Codable {
        var version: Int
        var cards: [Card]
    }

    private let passwords: PasswordStore
    private let vaultURL: URL
    /// nil until first used (reading the key is what may ask macOS for permission, once).
    private var cards: [Card]?
    private var key: SymmetricKey?

    init(passwords: PasswordStore) {
        self.passwords = passwords
        vaultURL = passwords.directory.appendingPathComponent("cards.vault")
    }

    /// False in a throwaway store without a test keychain (the same rule as `PasswordStore`).
    var isAvailable: Bool { passwords.hasVaultKeyAccess }

    // MARK: The vault

    /// The password vault's key: the same one, so cards never ask macOS for anything new.
    private func vaultKey() -> SymmetricKey? {
        if let key { return key }
        key = passwords.vaultKey()
        return key
    }

    /// The decrypted cards, loaded on first use. nil if the key can't be read.
    private func load() -> [Card]? {
        if let cards { return cards }
        guard let key = vaultKey() else { return nil }
        guard let sealed = try? Data(contentsOf: vaultURL) else {
            cards = []  // nothing saved yet
            return cards
        }
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let vault = try decoder.decode(Vault.self, from: AES.GCM.open(box, using: key))
            cards = vault.version == 1 ? vault.cards : []
            if vault.version != 1 { Store.setAside(vaultURL) }
        } catch {
            Store.setAside(vaultURL)  // never overwrite a vault that didn't open
            print("[cards] couldn't open the vault (\(error)); kept a copy")
            cards = []
        }
        return cards
    }

    private func write() {
        guard let cards, let key else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            let sealed = try AES.GCM.seal(try encoder.encode(Vault(version: 1, cards: cards)), using: key)
            guard let combined = sealed.combined else { return }
            try combined.write(to: vaultURL, options: [.atomic, .completeFileProtection])
        } catch {
            print("[cards] save failed: \(error)")
        }
    }

    // MARK: Reading

    /// Every saved card without its secrets, most recently used first.
    func summaries() -> [Summary] {
        (load() ?? [])
            .sorted { ($0.lastUsed ?? $0.created, $0.created) > ($1.lastUsed ?? $1.created, $1.created) }
            .map { card in
                Summary(id: card.id, nickname: card.nickname, holder: card.holder, brand: card.brand,
                        last4: card.last4, expMonth: card.expMonth, expYear: card.expYear,
                        label: card.label, expiryText: card.expiryText)
            }
    }

    /// A card with its number and CVV. Only call this after authenticating.
    func card(id: UUID) -> Card? {
        load()?.first { $0.id == id }
    }

    /// A saved card for these digits (one card is kept per number).
    func matching(number: String) -> Card? {
        let digits = Self.digits(number)
        guard !digits.isEmpty else { return nil }
        return load()?.first { Self.digits($0.number) == digits }
    }

    // MARK: Writing

    /// Adds a card, or updates the one with the same number (keeping its id, creation date and
    /// nickname when the new nickname is empty).
    @discardableResult
    func save(_ card: Card) -> SaveResult {
        guard var all = load() else { return .failed }
        let digits = Self.digits(card.number)
        guard !digits.isEmpty else { return .failed }
        var incoming = card
        incoming.number = digits
        let result: SaveResult
        if let index = all.firstIndex(where: { Self.digits($0.number) == digits }) {
            let existing = all[index]
            var merged = incoming
            merged.id = existing.id
            merged.created = existing.created
            merged.modified = existing.modified
            merged.lastUsed = existing.lastUsed
            let nickname = incoming.nickname.trimmingCharacters(in: .whitespaces)
            merged.nickname = nickname.isEmpty ? existing.nickname : incoming.nickname
            if merged == existing { return .unchanged }
            merged.modified = .now
            all[index] = merged
            result = .updated
        } else {
            all.append(incoming)
            result = .added
        }
        cards = all
        write()
        return result
    }

    @discardableResult
    func delete(id: UUID) -> Bool {
        guard var all = load(), let index = all.firstIndex(where: { $0.id == id }) else { return false }
        all.remove(at: index)
        cards = all
        write()
        return true
    }

    /// Remembers that a card was just filled, so it's offered first next time.
    func markUsed(id: UUID) {
        guard var all = load(), let index = all.firstIndex(where: { $0.id == id }) else { return }
        all[index].lastUsed = .now
        cards = all
        write()
    }

    // MARK: Helpers

    nonisolated static func digits(_ s: String) -> String {
        s.filter { ("0"..."9").contains($0) }
    }

    /// 12 to 19 digits and a valid Luhn check digit: a real card number, not a page's junk.
    nonisolated static func luhnValid(_ number: String) -> Bool {
        let digits = digits(number)
        guard (12...19).contains(digits.count) else { return false }
        var sum = 0
        for (offset, character) in digits.reversed().enumerated() {
            var value = Int(String(character)) ?? 0
            if offset % 2 == 1 {
                value *= 2
                if value > 9 { value -= 9 }
            }
            sum += value
        }
        return sum % 10 == 0
    }

    /// A new card (id and dates now), with the number reduced to digits and a two-digit year
    /// read as 20xx.
    static func makeCard(nickname: String, holder: String, number: String, expMonth: Int,
                         expYear: Int, cvv: String) -> Card {
        Card(id: UUID(), nickname: nickname, holder: holder, number: digits(number),
             expMonth: expMonth, expYear: expYear < 100 ? 2000 + expYear : expYear, cvv: cvv,
             created: .now, modified: .now, lastUsed: nil)
    }
}
