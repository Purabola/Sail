import AppKit
import Foundation
import Network
import SwiftUI
import WebKit

// Peek and the shift-hover preview (PLAN.md 60; run from `runSelfTest`, alone with SAIL_PEEK_TEST=1).
// A local server has a page of links (and sets a "signed in" cookie), an article, a product with
// JSON-LD, a page with no metadata at all, a page that never answers, a sign-out link, and a
// stand-in for the local model that streams its answer the way the model gateway does. Never the
// network, never the real model.
extension Browser {
    func runPeekSelfTest(_ check: (Bool, String) -> Void) async {
        // 1. Reading pages on their own.
        let base = URL(string: "http://127.0.0.1:9/")!
        let product = LinkFactsParser.parse(html: PeekServer.productHTML, url: base.appendingPathComponent("product"))
        check(product.kind == .product && product.productName == "AeroPress Clear Coffee Maker" && product.price == "$39.95"
              && product.listPrice == "$49.95" && product.discount == "20% off" && product.availability == "In stock"
              && product.inStock == true && product.brand == "AeroPress" && product.rating == "4.8★ (1,234 reviews)",
              "preview: a product's JSON-LD gives its full name, price, list price, discount, stock, brand and rating (got \(product.productName) | \(product.price) | \(product.listPrice) | \(product.discount) | \(product.availability) | \(product.brand) | \(product.rating))")
        let og = LinkFactsParser.parse(html: """
            <html><head><meta property="og:type" content="product"><meta property="og:title" content="Trail Shoe &amp; Sock Set">
            <meta property="product:price:amount" content="1299"><meta property="product:price:currency" content="USD">
            <meta property="product:original_price:amount" content="1499.00"><meta property="product:availability" content="out of stock">
            </head><body>x</body></html>
            """, url: base)
        check(og.kind == .product && og.productName == "Trail Shoe & Sock Set" && og.price == "$1,299" && og.listPrice == "$1,499"
              && og.discount == "13% off" && og.availability == "Out of stock" && og.inStock == false,
              "preview: OpenGraph product tags work without JSON-LD (got \(og.productName) | \(og.price) | \(og.listPrice) | \(og.discount) | \(og.availability))")
        let apple = LinkFactsParser.parse(html: """
            <html><head><meta property="og:type" content="product"><title>Buy iPhone</title></head><body><main>
            <h2>iPhone Pro Max</h2><p>From <span>$1,199</span> or $49.95/mo.</p><h2>iPhone Pro</h2><p>From <span>$1,099</span></p>
            <p>\(PeekServer.longText)</p></main></body></html>
            """, url: base)
        let single = LinkFactsParser.parse(html: """
            <html><head><meta property="og:type" content="product"><title>AirPods</title></head><body><main>
            <p>AirPods Pro. From <span>$249</span> or $20.75/mo. for 12 mo.</p><p>\(PeekServer.longText)</p></main></body></html>
            """, url: base)
        check(single.price == "From $249" && apple.price.isEmpty && apple.text.count > 200,
              "preview: a product with no price in its data takes the one price its text labels (monthly aside), and none when several models are listed (got \(single.price) | \(apple.price))")
        let article = LinkFactsParser.parse(html: PeekServer.articleHTML, url: base)
        check(article.title == "Momentum and Collisions" && article.description.hasPrefix("How momentum is conserved") && article.site == "Physics Notes",
              "preview: an article's OpenGraph title, description and site name (got \(article.title) | \(article.description) | \(article.site))")
        let bare = LinkFactsParser.parse(html: PeekServer.bareHTML, url: base)
        check(bare.kind == .page && !bare.hasStructuredFacts && bare.title == "127.0.0.1" && bare.text.hasPrefix("Spinach leaf disks"),
              "preview: a page with no metadata leaves only its text, for the model (got \(bare.title) | \(bare.text.prefix(30)))")
        let split = LinkFactsParser.bullets(from: "Here you go:\n- One fact\n• **Two** facts\n3. Three\n- Fou", finished: false)
        check(split.done == ["Here you go:", "One fact", "Two facts", "Three"] && split.partial == "Fou",
              "preview: streamed bullets are split as they arrive (got \(split))")
        let real = "- Product name: AeroPress Clear Coffee Maker\n- Price: $39.95\n- List price: $49.95\n- Discount: 20% off\n- Availability: In stock\n- Includes 350 micro-filters, stirrer, and scoop\n- BPA-free and dishwasher safe\n- Free shipping on orders over $35\n- 30-day returns available\n- Makes smooth, grit-free coffee\n- Weight: 0.86 lb\n"
        let kept = LinkFactsParser.bullets(from: real, finished: true, shown: product).done
        check(kept == ["Includes 350 micro-filters, stirrer, and scoop", "BPA-free and dishwasher safe", "Free shipping on orders over $35",
                       "30-day returns available", "Makes smooth, grit-free coffee"],
              "preview: bullets that repeat the card's name, price, discount and stock are dropped, at most 5 kept (the real 2B model's reply; got \(kept))")
        // The real 2B's replies to the page prompt (2026-11-13): "Key point:" lines, bare lines.
        let wiki = LinkFactsParser.pageSummary(from: "Summary: Linear momentum is defined as the product of mass and velocity in physics.\nKey point: Momentum is a vector quantity with magnitude and direction.\nKey point: Momentum is conserved in isolated systems.", finished: true)
        let github = LinkFactsParser.pageSummary(from: "This page describes LLM inference in C/C++ for the llama.cpp project.\nThe main goal is to enable LLM inference with minimal setup.\nThe project uses a plain C/C++ implementation.", finished: true)
        let plain = LinkFactsParser.bullets(from: "- Price is $39.95\n- In stock\n- Free shipping over $35\n", finished: true, shown: product).done
        check(plain == ["Free shipping over $35"], "preview: plain-sentence repeats of the price and stock are dropped too (got \(plain))")
        let hn = LinkFactsParser.pageSummary(from: "Summary: Hacker News lists recent tech news.\n- A key point: Each entry has a title and comment count.\n- Key point: Votes rank the list.", finished: true)
        check(hn.points == ["Each entry has a title and comment count.", "Votes rank the list."] && LinkFactsParser.clean("p = m &bull; v") == "p = m • v",
              "preview: \"- A key point:\" labels are dropped and &bull; is decoded (got \(hn.points))")
        let streaming = LinkFactsParser.pageSummary(from: "Summary: Hacker News is a platform for tech", finished: false)
        check(wiki.summary.hasPrefix("Linear momentum") && wiki.points == ["Momentum is a vector quantity with magnitude and direction.", "Momentum is conserved in isolated systems."]
              && github.summary.hasPrefix("This page describes") && github.points.count == 2
              && streaming.summary == "Hacker News is a platform for tech" && streaming.points.isEmpty,
              "preview: a page summary's first line is the summary, the rest key points, however the model marks them (got \(wiki.points) | \(github.points.count) | \(streaming.summary))")
        check(LinkPreviewer.looksLikeAnAction(URL(string: "https://x.com/account/logout")!)
              && LinkPreviewer.looksLikeAnAction(URL(string: "https://x.com/list?action=delete&id=4")!)
              && !LinkPreviewer.looksLikeAnAction(URL(string: "https://x.com/products/remote-control")!),
              "preview: sign-out and delete links are never fetched in the background")

        // 2. A local site.
        guard let server = try? PeekServer(), let port = await server.start() else {
            check(false, "peek: the local test server starts")
            return
        }
        defer { server.stop() }
        let origin = "http://127.0.0.1:\(port)"
        let savedSettings = (settings.peekEnabled, settings.linkPreviews, settings.linkPreviewUsesModel, settings.peekFromPinnedTabs)
        let model = LocalModel.shared
        let savedEndpoint = model.testEndpoint
        model.testEndpoint = URL(string: origin)
        model.resetForTest()
        previewer.resetForTest()
        previewer.testMouseInPage = true
        previewer.dwell = 0.05
        (settings.peekEnabled, settings.linkPreviews, settings.linkPreviewUsesModel) = (true, true, true)
        defer {
            (settings.peekEnabled, settings.linkPreviews, settings.linkPreviewUsesModel, settings.peekFromPinnedTabs) = savedSettings
            model.testEndpoint = savedEndpoint
            model.resetForTest()
            previewer.resetForTest()
            previewer.testMouseInPage = false
            previewer.dwell = 0.3
            previewer.fetchTimeout = 4
            closePeek()
            hidePreview()
        }

        let source = open(URL(string: "\(origin)/start")!)
        defer { close(source, discard: true) }
        func settle(_ webView: WKWebView?) async {
            for _ in 0..<50 {
                try? await Task.sleep(for: .milliseconds(100))
                if webView?.isLoading == false, webView?.url != nil { break }
            }
        }
        func until(_ seconds: Double = 4, _ condition: () -> Bool) async {
            for _ in 0..<Int(seconds * 20) where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        }
        func js(_ code: String, in webView: WKWebView?) async -> Any? {
            try? await webView?.callAsyncJavaScript(code, contentWorld: .page)
        }
        /// A click on a link, with Shift held unless `shift` is false: real mouse events at the
        /// link's spot (WebKit ignores the modifier keys of a click a script dispatches).
        var simulated: [String] = []
        func shiftClick(_ id: String, in webView: WKWebView?, shift: Bool = true) async {
            // A plain click: a script's click navigates exactly like the mouse's.
            if !shift {
                _ = await js("document.getElementById('\(id)').click()", in: webView)
                try? await Task.sleep(for: .milliseconds(150))
                return
            }
            // The Mac is in use and another app is in front: WebKit drops clicks into a window
            // that isn't key, so do what Sail's policy does with a real shift-click (TabDelegate).
            if webView?.window?.isKeyWindow != true {
                simulated.append(id)
                let href = await js("return document.getElementById('\(id)').href", in: webView) as? String
                if let href, let url = URL(string: href), let tab = allTabs.first(where: { $0.webView === webView }) ?? linkPeek,
                   wantsPeek(.shift, from: tab) {
                    openPeek(url, from: tab)
                }
                return
            }
            guard let webView, let window = webView.window,
                  let rect = await js("""
                    const a = document.getElementById('\(id)');
                    a.scrollIntoView({ block: 'center' });
                    const r = a.getBoundingClientRect();
                    return [r.left + Math.min(r.width / 2, 20), r.top + r.height / 2];
                    """, in: webView) as? [Double], rect.count == 2 else { return }
            // CSS pixels from the page's top-left → the web view's points (it's flipped) → the window.
            let zoom = webView.pageZoom * webView.magnification
            let inView = NSPoint(x: rect[0] * zoom, y: rect[1] * zoom)
            let point = webView.convert(webView.isFlipped ? inView : NSPoint(x: inView.x, y: webView.bounds.height - inView.y), to: nil)
            let flags: NSEvent.ModifierFlags = shift ? .shift : []
            if ProcessInfo.processInfo.environment["SAIL_PEEK_VERBOSE"] != nil, let content = window.contentView {
                let hit = content.hitTest(content.convert(point, from: nil))
                var chain: [String] = []
                var view = hit
                while let current = view, chain.count < 4 { chain.append(String(describing: type(of: current))); view = current.superview }
                print("[peek-test] click \(id) at \(point) hits \(chain.joined(separator: " < ")), key \(window.isKeyWindow), first responder \(String(describing: window.firstResponder.map { type(of: $0) }))")
            }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            let window = NSApp.windows.first(where: \.isBrowserWindow)
            // Not in front (or no window, launched in the background): straight to the handler the key monitor calls.
            if window?.isKeyWindow != true {
                simulated.append("key \(characters)")
                if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
                                                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) {
                    _ = handlePeekKey(event)
                }
                return
            }
            guard let window else { return }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: characters,
                                                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }
        await settle(source.webView)
        let tabsBefore = allTabs.count
        let browserWindow = NSApp.windows.first(where: \.isBrowserWindow)
        // SAIL_PEEK_BACKGROUND=1: never bring the window forward (the Mac is in use); clicks and
        // keys then go to Sail's handlers directly.
        let mayActivate = ProcessInfo.processInfo.environment["SAIL_PEEK_BACKGROUND"] == nil
            && ProcessInfo.processInfo.environment["SAIL_NO_ACTIVATE"] == nil
        for _ in 0..<20 where mayActivate && browserWindow?.isKeyWindow != true {
            NSApp.activate()
            browserWindow?.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .milliseconds(250))
        }
        print("[peek-test] Sail active \(NSApp.isActive), window key \(browserWindow?.isKeyWindow ?? false), main \(browserWindow?.isMainWindow ?? false)")

        // Peek opens over the page, in the same profile, and isn't a tab.
        await shiftClick("plain", in: source.webView)
        await until { linkPeek?.webView?.isLoading == false && linkPeek?.url?.path() == "/article" }
        let peek = linkPeek
        try? await Task.sleep(for: .milliseconds(300))
        check(peek != nil && peek?.url?.path() == "/article" && allTabs.count == tabsBefore && !allTabs.contains { $0 === peek }
              && source.url?.path() == "/start" && selectedTab === source,
              "peek: shift-click opens the link in a Peek, and the page under it stays (peek \(peek?.url?.path() ?? "none"), tabs \(tabsBefore)→\(allTabs.count), page \(source.url?.path() ?? "-"))")
        let noWindow = NSApp.windows.first(where: \.isBrowserWindow) == nil
        if noWindow { print("[peek-test] no browser window (launched in the background): the Peek's on-screen check is skipped") }
        check(peek?.webView?.configuration.websiteDataStore === space.profile.dataStore && (noWindow || peek?.webView?.window != nil),
              "peek: it uses this Space's profile and is on screen (same store \(peek?.webView?.configuration.websiteDataStore === space.profile.dataStore), in window \(peek?.webView?.window != nil))")
        let cookie = await js("return document.cookie", in: peek?.webView) as? String ?? ""
        check(cookie.contains("sid=peek123"), "peek: you stay signed in inside it (cookie \(cookie.isEmpty ? "missing" : "present"))")
        let saved = (try? JSONEncoder().encode(snapshot())).map { String(decoding: $0, as: UTF8.self) } ?? ""
        check(!saved.contains("/article"), "peek: nothing about it is saved (the save file doesn't mention its page)")

        // A link inside the Peek goes there, in the Peek.
        await shiftClick("next", in: peek?.webView, shift: false)
        await until { peek?.url?.path() == "/article2" && peek?.webView?.isLoading == false }
        check(linkPeek === peek && peek?.url?.path() == "/article2" && allTabs.count == tabsBefore && peek?.canGoBack == true,
              "peek: a link clicked inside it opens in the Peek (got \(peek?.url?.path() ?? "-"), tabs \(allTabs.count))")

        // Esc closes it, page and all.
        key("\u{1b}", 53)
        await until(2) { linkPeek == nil }
        check(linkPeek == nil && peek?.webView == nil && selectedTab === source && allTabs.count == tabsBefore,
              "peek: Esc closes it and its page (open \(linkPeek != nil), page alive \(peek?.webView != nil))")

        // ⌘W closes the Peek, not the tab under it.
        await shiftClick("plain", in: source.webView)
        await until { linkPeek != nil }
        let openedForW = linkPeek != nil
        if openedForW { key("w", 13, .command) }
        await until(2) { linkPeek == nil }
        try? await Task.sleep(for: .milliseconds(300))
        check(openedForW && linkPeek == nil && allTabs.contains { $0 === source } && selectedTab === source,
              "peek: right after Esc, a shift-click opens another Peek, and ⌘W closes it and leaves the tab (opened \(openedForW), open \(linkPeek != nil), tab kept \(allTabs.contains { $0 === source }))")

        if ProcessInfo.processInfo.environment["SAIL_PEEK_VERBOSE"] != nil {
            for delay in [0, 500] {
                try? await Task.sleep(for: .milliseconds(delay))
                let w = NSApp.windows.first(where: \.isBrowserWindow)
                print("[peek-test] after ⌘W +\(delay)ms: active \(NSApp.isActive), browser window visible \(w?.isVisible ?? false) key \(w?.isKeyWindow ?? false), key window \(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none"), windows \(NSApp.windows.map { "\(type(of: $0))(\($0.isVisible))" }), selected \(selectedTab?.url?.path() ?? "none"), source on screen \(source.webView?.window != nil), source in a Space \(allTabs.contains { $0 === source }), awake \(source.isAwake), today \(space.today.map { $0.url?.path() ?? "-" })")
            }
        }
        // A page that uses shift-click itself keeps it.
        _ = await js("document.getElementById('handled').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, shiftKey: true }))", in: source.webView)
        try? await Task.sleep(for: .milliseconds(700))
        let handled = await js("return window.handledShiftClicks || 0", in: source.webView) as? Int ?? 0
        check(linkPeek == nil && handled == 1 && source.url?.path() == "/start",
              "peek: a page's own shift-click (it calls preventDefault) is left to the page (peek \(linkPeek != nil), page saw \(handled))")

        // A new-window link, shift-clicked: Peek too, with the web view WebKit set up.
        await shiftClick("blank", in: source.webView)
        await until { linkPeek?.url?.path() == "/article" }
        check(linkPeek != nil && allTabs.count == tabsBefore, "peek: a shift-clicked target=_blank link opens in the Peek, not a tab (tabs \(allTabs.count))")
        closePeek()

        // Open as Tab (⌘↩): the same web view and history, right after the page it came from.
        await shiftClick("plain", in: source.webView)
        await until { linkPeek?.webView?.isLoading == false && linkPeek?.url?.path() == "/article" }
        let promoted = linkPeek
        await shiftClick("next", in: promoted?.webView, shift: false)
        await until { promoted?.url?.path() == "/article2" && promoted?.webView?.isLoading == false }
        let webView = promoted?.webView
        key("\r", 36, .command)
        await until(2) { linkPeek == nil }
        let index = space.today.firstIndex { $0 === promoted }
        let sourceIndex = space.today.firstIndex { $0 === source }
        check(linkPeek == nil && promoted != nil && selectedTab === promoted && promoted?.webView === webView && webView != nil
              && promoted?.canGoBack == true && index != nil && index == sourceIndex.map { $0 + 1 },
              "peek: ⌘↩ opens it as a tab with the same page and history, next to the tab it came from (selected \(selectedTab === promoted), same view \(promoted?.webView === webView), back \(promoted?.canGoBack ?? false), at \(index ?? -1) after \(sourceIndex ?? -1))")
        let savedNow = (try? JSONEncoder().encode(snapshot())).map { String(decoding: $0, as: UTF8.self) } ?? ""
        check(savedNow.contains("/article2"), "peek: once it's a tab, it's saved like one")
        if let promoted { close(promoted, discard: true) }
        select(source)
        try? await Task.sleep(for: .milliseconds(300))

        // ⌘O does the same (Arc's key).
        await shiftClick("plain", in: source.webView)
        await until { linkPeek != nil }
        let viaO = linkPeek
        key("o", 31, .command)
        await until(2) { linkPeek == nil }
        check(viaO != nil && space.today.contains { $0 === viaO } && selectedTab === viaO, "peek: ⌘O opens it as a tab too")
        if let viaO { close(viaO, discard: true) }
        select(source)
        try? await Task.sleep(for: .milliseconds(300))

        // A click outside it closes it.
        await shiftClick("plain", in: source.webView)
        await until { linkPeek != nil }
        try? await Task.sleep(for: .milliseconds(400))
        let clickOutsideInFront = NSApp.windows.first(where: \.isBrowserWindow)?.isKeyWindow == true
        if !clickOutsideInFront { simulated.append("click outside"); closePeek() }
        if clickOutsideInFront, let window = NSApp.windows.first(where: \.isBrowserWindow), let content = window.contentView {
            let point = NSPoint(x: content.bounds.width - 24, y: content.bounds.height / 2)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }
        await until(2) { linkPeek == nil }
        check(linkPeek == nil && allTabs.contains { $0 === source }, "peek: a click outside it closes it (open \(linkPeek != nil))")
        try? await Task.sleep(for: .milliseconds(300))
        if ProcessInfo.processInfo.environment["SAIL_PEEK_VERBOSE"] != nil {
            print("[peek-test] after the click outside: active \(NSApp.isActive), key window \(NSApp.keyWindow.map { String(describing: type(of: $0)) + " " + $0.title } ?? "none"), windows \(NSApp.windows.filter(\.isVisible).map { String(describing: type(of: $0)) })")
        }

        if mayActivate {
            NSApp.activate()
            NSApp.windows.first(where: \.isBrowserWindow)?.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .milliseconds(300))
        }

        // Pinned tabs: off by default; on, a link to another site opens in a Peek.
        settings.peekFromPinnedTabs = true
        pin(source)
        await shiftClick("othersite", in: source.webView, shift: false)
        await until { linkPeek != nil }
        check(linkPeek?.url?.host() == "localhost" && source.url?.path() == "/start",
              "peek: with the switch on, a pinned tab's link to another site opens in a Peek (peek \(linkPeek?.url?.absoluteString ?? "none"))")
        closePeek()
        unpin(source)
        settings.peekFromPinnedTabs = false
        select(source)

        // Switched off: shift-click is an ordinary click again.
        settings.peekEnabled = false
        _ = await js("document.getElementById('plain').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, shiftKey: true }))", in: source.webView)
        try? await Task.sleep(for: .milliseconds(700))
        await settle(source.webView)
        check(linkPeek == nil && source.url?.path() == "/article", "peek: with Peek off, shift-click just follows the link (peek \(linkPeek != nil), page \(source.url?.path() ?? "-"))")
        settings.peekEnabled = true
        source.load(URL(string: "\(origin)/start")!)
        await settle(source.webView)
        try? await Task.sleep(for: .milliseconds(300))

        if !simulated.isEmpty {
            print("[peek-test] Sail wasn't in front (the Mac is in use) for: \(simulated.joined(separator: ", ")). Those went to Sail's handlers directly, not through real mouse/keyboard events")
        }

        // 3. The shift-hover preview.
        func hover(_ id: String) async {
            _ = await js("document.getElementById('\(id)').dispatchEvent(new MouseEvent('mouseover', { bubbles: true }))", in: source.webView)
        }
        func leave() async {
            _ = await js("document.dispatchEvent(new MouseEvent('mouseout', { bubbles: true, relatedTarget: null }))", in: source.webView)
        }
        let started = Date.now
        shiftChanged(true)
        await hover("product")
        await until(3) { hoverPreview?.facts != nil }
        if ProcessInfo.processInfo.environment["SAIL_PEEK_VERBOSE"] != nil {
            print("[peek-test] preview: hovered \(source.hoveredLink ?? "nil"), shift \(previewer.shiftHeld), typed \(previewer.typedSinceShift), selected \(selectedTab === source), peek \(linkPeek != nil), card \(hoverPreview != nil), page \(source.url?.path() ?? "-"), in window \(source.webView?.window != nil)")
        }
        let factsAfter = Date.now.timeIntervalSince(started)
        let card = hoverPreview
        check(card?.facts?.price == "$39.95" && card?.facts?.discount == "20% off" && card?.facts?.productName == "AeroPress Clear Coffee Maker"
              && factsAfter < 1.5,
              "preview: Shift over a product link shows its name, price and discount first, in \(String(format: "%.2f", factsAfter)) s (got \(card?.facts?.price ?? "nothing"))")
        await until(4) { card?.phase == .done }
        check(card?.bullets.count == 3 && card?.summarized == true && card?.bullets.first == "Stream bullet one" && server.modelRequests == 1
              && server.lastModelRequest.contains("\"stream\":true") && server.lastModelRequest.contains("Price: $39.95") && server.lastModelRequest.contains("don't repeat") && server.lastModelRequest.contains("For a product") && card?.summary.isEmpty == true,
              "preview: then the local model's bullets stream in (got \(card?.bullets ?? []), \(server.modelRequests) request(s))")
        check(server.productCookie.contains("sid=peek123"), "preview: the page is fetched with this Space's cookies (signed in) (got \(server.productCookie.isEmpty ? "no cookie" : "the cookie"))")
        check(server.streamedPieces >= 3, "preview: the model's answer arrived in pieces, as the gateway streams it (\(server.streamedPieces))")

        // Shift let go: gone.
        shiftChanged(false)
        check(hoverPreview == nil, "preview: letting go of Shift closes the card")

        // Cached: the second time is instant and fetches nothing.
        let fetchesBefore = server.productFetches
        shiftChanged(true)
        await hover("product")
        await until(1) { hoverPreview != nil }
        check(hoverPreview?.bullets.count == 3 && server.productFetches == fetchesBefore && server.modelRequests == 1,
              "preview: a link previewed before shows at once from memory (fetches \(fetchesBefore)→\(server.productFetches), model \(server.modelRequests))")

        // A big page (1.5 MB, like Best Buy's): read in chunks, quickly.
        let bigStart = Date.now
        await hover("big")
        await until(4) { hoverPreview?.url.path() == "/big" && hoverPreview?.facts != nil }
        let bigAfter = Date.now.timeIntervalSince(bigStart)
        let bigPrice = hoverPreview?.facts?.price
        check(bigPrice == "$39.95" && bigAfter < 1.5,
              "preview: a 1.5 MB page shows its facts in \(String(format: "%.2f", bigAfter)) s (got \(bigPrice ?? "nothing"))")
        await until(4) { hoverPreview?.phase == .done }

        // A site that refuses plain requests (a bot check) but serves a browser: the hidden web view.
        await hover("blocked")
        await until(8) { hoverPreview?.url.path() == "/blocked" && hoverPreview?.facts?.price.isEmpty == false && hoverPreview?.phase == .done }
        check(hoverPreview?.facts?.price == "$39.95" && previewer.renders == 1 && server.blockedPlain >= 1 && server.blockedBrowser >= 1,
              "preview: a site that refuses the plain fetch is read once in a hidden web view (price \(hoverPreview?.facts?.price ?? "none"), renders \(previewer.renders), refused \(server.blockedPlain), served \(server.blockedBrowser))")

        // A page with nothing but text: the model alone.
        let modelBeforeBare = server.modelRequests
        await hover("bare")
        await until(4) { hoverPreview?.url.path() == "/bare" && hoverPreview?.phase == .done }
        check(hoverPreview?.url.path() == "/bare" && hoverPreview?.summary == "Spinach leaf disks float as they fill with oxygen."
              && hoverPreview?.bullets.count == 3 && server.modelRequests == modelBeforeBare + 1
              && server.lastModelRequest.contains("Summary: one sentence") && !server.lastModelRequest.contains("For a product"),
              "preview: a page that isn't a product gets what it is and its main point, then key points, from the page prompt (got \(hoverPreview?.summary ?? "-") | \(hoverPreview?.bullets ?? []), phase \(String(describing: hoverPreview?.phase)))")

        // The mouse leaves the link while it loads: gone, and its fetch cancelled.
        await hover("hang")
        await until(1) { hoverPreview?.url.path() == "/hang" }
        let wasShown = hoverPreview != nil
        await leave()
        await until(1) { hoverPreview == nil }
        check(wasShown && hoverPreview == nil && previewer.work == nil, "preview: moving off the link closes the card and stops its work (shown \(wasShown))")

        // A page that never answers is given up on quickly.
        previewer.fetchTimeout = 1.5
        let hangStart = Date.now
        await hover("hang")
        await until(4) { if case .failed = hoverPreview?.phase { true } else { false } }
        let gaveUp = Date.now.timeIntervalSince(hangStart)
        check(hoverPreview?.phase == .failed("The site didn't answer in time") && gaveUp < 3,
              "preview: a page that never answers is given up on after \(String(format: "%.1f", gaveUp)) s (phase \(String(describing: hoverPreview?.phase)))")

        // A sign-out link is never fetched.
        await hover("logout")
        await until(1) { hoverPreview?.url.path() == "/logout" }
        try? await Task.sleep(for: .milliseconds(300))
        check(server.logoutFetches == 0 && { if case .failed = hoverPreview?.phase { true } else { false } }(),
              "preview: a sign-out link isn't opened in the background")
        shiftChanged(false)

        // Typing a capital letter over a link isn't a preview.
        shiftChanged(true)
        previewKeyPressed()
        await hover("bare")
        try? await Task.sleep(for: .milliseconds(300))
        check(hoverPreview == nil, "preview: Shift used for typing doesn't open a card")
        shiftChanged(false)

        // The model switched off: only the page's own details.
        settings.linkPreviewUsesModel = false
        previewer.resetForTest()
        let modelBefore = server.modelRequests
        shiftChanged(true)
        await hover("product")
        await until(3) { hoverPreview?.phase == .done }
        check(hoverPreview?.facts?.price == "$39.95" && hoverPreview?.bullets.isEmpty == true && server.modelRequests == modelBefore,
              "preview: with the model off, only the page's own details show")
        shiftChanged(false)
        settings.linkPreviewUsesModel = true

        // Previews switched off.
        settings.linkPreviews = false
        shiftChanged(true)
        await hover("bare")
        try? await Task.sleep(for: .milliseconds(300))
        check(hoverPreview == nil, "preview: with previews off, Shift does nothing")
        shiftChanged(false)
    }

    /// SAIL_PREVIEW_FETCH=<url,url…>: what a preview reads from each page (the plain fetch, then
    /// the hidden web view if refused), with times, printed. Use a throwaway SAIL_STATE_DIR.
    func runPreviewFetch(_ list: String) {
        Task { @MainActor in
            let store = space.profile.dataStore
            for url in list.split(separator: ",").compactMap({ URL(string: String($0)) }) {
                let started = Date.now
                var how = "plain"
                var result = await previewer.fetch(url, store: store)
                var refusedCode: Int?
                if case .failure(.status(let code)) = result, LinkPreviewer.refusals.contains(code) { refusedCode = code }
                if case .success(let page) = result, LinkFactsParser.parse(html: page.html, url: page.finalURL).isNearlyEmpty { refusedCode = 0 }
                if let code = refusedCode {
                    how = code == 0 ? "plain (nearly empty), then hidden web view" : "plain refused (\(code)), then hidden web view"
                    if let html = await previewer.render(url, store: store) { result = .success((html, url)) }
                }
                let seconds = String(format: "%.2f", Date.now.timeIntervalSince(started))
                switch result {
                case .success(let page):
                    let f = LinkFactsParser.parse(html: page.html, url: page.finalURL)
                    if ProcessInfo.processInfo.environment["SAIL_PREVIEW_FETCH_PRICES"] != nil {
                        let text = LinkFactsParser.readableText(page.html, limit: 60_000)
                        print("[preview-fetch] labelled: " + LinkFactsParser.matches(#".{0,40}\b(?:From|Price|Now|Starting at)\s*:?\s*[$€£]\s?\d[\d,.]*.{0,25}"#, in: text, limit: 12).joined(separator: " ‖ "))
                    }
                    print("[preview-fetch] \(url.host() ?? "") \(seconds) s via \(how), \(page.html.utf8.count) B: kind \(f.kind.rawValue) | \(f.kind == .product ? f.productName : f.title) | price \(f.price) | list \(f.listPrice) | \(f.discount) | \(f.availability) | \(f.rating) | text \(f.text.count) chars")
                    if ProcessInfo.processInfo.environment["SAIL_PREVIEW_FETCH_MODEL"] != nil {
                        print("[preview-fetch]   description: \(f.description.prefix(160)) | worth summarizing \(Self.worthSummarizing(f))")
                        let asked = Date.now
                        let reply = await LocalModel.shared.previewBullets(
                            text: f.description.isEmpty ? f.text : f.description + "\n" + f.text, facts: f.promptLines,
                            title: f.title, site: f.site, product: f.kind == .product && !f.price.isEmpty, modelFile: settings.tabNamingModel,
                            engine: settings.localModelEngine) { _ in true }
                        print("[preview-fetch]   model \(String(format: "%.1f", Date.now.timeIntervalSince(asked))) s:\n" + (reply ?? "(no answer)"))
                    }
                case .failure(let failure):
                    print("[preview-fetch] \(url.host() ?? "") \(seconds) s via \(how): failed, \(failure.message)")
                }
            }
            fflush(stdout)
            exit(0)
        }
    }

    // MARK: Design renders

    /// The Peek (with a stand-in page) and the preview card, light and dark, as PNGs in `directory`.
    func runPeekRender(into directory: String) {
        Task { @MainActor in
            let folder = URL(fileURLWithPath: directory, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var written: [String] = []
            @MainActor func render<V: View>(_ name: String, _ view: V) {
                for dark in [false, true] {
                    NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    let scheme: ColorScheme = dark ? .dark : .light
                    let renderer = ImageRenderer(content: view.environment(self).environment(\.colorScheme, scheme))
                    renderer.scale = 2
                    guard let image = renderer.cgImage,
                          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { continue }
                    let file = folder.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
                    try? png.write(to: file)
                    written.append(file.lastPathComponent)
                }
            }
            let tab = makeTab(url: URL(string: "https://www.physicsclassroom.com/class/momentum")!, in: space)
            tab.title = "Momentum and Its Conservation"
            tab.canGoBack = true
            let window = CGSize(width: 1280, height: 800)
            let size = PeekLayout.size(in: window)
            render("peek", ZStack {
                PeekRenderBackdrop(color: space.color)
                Color.black.opacity(0.22)
                PeekCard(tab: tab) { PeekRenderPage() }
                    .frame(width: size.width, height: size.height)
            }
            .frame(width: window.width, height: window.height))

            @MainActor func card(_ build: (HoverPreview) -> Void) -> some View {
                let preview = HoverPreview(url: URL(string: "https://www.example-shop.com/aeropress-clear")!, anchor: .zero)
                build(preview)
                return HoverPreviewCard(preview: preview).frame(width: HoverPreviewCard.width).padding(28)
                    .background(Color(nsColor: .controlBackgroundColor))
            }
            let product = LinkFactsParser.parse(html: PeekServer.productHTML, url: URL(string: "https://www.example-shop.com/aeropress-clear")!)
            render("preview-product", card { preview in
                preview.facts = product
                preview.bullets = ["Clear Tritan body, brews 1–3 cups in about a minute",
                                   "Includes 100 paper filters and a stirrer",
                                   "Ships free over $35; 30-day returns"]
                preview.summarized = true
                preview.phase = .done
            })
            render("preview-product-streaming", card { preview in
                preview.facts = product
                preview.bullets = ["Clear Tritan body, brews 1–3 cups in about a minute"]
                preview.partial = "Includes 100 paper"
                preview.phase = .summarizing
            })
            var article = LinkFactsParser.parse(html: PeekServer.articleHTML, url: URL(string: "https://notes.example.edu/momentum")!)
            article.byline = "Ms. Rivera · Nov 3, 2026"
            render("preview-article", card { preview in
                preview.facts = article
                preview.summary = "Explains momentum as mass in motion and how it's conserved when objects collide."
                preview.bullets = ["Momentum is mass times velocity and is a vector",
                                   "Total momentum is conserved when no outside force acts",
                                   "Worked example: two carts on an air track"]
                preview.summarized = true
                preview.phase = .done
            })
            render("preview-loading", card { preview in preview.phase = .fetching })
            render("preview-failed", card { preview in
                var facts = LinkFacts()
                facts.site = "example.com"
                facts.title = "example.com"
                preview.facts = facts
                preview.phase = .failed("The site didn't answer in time")
            })
            print("[peek-render] wrote \(written.count) files: \(written.joined(separator: ", "))")
            fflush(stdout)
            exit(0)
        }
    }
}

/// The browser behind the Peek in the design render: a sidebar and a page, drawn flat.
private struct PeekRenderBackdrop: View {
    let color: Color
    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(0..<9, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(index == 2 ? 0.14 : 0.06)).frame(height: 26)
                }
                Spacer()
            }
            .frame(width: 220)
            .padding(.top, 40)
            RoundedRectangle(cornerRadius: Layout.pageCorner, style: .continuous).fill(Color(nsColor: .textBackgroundColor))
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Unit 4: Momentum").font(.system(size: 26, weight: .bold))
                        ForEach(0..<6, id: \.self) { _ in Text("Read the linked notes before Thursday's lab. ").foregroundStyle(.secondary) }
                    }
                    .padding(40)
                }
        }
        .padding(8)
        .background(color.opacity(0.22))
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// A stand-in page inside the Peek for the design render (a real web view can't be drawn there).
private struct PeekRenderPage: View {
    var body: some View {
        Rectangle().fill(Color(nsColor: .textBackgroundColor))
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Momentum and Its Conservation").font(.system(size: 30, weight: .bold, design: .serif))
                    Text("Lesson 1 · The Impulse–Momentum Change Theorem").foregroundStyle(.secondary)
                    ForEach(0..<7, id: \.self) { index in
                        Text("Momentum can be defined as “mass in motion.” All objects have mass, so if an object is moving, it has momentum, its mass in motion. The amount of momentum depends on how much stuff is moving and how fast.")
                            .font(.system(size: 15, design: .serif))
                            .opacity(index == 6 ? 0.4 : 1)
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(48)
            }
    }
}

/// The test site (loopback only).
final class PeekServer: @unchecked Sendable {
    private let listener: NWListener
    private var ready = false
    private(set) var modelRequests = 0
    private(set) var lastModelRequest = ""
    private(set) var productFetches = 0
    private(set) var productCookie = ""
    private(set) var logoutFetches = 0
    private(set) var streamedPieces = 0
    private(set) var blockedPlain = 0
    private(set) var blockedBrowser = 0
    private var held: [NWConnection] = []

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async -> UInt16? {
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            self?.receive(on: connection, buffer: Data())
        }
        return await withCheckedContinuation { (done: CheckedContinuation<UInt16?, Never>) in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.ready else { return }
                switch state {
                case .ready: self.ready = true; done.resume(returning: self.listener.port?.rawValue)
                case .failed, .cancelled: self.ready = true; done.resume(returning: nil)
                default: break
                }
            }
            listener.start(queue: .main)
        }
    }

    func stop() {
        held.forEach { $0.cancel() }
        listener.cancel()
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, _ in
            guard let self else { return }
            let buffer = buffer + (data ?? Data())
            let text = String(decoding: buffer, as: UTF8.self)
            if let headerEnd = text.range(of: "\r\n\r\n") {
                let length = text[..<headerEnd.lowerBound].split(separator: "\r\n")
                    .first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                if text.utf8.count - text[..<headerEnd.upperBound].utf8.count >= length || done {
                    self.answer(text, on: connection)
                    return
                }
            }
            if done { connection.cancel() } else { self.receive(on: connection, buffer: buffer) }
        }
    }

    private func answer(_ request: String, on connection: NWConnection) {
        let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let send = { (response: Data) in
            connection.send(content: response, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        }
        switch path.split(separator: "?").first.map(String.init) ?? path {
        case "/start":
            send(Self.reply("200 OK", "Content-Type: text/html; charset=utf-8\r\nSet-Cookie: sid=peek123; Path=/\r\n", Data(Self.startHTML.utf8)))
        case "/article":
            send(Self.html(Self.articleHTML))
        case "/article2":
            send(Self.html("<!doctype html><title>Second Page</title><p>The next page.</p>"))
        case "/product":
            productFetches += 1
            productCookie = request.split(separator: "\r\n").first { $0.lowercased().hasPrefix("cookie:") }.map(String.init) ?? ""
            send(Self.html(Self.productHTML))
        case "/big":
            send(Self.html(Self.productHTML.replacingOccurrences(of: "</main>", with: "<div hidden>" + String(repeating: "x", count: 1_500_000) + "</div></main>")))
        case "/blocked":
            // WebKit sends Sec-Fetch-Mode with a page load; a plain URLSession request doesn't.
            if request.lowercased().contains("sec-fetch-mode:") {
                blockedBrowser += 1
                send(Self.html(Self.productHTML))
            } else {
                blockedPlain += 1
                send(Self.reply("403 Forbidden", "Content-Type: text/html\r\n", Data("<title>Pardon Our Interruption</title>".utf8)))
            }
        case "/bare":
            send(Self.html(Self.bareHTML))
        case "/logout":
            logoutFetches += 1
            send(Self.html("<p>Signed out.</p>"))
        case "/hang":
            held.append(connection)  // never answered
        case "/v1/chat/completions":
            modelRequests += 1
            lastModelRequest = request
            stream(on: connection, page: request.contains("Summary: one sentence"))
        default:
            send(Self.reply("404 Not Found", ""))
        }
    }

    /// The gateway's streamed answer (OpenAI's format): `data:` lines, a few words at a time, with
    /// a keepalive comment first and `[DONE]` last.
    private func stream(on connection: NWConnection, page: Bool) {
        let header = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n: keepalive\n\n"
        connection.send(content: Data(header.utf8), completion: .contentProcessed { _ in })
        let pieces = page
            ? ["Summary: Spinach leaf", " disks float as they fill with oxygen.\n", "- Stream bullet one\n- Stream", " bullet two\n", "- Stream bullet three\n"]
            : ["- Stream bullet", " one\n- Stream", " bullet two\n", "- Stream bullet three\n"]
        for (index, piece) in pieces.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08 * Double(index + 1)) { [weak self] in
                let chunk: [String: Any] = ["choices": [["index": 0, "delta": ["content": piece]]]]
                let json = String(decoding: (try? JSONSerialization.data(withJSONObject: chunk)) ?? Data(), as: UTF8.self)
                connection.send(content: Data("data: \(json)\n\n".utf8), completion: .contentProcessed { _ in })
                self?.streamedPieces += 1
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08 * Double(pieces.count + 1)) {
            connection.send(content: Data("data: [DONE]\n\n".utf8), isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    private static func reply(_ status: String, _ headers: String, _ body: Data = Data()) -> Data {
        Data("HTTP/1.1 \(status)\r\n\(headers)Content-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
    }

    private static func html(_ body: String) -> Data {
        reply("200 OK", "Content-Type: text/html; charset=utf-8\r\n", Data(body.utf8))
    }

    static let longText = String(repeating: "Momentum is the product of mass and velocity, and in a closed system the total momentum before a collision equals the total after it. ", count: 6)

    static let startHTML = """
        <!doctype html><title>Links</title>
        <a id="plain" href="/article">Article</a>
        <a id="handled" href="/article">Handled</a>
        <a id="blank" target="_blank" href="/article">New window</a>
        <a id="product" href="/product">Product</a>
        <a id="bare" href="/bare">Bare</a>
        <a id="big" href="/big">Big</a>
        <a id="blocked" href="/blocked">Blocked</a>
        <a id="hang" href="/hang">Hang</a>
        <a id="logout" href="/account/logout">Sign out</a>
        <a id="othersite" href="#">Other site</a>
        <script>
          document.getElementById('othersite').href = 'http://localhost:' + location.port + '/article';
          document.getElementById('handled').addEventListener('click', (e) => {
            if (e.shiftKey) { e.preventDefault(); window.handledShiftClicks = (window.handledShiftClicks || 0) + 1; }
          });
        </script>
        """

    static let articleHTML = """
        <!doctype html><html><head><title>Momentum | Physics Notes</title>
        <meta property="og:title" content="Momentum and Collisions">
        <meta property="og:site_name" content="Physics Notes">
        <meta property="og:description" content="How momentum is conserved in collisions, with worked examples.">
        </head><body><article><h1>Momentum and Collisions</h1><p>\(longText)</p>
        <a id="next" href="/article2">Next page</a></article></body></html>
        """

    static let productHTML = """
        <!doctype html><html><head><title>AeroPress Clear | Shop</title>
        <script type="application/ld+json">
        {"@context": "https://schema.org", "@graph": [
          {"@type": "BreadcrumbList", "itemListElement": []},
          {"@type": "Product", "name": "AeroPress Clear Coffee Maker", "brand": {"@type": "Brand", "name": "AeroPress"},
           "description": "A clear, shatterproof coffee press.",
           "aggregateRating": {"@type": "AggregateRating", "ratingValue": "4.82", "reviewCount": "1234"},
           "offers": {"@type": "Offer", "price": "39.95", "priceCurrency": "USD", "availability": "https://schema.org/InStock",
             "priceSpecification": [{"@type": "UnitPriceSpecification", "priceType": "https://schema.org/ListPrice", "price": 49.95, "priceCurrency": "USD"}]}}
        ]}
        </script></head><body><main><h1>AeroPress Clear Coffee Maker</h1><p>\(longText)</p></main></body></html>
        """

    static let bareHTML = """
        <html><body><p>Spinach leaf disks float as photosynthesis fills them with oxygen. \(longText)</p></body></html>
        """
}
