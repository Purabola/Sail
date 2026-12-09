import Foundation
import WebKit
import CryptoKit

/// Saved payment cards end to end (`SAIL_CARD_TEST`, with `SAIL_TEST_KEYCHAIN`): the encrypted
/// `cards.vault`, the page's card script, the fills (each only after the card authentication) and
/// the save offers. Prints results only, and a card only as its brand and last four.
///
/// Always run against a throwaway keychain and state folder, never the real Keychain.
extension Browser {
    func runCardTest() {
        Task { @MainActor in
            var failures = 0
            func check(_ ok: Bool, _ name: String, _ why: String = "") {
                print("[cardtest] \(ok ? "PASS" : "FAIL") \(name)\(ok || why.isEmpty ? "" : " (\(why))")")
                if !ok { failures += 1 }
            }
            func finish() {
                print("[cardtest] \(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")")
                fflush(stdout)
                exit(failures == 0 ? 0 : 1)
            }
            // Polls up to 3 s at 100 ms: pages and the app answer asynchronously.
            @MainActor func poll(_ seconds: Double = 3, _ condition: () -> Bool) async -> Bool {
                let end = Date.now.addingTimeInterval(seconds)
                while Date.now < end {
                    if condition() { return true }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                return condition()
            }

            // The public test numbers (Stripe's docs), a made-up CVV.
            let visa = "4242424242424242"
            let mastercard = "5555555555554444"
            let amex = "378282246310005"
            let cvv = "917"

            // a. The store's plain rules.
            check(CardStore.luhnValid(visa) && CardStore.luhnValid(mastercard) && CardStore.luhnValid(amex),
                  "store: Luhn accepts the three test numbers")
            check(!CardStore.luhnValid("4242424242424241"), "store: Luhn rejects a wrong check digit")
            check(CardStore.Brand.of(visa) == .visa && CardStore.Brand.of(mastercard) == .mastercard
                  && CardStore.Brand.of(amex) == .amex, "store: brand from the leading digits")
            let made = CardStore.makeCard(nickname: "", holder: "ARJUN TEST", number: visa,
                                          expMonth: 4, expYear: 2034, cvv: cvv)
            check(made.label == "Visa •••• 4242" && made.expiryText == "04/34"
                  && CardStore.makeCard(nickname: "", holder: "", number: visa, expMonth: 4, expYear: 29,
                                        cvv: "").expYear == 2029,
                  "store: label, expiry text and a two-digit year read as 20xx")

            // b. Saving, updating, unchanged, and what a list shows.
            let countBeforeSave = cards.summaries().count
            check(cards.save(made) == .added && cards.summaries().count == countBeforeSave + 1,
                  "store: save adds a card")
            var changed = made
            changed.expMonth = 5
            check(cards.save(changed) == .updated, "store: same number with a new expiry is an update")
            check(cards.save(changed) == .unchanged, "store: the same card again changes nothing")
            let visaSummary = cards.summaries().first { $0.last4 == "4242" }
            check(visaSummary?.brand == .visa && visaSummary?.expiryText == "05/34"
                  && cards.summaries().count == countBeforeSave + 1,
                  "store: the list shows brand and last four only",
                  "count \(cards.summaries().count), expiry \(visaSummary?.expiryText ?? "none")")

            // c. The vault file itself: encrypted, nothing readable in it.
            let vaultURL = store.directory.appendingPathComponent("cards.vault")
            let sealed = (try? Data(contentsOf: vaultURL)) ?? Data()
            func hasBytes(_ text: String) -> Bool { sealed.range(of: Data(text.utf8)) != nil }
            check(!sealed.isEmpty && !hasBytes(visa) && !hasBytes(cvv) && !hasBytes("ARJUN"),
                  "vault: cards.vault is encrypted (no number, CVV or name in it)")

            // d. The same key and cards after a fresh load, and no second Keychain item.
            guard let visaID = visaSummary?.id else {
                check(false, "vault: a fresh store reads the cards back", "no saved card to read")
                finish()
                return
            }
            let freshStore = CardStore(passwords: passwords)
            let readBack = freshStore.card(id: visaID)
            check(freshStore.summaries().count == cards.summaries().count && readBack?.number == visa
                  && readBack?.cvv == cvv, "vault: a fresh store reads the same cards back")
            let vaultKey = passwords.vaultKey()
            let opened = vaultKey.flatMap { key in
                (try? AES.GCM.SealedBox(combined: sealed)).flatMap { try? AES.GCM.open($0, using: key) }
            }
            check(opened != nil, "vault: cards.vault opens with the password vault's key")
            if let keychainPath = ProcessInfo.processInfo.environment["SAIL_TEST_KEYCHAIN"] {
                check(keyItems(in: keychainPath) == 1, "vault: one vault key in the test Keychain, none for cards",
                      "\(keyItems(in: keychainPath)) key items")
            } else {
                check(false, "vault: one vault key in the test Keychain, none for cards", "no SAIL_TEST_KEYCHAIN")
            }

            // The page side, in one throwaway tab (nothing loads from the network).
            // Launched with `open -g`, Sail keeps no window and a page with no size (or behind
            // another app) counts as hidden, and WebKit then skips the page script's scans. Ask
            // for the window the way a link from another app does (shown, never activated), give
            // the page a size, keep the window behind everything, and stop WebKit hiding a page
            // that another app covers.
            BrowserWindow.show(activate: false)
            let tab = open(URL(string: "about:blank")!)
            try? await Task.sleep(for: .milliseconds(400))
            tab.wake()
            guard let webView = tab.webView else {
                check(false, "page: the test tab has a page")
                finish()
                return
            }
            if webView.bounds.width < 100 || webView.bounds.height < 100 {
                webView.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
            }
            if webView.responds(to: NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")) {
                WebKitInternals.set(webView, "_setWindowOcclusionDetectionEnabled:", false)
            }
            let spy = CardTestFrameSpy()
            let handler = CardTestFrameSpy.handlerName
            webView.configuration.userContentController.add(spy, contentWorld: .defaultClient, name: handler)
            defer {
                webView.configuration.userContentController
                    .removeScriptMessageHandler(forName: handler, contentWorld: .defaultClient)
            }

            // The authentication answer the page part flips (the only way to say no to Touch ID).
            var authAnswer = true
            cardAuthOverride = { authAnswer }

            @MainActor func run(_ body: String, world: WKContentWorld? = nil) async -> Any? {
                let result = try? await webView.callAsyncJavaScript(body, arguments: [:],
                                                                    contentWorld: world ?? .page)
                return result.flatMap { $0 }
            }
            @MainActor func number(_ body: String, world: WKContentWorld? = nil) async -> Int {
                let result = await run("return (\(body)) ? 1 : 0", world: world)
                if let value = result as? NSNumber { return value.intValue }
                if let value = result as? Int { return value }
                return -1
            }
            /// The values of fields in the page, in the order asked for ("" when empty).
            @MainActor func values(_ ids: [String]) async -> [String] {
                let list = ids.map {
                    "document.querySelector('#\($0)') ? document.querySelector('#\($0)').value : 'missing'"
                }.joined(separator: ", ")
                let result = await run("return [\(list)].join(String.fromCharCode(1))") as? String
                return (result ?? "").components(separatedBy: "\u{1}")
            }
            /// Counts the test's own pages, so each load waits for its own document.
            var pageTag = 0
            /// The page's main frame, which only a script's message can hand back.
            @MainActor func mainFrame() async -> WKFrameInfo? {
                spy.frame = nil
                _ = await run("window.webkit.messageHandlers.\(handler).postMessage('frame'); return 1",
                              world: .defaultClient)
                _ = await poll { spy.frame != nil }
                return spy.frame
            }
            /// Loads a page and hands back its main frame once Sail's card script has been over it.
            /// The title is the page's own tag, so the page before it can't answer for it.
            @MainActor func load(_ html: String, at base: String, field: String) async -> WKFrameInfo? {
                tab.enteredCard = nil
                dismissCardSave()
                pageTag += 1
                let tag = "sailpage\(pageTag)"
                webView.loadHTMLString("<title>\(tag)</title>" + html, baseURL: URL(string: base))
                // The script scans at document end and wires the fields it finds.
                let armed = "document.title === '\(tag)' && document.querySelector('#\(field)') ? document.querySelector('#\(field)').dataset.sailCardField === '1' : false"
                var ready = false
                let end = Date.now.addingTimeInterval(5)
                while Date.now < end {
                    if await number(armed, world: .defaultClient) == 1 { ready = true; break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard ready else { return nil }
                return await mainFrame()
            }

            let months = (1...12).map { String(format: "<option value=\"%02d\">%02d</option>", $0, $0) }.joined()
            let years = ["2029", "2034", "2035", "2036"].map { "<option value=\"\($0)\">\($0)</option>" }.joined()
            @MainActor func checkout(holder: String) -> String {
                """
                <form id="pay" onsubmit="event.preventDefault()">
                  <input id="name" autocomplete="cc-name" value="\(holder)">
                  <input id="num" autocomplete="cc-number">
                  <select id="month" autocomplete="cc-exp-month"><option value="">Month</option>\(months)</select>
                  <select id="year" autocomplete="cc-exp-year"><option value="">Year</option>\(years)</select>
                  <input id="cvc" autocomplete="cc-csc">
                  <button id="paybutton">Pay</button>
                </form>
                """
            }
            @MainActor func typeCard(_ number: String, holder: String, month: String, year: String, cvv code: String) async {
                _ = await run("""
                    const set = (id, value) => {
                      const el = document.getElementById(id);
                      const proto = el.tagName === 'SELECT' ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
                      Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, value);
                      el.dispatchEvent(new Event('change', { bubbles: true }));
                    };
                    set('num', '\(number)'); set('name', '\(holder)');
                    set('month', '\(month)'); set('year', '\(year)'); set('cvc', '\(code)');
                    return 1
                    """)
            }
            @MainActor func pay() async {
                _ = await run("document.getElementById('paybutton').click(); return 1")
            }

            // The window lays out once it's on screen, and the page has no size before that.
            let laidOut = Date.now.addingTimeInterval(5)
            while Date.now < laidOut {
                if await number("window.innerWidth > 0 && !document.hidden") == 1 { break }
                try? await Task.sleep(for: .milliseconds(100))
            }

            // e + f. The page notices the card form, and a fill after the card authentication.
            let armedFrame = await load(checkout(holder: "TYPED NAME"), at: "https://shop.example/checkout", field: "num")
            check(armedFrame != nil && tab.cardFrames.count >= 1,
                  "page: the card form is recognised, in the frame that sent it", "\(tab.cardFrames.count) frames")
            check(await number("document.querySelector('#num').dataset.sailCardNumber === '1'") == 1,
                  "page: a click on the number field would ask for the card menu")
            if let frame = armedFrame {
                let filled = await fillCard(id: visaID, into: frame, tab: tab)
                let got = await values(["num", "name", "month", "year", "cvc"])
                check(filled && got == [visa, "TYPED NAME", "05", "2034", cvv],
                      "fill: the number, expiry and CVV go in, and what you typed stays", "\(got.count) fields")
            } else {
                check(false, "fill: the number, expiry and CVV go in, and what you typed stays", "no frame")
            }

            // g. Turned down at the card authentication: nothing goes in.
            authAnswer = false
            let deniedFrame = await load(checkout(holder: ""), at: "https://shop.example/checkout", field: "num")
            if let frame = deniedFrame {
                let filled = await fillCard(id: visaID, into: frame, tab: tab)
                let got = await values(["num", "name", "month", "year", "cvc"])
                check(!filled && got == ["", "", "", "", ""], "fill: no Touch ID decision, no card in the page",
                      "filled \(filled), \(got.map { $0.isEmpty ? "empty" : "set" }.joined(separator: " "))")
            } else {
                check(false, "fill: no Touch ID decision, no card in the page", "no frame")
            }
            authAnswer = true

            // h. One "MM / YY" field gets the whole expiry.
            let combinedHTML = """
                <form id="pay" onsubmit="event.preventDefault()">
                  <input id="exp" autocomplete="cc-exp" placeholder="MM / YY">
                </form>
                """
            if let frame = await load(combinedHTML, at: "https://shop.example/pay", field: "exp") {
                let card = CardStore.makeCard(nickname: "", holder: "", number: visa,
                                              expMonth: 4, expYear: 2029, cvv: "")
                _ = await tab.fillCard(card, in: frame)
                let got = await values(["exp"])
                check(got.first == "04 / 29", "fill: a combined MM / YY field gets \"04 / 29\"",
                      "got \(got.first ?? "nothing")")
            } else {
                check(false, "fill: a combined MM / YY field gets \"04 / 29\"", "no frame")
            }

            // A card form split over frames of one site (Stripe Elements): the origin's other
            // frame gets the expiry and CVC, never a frame of another site.
            let splitHTML = """
                <form id="pay" onsubmit="event.preventDefault()">
                  <input id="num" autocomplete="cc-number">
                  <iframe id="inner" srcdoc='<input id="exp" autocomplete="cc-exp" placeholder="MM / YY"><input id="cvc" autocomplete="cc-csc">'></iframe>
                  <button id="paybutton">Pay</button>
                </form>
                """
            let splitFrame = await load(splitHTML, at: "https://shop.example/split", field: "num")
            _ = await poll { tab.cardFrames.count >= 2 }
            if let frame = splitFrame {
                let filled = await fillCard(id: visaID, into: frame, tab: tab)
                let outside = await values(["num"])
                let inside = (await run("""
                    const doc = document.getElementById('inner').contentDocument;
                    const exp = doc && doc.getElementById('exp'), cvc = doc && doc.getElementById('cvc');
                    return [exp ? exp.value : 'missing', cvc ? cvc.value : 'missing'].join(String.fromCharCode(1))
                    """) as? String)?.components(separatedBy: "\u{1}") ?? []
                check(filled && outside.first == visa && inside == ["05 / 34", cvv],
                      "fill: a split card form fills its other frame of the same site too",
                      "filled \(filled), \(inside)")
            } else {
                check(false, "fill: a split card form fills its other frame of the same site too", "no frame")
            }

            // i. Paying with a new card: the bar asks to save it.
            let newCardFrame = await load(checkout(holder: ""), at: "https://shop.example/checkout", field: "num")
            check(newCardFrame != nil, "save: a checkout page to type a new card into")
            await typeCard(mastercard, holder: "TEST HOLDER", month: "07", year: "2035", cvv: "456")
            await pay()
            let asked = await poll { pendingCardSave != nil }
            check(asked && pendingCardSave?.card.last4 == "4444" && pendingCardSave?.isUpdate == false,
                  "save: paying with a new card asks to save it", asked ? "update \(pendingCardSave?.isUpdate == true)" : "no prompt")
            let countBeforeSaveMC = cards.summaries().count
            saveCardPending(nickname: "Test")
            let savedMC = cards.summaries().first { $0.last4 == "4444" }
            check(savedMC?.nickname == "Test" && cards.summaries().count == countBeforeSaveMC + 1
                  && pendingCardSave == nil, "save: saving it adds the card with its nickname")

            // j. The same card again asks nothing; a new expiry asks to update.
            await typeCard(mastercard, holder: "TEST HOLDER", month: "07", year: "2035", cvv: "456")
            await pay()
            try? await Task.sleep(for: .milliseconds(800))
            check(pendingCardSave == nil, "save: the card as saved is not asked about again")
            await typeCard(mastercard, holder: "TEST HOLDER", month: "09", year: "2035", cvv: "456")
            await pay()
            let updateAsked = await poll { pendingCardSave != nil }
            check(updateAsked && pendingCardSave?.isUpdate == true,
                  "save: the same number with a new expiry asks to update")

            // k. Never for this site.
            neverSaveCardsForPendingSite()
            check(settings.neverSaveCardSites.contains("shop.example") && pendingCardSave == nil,
                  "save: never for this site adds it and drops the question")
            await typeCard(mastercard, holder: "TEST HOLDER", month: "10", year: "2036", cvv: "456")
            await pay()
            try? await Task.sleep(for: .milliseconds(800))
            check(pendingCardSave == nil, "save: a site on the never list is not asked")
            settings.neverSaveCardSites.remove("shop.example")

            // l. Cards turned off in Settings.
            settings.saveAndFillCards = false
            await typeCard(mastercard, holder: "TEST HOLDER", month: "11", year: "2036", cvv: "456")
            await pay()
            try? await Task.sleep(for: .milliseconds(800))
            check(pendingCardSave == nil, "save: with cards turned off, nothing is asked")
            settings.saveAndFillCards = true

            // m. A plain-http page (not localhost) is never offered a saved card.
            let httpFrame = await load(checkout(holder: ""), at: "http://shop.example/checkout", field: "num")
            check(httpFrame != nil, "page: a plain-http checkout page loads")
            await typeCard(mastercard, holder: "TEST HOLDER", month: "12", year: "2036", cvv: "456")
            await pay()
            try? await Task.sleep(for: .milliseconds(800))
            check(pendingCardSave == nil && tab.cardFrames.isEmpty,
                  "page: a plain-http site (not localhost) gets no card form at all")

            // n. Deleting.
            let countBeforeDelete = cards.summaries().count
            var removed = true
            for summary in cards.summaries() { removed = cards.delete(id: summary.id) && removed }
            check(removed && countBeforeDelete > 1 && cards.summaries().isEmpty
                  && CardStore(passwords: passwords).summaries().isEmpty,
                  "store: delete removes the cards, here and after a fresh load")

            cardAuthOverride = nil
            close(tab)
            finish()
        }
    }

    /// How many generic passwords in this keychain use the password vault's service (read only:
    /// `security` lists a keychain's attributes, and never asks for a password that way).
    private func keyItems(in keychainPath: String) -> Int {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["dump-keychain", keychainPath]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        guard (try? task.run()) != nil else { return -1 }
        let dump = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let text = String(data: dump, encoding: .utf8) ?? ""
        return text.components(separatedBy: "\"svce\"<blob>=\"Sail password vault\"").count - 1
    }
}

/// Hands the page's main frame back to the card test: a page can't give one, a script's message can.
@MainActor private final class CardTestFrameSpy: NSObject, WKScriptMessageHandler {
    static let handlerName = "sailCardTest"
    var frame: WKFrameInfo?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        frame = message.frameInfo
    }
}
