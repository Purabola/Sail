import Foundation

/// One rule in WebKit's content-blocker format, before it's turned into JSON.
struct ContentRule {
    struct Trigger {
        var urlFilter: String
        var caseSensitive = false
        var resourceType: [String]?
        var loadType: [String]?
        var loadContext: [String]?
        var ifDomain: [String]?
        var unlessDomain: [String]?
        var ifTopURL: [String]?
    }
    struct Action {
        var type: String
        var selector: String?
    }
    var trigger: Trigger
    var action: Action

    /// The rule as one JSON object. Converted rules are kept in this form: a small string per
    /// rule is far lighter than 100k+ structs, and a whole list is just these joined.
    var json: String {
        var t = #""url-filter":"# + Self.quote(trigger.urlFilter)
        if trigger.caseSensitive { t += #","url-filter-is-case-sensitive":true"# }
        let lists = [("resource-type", trigger.resourceType), ("load-type", trigger.loadType),
                     ("load-context", trigger.loadContext), ("if-domain", trigger.ifDomain),
                     ("unless-domain", trigger.unlessDomain), ("if-top-url", trigger.ifTopURL)]
        for (key, values) in lists {
            guard let values else { continue }
            t += #","\#(key)":["# + values.map(Self.quote).joined(separator: ",") + "]"
        }
        var a = #""type":"\#(action.type)""#
        if let selector = action.selector { a += #","selector":"# + Self.quote(selector) }
        return #"{"trigger":{\#(t)},"action":{\#(a)}}"#
    }

    static func quote(_ string: String) -> String {
        var out = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out += #"\""#
            case "\\": out += #"\\"#
            case _ where scalar.value < 0x20: out += String(format: #"\u%04x"#, scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// A compilable rule list from rules' JSON.
    static func list(_ rules: [String]) -> String {
        "[" + rules.joined(separator: ",") + "]"
    }
}

/// Converts Adblock Plus filter lists (EasyList syntax) to WebKit content-blocker rules.
///
/// Only rules that WebKit can express *exactly* are converted; everything else is skipped and
/// counted by reason. Skipping under-blocks a little; approximating can break sites.
struct FilterConverter {
    /// Bump whenever the output for the same input changes, so cached compiled lists are rebuilt.
    static let version = 2  // 2: type-less rules no longer block whole pages
    /// Rules per compiled list. Safari caps a content blocker at ~150k; smaller lists compile faster.
    static let maxRulesPerList = 50_000

    struct Output: Sendable {
        /// Ready-to-compile lists. Each one ends with the exceptions that can apply to it,
        /// because `ignore-previous-rules` only reaches earlier rules in the same list.
        var lists: [[String]] = []
        /// Per source: "block", "allow", "hide" (selectors) and "skip: <reason>" counts.
        var stats: [String: [String: Int]] = [:]
    }

    /// Network blocking rules, network exceptions, element-hiding selectors by domain set, and
    /// page-level exceptions (`$document` / `$elemhide`) that also cancel element hiding.
    private var blocking: [String] = []
    private var exceptions: [String] = []
    private var hiding: [[String]: [String]] = [:]
    private var hidingOrder: [[String]] = []
    private var pageExceptions: [String] = []
    private var stats: [String: [String: Int]] = [:]
    private var source = ""

    static func convert(_ sources: [(name: String, text: String)]) -> Output {
        var converter = FilterConverter()
        for (name, text) in sources {
            converter.source = name
            text.enumerateLines { line, _ in converter.add(line) }
        }
        return converter.output()
    }

    private mutating func count(_ key: String) {
        stats[source, default: [:]][key, default: 0] += 1
    }

    private mutating func skip(_ reason: String) { count("skip: \(reason)") }

    // MARK: Lines

    private mutating func add(_ rawLine: String) {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") { return }
        if let marker = Self.cosmeticMarker(in: line) {
            addCosmetic(line, marker: marker)
        } else {
            addNetwork(line)
        }
    }

    /// Element-hiding and other in-page markers. Network rules never contain these.
    private static let cosmeticMarkers = ["#@?#", "#@$#", "#@#", "#?#", "#$#", "#%#", "##"]

    private static func cosmeticMarker(in line: String) -> Range<String.Index>? {
        cosmeticMarkers.lazy.compactMap { line.range(of: $0) }.min { $0.lowerBound < $1.lowerBound }
    }

    // MARK: Element hiding

    /// Procedural / extended selectors that are not plain CSS.
    private static let extendedSelectors = [
        ":-abp-", ":has-text", ":contains(", ":xpath", ":upward", ":remove", ":style(", ":matches-",
        ":min-text-length", ":watch-attr", ":nth-ancestor", ":others", ":if(", ":if-not", ":properties(",
    ]

    private mutating func addCosmetic(_ line: String, marker: Range<String.Index>) {
        guard line[marker] == "##" else { return skip("cosmetic \(line[marker])") }
        let selector = String(line[marker.upperBound...]).trimmingCharacters(in: .whitespaces)
        let domainPart = line[..<marker.lowerBound]
        // Generic hiding adds a stylesheet to every page; off by design (PLAN.md 2b).
        guard !domainPart.isEmpty else { return skip("generic element hiding") }
        guard !selector.isEmpty, !selector.hasPrefix("+js("), !selector.hasPrefix("^"),
              !selector.contains("{"), !selector.contains("}"),
              selector.allSatisfy(\.isASCII),
              !Self.extendedSelectors.contains(where: selector.contains)
        else { return skip("extended selector") }

        var domains: [String] = []
        for entry in domainPart.split(separator: ",") {
            let entry = entry.trimmingCharacters(in: .whitespaces).lowercased()
            if entry.hasPrefix("~") { return skip("cosmetic ~domain") }
            // Entries like "google.*" can't be expressed; dropping one only hides on fewer sites.
            if let domain = Self.domain(entry) { domains.append(domain) }
        }
        guard !domains.isEmpty else { return skip("cosmetic domain") }
        let key = Array(Set(domains)).sorted()
        if hiding[key] == nil { hidingOrder.append(key) }
        hiding[key, default: []].append(selector)
        count("hide")
    }

    /// A lowercase ASCII hostname, or nil (wildcards, paths, regexes, non-ASCII).
    private static func domain(_ entry: String) -> String? {
        guard !entry.isEmpty, !entry.hasPrefix("."), !entry.hasSuffix("."),
              entry.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        else { return nil }
        return entry
    }

    // MARK: Network rules

    /// ABP resource types → WebKit resource types. "subdocument" is handled separately
    /// (WebKit treats frames as "document" loads in a child frame).
    private static let resourceTypes: [String: String] = [
        "script": "script", "image": "image", "stylesheet": "style-sheet", "css": "style-sheet",
        "font": "font", "media": "media", "xmlhttprequest": "fetch", "xhr": "fetch",
        "websocket": "websocket", "ping": "ping", "beacon": "ping", "popup": "popup", "other": "other",
    ]
    /// Types an unrestricted ABP rule covers, used to expand `~type` (frames are added separately).
    private static let normalTypes = ["script", "image", "style-sheet", "font", "media", "fetch",
                                      "websocket", "ping", "other", "svg-document"]
    /// Types WebKit has no equivalent for. Dropping one narrows a rule (safe); a rule left with none is skipped.
    private static let unsupportedTypes: Set<String> = ["object", "object-subrequest", "webrtc", "webbundle"]

    /// "||example.com^" (or "||example.com^|"): a whole host, nothing after it.
    private static func isHostOnly(_ pattern: String) -> Bool {
        guard pattern.hasPrefix("||") else { return false }
        var host = pattern.dropFirst(2)
        if host.hasSuffix("^|") { host = host.dropLast(2) } else if host.hasSuffix("^") { host = host.dropLast() } else { return false }
        return !host.isEmpty && host.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
    }

    private mutating func addNetwork(_ line: String) {
        var text = Substring(line)
        let isException = text.hasPrefix("@@")
        if isException { text = text.dropFirst(2) }

        var options: [Substring] = []
        if let dollar = text.lastIndex(of: "$"), !(text.hasPrefix("/") && text.hasSuffix("/")) {
            options = text[text.index(after: dollar)...].split(separator: ",")
            text = text[..<dollar]
        }
        let pattern = String(text)
        if pattern.count > 2, pattern.hasPrefix("/"), pattern.hasSuffix("/") { return skip("regex") }

        var trigger = ContentRule.Trigger(urlFilter: "")
        var types: Set<String> = [], excludedTypes: Set<String> = []
        var frames = false, excludedFrames = false, onlyUnsupportedTypes = false
        var document = false, elemhide = false

        for option in options {
            let negated = option.hasPrefix("~")
            let body = negated ? option.dropFirst() : option
            let name = body.split(separator: "=", maxSplits: 1).first.map { $0.lowercased() } ?? ""
            switch name {
            case "third-party", "3p":
                trigger.loadType = [negated ? "first-party" : "third-party"]
            case "first-party", "1p":
                trigger.loadType = [negated ? "third-party" : "first-party"]
            case "match-case":
                trigger.caseSensitive = true
            case "important":
                continue  // No priorities in WebKit; treat as a normal rule.
            case "domain", "from":
                guard let equals = body.firstIndex(of: "=") else { return skip("$\(name)") }
                if let error = Self.applyDomains(String(body[body.index(after: equals)...]), to: &trigger) {
                    return skip(error)
                }
            case "subdocument", "frame":
                if negated { excludedFrames = true } else { frames = true }
            case "document", "doc":
                if negated { return skip("~document") }
                document = true
            case "elemhide", "ehide":
                elemhide = true
            case "generichide", "ghide", "genericblock":
                return skip("generic exception")  // Sail has no generic hiding/blocking to undo.
            default:
                if let type = Self.resourceTypes[name] {
                    if negated { excludedTypes.insert(type) } else { types.insert(type) }
                } else if Self.unsupportedTypes.contains(name) {
                    if !negated { onlyUnsupportedTypes = true }
                } else {
                    return skip("$\(name)")
                }
            }
        }

        guard let filters = Self.urlFilters(pattern) else { return skip("pattern") }
        let restricted = trigger.ifDomain != nil || trigger.unlessDomain != nil || trigger.loadType != nil

        // Whole-page exceptions: everything on matching pages is allowed (or just not hidden).
        if isException && (document || elemhide) {
            guard types.isEmpty, excludedTypes.isEmpty, !frames, trigger.ifDomain == nil,
                  trigger.unlessDomain == nil, trigger.loadType == nil, filters != [".*"]
            else { return skip("page exception options") }
            let rule = ContentRule(trigger: .init(urlFilter: ".*", ifTopURL: filters),
                                   action: .init(type: "ignore-previous-rules")).json
            if document { exceptions.append(rule) }
            pageExceptions.append(rule)
            return count("allow")
        }
        if elemhide { return skip("$elemhide") }
        if filters == [".*"] && !restricted && types.isEmpty && !frames && !document {
            return skip("matches everything")
        }

        // Each (resource types, load context) pair becomes its own rule with the same URL filters.
        var variants: [(types: [String]?, context: [String]?)] = []
        if !types.isEmpty || frames || document || onlyUnsupportedTypes {
            guard excludedTypes.isEmpty, !excludedFrames else { return skip("mixed ~types") }
            if !types.isEmpty { variants.append((types.sorted(), nil)) }
            switch (frames, document) {
            case (true, true): variants.append((["document"], nil))
            case (true, false): variants.append((["document"], ["child-frame"]))
            case (false, true): variants.append((["document"], ["top-frame"]))
            case (false, false): break
            }
            if variants.isEmpty { return skip("unsupported type") }
        } else if !excludedTypes.isEmpty || excludedFrames {
            variants.append((Self.normalTypes.filter { !excludedTypes.contains($0) }, nil))
            if !excludedFrames { variants.append((["document"], ["child-frame"])) }
        } else if isException || Self.isHostOnly(pattern) {
            // Exceptions allow everything; a bare "||tracker.com^" blocks whole pages too (like
            // uBlock Origin's strict blocking of known tracker domains).
            variants.append((nil, nil))
        } else {
            // Like uBlock Origin and AdBlock: a rule without types blocks what pages load, not the
            // page you navigate to ("||google.com/pagead/landing?" mustn't block clicking an ad
            // link into a "blocked" error page).
            variants.append((Self.normalTypes, nil))
            variants.append((["document"], ["child-frame"]))
        }

        let action = ContentRule.Action(type: isException ? "ignore-previous-rules" : "block")
        for filter in filters {
            for variant in variants {
                var t = trigger
                t.urlFilter = filter
                t.resourceType = variant.types
                t.loadContext = variant.context
                let rule = ContentRule(trigger: t, action: action).json
                if isException { exceptions.append(rule) } else { blocking.append(rule) }
            }
        }
        count(isException ? "allow" : "block")
    }

    /// Fills if-domain / unless-domain. Returns a skip reason if the list can't be expressed exactly.
    private static func applyDomains(_ value: String, to trigger: inout ContentRule.Trigger) -> String? {
        var include: [String] = [], exclude: [String] = []
        var droppedInclude = false
        for entry in value.split(separator: "|") {
            let entry = entry.lowercased()
            if entry.hasPrefix("~") {
                // A dropped exclusion would widen the rule.
                guard let domain = domain(String(entry.dropFirst())) else { return "~domain entry" }
                exclude.append("*" + domain)
            } else if let domain = domain(entry) {
                include.append("*" + domain)
            } else {
                droppedInclude = true  // Dropping an inclusion only narrows the rule.
            }
        }
        // WebKit allows only one of if-domain / unless-domain per rule.
        if !include.isEmpty && !exclude.isEmpty { return "domain= with both kinds" }
        if include.isEmpty && exclude.isEmpty && droppedInclude { return "domain entry" }
        if !include.isEmpty { trigger.ifDomain = include }
        if !exclude.isEmpty { trigger.unlessDomain = exclude }
        return nil
    }

    // MARK: Patterns

    /// ABP's `^`: any character except a letter, digit or `_ - . %`, or the end of the URL.
    private static let separator = "[^a-zA-Z0-9_.%-]"
    /// `||`: scheme, then the domain from its start or after any dot in the host.
    private static let domainAnchor = "^[a-z][a-z0-9.+-]*://([^/?#]*\\.)?"

    /// Translates an ABP URL pattern to one or more WebKit url-filter regexes (several when one
    /// rule needs alternatives, since WebKit has no `|`). Nil if it can't be expressed exactly.
    static func urlFilters(_ pattern: String) -> [String]? {
        var p = Substring(pattern)
        var prefix = "", suffix = ""
        var hostAnchored = false
        if p.hasPrefix("||") {
            prefix = domainAnchor; p = p.dropFirst(2); hostAnchored = true
        } else if p.hasPrefix("|") {
            prefix = "^"; p = p.dropFirst()
        }
        if p.hasSuffix("|") { suffix = "$"; p = p.dropLast() }
        if prefix.isEmpty { while p.hasPrefix("*") { p = p.dropFirst() } }
        if suffix.isEmpty { while p.hasSuffix("*") { p = p.dropLast() } }
        guard !hostAnchored || !(p.first == "*" || p.first == "." || p.isEmpty) else { return nil }

        // A trailing `^` means "separator or end of URL": two rules. Right after a bare host it
        // can only be "/" or ":" (WebKit URLs always have a path), so one rule is enough.
        var endings = [suffix]
        if suffix.isEmpty, p.hasSuffix("^") {
            p = p.dropLast()
            let bareHost = hostAnchored && !p.contains(where: { "/^*?".contains($0) })
            endings = bareHost ? [separator] : [separator, "$"]
        }

        var body = ""
        for c in p {
            guard c.isASCII, !c.isWhitespace, let ascii = c.asciiValue, ascii >= 0x20 else { return nil }
            switch c {
            case "*": body += ".*"
            case "^": body += separator
            case ".", "+", "?", "(", ")", "[", "]", "{", "}", "\\", "$", "|": body += "\\" + String(c)
            default: body.append(c)
            }
        }
        if prefix.isEmpty && body.isEmpty && endings == [""] { return [".*"] }
        return endings.map { prefix + body + $0 }
    }

    // MARK: Output

    /// Longest joined selector string per hiding rule; one invalid selector voids the whole rule,
    /// so groups are kept modest.
    private static let maxSelectorLength = 2_000

    private func output() -> Output {
        var hideRules: [String] = []
        for domains in hidingOrder {
            var group = ""
            func flush() {
                guard !group.isEmpty else { return }
                hideRules.append(ContentRule(
                    trigger: .init(urlFilter: ".*", ifDomain: domains.map { "*" + $0 }),
                    action: .init(type: "css-display-none", selector: group)).json)
                group = ""
            }
            for selector in Self.unique(hiding[domains] ?? []) {
                if !group.isEmpty && group.count + selector.count + 2 > Self.maxSelectorLength { flush() }
                group += group.isEmpty ? selector : ", " + selector
            }
            flush()
        }

        var out = Output(stats: stats)
        let allow = Self.unique(exceptions)
        let block = Self.unique(blocking)
        let perList = max(1, Self.maxRulesPerList - allow.count)
        for start in stride(from: 0, to: block.count, by: perList) {
            out.lists.append(Array(block[start..<min(start + perList, block.count)]) + allow)
        }
        let pageAllow = Self.unique(pageExceptions)
        let hidePerList = max(1, Self.maxRulesPerList - pageAllow.count)
        for start in stride(from: 0, to: hideRules.count, by: hidePerList) {
            out.lists.append(Array(hideRules[start..<min(start + hidePerList, hideRules.count)]) + pageAllow)
        }
        return out
    }

    /// Drops repeats, keeping first-seen order.
    private static func unique<T: Hashable>(_ items: [T]) -> [T] {
        var seen = Set<T>()
        return items.filter { seen.insert($0).inserted }
    }
}
