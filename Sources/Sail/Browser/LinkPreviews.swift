import AppKit
import Observation
import WebKit

// The shift-hover preview (PLAN.md 60), after Arc's "5-second previews": hold Shift over a link
// and a small card near the mouse says what's behind it. The page is fetched off-screen with a
// plain request carrying the Space profile's cookies (no web view, no page process), its own
// structured data (JSON-LD Product/Offer/Article, OpenGraph, meta description) is shown at once,
// and only then the local model (LocalModel, the one tab naming uses; nothing leaves the Mac)
// streams 3–5 bullets in. One fetch and one summary per address per session; the card goes away,
// and its work is cancelled, when the mouse leaves the link or Shift is let go.

/// What a page says about itself, read from its HTML.
struct LinkFacts: Equatable {
    enum Kind: String { case page, product, article, file }
    var kind = Kind.page
    var title = ""
    var site = ""
    var description = ""
    // Products
    var productName = ""
    var brand = ""
    var price = ""
    var listPrice = ""
    var discount = ""
    var availability = ""
    var inStock: Bool?
    var rating = ""
    // Articles
    var byline = ""
    /// The page's readable text, for the model (never shown).
    var text = ""

    /// What the card shows above the bullets, as lines for the model's prompt (the description
    /// isn't: it gives way to the bullets, so it goes in with the page's text).
    var promptLines: String {
        var lines: [String] = []
        if !productName.isEmpty { lines.append("Product: \(productName)") }
        if !brand.isEmpty { lines.append("Brand: \(brand)") }
        if !price.isEmpty { lines.append("Price: \(price)") }
        if !listPrice.isEmpty { lines.append("List price: \(listPrice)") }
        if !discount.isEmpty { lines.append("Discount: \(discount)") }
        if !availability.isEmpty { lines.append("Availability: \(availability)") }
        return lines.joined(separator: "\n")
    }

    /// A page its scripts draw: no price, no description and next to no text in the HTML.
    var isNearlyEmpty: Bool { price.isEmpty && text.count < 200 && (description.isEmpty || kind == .product) }

    /// Enough said without the model: a product with its price, or a page with a description and
    /// too little text to summarize.
    var hasStructuredFacts: Bool { !price.isEmpty || !description.isEmpty || !productName.isEmpty }
}

enum LinkFactsParser {
    /// Reads the facts from a page's HTML. Pure (the self-test runs it on fixed pages).
    static func parse(html: String, url: URL) -> LinkFacts {
        var facts = LinkFacts()
        facts.site = url.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
        let meta = metaTags(html)
        func m(_ keys: String...) -> String { keys.lazy.compactMap { meta[$0] }.first { !$0.isEmpty } ?? "" }
        facts.title = m("og:title", "twitter:title")
        if facts.title.isEmpty, let title = firstMatch(#"<title[^>]*>([\s\S]*?)</title>"#, in: html) {
            facts.title = clean(title)
        }
        if let siteName = meta["og:site_name"], !siteName.isEmpty { facts.site = siteName }
        facts.description = m("og:description", "description", "twitter:description")

        // JSON-LD first: it's exact.
        let nodes = jsonLDNodes(html)
        if let product = nodes.first(where: { isType($0, ["Product", "ProductGroup", "IndividualProduct", "Vehicle"]) }) {
            readProduct(product, into: &facts)
        } else if let article = nodes.first(where: { isType($0, ["Article", "NewsArticle", "BlogPosting", "Report", "ScholarlyArticle", "TechArticle"]) }) {
            facts.kind = .article
            if facts.title.isEmpty { facts.title = clean(string(article["headline"]) ?? string(article["name"]) ?? "") }
            let author = (array(article["author"]).compactMap { string($0["name"]) ?? string($0) }).prefix(2).joined(separator: ", ")
            let date = (string(article["datePublished"]) ?? "").prefix(10)
            facts.byline = [author, readableDate(String(date))].filter { !$0.isEmpty }.joined(separator: " · ")
            if facts.description.isEmpty { facts.description = clean(string(article["description"]) ?? "") }
        }
        // Then OpenGraph's product tags, and microdata.
        if facts.price.isEmpty {
            let amount = m("product:price:amount", "og:price:amount", "product:sale_price:amount")
            let currency = m("product:price:currency", "og:price:currency", "product:sale_price:currency")
            if !amount.isEmpty {
                facts.kind = .product
                facts.price = money(amount, currency)
                let original = m("product:original_price:amount")
                if !original.isEmpty { facts.listPrice = money(original, m("product:original_price:currency", "product:price:currency")) }
                if facts.availability.isEmpty { setAvailability(m("product:availability", "og:availability"), into: &facts) }
            } else if let price = attribute(itemprop: "price", in: html) {
                facts.kind = .product
                facts.price = money(price, attribute(itemprop: "priceCurrency", in: html) ?? "")
                if facts.availability.isEmpty { setAvailability(attribute(itemprop: "availability", in: html) ?? "", into: &facts) }
            }
        }
        if facts.kind != .product, m("og:type").lowercased().contains("product") { facts.kind = .product }
        if facts.site.lowercased().contains("amazon.") || url.host()?.contains("amazon.") == true { readAmazon(html, into: &facts) }
        if facts.kind == .product, facts.productName.isEmpty { facts.productName = facts.title }
        let fullText = readableText(html, limit: 60_000)
        facts.text = String(fullText.prefix(4000))
        // A product page with no price in its data: a price its text labels ("From $249"), monthly
        // and lease prices aside, but only if there's one. Apple's Buy iPhone page lists seven
        // models' "from" prices: no single one is the price, so the bullets say it instead.
        if facts.kind == .product, facts.price.isEmpty {
            let labelled = Set(matches(#"\b(?:From|Price|Now|Sale price|Our price|Starting at)\s*:?\s*([$€£]\s?\d[\d,]*+(?:\.\d{2})?+)(?!\s*/\s*mo|\s*per\s*mo|\s*a\s*month|\s*monthly)"#,
                                       in: fullText, group: 1, limit: 40).map { $0.replacingOccurrences(of: " ", with: "") })
            if labelled.count == 1, let only = labelled.first { facts.price = "From " + only }
        }
        computeDiscount(&facts)
        if facts.title.isEmpty { facts.title = facts.site }
        return facts
    }

    // MARK: Products

    private static func readProduct(_ product: [String: Any], into facts: inout LinkFacts) {
        facts.kind = .product
        facts.productName = clean(string(product["name"]) ?? "")
        facts.brand = clean(array(product["brand"]).compactMap { string($0["name"]) }.first ?? string(product["brand"]) ?? "")
        if facts.description.isEmpty { facts.description = clean(string(product["description"]) ?? "") }
        var offers = array(product["offers"])
        if offers.isEmpty { offers = array(product["hasVariant"]).flatMap { array($0["offers"]) } }
        let offer = offers.first { string($0["price"]) != nil || string($0["lowPrice"]) != nil } ?? offers.first
        if let offer {
            let currency = string(offer["priceCurrency"]) ?? ""
            if let price = string(offer["price"]) {
                facts.price = money(price, currency)
            } else if let low = string(offer["lowPrice"]) {
                let high = string(offer["highPrice"]).map { "–" + money($0, currency) } ?? ""
                facts.price = money(low, currency) + (high == "–" + money(low, currency) ? "" : high)
            }
            for spec in array(offer["priceSpecification"]) {
                let type = (string(spec["priceType"]) ?? "").lowercased()
                guard let value = string(spec["price"]) else { continue }
                let specCurrency = string(spec["priceCurrency"]) ?? currency
                if type.contains("listprice") || type.contains("strikethrough") || type.contains("msrp") {
                    facts.listPrice = money(value, specCurrency)
                } else if facts.price.isEmpty {
                    facts.price = money(value, specCurrency)
                }
            }
            setAvailability(string(offer["availability"]) ?? "", into: &facts)
        }
        if let rating = array(product["aggregateRating"]).first, let value = string(rating["ratingValue"]) {
            let count = string(rating["reviewCount"]) ?? string(rating["ratingCount"])
            let rounded = Double(value).map { String(format: "%.1f", $0) } ?? value
            facts.rating = "\(rounded)★" + (count.map { " (\(Int(Double($0) ?? 0).formatted()) reviews)" } ?? "")
        }
    }

    /// Amazon publishes no JSON-LD on product pages; its title and price spans are stable.
    private static func readAmazon(_ html: String, into facts: inout LinkFacts) {
        if let title = firstMatch(#"id="productTitle"[^>]*>([\s\S]*?)</span>"#, in: html) {
            facts.kind = .product
            facts.productName = clean(title)
        }
        if facts.price.isEmpty, let region = firstMatch(#"id="corePrice[^"]*"([\s\S]{0,6000})"#, in: html) ?? Optional(html),
           let price = firstMatch(#"class="a-price[^"]*"[^>]*>\s*<span class="a-offscreen">([^<]+)<"#, in: region) {
            facts.kind = .product
            facts.price = clean(price)
            if let list = firstMatch(#"class="a-price a-text-price[^"]*"[^>]*>\s*<span class="a-offscreen">([^<]+)<"#, in: region) {
                facts.listPrice = clean(list)
            }
        }
        if facts.availability.isEmpty, let stock = firstMatch(#"id="availability"[\s\S]{0,400}?<span[^>]*>([\s\S]*?)</span>"#, in: html) {
            let text = clean(stock)
            if !text.isEmpty, text.count < 60 { facts.availability = text; facts.inStock = text.lowercased().contains("in stock") }
        }
    }

    private static func setAvailability(_ raw: String, into facts: inout LinkFacts) {
        let key = raw.split(separator: "/").last.map(String.init)?.lowercased() ?? ""
        let known: [String: (String, Bool)] = [
            "instock": ("In stock", true), "in stock": ("In stock", true), "onlineonly": ("In stock online", true),
            "instoreonly": ("In stores only", true), "limitedavailability": ("Limited stock", true),
            "preorder": ("Pre-order", false), "presale": ("Pre-sale", false), "backorder": ("Back-ordered", false),
            "outofstock": ("Out of stock", false), "out of stock": ("Out of stock", false), "soldout": ("Sold out", false),
            "discontinued": ("Discontinued", false), "oos": ("Out of stock", false),
        ]
        guard let (text, inStock) = known[key] else { return }
        facts.availability = text
        facts.inStock = inStock
    }

    /// "Save 20%" when the list price is above the price.
    private static func computeDiscount(_ facts: inout LinkFacts) {
        guard let price = number(facts.price), let list = number(facts.listPrice), list > price, price > 0 else {
            if !facts.listPrice.isEmpty, number(facts.listPrice) == number(facts.price) { facts.listPrice = "" }
            return
        }
        let percent = Int(((list - price) / list * 100).rounded())
        if percent >= 1 { facts.discount = "\(percent)% off" }
    }

    /// The first number in a price ("$1,299.00" → 1299).
    static func number(_ text: String) -> Double? {
        guard let match = firstMatch(#"(\d[\d,]*(?:\.\d+)?)"#, in: text) else { return nil }
        return Double(match.replacingOccurrences(of: ",", with: ""))
    }

    /// "79.99" + "USD" → "$79.99".
    static func money(_ amount: String, _ currency: String) -> String {
        let trimmed = amount.trimmingCharacters(in: .whitespaces)
        guard let value = Double(trimmed.replacingOccurrences(of: ",", with: "")) else { return clean(trimmed) }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = Locale(identifier: "en_US")
        if currency.count == 3 { formatter.currencyCode = currency.uppercased() } else if !currency.isEmpty { formatter.currencySymbol = currency }
        if value == value.rounded(), value >= 100 { formatter.maximumFractionDigits = 0 }
        return formatter.string(from: NSNumber(value: value)) ?? trimmed
    }

    private static func readableDate(_ iso: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: iso) else { return "" }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    // MARK: HTML

    /// Every <meta>'s property/name/itemprop → content (first one wins), lowercased keys.
    static func metaTags(_ html: String) -> [String: String] {
        var result: [String: String] = [:]
        for tag in matches(#"<meta\b[^>]*>"#, in: html) {
            let attributes = self.attributes(tag)
            guard let key = (attributes["property"] ?? attributes["name"] ?? attributes["itemprop"])?.lowercased(),
                  let content = attributes["content"], result[key] == nil else { continue }
            result[key] = clean(content)
        }
        return result
    }

    private static func attributes(_ tag: String) -> [String: String] {
        var result: [String: String] = [:]
        let regex = try! NSRegularExpression(pattern: #"([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#)
        let ns = tag as NSString
        for match in regex.matches(in: tag, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: match.range(at: 1)).lowercased()
            let value = (2...4).compactMap { match.range(at: $0).location == NSNotFound ? nil : ns.substring(with: match.range(at: $0)) }.first ?? ""
            if result[name] == nil { result[name] = value }
        }
        return result
    }

    /// `content` (or the text) of the first element with this itemprop.
    private static func attribute(itemprop: String, in html: String) -> String? {
        guard let tag = firstMatch(#"(<[a-z]+\b[^>]*itemprop\s*=\s*["']"# + itemprop + #"["'][^>]*>)"#, in: html) else { return nil }
        if let content = attributes(tag)["content"], !content.isEmpty { return content }
        return nil
    }

    /// Every object in the page's JSON-LD blocks (inside @graph and arrays too).
    static func jsonLDNodes(_ html: String) -> [[String: Any]] {
        var nodes: [[String: Any]] = []
        func walk(_ value: Any) {
            if let dict = value as? [String: Any] {
                nodes.append(dict)
                if let graph = dict["@graph"] { walk(graph) }
                if let main = dict["mainEntity"] { walk(main) }
            } else if let list = value as? [Any] {
                list.forEach(walk)
            }
        }
        for block in matches(#"<script[^>]*type\s*=\s*["']?application/ld\+json["']?[^>]*>([\s\S]*?)</script>"#, in: html, group: 1) {
            let text = block.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "<!--", with: "").replacingOccurrences(of: "-->", with: "")
            if let json = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) { walk(json) }
        }
        return nodes
    }

    private static func isType(_ node: [String: Any], _ types: [String]) -> Bool {
        let declared = (node["@type"] as? String).map { [$0] } ?? (node["@type"] as? [String]) ?? []
        return declared.contains { type in types.contains { type.hasSuffix($0) } }
    }

    private static func string(_ value: Any?) -> String? {
        switch value {
        case let text as String: text.isEmpty ? nil : text
        case let number as NSNumber: number.stringValue
        case let dict as [String: Any]: (dict["@value"] as? String) ?? (dict["name"] as? String)
        default: nil
        }
    }

    private static func array(_ value: Any?) -> [[String: Any]] {
        if let dict = value as? [String: Any] { return [dict] }
        return (value as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    /// The page's readable text: its <article> or <main> if it has one with real text, else the
    /// body, without scripts, styles, navigation or markup.
    static func readableText(_ html: String, limit: Int = 4000) -> String {
        var body = html
        for tag in ["script", "style", "noscript", "svg", "template", "head", "nav", "footer", "header"] {
            body = body.replacingOccurrences(of: "<\(tag)\\b[\\s\\S]*?</\(tag)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }
        func text(_ html: String) -> String {
            clean(html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression))
        }
        for region in ["article", "main"] {
            if let inner = firstMatch("<\(region)\\b[^>]*>([\\s\\S]*?)</\(region)>", in: body) {
                let found = text(inner)
                if found.count > 400 { return String(found.prefix(limit)) }
            }
        }
        return String(text(body).prefix(limit))
    }

    /// Entities decoded, whitespace collapsed.
    static func clean(_ text: String) -> String {
        var result = text
        let named = ["&amp;": "&", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " ",
                     "&ndash;": "–", "&mdash;": "—", "&rsquo;": "’", "&lsquo;": "‘", "&ldquo;": "“", "&rdquo;": "”",
                     "&hellip;": "…", "&reg;": "®", "&trade;": "™", "&copy;": "©", "&bull;": "•", "&middot;": "·",
                     "&times;": "×", "&deg;": "°", "&frac12;": "½", "&eacute;": "é"]
        if result.contains("&") {
            for (entity, character) in named { result = result.replacingOccurrences(of: entity, with: character) }
            for match in matches(#"&#(x?[0-9a-fA-F]+);"#, in: result, group: 1) {
                let value = match.hasPrefix("x") ? UInt32(match.dropFirst(), radix: 16) : UInt32(match)
                if let value, let scalar = Unicode.Scalar(value) {
                    result = result.replacingOccurrences(of: "&#\(match);", with: String(Character(scalar)))
                }
            }
        }
        return result.replacingOccurrences(of: "<[^>]{0,200}>", with: "", options: .regularExpression)  // <wbr/> in eBay's titles
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func firstMatch(_ pattern: String, in text: String) -> String? {
        matches(pattern, in: text, group: 1, limit: 1).first
    }

    static func matches(_ pattern: String, in text: String, group: Int = 0, limit: Int = .max) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        var found: [String] = []
        regex.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { match, _, stop in
            guard let match, match.numberOfRanges > group, match.range(at: group).location != NSNotFound else { return }
            found.append(ns.substring(with: match.range(at: group)))
            if found.count >= limit { stop.pointee = true }
        }
        return found
    }

    /// Bullets from the model's reply so far: "- x", "• x", "1. x" lines. The last line is still
    /// being written unless `finished`.
    /// A page's summary reply: its first line is the summary (with or without "Summary:"), the
    /// rest are key points (with or without "- " or "Key point:"; the 2B mixes them). The line
    /// still being written is `partial`, or the summary itself while that's unfinished.
    static func pageSummary(from reply: String, finished: Bool) -> (summary: String, points: [String], partial: String) {
        var lines = reply.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let last = finished ? nil : lines.popLast()
        func tidy(_ line: String) -> String {
            line.replacingOccurrences(of: #"^(?:[-•*·]|\d+[.)])\s*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^(?:\*\*)?(?:an?\s+)?(?:summary|main point|key points?|point)\s*(?:\*\*)?\s*:\s*(?:\*\*)?"#, with: "",
                                      options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: "**", with: "")
                .trimmingCharacters(in: .whitespaces)
        }
        var done = lines.map(tidy).filter { $0.count > 2 && !$0.hasPrefix("(") }
        guard !done.isEmpty else { return (last.map(tidy) ?? "", [], "") }  // the summary, still coming
        let summary = done.removeFirst()
        let points = Array(done.prefix(4))
        return (summary, points, points.count >= 4 ? "" : (last.map(tidy) ?? ""))
    }

    /// With `shown` (the card's facts), lines that only restate the product's name, price,
    /// discount or stock are dropped: the 2B model repeats them whatever the prompt says.
    static func bullets(from reply: String, finished: Bool, shown: LinkFacts? = nil) -> (done: [String], partial: String) {
        var lines = reply.components(separatedBy: "\n")
        let last = finished ? "" : (lines.popLast() ?? "")
        func tidy(_ line: String) -> String {
            line.replacingOccurrences(of: #"^\s*(?:[-•*·]|\d+[.)])\s*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "**", with: "")
                .trimmingCharacters(in: .whitespaces)
        }
        func repeatsCard(_ line: String) -> Bool {
            guard let shown, shown.kind == .product, !shown.price.isEmpty else { return false }
            let lower = line.lowercased()
            return lower.range(of: #"^(product( name)?|name|title|brand|price|sale price|list price|original price|discount|savings|availability|stock)\s*:"#,
                               options: .regularExpression) != nil
                || lower == shown.productName.lowercased()
                || (!shown.availability.isEmpty && lower.hasPrefix(shown.availability.lowercased())
                    && line.split(separator: " ").count <= shown.availability.split(separator: " ").count + 1)  // "In stores only availability"
                || (lower.contains(shown.price.lowercased()) && line.split(separator: " ").count <= 6)  // "Price is $245"
        }
        let done = lines.map(tidy).filter { $0.count > 2 && !repeatsCard($0) }
        let partial = tidy(last)
        return (Array(done.prefix(5)), done.count >= 5 || repeatsCard(partial) ? "" : partial)
    }
}

// MARK: The card's state

@MainActor @Observable
final class HoverPreview: Identifiable {
    enum Phase: Equatable { case fetching, summarizing, done, failed(String) }
    let id = UUID()
    let url: URL
    /// Where the mouse was, in the window (top-left origin).
    let anchor: CGPoint
    var facts: LinkFacts?
    var bullets: [String] = []
    /// What the page is and its main point, one sentence (pages that aren't products).
    var summary = ""
    var partial = ""
    var phase = Phase.fetching
    /// The bullets came from the model (vs. only the page's own data).
    var summarized = false

    init(url: URL, anchor: CGPoint) {
        self.url = url
        self.anchor = anchor
    }
}

/// Fetches and caches previews, and tracks Shift.
@MainActor
final class LinkPreviewer {
    struct Cached {
        var facts: LinkFacts?
        var bullets: [String]
        var failure: String?
        var summary = ""
    }
    private(set) var cache: [String: Cached] = [:]
    private var order: [String] = []
    /// Pages fetched this session (the self-test checks the cache with it), and loaded in a
    /// hidden web view after a plain fetch was refused.
    private(set) var fetches = 0
    private(set) var renders = 0
    var shiftHeld = false
    /// A key was typed while Shift was down: that was typing, not a shift-hover.
    var typedSinceShift = false
    var pending: Task<Void, Never>?
    var work: Task<Void, Never>?
    var monitors: [Any] = []
    /// How long a page fetch may take.
    var fetchTimeout: TimeInterval = 4
    /// Shift (or a new link under it) must rest this long before a card opens.
    var dwell: TimeInterval = 0.3
    /// Self-test: treat the mouse as over the page (and the window as in front).
    var testMouseInPage = false

    func cached(_ url: URL) -> Cached? { cache[Self.key(url)] }

    func store(_ url: URL, _ value: Cached) {
        let key = Self.key(url)
        if cache[key] == nil { order.append(key) }
        cache[key] = value
        if order.count > 150 { cache[order.removeFirst()] = nil }
    }

    func resetForTest() {
        cache = [:]
        order = []
        fetches = 0
        renders = 0
    }

    /// Answers that mean "not to a script": bot checks (eBay answers 403, or 418 on some pages).
    static let refusals: Set<Int> = [401, 403, 405, 406, 418, 429, 503]

    static func key(_ url: URL) -> String {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        return components?.string ?? url.absoluteString
    }

    /// Links a background GET could act on (sign out, unsubscribe, delete) aren't fetched.
    static func looksLikeAnAction(_ url: URL) -> Bool {
        let text = (url.path() + "?" + (url.query() ?? "")).lowercased()
        return text.range(of: #"(log|sign)[-_]?(out|off)|unsubscribe|/delete|/remove|action=(delete|remove|logout)|/cancel"#,
                          options: .regularExpression) != nil
    }

    /// The page, fetched like a top-level visit with the profile's cookies; HTML only, at most 2 MB.
    func fetch(_ url: URL, store dataStore: WKWebsiteDataStore) async -> Result<(html: String, finalURL: URL), PreviewFailure> {
        fetches += 1
        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: fetchTimeout)
        request.setValue("text/html,application/xhtml+xml;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) \(Space.safariUserAgentSuffix)",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let cookie = await Self.cookieHeader(for: url, in: dataStore) { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = fetchTimeout
        configuration.timeoutIntervalForResource = fetchTimeout + 1
        // Read-only: the profile's cookies go with the request, but nothing the answer sets is kept.
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        // The body is read in chunks by a data delegate, stopping at 2 MB. (Reading URLSession's
        // async bytes one at a time took ~7 µs a byte: Best Buy's 1.2 MB page took 9.5 s, past the
        // limit, where the whole read takes 0.2 s. Measured 2026-11-13.)
        let reader = CappedReader(limit: 2_000_000)
        let task = session.dataTask(with: request)
        task.delegate = reader
        let outcome: CappedReader.Outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                reader.done = { done.resume(returning: $0) }
                task.resume()
            }
        } onCancel: { task.cancel() }
        if Task.isCancelled { return .failure(.cancelled) }
        switch outcome {
        case .failed(let error):
            return .failure((error as? URLError)?.code == .timedOut ? .timedOut : .unreachable)
        case .finished(let response, let data):
            guard let http = response as? HTTPURLResponse else { return .failure(.unreadable) }
            guard (200..<300).contains(http.statusCode) else { return .failure(.status(http.statusCode)) }
            let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if type.contains("pdf") { return .failure(.file("PDF document")) }
            guard type.isEmpty || type.contains("html") || type.contains("xml") else {
                return .failure(.file(type.split(separator: ";").first.map(String.init) ?? "File"))
            }
            let html = String(decoding: data, as: UTF8.self)
            // A bot check ("Pardon our interruption", a captcha) instead of the page.
            if data.count < 60_000, html.range(of: #"captcha|are you a robot|pardon our interruption|access denied|verify you are human|unusual traffic"#,
                                               options: [.regularExpression, .caseInsensitive]) != nil {
                return .failure(.status(403))
            }
            return .success((html, http.url ?? url))
        }
    }

    /// Collects a response's body in the chunks URLSession hands over, up to `limit` bytes.
    final class CappedReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        enum Outcome { case finished(URLResponse?, Data), failed(Error) }
        let limit: Int
        var done: ((Outcome) -> Void)?
        private var data = Data()
        private var response: URLResponse?
        private let lock = NSLock()

        init(limit: Int) { self.limit = limit }

        private func finish(_ outcome: Outcome) {
            lock.lock()
            let callback = done
            done = nil
            lock.unlock()
            callback?(outcome)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
            self.response = response
            return .allow
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            data.append(chunk)
            if data.count >= limit {
                finish(.finished(response ?? dataTask.response, data))
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error, (error as? URLError)?.code != .cancelled || data.isEmpty {
                finish(.failed(error))
            } else {
                finish(.finished(response ?? task.response, data))
            }
        }
    }

    /// For a site that refuses a plain request (eBay's bot check answers 403): the page loaded
    /// once in a hidden web view with the profile's data, its HTML read, the view closed. Costs a
    /// page process for a few seconds, so only after the plain fetch was refused.
    func render(_ url: URL, store dataStore: WKWebsiteDataStore, timeout: TimeInterval = 6) async -> String? {
        renders += 1
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.applicationNameForUserAgent = Space.safariUserAgentSuffix
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 900), configuration: configuration)
        let waiter = LoadWaiter()
        webView.navigationDelegate = waiter
        defer {
            webView.stopLoading()
            let close = Selector(("_close"))
            if webView.responds(to: close) { webView.perform(close) }
        }
        webView.load(URLRequest(url: url))
        let started = Date.now
        // Read it as soon as there's something to read: the HTML parsed (not every image loaded:
        // eBay took 7.7 s to finish) and not a bot-check page (they move on by themselves), with
        // structured data or real text, or once loading finished, or at the limit.
        let ready = """
            (() => {
              if (document.readyState === 'loading') return false;
              if (/interruption|just a moment|captcha|verify you are human/i.test(document.title)) return false;
              const text = (document.body && document.body.innerText.length) || 0;
              if (document.querySelector('script[type="application/ld+json"]') && text > 200) return true;
              return text > 1500 || (document.readyState === 'complete' && text > 200);
            })()
            """
        while Date.now.timeIntervalSince(started) < timeout {
            if Task.isCancelled { return nil }
            try? await Task.sleep(for: .milliseconds(200))
            if let isReady = try? await webView.evaluateJavaScript(ready) as? Bool, isReady { break }
            // Loading finished isn't enough: eBay and Apple draw their page after it. Wait for text.
        }
        if Task.isCancelled { return nil }
        return try? await webView.evaluateJavaScript("document.documentElement.outerHTML") as? String
    }

    final class LoadWaiter: NSObject, WKNavigationDelegate {
        var finished = false
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finished = true }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finished = true }
    }

    enum PreviewFailure: Error, Equatable {
        case cancelled, timedOut, unreachable, unreadable, status(Int), file(String)
        var message: String {
            switch self {
            case .cancelled: ""
            case .timedOut: "The site didn't answer in time"
            case .unreachable: "Couldn't reach the site"
            case .unreadable: "Nothing to preview"
            case .status(let code): code == 401 || code == 403 ? "The site wouldn't show this page to a preview (\(code))" : "The site answered with an error (\(code))"
            case .file(let kind): kind
            }
        }
    }

    /// The profile's cookies that a visit to `url` would send.
    static func cookieHeader(for url: URL, in dataStore: WKWebsiteDataStore) async -> String? {
        let cookies: [HTTPCookie] = await withCheckedContinuation { done in
            dataStore.httpCookieStore.getAllCookies { done.resume(returning: $0) }
        }
        guard let host = url.host()?.lowercased() else { return nil }
        let path = url.path().isEmpty ? "/" : url.path()
        let matching = cookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            let domainMatches = domain.hasPrefix(".")
                ? host == domain.dropFirst() || host.hasSuffix(domain)
                : host == domain
            return domainMatches && path.hasPrefix(cookie.path)
                && (!cookie.isSecure || url.scheme == "https")
                && (cookie.expiresDate.map { $0 > .now } ?? true)
        }
        guard !matching.isEmpty else { return nil }
        return HTTPCookie.requestHeaderFields(with: matching)["Cookie"]
    }
}

// MARK: Driving it

extension Browser {
    /// Shift and mouse-down monitors (installed once, with the other monitors).
    func installPreviewMonitor() {
        guard previewer.monitors.isEmpty else { return }
        previewer.monitors.append(NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.shiftChanged(event.modifierFlags.intersection([.shift, .command, .option, .control]) == .shift)
            return event
        } as Any)
        // A click (a shift-click opening a Peek, too) or a scroll puts the card away.
        previewer.monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            if self?.hoverPreview != nil { self?.hidePreview() }
            return event
        } as Any)
        previewer.monitors.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.shiftChanged(false)
            }
        })
    }

    func shiftChanged(_ down: Bool) {
        guard down != previewer.shiftHeld else { return }
        previewer.shiftHeld = down
        previewer.typedSinceShift = false
        if down { schedulePreview() } else { hidePreview() }
    }

    /// Any key while Shift is down: typing, not previewing.
    func previewKeyPressed() {
        guard previewer.shiftHeld else { return }
        previewer.typedSinceShift = true
        hidePreview()
    }

    /// The link under the mouse changed (Media.LinkBridge).
    func hoveredLinkChanged(_ tab: Tab) {
        guard previewer.shiftHeld, !previewer.typedSinceShift, tab === selectedTab else { return }
        if let shown = hoverPreview, tab.hoveredLink.flatMap(URL.init(string:)).map(LinkPreviewer.key) == LinkPreviewer.key(shown.url) { return }
        hidePreview()
        if tab.hoveredLink != nil { schedulePreview() }
    }

    func hidePreview() {
        previewer.pending?.cancel()
        previewer.pending = nil
        previewer.work?.cancel()
        previewer.work = nil
        if hoverPreview != nil { hoverPreview = nil }
    }

    private func schedulePreview() {
        previewer.pending?.cancel()
        guard settings.linkPreviews else { return }
        previewer.pending = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .seconds(previewer.dwell))
            guard !Task.isCancelled else { return }
            showPreviewForHoveredLink()
        }
    }

    /// Shift has rested on a link: open the card for it, if everything says it's a hover over the
    /// page you're looking at.
    func showPreviewForHoveredLink() {
        guard settings.linkPreviews, previewer.shiftHeld, !previewer.typedSinceShift, linkPeek == nil,
              commandBar == nil, renamingID == nil, focusChallenge == nil, focusSetup == nil,
              let tab = selectedTab, let link = tab.hoveredLink.flatMap(URL.init(string:)),
              ["http", "https"].contains(link.scheme?.lowercased() ?? ""),
              let webView = tab.webView else { return }
        // A link to a spot on this same page says nothing new.
        if let current = tab.url, LinkPreviewer.key(current) == LinkPreviewer.key(link), link.fragment != nil { return }
        let anchor: CGPoint
        if let window = webView.window, let content = window.contentView {
            guard window.isKeyWindow || previewer.testMouseInPage else { return }
            let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let inPage = webView.convert(inWindow, from: nil)
            guard previewer.testMouseInPage || webView.bounds.contains(inPage) else { return }
            anchor = CGPoint(x: inWindow.x, y: content.bounds.height - inWindow.y)
        } else if previewer.testMouseInPage {
            anchor = CGPoint(x: 200, y: 200)  // self-test with no window (launched in the background)
        } else {
            return
        }
        startPreview(link, at: anchor, profile: space.profile.dataStore)
    }

    /// Opens the card for `url` at `anchor` and fills it: cached, or fetched then summarized.
    func startPreview(_ url: URL, at anchor: CGPoint, profile dataStore: WKWebsiteDataStore) {
        previewer.work?.cancel()
        let preview = HoverPreview(url: url, anchor: anchor)
        hoverPreview = preview
        if let cached = previewer.cached(url) {
            preview.facts = cached.facts
            preview.bullets = cached.bullets
            preview.summary = cached.summary
            preview.summarized = !cached.bullets.isEmpty || !cached.summary.isEmpty
            preview.phase = cached.failure.map { .failed($0) } ?? .done
            if cached.failure == nil, cached.bullets.isEmpty, settings.linkPreviewUsesModel, cached.facts.map(Self.worthSummarizing) == true {
                // Facts kept from an earlier hover whose summary was cut short: summarize now.
                previewer.work = Task { @MainActor [weak self] in await self?.summarize(preview) }
            }
            return
        }
        if LinkPreviewer.looksLikeAnAction(url) {
            var facts = LinkFacts()
            facts.site = url.host() ?? ""
            facts.title = url.host() ?? url.absoluteString
            preview.facts = facts
            preview.phase = .failed("Not opened in the background: this link may sign you out or change something")
            return
        }
        previewer.work = Task { @MainActor [weak self] in
            guard let self else { return }
            var result = await previewer.fetch(url, store: dataStore)
            guard !Task.isCancelled, hoverPreview === preview else { return }
            // Refused (a bot check), or a page its scripts draw (next to no text, no data): load it
            // once the way a tab would, hidden.
            var refused = false
            if case .failure(.status(let code)) = result, LinkPreviewer.refusals.contains(code) { refused = true }
            if case .success(let page) = result, LinkFactsParser.parse(html: page.html, url: page.finalURL).isNearlyEmpty { refused = true }
            if refused {
                if let html = await previewer.render(url, store: dataStore) {
                    let facts = LinkFactsParser.parse(html: html, url: url)
                    if facts.hasStructuredFacts || facts.text.count >= 200 { result = .success((html, url)) }
                }
                guard !Task.isCancelled, hoverPreview === preview else { return }
            }
            switch result {
            case .failure(let failure):
                if failure == .cancelled { return }
                var facts = LinkFacts()
                facts.site = url.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
                facts.title = url.lastPathComponent.isEmpty || url.lastPathComponent == "/" ? facts.site : url.lastPathComponent
                if case .file = failure { facts.kind = .file }
                preview.facts = facts
                preview.phase = .failed(failure.message)
                if failure != .timedOut { previewer.store(url, .init(facts: facts, bullets: [], failure: failure.message)) }
            case .success(let page):
                let facts = LinkFactsParser.parse(html: page.html, url: page.finalURL)
                preview.facts = facts
                previewer.store(url, .init(facts: facts, bullets: [], failure: nil))
                if settings.linkPreviewUsesModel, Self.worthSummarizing(facts) {
                    await summarize(preview)
                } else {
                    preview.phase = facts.hasStructuredFacts || !facts.text.isEmpty ? .done : .failed("This page doesn't say much about itself")
                }
            }
        }
    }

    /// A preview the model said nothing for. No engine has the model: the page's own facts are the
    /// preview, not a failure. An engine that didn't answer: a failure, unless there are facts.
    static func unansweredPhase(_ facts: LinkFacts, hasEngine: Bool) -> HoverPreview.Phase {
        facts.hasStructuredFacts || (!hasEngine && !facts.text.isEmpty) ? .done : .failed("The model on this Mac didn't answer in time")
    }

    /// Enough text for the model to say something the facts don't.
    static func worthSummarizing(_ facts: LinkFacts) -> Bool { facts.text.count >= 200 }

    private func summarize(_ preview: HoverPreview) async {
        guard let facts = preview.facts else { return }
        preview.phase = .summarizing
        // A product: bullets on what the card doesn't show yet. Anything else: what the page is
        // and its main point, then its key points.
        let product = facts.kind == .product && !facts.price.isEmpty
        func apply(_ text: String, finished: Bool) -> Int {
            if product {
                let split = LinkFactsParser.bullets(from: text, finished: finished, shown: facts)
                preview.bullets = split.done
                preview.partial = split.partial
                return split.done.count
            }
            let page = LinkFactsParser.pageSummary(from: text, finished: finished)
            preview.summary = page.summary
            preview.bullets = page.points
            preview.partial = page.partial
            return page.points.count + 1
        }
        let reply = await LocalModel.shared.previewBullets(
            text: facts.description.isEmpty ? facts.text : facts.description + "\n" + facts.text, facts: facts.promptLines,
            title: facts.title, site: facts.site, product: product, modelFile: settings.tabNamingModel,
            engine: settings.localModelEngine) { text in
                apply(text, finished: false) < 5
            }
        guard !Task.isCancelled else { return }
        preview.bullets = []
        preview.summary = ""
        _ = apply(reply ?? "", finished: true)
        preview.partial = ""
        let said = !preview.bullets.isEmpty || !preview.summary.isEmpty
        preview.summarized = said
        if !said {
            preview.phase = Self.unansweredPhase(facts, hasEngine: LocalModel.shared.hasEngine)
        } else {
            preview.phase = .done
            previewer.store(preview.url, .init(facts: facts, bullets: preview.bullets, failure: nil, summary: preview.summary))
        }
    }
}
