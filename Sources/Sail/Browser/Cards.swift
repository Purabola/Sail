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

    /// How long a card typed into a page is remembered for the save offer.
    static let enteredWindow: TimeInterval = 600

    /// Which frame a card report came from (WebKit hands back a new object for the same frame).
    static func frameKey(_ frame: WKFrameInfo) -> String {
        let origin = frame.securityOrigin
        return "\(origin.protocol)://\(origin.host):\(origin.port)|\(frame.isMainFrame ? "main" : "sub")"
            + "|\(frame.request.url?.absoluteString ?? "")"
    }

    /// The same site: a card goes only into frames of the one that asked for it.
    static func sameOrigin(_ a: WKSecurityOrigin, _ b: WKSecurityOrigin) -> Bool {
        a.protocol == b.protocol && a.host == b.host && a.port == b.port
    }

    /// A month and year from what a page's expiry fields held. A combined field ("04/29",
    /// "4 / 2029", "0429") comes in as the month and is split here; a two-digit year is 20xx.
    static func expiry(month monthText: String, year yearText: String) -> (month: Int, year: Int) {
        var month = 0
        var year = 0
        let parts = monthText.split(whereSeparator: { !$0.isNumber }).map(String.init)
        if parts.count >= 2 {
            month = Int(parts[0]) ?? 0
            year = Int(parts[1]) ?? 0
        } else if let only = parts.first {
            if only.count <= 2 { month = Int(only) ?? 0 }
            else if only.count == 4 {  // "0429"
                month = Int(only.prefix(2)) ?? 0
                year = Int(only.suffix(2)) ?? 0
            }
        }
        if year == 0, let typed = Int(CardStore.digits(yearText)) { year = typed }
        if year > 0 && year < 100 { year += 2000 }
        return (month, year)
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
        var filled = await tab.fillCard(card, in: frame)
        // A card form split over frames (Stripe Elements): the same site's other card frames get
        // the card too, never a frame of another site.
        let clicked = Cards.frameKey(frame)
        for other in tab.cardFrames where Cards.frameKey(other) != clicked
            && Cards.sameOrigin(other.securityOrigin, origin) {
            filled += await tab.fillCard(card, in: other)
        }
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

    // MARK: What the page reports

    /// Clicked into a card-number field: a small menu right at the pointer with the saved cards
    /// (brand and last four only) to fill in. Picking one asks for Touch ID first.
    func showCardMenu(frame: WKFrameInfo, tab: Tab) {
        guard settings.saveAndFillCards else { return }
        // Only into a frame of a site passwords are allowed on (the card goes there).
        let origin = frame.securityOrigin
        guard PasswordStore.allowsPasswords(scheme: origin.protocol, host: origin.host) else { return }
        guard let webView = tab.webView, webView.window != nil, visibleTabs.contains(where: { $0 === tab }) else { return }
        let saved = cards.summaries()
        guard !saved.isEmpty else { return }
        let menu = NSMenu()
        for summary in saved {
            let item = NSMenuItem(title: summary.label, action: #selector(CardMenuTarget.pick(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "creditcard", accessibilityDescription: nil)
            item.subtitle = "exp \(summary.expiryText)"
            item.target = CardMenuTarget.shared
            let id = summary.id
            item.representedObject = { [weak self, weak tab] in
                guard let self, let tab else { return }
                Task { @MainActor in _ = await self.fillCard(id: id, into: frame, tab: tab) }
            } as () -> Void
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let show = NSMenuItem(title: "Show Cards…", action: #selector(CardMenuTarget.pick(_:)), keyEquivalent: "")
        show.target = CardMenuTarget.shared
        show.representedObject = { [weak self] in self?.windowToOpen = "passwords" } as () -> Void
        menu.addItem(show)
        // At the pointer, just below the click (the field that was clicked), like the account menu.
        let point = webView.convert(webView.window!.mouseLocationOutsideOfEventStream, from: nil)
        menu.popUp(positioning: nil, at: NSPoint(x: point.x, y: point.y - 8), in: webView)
    }

    /// A payment form reported what it holds. Kept for this tab in memory only, and offered for
    /// saving once the form is submitted (or the page moves on).
    ///
    /// A card form can be split over frames of one site (Stripe Elements puts the number, the
    /// expiry and the CVC in frames of their own), so a report with fields the card already in the
    /// tab is missing fills those gaps; a report with another number replaces the card, and one
    /// with no number can only fill gaps.
    func cardEntered(_ body: [String: Any], tab: Tab, site: String) {
        let now = Date.now
        let digits = CardStore.digits(body["number"] as? String ?? "")
        let expiry = Cards.expiry(month: body["expMonth"] as? String ?? "",
                                  year: body["expYear"] as? String ?? "")
        let holder = (body["holder"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let cvv = CardStore.digits(body["cvv"] as? String ?? "")
        let saved = tab.enteredCard.flatMap { entered in
            entered.site == site && now.timeIntervalSince(entered.at) < Cards.enteredWindow ? entered.card : nil
        }
        guard digits.count >= 12 else {
            guard var card = saved else { return }  // no number yet: nothing to fill in
            if card.expMonth == 0 || card.expYear == 0, (1...12).contains(expiry.month), expiry.year > 0 {
                card.expMonth = expiry.month
                card.expYear = expiry.year
            }
            if card.holder.isEmpty, !holder.isEmpty { card.holder = holder }
            if card.cvv.isEmpty, !cvv.isEmpty { card.cvv = cvv }
            tab.enteredCard = (site: site, card: card, at: now)
            return
        }
        var card = CardStore.makeCard(nickname: "", holder: holder, number: digits,
                                      expMonth: expiry.month, expYear: expiry.year, cvv: cvv)
        // The same card, seen in another frame: keep the details this frame doesn't have.
        if let saved, CardStore.digits(saved.number) == digits {
            if card.expMonth == 0 || card.expYear == 0 {
                card.expMonth = saved.expMonth
                card.expYear = saved.expYear
            }
            if card.holder.isEmpty { card.holder = saved.holder }
            if card.cvv.isEmpty { card.cvv = saved.cvv }
        }
        tab.enteredCard = (site: site, card: card, at: now)
    }

    /// A frame with some of a card form checked in. Frames of the clicked one's site are filled
    /// too (a split card form), so they're kept for this page here.
    func cardFrameReported(frame: WKFrameInfo, tab: Tab) {
        let origin = frame.securityOrigin
        guard PasswordStore.allowsPasswords(scheme: origin.protocol, host: origin.host) else { return }
        let key = Cards.frameKey(frame)
        if let index = tab.cardFrames.firstIndex(where: { $0 === frame || Cards.frameKey($0) == key }) {
            tab.cardFrames[index] = frame  // the newest handle for that frame
        } else {
            tab.cardFrames.append(frame)
            if tab.cardFrames.count > 8 { tab.cardFrames.removeFirst() }  // a page needs a handful
        }
    }

    /// The payment form was submitted: offer to save the card typed into it, once.
    func cardSubmitted(tab: Tab, site: String) {
        guard let entered = tab.enteredCard else { return }
        tab.enteredCard = nil
        guard Date.now.timeIntervalSince(entered.at) < Cards.enteredWindow else { return }
        proposeCardSave(tab: tab, site: entered.site.isEmpty ? site : entered.site, card: entered.card)
    }

    /// The tab went to another page: a card typed into the old one (whose Pay button may have
    /// been in a frame of its own, like Stripe's) gets its save offer now.
    func tabURLChanged(_ tab: Tab) {
        guard let entered = tab.enteredCard else { return }
        tab.enteredCard = nil
        guard Date.now.timeIntervalSince(entered.at) < Cards.enteredWindow else { return }
        proposeCardSave(tab: tab, site: entered.site, card: entered.card)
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

/// Runs the closure stored on a card menu item.
final class CardMenuTarget: NSObject {
    static let shared = CardMenuTarget()
    @objc func pick(_ item: NSMenuItem) { (item.representedObject as? () -> Void)?() }
}
