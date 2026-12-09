import WebKit
import LocalAuthentication

/// Saved payment cards: the card menu's state, the bar that offers to save a new card, and the one
/// place card data goes into a page.
///
/// A fill starts only from a click: the page reports a click on a card-number field, and picking a
/// card there asks for Touch ID (or the Mac password) first, every time. The card then goes into
/// the exact frame that reported the click, and only if that frame's site is one passwords are
/// allowed on. Nothing about a card is ever printed or toasted beyond its brand and last four.
enum Cards {
    /// A card a page handed over, waiting for "Save card?" above the page.
    struct PendingSave: Identifiable {
        let id = UUID()
        let tabID: UUID
        let site: String
        var card: CardStore.Card
        let isUpdate: Bool
    }
}

extension Browser {
    /// Touch ID or the Mac password before a card number is filled or revealed. Every time: a card
    /// is worth more than a 5-minute window (unlike passwords, which keep theirs).
    func authenticateForCards(reason: String) async -> Bool {
        if ProcessInfo.processInfo.environment["SAIL_TEST_KEYCHAIN"] != nil, let cardAuthOverride {
            return cardAuthOverride()
        }
        let context = LAContext()
        guard (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true else {
            return false
        }
        return true
    }

    /// Fills a saved card into the frame that asked for it. False when the site isn't allowed, the
    /// prompt was turned down, or the page had no card field left to fill.
    func fillCard(id: UUID, into frame: WKFrameInfo, tab: Tab) async -> Bool {
        let origin = frame.securityOrigin
        guard PasswordStore.allowsPasswords(scheme: origin.protocol, host: origin.host) else { return false }
        guard await authenticateForCards(reason: "fill in your saved card") else { return false }
        guard let card = cards.card(id: id) else { return false }
        let filled = await tab.fillCard(card, in: frame)
        guard filled > 0 else { return false }
        cards.markUsed(id: id)
        cardsChanged()
        showToast("Card filled", symbol: "creditcard.fill")
        return true
    }

    /// The page reported a card from a payment form: ask to save it, unless cards are off, the
    /// number isn't a real one, the card has expired, this site said never, or it's already saved
    /// exactly as it is.
    func proposeCardSave(tab: Tab, site: String, card: CardStore.Card) {
        guard settings.saveAndFillCards, CardStore.luhnValid(card.number),
              (1...12).contains(card.expMonth), !isExpired(card),
              !settings.neverSaveCardSites.contains(site) else { return }
        let existing = cards.matching(number: card.number)
        if let existing, CardStore.digits(existing.number) == CardStore.digits(card.number),
           existing.expMonth == card.expMonth, existing.expYear == card.expYear,
           existing.holder == card.holder, existing.cvv == card.cvv {
            return  // already saved as it was submitted
        }
        if let pending = pendingCardSave, pending.tabID == tab.id,
           CardStore.digits(pending.card.number) == CardStore.digits(card.number) {
            return  // this page already asked about this card
        }
        var card = card
        card.number = CardStore.digits(card.number)
        pendingCardSave = Cards.PendingSave(tabID: tab.id, site: site, card: card, isUpdate: existing != nil)
        let saved = cards.summaries().count
        navigationLog.log("card form on \(site, privacy: .public): \(saved) saved card(s)")
    }

    /// Saves the card the bar is asking about, with the nickname typed there.
    func saveCardPending(nickname: String) {
        guard let pending = pendingCardSave else { return }
        var card = pending.card
        card.nickname = nickname.trimmingCharacters(in: .whitespaces)
        let result = cards.save(card)
        pendingCardSave = nil
        cardsChanged()
        showToast(result == .failed ? "Couldn't save the card" : "Card saved", symbol: "creditcard.fill")
    }

    /// "Never for This Site": no more save questions for cards from this site.
    func neverSaveCardsForPendingSite() {
        guard let pending = pendingCardSave else { return }
        settings.neverSaveCardSites.insert(pending.site)
        pendingCardSave = nil
        markDirty()
    }

    /// "Not Now": asks again next time a card is used on the site.
    func dismissCardSave() {
        pendingCardSave = nil
    }

    /// Any change to the saved cards, so the lists that show them redraw.
    func cardsChanged() {
        cardsRevision += 1
    }

    /// A card is good through the end of its expiry month.
    private func isExpired(_ card: CardStore.Card) -> Bool {
        let parts = Calendar.current.dateComponents([.year, .month], from: .now)
        let year = parts.year ?? 0
        let month = parts.month ?? 1
        return card.expYear < year || (card.expYear == year && card.expMonth < month)
    }
}

extension Tab {
    /// Fills a card into `frame` through the page's card script. Returns how many fields took it
    /// (0 when the page has no card form, or the script failed).
    func fillCard(_ card: CardStore.Card, in frame: WKFrameInfo) async -> Int {
        guard let webView else { return 0 }
        let filled = try? await webView.callAsyncJavaScript(
            "return window.__sailFillCard ? window.__sailFillCard(c) : 0",
            arguments: ["c": ["number": card.number, "holder": card.holder, "expMonth": card.expMonth,
                              "expYear": card.expYear, "cvv": card.cvv]],
            in: frame, contentWorld: .defaultClient)
        return (filled as? Int) ?? 0
    }
}
