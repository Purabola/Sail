import AppKit
import Foundation
import Network
import PDFKit
import WebKit

// Tab auto-naming (PLAN.md 59; run from `runSelfTest`, alone with SAIL_TAB_NAMING_TEST=1). A local
// server stands in for Schoology: a materials page (titled "Schoology", with the assignment's
// heading) whose links open in new tabs: a PDF with Title metadata, an attachment PDF named only by
// its Content-Disposition, pages titled "Schoology" and "document.pdf", and a page with a real
// title. Another page off "Schoology" leaves only the model, which is a mock endpoint here
// (SAIL_TAB_NAMING_REAL=1 also asks the real local model once). Never the real Schoology.
extension Browser {
    func runTabNamingSelfTest(_ check: (Bool, String) -> Void) async {
        // 1. The rules on their own.
        let useless = ["Schoology", "app.schoology.com", "document.pdf", "8f3a9c21e0b7", "Untitled", "",
                       "Download.pdf", "Viewer", "https://app.schoology.com/x"]
        let fine = ["Unit 4 Review Packet", "Momentum Lab - Google Docs", "Sign in – Google Accounts", "YouTube"]
        check(useless.allSatisfy { TabNaming.isUseless($0, url: URL(string: "https://app.schoology.com/x")) }
              && fine.allSatisfy { !TabNaming.isUseless($0, url: URL(string: "https://app.schoology.com/x")) },
              "tab names: useless titles are told from real ones (useless: \(useless.filter { !TabNaming.isUseless($0, url: URL(string: "https://app.schoology.com/x")) }), fine: \(fine.filter { TabNaming.isUseless($0, url: URL(string: "https://app.schoology.com/x")) }))")
        let cleaned = [TabNaming.cleanFileName("Unit_4_Lab_Instructions (1).pdf"), TabNaming.cleanFileName("chem-lab-safety.docx"),
                       TabNaming.cleanFileName("document.pdf"), TabNaming.cleanFileName("Scan 0042.pdf"), TabNaming.cleanFileName("5f3a9c0e21.pdf"),
                       TabNaming.nameFromPDFTitle("Microsoft Word - Momentum_Notes.docx"), TabNaming.nameFromLinkText("Download"),
                       TabNaming.firstHeading(in: "Name ________ Date ____ Period __\nAP Physics 1 Unit 4 Review\n1. A block…"),
                       TabNaming.cleanModelReply("<think></think>Title: \"Photosynthesis Lab Report.\"\nmore"),
                       TabDelegate.filename(fromDisposition: "attachment; filename*=UTF-8''Unit%204%20Notes.pdf; filename=\"x.pdf\""),
                       TabDelegate.filename(fromDisposition: "inline; filename=\"Worksheet 3.pdf\"")]
        let expected: [String?] = ["Unit 4 Lab Instructions", "chem lab safety", nil, nil, nil, "Momentum Notes", nil,
                                   "AP Physics 1 Unit 4 Review", "Photosynthesis Lab Report", "Unit 4 Notes.pdf", "Worksheet 3.pdf"]
        check(cleaned == expected, "tab names: file names, PDF titles, headings, link text and model replies are tidied (got \(cleaned))")
        check(!LocalModel.isLocal(URL(string: "http://example.com:11434")!) && !LocalModel.isLocal(URL(string: "https://127.0.0.1:1")!)
              && LocalModel.isLocal(URL(string: "http://127.0.0.1:8080")!),
              "tab names: the model is only ever asked on this Mac (loopback, plain http)")
        let names = ["qwen3.5-4b-4bit", LocalModel.defaultModel, "other:1b"]
        check(LocalModel.pick(names, preferred: "") == LocalModel.defaultModel && LocalModel.pick(names, preferred: "other:1b") == "other:1b"
              && LocalModel.pick(names, preferred: "Qwen_Qwen3.5-2B-Q4_K_M.gguf") == LocalModel.defaultModel
              && LocalModel.pick(names, preferred: "nemotron-3.5-bolt:e4b-nvfp4") == LocalModel.defaultModel && LocalModel.pick(["other:1b"], preferred: "") == nil,
              "tab names: the chosen model is used, else the default; an old .gguf or Ollama choice is ignored")
        let piece = LocalModel.streamEvent(#"data: {"choices":[{"delta":{"content":"Hi"}}]}"#)
        let last = LocalModel.streamEvent(#"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#)
        let reasoning = LocalModel.streamEvent(#"data: {"choices":[{"delta":{"reasoning_content":"hmm"}}]}"#)
        check(piece?.text == "Hi" && piece?.done == false && last?.done == true && reasoning?.text == ""
              && LocalModel.streamEvent("data: [DONE]")?.done == true && LocalModel.streamEvent(": keepalive") == nil
              && !LocalModel.usableModels.contains("qwen3.6-35b-4bit") && !LocalModel.usableModels.contains("qwen3.8-27b-4bit"),
              "tab names: the model's stream is read (text, end, keepalives, no reasoning); the large models aren't offered")

        // 2. Tabs opened from links on a local "Schoology".
        guard let server = try? TabNamingServer(), let port = await server.start() else {
            check(false, "tab names: the local test server starts")
            return
        }
        defer { server.stop() }
        TabNaming.testSchoologyHosts = ["127.0.0.1"]
        let model = LocalModel.shared
        let savedEndpoint = model.testEndpoint
        let savedSettings = (settings.tabAutoNaming, settings.tabNamingUsesModel)
        model.testEndpoint = URL(string: "http://127.0.0.1:\(port)")
        model.resetForTest()
        settings.tabAutoNaming = true
        settings.tabNamingUsesModel = true
        tabNameCache = [:]
        defer {
            TabNaming.testSchoologyHosts = []
            model.testEndpoint = savedEndpoint
            model.resetForTest()
            (settings.tabAutoNaming, settings.tabNamingUsesModel) = savedSettings
            tabNameCache = [:]
        }

        let schoology = open(URL(string: "http://127.0.0.1:\(port)/course/1/materials")!)
        let plain = open(URL(string: "http://localhost:\(port)/plain")!)
        var opened: [Tab] = []
        defer {
            for tab in opened + [schoology, plain] { close(tab, discard: true) }
        }
        func loaded(_ tab: Tab) async {
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(150))
                if tab.webView?.isLoading == false, tab.webView?.url != nil { break }
            }
        }
        await loaded(schoology)
        await loaded(plain)
        /// Hovers the link (as the mouse would: the page script reports its text) and clicks it;
        /// returns the tab it opened.
        func click(_ id: String, in source: Tab) async -> Tab? {
            select(source)
            try? await Task.sleep(for: .milliseconds(200))
            let before = Set(allTabs.map(ObjectIdentifier.init))
            _ = try? await source.webView?.callAsyncJavaScript("""
                const a = document.getElementById(id);
                a.dispatchEvent(new MouseEvent('mouseover', { bubbles: true }));
                await new Promise(r => setTimeout(r, 150));
                a.click();
                """, arguments: ["id": id], contentWorld: .page)
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(100))
                if let tab = allTabs.first(where: { !before.contains(ObjectIdentifier($0)) }) {
                    opened.append(tab)
                    return tab
                }
            }
            return nil
        }
        /// Waits for the tab's sidebar title to become `title` (or gives up after ~6 s).
        func title(of tab: Tab?, becomes title: String, seconds: Double = 6) async -> String {
            for _ in 0..<Int(seconds * 10) {
                if tab?.displayTitle == title { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return tab.map { "\($0.displayTitle) [\($0.autoTitleSource?.rawValue ?? "page title")]" } ?? "no tab opened"
        }

        let pdf = await click("pdfmeta", in: schoology)
        let pdfTitle = await title(of: pdf, becomes: "Momentum Review Packet")
        check(pdf?.displayTitle == "Momentum Review Packet",
              "tab names: a PDF with an id for a name is named from its Title metadata (got \(pdfTitle))")

        let attachment = await click("attach", in: schoology)
        let attachmentTitle = await title(of: attachment, becomes: "Unit 4 Lab Instructions")
        check(attachment?.displayTitle == "Unit 4 Lab Instructions" && attachment?.autoTitleSource == .filename && attachment?.isPDF == true,
              "tab names: an attachment PDF (no title inside) is named from its Content-Disposition file name and shown in the tab (got \(attachmentTitle), pdf \(attachment?.isPDF ?? false))")

        let linked = await click("linked", in: schoology)
        let linkedTitle = await title(of: linked, becomes: "Conservation of Energy Notes")
        check(linked?.displayTitle == "Conservation of Energy Notes" && linked?.autoTitleSource == .linkText && linked?.title == "Schoology",
              "tab names: a page titled \"Schoology\" is named from the link you clicked (got \(linkedTitle))")

        let generic = await click("generic", in: schoology)
        let genericTitle = await title(of: generic, becomes: "Unit 4: Momentum")
        check(generic?.displayTitle == "Unit 4: Momentum" && generic?.autoTitleSource == .openerName,
              "tab names: a \"document.pdf\" page from a \"Download\" link is named after the Schoology assignment it came from (got \(genericTitle))")

        let good = await click("good", in: schoology)
        _ = await title(of: good, becomes: "Real Article Title")
        try? await Task.sleep(for: .milliseconds(500))
        check(good?.displayTitle == "Real Article Title" && good?.autoTitle == nil,
              "tab names: a page with a real title keeps it (got \(good?.displayTitle ?? "no tab"), auto \(good?.autoTitle ?? "none"))")

        // Renamed by hand while loading (a slow page): never renamed by Sail.
        let slow = await click("slow", in: schoology)
        if let slow { rename(slow, to: "My Own Name") }
        try? await Task.sleep(for: .seconds(2.5))
        check(slow?.displayTitle == "My Own Name" && slow?.autoTitle == nil,
              "tab names: a tab you renamed is never renamed (got \(slow?.displayTitle ?? "no tab"), auto \(slow?.autoTitle ?? "none"))")

        // Use Page Title undoes it; another page in the tab shows its own title.
        if let linked { usePageTitle(linked) }
        let undone = linked?.displayTitle
        let undoneRecord = linked?.record.autoTitle
        generic?.load(URL(string: "http://127.0.0.1:\(port)/article")!)
        _ = await title(of: generic, becomes: "Real Article Title")
        check(undone == "Schoology" && undoneRecord == nil && generic?.displayTitle == "Real Article Title" && generic?.autoTitle == nil,
              "tab names: Use Page Title goes back to the page's title; going to another page drops the name (got \(undone ?? "-"), then \(generic?.displayTitle ?? "-"))")

        // Saved with the tab, and back after a relaunch.
        let saved = attachment.map { Tab(record: $0.record, browser: self, makeConfiguration: { WKWebViewConfiguration() }) }
        check(saved?.displayTitle == "Unit 4 Lab Instructions" && saved?.autoTitleSource == .filename,
              "tab names: an automatic name is saved with the tab (got \(saved?.displayTitle ?? "-"))")

        // The model: only when the rules have nothing (a "Viewer" page from a "View" link, not on Schoology).
        let callsBefore = server.modelRequests
        let modelTab = await click("model", in: plain)
        let modelTitle = await title(of: modelTab, becomes: "Photosynthesis Lab Report")
        let prompt = server.lastModelRequest
        check(modelTab?.displayTitle == "Photosynthesis Lab Report" && modelTab?.autoTitleSource == .model
              && server.modelRequests == callsBefore + 1 && prompt.contains("chloroplasts") && prompt.contains("enable_thinking"),
              "tab names: when the rules find nothing, the local model names the page from its text (got \(modelTitle), \(server.modelRequests - callsBefore) request(s))")
        // Named rule tabs never asked the model, and the same page isn't asked twice.
        let again = await model.title(forText: "Photosynthesis in chloroplasts…", site: "localhost",
                                      url: TabNaming.key(modelTab?.url) ?? "", modelFile: "")
        check(again == "Photosynthesis Lab Report" && server.modelRequests == callsBefore + 1,
              "tab names: the model is asked once per page, and not at all when the rules found a name (\(server.modelRequests) request(s) in all)")

        // Switched off: no names at all.
        settings.tabAutoNaming = false
        let off = await click("linked2", in: schoology)
        try? await Task.sleep(for: .seconds(1.5))
        check(off != nil && off?.autoTitle == nil && off?.displayTitle == "Schoology",
              "tab names: with the Settings switch off, tabs keep their page titles (got \(off?.displayTitle ?? "no tab"))")
        settings.tabAutoNaming = true

        // A model that never answers is given up on after the time limit (shortened here).
        if let hanging = try? CannedServer(status: 0, contentType: "application/json"), let hangPort = await hanging.start() {
            model.testEndpoint = URL(string: "http://127.0.0.1:\(hangPort)")
            let savedTimeout = model.timeout
            model.timeout = 2
            defer { model.timeout = savedTimeout }
            let started = Date.now
            let none = await model.title(forText: "Some text about cells and mitochondria", site: "x", url: "http://x/hang", modelFile: "")
            let waited = Date.now.timeIntervalSince(started)
            hanging.stop()
            check(none == nil && waited < 3.5 && waited > 1, "tab names: a model that doesn't answer is given up on at the limit (waited \(String(format: "%.1f", waited)) s)")
            model.testEndpoint = URL(string: "http://127.0.0.1:\(port)")
        }

        // The real thing, once, only when asked (the gateway, on this Mac).
        if ProcessInfo.processInfo.environment["SAIL_TAB_NAMING_REAL"] != nil {
            model.testEndpoint = nil
            model.resetForTest()
            await model.refresh()
            print("[selftest] model: \(model.summary(preferred: ""))")
            let started = Date.now
            let first = await model.title(forText: "AP Physics 1 Unit 4 Review Packet\nName: ____ Period: __\n1. A 2.0 kg block slides down a frictionless incline…",
                                          site: "app.schoology.com", url: "http://real/1", modelFile: "")
            let cold = Date.now.timeIntervalSince(started)
            let warmStart = Date.now
            let second = await model.title(forText: "Lab: Conservation of Momentum\nPurpose: To determine whether momentum is conserved in collisions between carts on a track.",
                                           site: "drive.google.com", url: "http://real/2", modelFile: "")
            let warm = Date.now.timeIntervalSince(warmStart)
            print("[selftest] model answers: \(first ?? "nil") (\(String(format: "%.1f", cold)) s with start-up), \(second ?? "nil") (\(String(format: "%.1f", warm)) s)")
            check(first != nil && second != nil && warm < 3.5, "tab names: the real local model names pages (\(first ?? "nil"); \(second ?? "nil"))")
        }
    }
}

/// The test's "Schoology" pages and files, and a stand-in model endpoint (OpenAI chat format).
/// Runs on the main queue.
final class TabNamingServer: @unchecked Sendable {
    private let listener: NWListener
    private var ready = false
    private(set) var modelRequests = 0
    private(set) var lastModelRequest = ""

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)  // loopback only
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

    func stop() { listener.cancel() }

    /// Reads the whole request (a POST's body too), then answers.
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
        if path.hasPrefix("/slow") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { send(Self.respond(to: path)) }
            return
        }
        if path == "/v1/chat/completions" {
            modelRequests += 1
            lastModelRequest = request
            let reply: [String: Any] = ["choices": [["index": 0, "message": ["role": "assistant", "content": "Title: \"Photosynthesis Lab Report.\""]]]]
            send(Self.reply("200 OK", "Content-Type: application/json\r\n", (try? JSONSerialization.data(withJSONObject: reply)) ?? Data()))
            return
        }
        send(Self.respond(to: path))
    }

    /// A one-page PDF, with Title metadata or without.
    static func pdf(title: String?) -> Data {
        let document = PDFDocument()
        let image = NSImage(size: NSSize(width: 300, height: 200), flipped: false) { rect in
            NSColor.systemIndigo.setFill()
            rect.fill()
            return true
        }
        if let page = PDFPage(image: image) { document.insert(page, at: 0) }
        if let title { document.documentAttributes = [PDFDocumentAttribute.titleAttribute: title] }
        return document.dataRepresentation() ?? Data()
    }

    private static func reply(_ status: String, _ headers: String, _ body: Data = Data()) -> Data {
        Data("HTTP/1.1 \(status)\r\n\(headers)Content-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
    }

    private static func page(_ title: String, _ body: String) -> Data {
        reply("200 OK", "Content-Type: text/html; charset=utf-8\r\n",
              Data("<!doctype html><title>\(title)</title><body>\(body)</body>".utf8))
    }

    private static func respond(to path: String) -> Data {
        switch path.split(separator: "?").first.map(String.init) ?? path {
        case "/course/1/materials":  // the "Schoology" page the links are on
            return page("Schoology", """
                <div id="center-top"><h2 class="page-title">Unit 4: Momentum</h2></div>
                <a id="pdfmeta" target="_blank" href="/files/8f3a9c21e0b7.pdf">8f3a9c21e0b7.pdf</a>
                <a id="attach" target="_blank" href="/attachment/987654">Attachment</a>
                <a id="linked" target="_blank" href="/view/5f3a9c0e21">Conservation of Energy Notes</a>
                <a id="linked2" target="_blank" href="/view/5f3a9c0e22">Conservation of Energy Notes</a>
                <a id="generic" target="_blank" href="/view/77341209">Download</a>
                <a id="good" target="_blank" href="/article">Read this</a>
                <a id="slow" target="_blank" href="/slow/viewer">Slow Handout</a>
                """)
        case "/plain":
            return page("Class links", #"<a id="model" target="_blank" href="/view/41d2e8">View</a>"#)
        case "/files/8f3a9c21e0b7.pdf":  // shown in the tab as is
            return reply("200 OK", "Content-Type: application/pdf\r\n", pdf(title: "Momentum Review Packet"))
        case "/attachment/987654":  // an attachment PDF: only its Content-Disposition names it
            return reply("200 OK", "Content-Type: application/pdf\r\nContent-Disposition: attachment; filename=\"Unit_4_Lab_Instructions.pdf\"\r\n",
                         pdf(title: nil))
        case "/view/5f3a9c0e21", "/view/5f3a9c0e22":
            return page("Schoology", "<p>Notes.</p>")
        case "/view/77341209":
            return page("document.pdf", "<p>A file.</p>")
        case "/slow/viewer":
            return page("Schoology", "<p>Slow.</p>")
        case "/article":
            return page("Real Article Title", "<p>Words.</p>")
        case "/view/41d2e8":
            return page("Viewer", """
                <h3>Lab 6</h3><p>Photosynthesis happens in the chloroplasts of plant cells. In this lab you will measure
                the rate of oxygen production by spinach leaf disks under different light intensities and record your
                observations in the data table.</p>
                """)
        default:
            return reply("404 Not Found", "")
        }
    }
}
