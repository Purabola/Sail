import SwiftUI
import AppKit

// SAIL_RENDER_REDESIGN=<dir>: draws Sail's surfaces (the main window in two Spaces, the command bar,
// every Settings page, the editors, the other windows and the small bars and pills) into <dir> as
// PNGs, light and dark, at 2×, from made-up data, then quits. For comparing a visual redesign:
// it renders the real views by type, so the same hook gives the "before" and "after" pictures.
// Only with SAIL_STATE_DIR (the made-up tabs, history and downloads go into that throwaway folder).
//
// Most surfaces are drawn through an offscreen window (never ordered in, never key), because
// ImageRenderer can't draw AppKit-backed views (text fields, toggles, pickers, forms, hover
// backgrounds). Web pages don't draw at all: the tabs stay asleep, so the page area shows Sail's
// placeholder.

extension Browser {
    func runRedesignRender(into directory: String) {
        Task { @MainActor in
            guard store.isTestStore else {
                print("[redesign-render] FAILED needs SAIL_STATE_DIR=<empty dir>: it adds made-up tabs, history and downloads")
                fflush(stdout)
                exit(1)
            }
            // Nothing here may reach the real Keychain's Gmail sign-in.
            gmail.store = .memory()
            let renderer = RedesignRenderer(browser: self, folder: URL(fileURLWithPath: directory, isDirectory: true))
            try? await Task.sleep(for: .milliseconds(600))  // let launch settle
            await renderRedesignSurfaces(renderer)
            print("[redesign-render] wrote \(renderer.written) files to \(renderer.folder.path)")
            for name in renderer.failed { print("[redesign-render] FAILED \(name)") }
            fflush(stdout)
            exit(0)
        }
    }

    // MARK: Sample data

    /// Two Spaces with pinned tabs (one folder each) and Today tabs, all asleep. Returns them.
    private func setUpRedesignSample() -> (school: Space, personal: Space) {
        let school = spaces[0]
        let personal = spaces.count > 1 ? spaces[1] : newSpace()
        editingSpaceID = nil
        school.name = "School"
        school.icon = SpaceSymbol.from("graduationcap")
        school.colorHex = "#2A9D8F"
        school.showsFocusStart = true
        school.profile.name = "School"
        personal.name = "Personal"
        personal.icon = SpaceSymbol.from("house")
        personal.colorHex = "#E07A3F"
        personal.showsFocusStart = false
        if personal.profile !== school.profile { personal.profile.name = "Personal" }

        func tab(_ address: String, _ title: String, minutesAgo: Double, in space: Space, pinned: Bool = false) -> Tab {
            let tab = makeTab(url: URL(string: address)!, in: space)
            tab.title = title
            tab.lastActive = .now.addingTimeInterval(-minutesAgo * 60)
            if pinned { tab.pinnedURL = tab.url }
            return tab
        }

        school.pinned = [
            .tab(tab("https://district.schoology.com/home", "Home | Schoology", minutesAgo: 30, in: school, pinned: true)),
            .tab(tab("https://mail.google.com/mail/u/0/#inbox", "Inbox - Gmail", minutesAgo: 90, in: school, pinned: true)),
            .tab(tab("https://calendar.google.com/calendar/r/week", "Google Calendar - Week", minutesAgo: 300, in: school, pinned: true)),
            .folder(Folder(name: "AP Physics 1", items: [
                .tab(tab("https://district.schoology.com/course/7421/materials", "AP Physics 1 - Materials", minutesAgo: 60, in: school, pinned: true)),
                .tab(tab("https://www.physicsclassroom.com/class/momentum", "Momentum and Its Conservation", minutesAgo: 600, in: school, pinned: true)),
            ])),
        ]
        let docs = tab("https://docs.google.com/document/d/1APP1lab6/edit", "APP1 Lab 6 Analysis - Google Docs", minutesAgo: 1, in: school)
        school.today = [
            docs,
            tab("https://www.desmos.com/calculator/unitcircle", "Unit Circle | Desmos", minutesAgo: 12, in: school),
            tab("https://www.chiefdelphi.com/t/swerve-module-thread/451209", "Swerve module thread - Technical - Chief Delphi", minutesAgo: 45, in: school),
            tab("https://district.schoology.com/attachment/2231/Projectile%20Motion%20Lab.pdf", "Projectile Motion Lab.pdf", minutesAgo: 80, in: school),
            tab("https://www.khanacademy.org/math/precalculus/trig-identities", "Trig identities | Khan Academy", minutesAgo: 140, in: school),
        ]
        school.selectedTabID = docs.id

        personal.pinned = [
            .tab(tab("https://www.youtube.com/", "YouTube", minutesAgo: 200, in: personal, pinned: true)),
            .tab(tab("https://github.com/", "GitHub", minutesAgo: 400, in: personal, pinned: true)),
            .folder(Folder(name: "Espresso Scale", items: [
                .tab(tab("https://docs.kicad.org/9.0/en/pcbnew/pcbnew.html", "PCB Editor | KiCad 9.0", minutesAgo: 900, in: personal, pinned: true)),
                .tab(tab("https://www.digikey.com/en/products/filter/load-cells/", "Load Cells | DigiKey", minutesAgo: 1200, in: personal, pinned: true)),
            ])),
        ]
        let printables = tab("https://www.printables.com/model/voron-micron", "Voron Micron by Voron Design | Printables", minutesAgo: 3, in: personal)
        personal.today = [
            printables,
            tab("https://www.reddit.com/r/3Dprinting/", "r/3Dprinting", minutesAgo: 20, in: personal),
            tab("https://cad.onshape.com/documents/robot-arm", "Robot Arm v3 | Onshape", minutesAgo: 75, in: personal),
            tab("https://en.wikipedia.org/wiki/Strain_gauge", "Strain gauge - Wikipedia", minutesAgo: 160, in: personal),
        ]
        personal.selectedTabID = printables.id
        currentSpaceID = school.id
        return (school, personal)
    }

    /// History (written to the test store before it's first read, so the days vary) and the Archive.
    private func setUpRedesignHistory(_ school: Space) {
        let now = Date.now
        if histories[school.profile.id] == nil {
            let pages: [(String, String, Double)] = [
                ("https://docs.google.com/document/d/1APP1lab6/edit", "APP1 Lab 6 Analysis - Google Docs", 0.02),
                ("https://www.desmos.com/calculator/unitcircle", "Unit Circle | Desmos", 0.2),
                ("https://www.chiefdelphi.com/t/swerve-module-thread/451209", "Swerve module thread - Technical - Chief Delphi", 0.8),
                ("https://district.schoology.com/home", "Home | Schoology", 1.5),
                ("https://www.khanacademy.org/math/precalculus/trig-identities", "Trig identities | Khan Academy", 2.3),
                ("https://www.physicsclassroom.com/class/momentum", "Momentum and Its Conservation", 26),
                ("https://quizlet.com/chinese-2-unit-4", "Chinese 2 Unit 4 Flashcards | Quizlet", 27),
                ("https://www.wcproducts.com/swerve-x", "Swerve X | WCP", 30),
                ("https://en.wikipedia.org/wiki/Unit_circle", "Unit circle - Wikipedia", 52),
            ]
            let entries = pages.map { History.Entry(url: URL(string: $0.0)!, title: $0.1, visits: 2, lastVisit: now.addingTimeInterval(-$0.2 * 3600)) }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(entries) {
                try? data.write(to: store.directory.appendingPathComponent("history-\(school.profile.id.uuidString).json"))
            }
        }
        archive = [
            ArchiveEntry(id: UUID(), url: URL(string: "https://www.desmos.com/calculator/projectile"), title: "Projectile motion | Desmos",
                         spaceID: school.id, archivedAt: now.addingTimeInterval(-3 * 3600)),
            ArchiveEntry(id: UUID(), url: URL(string: "https://district.schoology.com/assignment/1234567890"), title: "U2 L2 Rampwood | Schoology",
                         spaceID: school.id, archivedAt: now.addingTimeInterval(-5 * 3600)),
            ArchiveEntry(id: UUID(), url: URL(string: "https://www.chiefdelphi.com/t/2026-game-reveal"), title: "2026 game reveal - Chief Delphi",
                         spaceID: school.id, archivedAt: now.addingTimeInterval(-28 * 3600)),
            ArchiveEntry(id: UUID(), url: URL(string: "https://docs.google.com/document/d/1essay/edit"), title: "Lit essay draft - Google Docs",
                         spaceID: school.id, archivedAt: now.addingTimeInterval(-50 * 3600)),
        ]
    }

    // MARK: Surfaces

    private func renderRedesignSurfaces(_ r: RedesignRenderer) async {
        let (school, personal) = setUpRedesignSample()
        setUpRedesignHistory(school)
        let mainSize = CGSize(width: 1180, height: 740)
        func main(_ name: String) {
            r.render(name, width: mainSize.width, height: mainSize.height, chrome: .hiddenTitle, padding: 0) { BrowserView() }
        }

        // The main window.
        currentSpaceID = school.id
        main("main-school")
        currentSpaceID = personal.id
        main("main-personal")
        currentSpaceID = school.id
        sidebarVisible = false
        main("main-sidebar-hidden")
        sidebarVisible = true

        // The command bar: ⌘T with a typed query, then ⌘L in place. No search suggestions (no network).
        let engine = settings.searchEngine
        commandModel.engine = { SearchEngine(id: engine.id, name: engine.name, searchTemplate: engine.searchTemplate, suggestTemplate: "") }
        commandBar = .newTab
        main("command-bar-empty")
        commandModel.type("unit circle")
        main("command-bar")
        commandBar = nil
        commandBar = .editCurrent
        main("command-bar-edit")
        commandBar = nil
        commandModel.engine = { [unowned self] in settings.searchEngine }

        // The Peek over the window (its page is asleep: Sail's placeholder).
        if let peeked = school.today.dropFirst(2).first {
            linkPeek = peeked
            main("peek")
            linkPeek = nil
        }

        // Settings, one page at a time, at the Settings window's page size.
        let pages: [(String, AnyView)] = [
            ("settings-general", AnyView(GeneralSettings())),
            ("settings-search", AnyView(SearchSettings())),
            ("settings-shortcuts", AnyView(ShortcutsSettings())),
            ("settings-focus", AnyView(FocusSettings())),
            ("settings-privacy", AnyView(PrivacySettings())),
            ("settings-passwords", AnyView(PasswordsSettings())),
            ("settings-profiles", AnyView(ProfilesSettings())),
        ]
        for (name, page) in pages {
            r.render(name, chrome: .titled("Settings"), padding: 0) { page }
        }

        // Editors.
        r.render("space-editor", chrome: .none, padding: 0) { SpaceEditor(space: school).background(Color(nsColor: .windowBackgroundColor)) }

        // Windows.
        r.render("history", width: 620, height: 520, chrome: .titled("History"), padding: 0) { HistoryView() }
        r.render("archive", width: 560, height: 520, chrome: .titled("Archive"), padding: 0) { ArchiveView() }
        r.render("passwords", width: 620, height: 480, chrome: .titled("Passwords"), padding: 0) { PasswordsView() }
        let calendar = Calendar.current
        let afternoon = calendar.date(bySettingHour: 15, minute: 10, second: 0, of: .now) ?? .now
        screenTime.replaceLog(screenTimeSample(now: afternoon))
        r.render("screen-time", width: 560, height: 1040, chrome: .titled("Screen Time"), padding: 0) { ScreenTimeView() }
        renderMemory { name, width, view in
            r.render(name, width: width, chrome: .titled("Memory"), padding: 0, snapshot: true) { view }
        }
        currentSpaceID = school.id
        renderArcImport(r)

        // The upload chooser: an image on a private clipboard and three made-up files.
        let uploads = store.directory.appendingPathComponent("Uploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: uploads, withIntermediateDirectories: true)
        let shot = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let uploadPasteboard = NSPasteboard.withUniqueName()
        uploadPasteboard.clearContents()
        uploadPasteboard.setData(shot.representation(using: .png, properties: [:]), forType: .png)
        UploadChooser.testRecents = ["Projectile Motion Lab.pdf", "Screenshot 2026-10-29 at 13.07.18.png", "Chinese presentation script.docx"]
            .map { name in
                let url = uploads.appendingPathComponent(name)
                try? Data("x".utf8).write(to: url)
                return url
            }
        let chooser = UploadChooser(site: "district.schoology.com", filter: UploadFilter(), multiple: false, pasteboard: uploadPasteboard)
        await chooser.load()
        UploadChooser.testRecents = nil
        r.render("upload-chooser", width: 400, chrome: .none) { UploadChooserView(chooser: chooser) }
        uploadPasteboard.releaseGlobally()

        // Small surfaces, over the window's colour.
        guard let selected = school.selectedTab else { return }
        findText = "momentum"
        findFoundMatch = true
        r.render("find-bar", backdrop: .window) { FindBar() }
        findText = "torque"
        findFoundMatch = false
        r.render("find-bar-not-found", backdrop: .window) { FindBar() }
        findText = ""
        findFoundMatch = true
        pdfPageCount = 12
        pageText = "4"
        r.render("page-bar", backdrop: .window) { PageBar() }
        pdfPageCount = nil
        pageText = ""

        toastSymbol = "link"
        toast = "Link copied"
        r.render("toast", width: 360, height: 90, backdrop: .window) { Toast().frame(maxHeight: .infinity, alignment: .bottom) }
        toast = nil
        toastSymbol = "checkmark.circle.fill"

        codeOffer = CodeOffer(tabID: selected.id, found: OneTimeCodes.Found(code: "482913", source: "Messages", from: "Google", date: .now))
        r.render("code-pill", width: 620, backdrop: .window) { CodePill() }
        codeOffer = CodeOffer(tabID: selected.id, found: nil, needsAccess: true)
        r.render("code-pill-access", width: 620, backdrop: .window) { CodePill() }
        codeOffer = nil

        selected.hoveredLink = "https://district.schoology.com/assignment/1234567890/info"
        r.render("link-preview", width: 560, backdrop: .window) { LinkPreview().frame(maxWidth: .infinity, alignment: .leading) }
        selected.hoveredLink = nil

        pendingSave = Passwords.PendingSave(tabID: selected.id, site: "district.schoology.com", username: "student@example.org",
                                            password: "x", isUpdate: false)
        r.render("save-password-bar", width: 820, backdrop: .window) { SavePasswordBar() }
        pendingSave = nil

        let broken = makeTab(url: URL(string: "https://www.reddit.com/r/FRC/")!, in: school)
        broken.loadError = LoadError(status: 429, url: broken.url)
        r.render("load-error", width: 820, height: 520, backdrop: .window) { LoadErrorPage(tab: broken) }
        let offline = makeTab(url: URL(string: "https://www.chiefdelphi.com/latest")!, in: school)
        offline.loadError = LoadError(URLError(.notConnectedToInternet), url: offline.url)
        if offline.loadError != nil {
            r.render("load-error-offline", width: 820, height: 520, backdrop: .window) { LoadErrorPage(tab: offline) }
        }

        // The shift-hover link preview card (PLAN.md 60).
        let productURL = URL(string: "https://www.example-shop.com/aeropress-clear")!
        let product = HoverPreview(url: productURL, anchor: .zero)
        product.facts = LinkFactsParser.parse(html: PeekServer.productHTML, url: productURL)
        product.bullets = ["Clear Tritan body, brews 1–3 cups in about a minute",
                           "Includes 100 paper filters and a stirrer",
                           "Ships free over $35; 30-day returns"]
        product.summarized = true
        product.phase = .done
        r.render("hover-preview", width: HoverPreviewCard.width, backdrop: .window) { HoverPreviewCard(preview: product) }
        let articleURL = URL(string: "https://notes.example.edu/momentum")!
        let article = HoverPreview(url: articleURL, anchor: .zero)
        article.facts = LinkFactsParser.parse(html: PeekServer.articleHTML, url: articleURL)
        article.summary = "Explains momentum as mass in motion and how it's conserved when objects collide."
        article.bullets = ["Momentum is mass times velocity and is a vector",
                           "Total momentum is conserved when no outside force acts"]
        article.summarized = true
        article.phase = .done
        r.render("hover-preview-article", width: HoverPreviewCard.width, backdrop: .window) { HoverPreviewCard(preview: article) }

        // Classes (Dev/ClassProbes.swift): the sidebar section and the editor.
        renderClasses { name, width, height, background, view in
            let file = name == "classes-editor-week" ? "classes-editor" : name
            if background == .none {
                r.render(file, width: width, height: height, chrome: .none, padding: 0) { view.background(Color(nsColor: .windowBackgroundColor)) }
            } else {
                r.render(file, width: width, height: height, backdrop: background) { view }
            }
        }
        currentSpaceID = school.id

        // The Downloads list lives in a popover off the sidebar button (a private view): drawn
        // from the popover the browser window opens, if it has one on screen.
        renderDownloads(r)
    }

    /// File › Import from Arc. Its onAppear reads Arc's real sidebar file, so it's only drawn
    /// with ImageRenderer, and only if ImageRenderer doesn't run onAppear here (checked first).
    private func renderArcImport(_ r: RedesignRenderer) {
        var appeared = false
        let probe = Color.clear.frame(width: 4, height: 4).onAppear { appeared = true }
        _ = ImageRenderer(content: probe).cgImage
        r.settle(0.2)
        guard !appeared else {
            r.fail("arc-import (ImageRenderer runs onAppear, which would read Arc's real data)")
            return
        }
        let tab = { (address: String, title: String) in ArcImport.Tab(url: URL(string: address)!, title: title) }
        var plan = ArcImport()
        var schoolSpace = ArcImport.Space(name: "School", icon: "graduationcap", colorHex: "#2A9D8F", profileKey: "default")
        schoolSpace.pinned = [.tab(tab("https://district.schoology.com/home", "Schoology")),
                              .folder(name: "AP Physics 1", tabs: [tab("https://www.physicsclassroom.com/", "Physics Classroom"),
                                                                   tab("https://www.desmos.com/calculator", "Desmos")])]
        schoolSpace.today = [tab("https://docs.google.com/document/d/1/edit", "APP1 Lab 6 Analysis")]
        var robotics = ArcImport.Space(name: "Robotics", icon: "gearshape.2", colorHex: "#E07A3F", profileKey: "Profile 1")
        robotics.pinned = [.tab(tab("https://www.chiefdelphi.com/", "Chief Delphi"))]
        robotics.today = [tab("https://www.wcproducts.com/", "WCP"), tab("https://cad.onshape.com/", "Onshape")]
        robotics.splits = [[robotics.today[0], robotics.today[1]]]
        plan.spaces = [schoolSpace, robotics]
        plan.skippedEasels = 1
        arcImportPlan = plan
        arcImportError = nil
        arcImportResult = nil
        r.renderImage("arc-import") { ArcImportView() }
        arcImportPlan = nil
    }

    private func renderDownloads(_ r: RedesignRenderer) {
        let folder = downloads.folder.standardizedFileURL.path
        guard folder.hasPrefix(store.directory.standardizedFileURL.path) else {
            r.fail("downloads-list (the downloads folder isn't inside SAIL_STATE_DIR)")
            return
        }
        for name in ["Rampwood data.csv", "Swerve X assembly.step", "Projectile Motion Lab.pdf"] {
            downloads.save(Data("made-up file for the redesign render\n".utf8), suggestedFilename: name, from: [])
        }
        downloads.isShowingList = false
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            downloads.isShowingList = true
            r.settle(0.8)
            let popover = NSApp.windows.first { String(describing: type(of: $0)).contains("Popover") && $0.isVisible }
            if let view = popover?.contentView?.superview ?? popover?.contentView {
                r.capture(view, name: "downloads-list-\(dark ? "dark" : "light")")
            } else {
                r.fail("downloads-list-\(dark ? "dark" : "light") (no popover: the browser window isn't on screen)")
            }
            downloads.isShowingList = false
            r.settle(0.4)
        }
    }
}

/// Draws views into PNGs, light then dark.
@MainActor
final class RedesignRenderer {
    enum Chrome: Equatable {
        /// Just the view.
        case none
        /// A window with a hidden title bar (the browser window): the window buttons over the content.
        case hiddenTitle
        /// A normal titled window.
        case titled(String)
    }

    let browser: Browser
    let folder: URL
    private(set) var written = 0
    private(set) var failed: [String] = []

    init(browser: Browser, folder: URL) {
        self.browser = browser
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func fail(_ name: String) {
        failed.append(name)
        print("[redesign-render] FAILED \(name)")
        fflush(stdout)
    }

    /// Lets SwiftUI and AppKit catch up (layout, observation updates) without leaving this call.
    func settle(_ seconds: Double) {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end {
            RunLoop.current.run(mode: .default, before: end)
        }
    }

    /// Through an offscreen window. Without `height`, the view's own height at `width` (or its
    /// own size without either). `backdrop` puts the view on a coloured backdrop with padding.
    func render<V: View>(_ name: String, width: CGFloat? = nil, height: CGFloat? = nil, chrome: Chrome = .none,
                         backdrop: Browser.Background? = nil, padding: CGFloat = 24, snapshot: Bool = false,
                         @ViewBuilder _ view: () -> V) {
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let scheme: ColorScheme = dark ? .dark : .light
            let sized = AnyView(view().frame(width: width, height: height).fixedSize(horizontal: width == nil, vertical: height == nil))
            let padded: AnyView = backdrop.map { backdrop in
                AnyView(sized.padding(padding).background(backdrop.color(scheme, space: browser.space.color)))
            } ?? AnyView(sized)
            let content = padded
                .environment(browser)
                .environment(\.colorScheme, scheme)
                .environment(\.focusSnapshot, snapshot)
            let savedBrowserWindow = NSWindow.browser
            let savedSidebarFrame = browser.sidebarFrame
            defer {
                NSWindow.browser = savedBrowserWindow
                browser.sidebarFrame = savedSidebarFrame
            }
            let hosting = NSHostingView(rootView: content)
            var size = hosting.fittingSize
            if let width { size.width = width + (backdrop == nil ? 0 : 2 * padding) }
            if let height { size.height = height + (backdrop == nil ? 0 : 2 * padding) }
            guard size.width >= 1, size.height >= 1 else {
                fail("\(name)-\(dark ? "dark" : "light") (no size)")
                continue
            }
            let style: NSWindow.StyleMask = switch chrome {
            case .none: [.borderless]
            case .hiddenTitle: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            case .titled: [.titled, .closable, .miniaturizable, .resizable]
            }
            let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -30_000, y: -30_000), size: size),
                                  styleMask: style, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            switch chrome {
            case .hiddenTitle:
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
            case .titled(let title):
                window.title = title
            case .none:
                window.isOpaque = false
                window.backgroundColor = .clear
            }
            window.contentView = hosting
            window.setContentSize(size)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.layoutSubtreeIfNeeded()
            settle(0.35)
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let target: NSView = chrome == .none ? hosting : (hosting.superview ?? hosting)
            capture(target, name: "\(name)-\(dark ? "dark" : "light")")
            window.contentView = nil
            window.close()
        }
    }

    /// Through ImageRenderer (no AppKit controls drawn; for views that mustn't run onAppear).
    func renderImage<V: View>(_ name: String, @ViewBuilder _ view: () -> V) {
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let scheme: ColorScheme = dark ? .dark : .light
            let content = view()
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(browser)
                .environment(\.colorScheme, scheme)
                .environment(\.focusSnapshot, true)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let file = "\(name)-\(dark ? "dark" : "light")"
            guard let image = renderer.cgImage,
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                fail(file)
                continue
            }
            write(png, file)
        }
    }

    /// A view's pixels at 2×.
    func capture(_ view: NSView, name: String) {
        let bounds = view.bounds
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((bounds.width * 2).rounded()),
                                         pixelsHigh: Int((bounds.height * 2).rounded()), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return fail(name) }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return fail(name) }
        write(png, name)
    }

    private func write(_ png: Data, _ name: String) {
        let file = folder.appendingPathComponent("\(name).png")
        do {
            try png.write(to: file)
            written += 1
        } catch {
            fail("\(name) (\(error.localizedDescription))")
        }
    }
}
