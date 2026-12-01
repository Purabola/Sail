import SwiftUI
import AppKit
import Observation

/// State for the ⌘T / ⌘L bar: what's typed, which row is highlighted, and search suggestions.
@MainActor @Observable
final class CommandBarModel {
    var text = "" {
        didSet {
            guard text != oldValue else { return }
            selection = 0
            mouseAtLastKey = NSEvent.mouseLocation
            scheduleSuggestions()
        }
    }
    var selection = 0
    /// A site keyword turned into a pill ("amz " → [Amazon]); `text` is then just the query.
    var keyword: String? {
        didSet { if keyword != oldValue { selection = 0 } }
    }
    private(set) var suggestions: [String] = []
    /// What was typed when `suggestions` were fetched. They stay up only while you keep typing
    /// the same thing ("sail b" still shows the suggestions for "sail").
    private(set) var suggestionsQuery = ""
    /// Mouse position at the last keystroke. Rows shifting under a still pointer mustn't steal the
    /// highlight, so hover only counts once the mouse has actually moved.
    @ObservationIgnored var mouseAtLastKey: CGPoint?

    @ObservationIgnored var engine: () -> SearchEngine = { .google }
    /// The site-search keywords in effect (Settings › Search can change them).
    @ObservationIgnored var keywords: () -> [String: KeywordSite] = { SearchEngine.defaultKeywords }
    @ObservationIgnored private var task: Task<Void, Never>?
    /// No cookies, so suggestion requests aren't tied to your logins.
    @ObservationIgnored private let session = URLSession(configuration: .ephemeral)

    func reset(text: String) {
        task?.cancel()
        suggestions = []
        keyword = nil
        self.text = text
        selection = 0
    }

    /// What was typed, pill included: "amz headphones". This is what gets searched.
    var fullText: String {
        keyword.map { "\($0) \(text)" } ?? text
    }

    /// Typing (or pasting) a keyword and a space turns it into the pill.
    func type(_ new: String) {
        if keyword == nil, let space = new.firstIndex(of: " "),
           case let key = String(new[..<space]), SearchEngine.site(forKeyword: key, in: keywords()) != nil {
            keyword = key.lowercased()
            text = String(new[new.index(after: space)...])
        } else {
            text = new
        }
    }

    /// Waits until typing pauses briefly, so fast typing doesn't send a request per key.
    private func scheduleSuggestions() {
        task?.cancel()
        let query = text.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, !Self.looksLikeURL(query), let url = engine().suggestURL(for: query) else {
            suggestions = []
            return
        }
        task = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled,
                  let (data, _) = try? await session.data(from: url),
                  !Task.isCancelled,
                  // Format: ["query", ["suggestion 1", "suggestion 2", ...]]
                  let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  json.count > 1, let list = json[1] as? [String] else { return }
            suggestions = Array(list.filter { $0.lowercased() != query.lowercased() }.prefix(5))
            suggestionsQuery = query.lowercased()
        }
    }

    static func looksLikeURL(_ text: String) -> Bool {
        Browser.address(from: text) != nil
    }
}

struct CommandResult: Identifiable {
    enum Icon {
        case symbol(String)
        case site(URL?)
    }
    let id: String
    let icon: Icon
    let title: String
    let detail: String
    let perform: () -> Void
}

extension Browser {
    /// Rows for the command bar, best match first.
    func commandResults() -> [CommandResult] {
        let text = commandModel.fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        var results: [CommandResult] = []
        // A site pill: only that site's search, plus suggestions for it.
        if let keyword = commandModel.keyword, let site = SearchEngine.site(forKeyword: keyword, in: settings.keywords) {
            let query = commandModel.text.trimmingCharacters(in: .whitespaces)
            guard !query.isEmpty else { return [] }
            return [CommandResult(id: "search", icon: .symbol("magnifyingglass"), title: query,
                                  detail: "Search \(site.name)") { [unowned self] in submit(text) }] + suggestionResults()
        }
        guard !text.isEmpty else {
            // Empty ⌘T: jump back to recent tabs in this Space (for a split: tabs not already shown).
            let shown = commandBar == .split ? visibleTabs : []
            return space.allTabs.filter { tab in !shown.contains { $0 === tab } }
                .sorted { $0.lastActive > $1.lastActive }.prefix(6).map(tabResult)
        }

        // "focus 50 essay": start a focus. Typing the whole word puts it first; a beginning ("fo")
        // goes after the first row, so "fo" + Return still opens what you were typing.
        let focusRows = commandBar == .newTab ? focusCommandResults(text) : nil

        if !text.contains(" "), !CommandBarModel.looksLikeURL(text),
           let host = history(for: space.profile).completion(for: text), let url = URL(string: "https://\(host)") {
            results.append(CommandResult(id: "complete-\(host)", icon: .site(url), title: host,
                                         detail: isBlocking(url) ? "Blocked during focus" : "Open · Tab to complete") { [unowned self] in
                submit(host)
            })
        }
        if CommandBarModel.looksLikeURL(text), let url = resolve(text) {
            results.append(CommandResult(id: "open", icon: .site(url), title: url.absoluteString,
                                         detail: isBlocking(url) ? "Blocked during focus"
                                            : commandBar == .editCurrent ? "Go" : "Open") { [unowned self] in
                submit(text)
            })
        } else {
            let keyword = SearchEngine.keywordSearch(text, in: settings.keywords)
            results.append(CommandResult(id: "search", icon: .symbol("magnifyingglass"),
                                         title: keyword.map { _ in String(text.split(separator: " ", maxSplits: 1)[1]) } ?? text,
                                         detail: "Search \(keyword?.name ?? settings.searchEngine.name)") { [unowned self] in
                submit(text)
            })
        }
        if let focusRows {
            let whole = text.lowercased().split(separator: " ").first == "focus"
            results.insert(contentsOf: focusRows, at: whole ? 0 : min(1, results.count))
        }
        // "add task …" can only mean a task; "task …" might be a search, so it goes second.
            results.insert(task, at: text.lowercased().hasPrefix("add task ") ? 0 : min(1, results.count))
        }
        guard commandBar != .editCurrent else {
            return results + suggestionResults()
        }

        let query = text.lowercased()
        let shown = visibleTabs
        // Split view can show tabs from any Space (each keeps its own profile); only tabs not shown already.
        let candidates = commandBar == .split
            ? spaces.flatMap(\.allTabs).filter { tab in !shown.contains { $0 === tab } }
            : spaces.flatMap(\.allTabs)
        let tabs = candidates.filter {
            $0.displayTitle.lowercased().contains(query) || ($0.url?.absoluteString.lowercased().contains(query) ?? false)
        }
        results += tabs.prefix(4).map(tabResult)
        // Pages from this profile's history that aren't already open.
        let openURLs = Set(tabs.compactMap { $0.url?.absoluteString })
        results += cachedHistorySearch(text)
            .filter { !openURLs.contains($0.url.absoluteString) }
            .prefix(3)
            .map { entry in
                CommandResult(id: "history-\(entry.url.absoluteString)", icon: .site(entry.url),
                              title: entry.title.isEmpty ? entry.url.absoluteString : entry.title,
                              detail: isBlocking(entry.url) ? "Blocked during focus" : "History") { [unowned self] in
                    if commandBar == .split, let base = splitBase {
                        addToSplit(open(entry.url), alongside: base)
                    } else {
                        open(entry.url)
                    }
                    commandBar = nil
                }
            }
        if commandBar == .newTab {
            // The focus rows above already cover the focus commands.
            results += actions().filter { $0.title.lowercased().contains(query) && (focusRows == nil || !$0.id.contains("focus")) }
                .prefix(4)
        }
        // Last: suggestions arrive a moment after you type, and must not shift rows you may have
        // already arrowed to (Enter would run something else).
        results += suggestionResults()
        return results
    }

    private func tabResult(_ tab: Tab) -> CommandResult {
        let otherSpace = spaces.first { $0.allTabs.contains { $0 === tab } }.flatMap { $0 === space ? nil : $0 }
        if commandBar == .split {
            return CommandResult(id: "tab-\(tab.id)", icon: .site(tab.url), title: tab.displayTitle,
                                 detail: otherSpace.map { "Add to Split View · \($0.name)" } ?? "Add to Split View") { [unowned self] in
                if let base = splitBase, space.allTabs.contains(where: { $0 === base }) { addToSplit(tab, alongside: base) }
                commandBar = nil
            }
        }
        return CommandResult(id: "tab-\(tab.id)", icon: .site(tab.url), title: tab.displayTitle,
                             detail: otherSpace.map { "Switch to Tab · \($0.name)" } ?? "Switch to Tab") { [unowned self] in
            if let otherSpace { switchSpace(to: otherSpace) }
            select(tab)
            commandBar = nil
        }
    }

    private func suggestionResults() -> [CommandResult] {
        let typed = commandModel.text.trimmingCharacters(in: .whitespaces).lowercased()
        guard typed.hasPrefix(commandModel.suggestionsQuery) else { return [] }
        return commandModel.suggestions.map { suggestion in
            CommandResult(id: "suggest-\(suggestion)", icon: .symbol("magnifyingglass"), title: suggestion,
                          detail: "") { [unowned self] in
                submit(commandModel.keyword.map { "\($0) \(suggestion)" } ?? suggestion)
            }
        }
    }

    /// Commands you can run by name from the bar.
    private func actions() -> [CommandResult] {
        func action(_ title: String, _ symbol: String, _ run: @escaping () -> Void) -> CommandResult {
            CommandResult(id: "action-\(title)", icon: .symbol(symbol), title: title, detail: "Command") { [unowned self] in
                commandBar = nil
                run()
            }
        }
        var list = [
            action("New Space", "plus.square.on.square") { [unowned self] in newSpace() },
            action("Edit Space", "slider.horizontal.3") { [unowned self] in editingSpaceID = space.id },
            action("New Folder", "folder.badge.plus") { [unowned self] in newFolder() },
            action("Toggle Sidebar", "sidebar.left") { [unowned self] in sidebarVisible.toggle() },
            action("Toggle Dark Mode", "circle.lefthalf.filled") { [unowned self] in toggleDarkMode() },
            action("Add Split View", "rectangle.split.2x1") { [unowned self] in startSplit() },
            action("Reopen Closed Tab", "arrow.uturn.backward") { [unowned self] in reopenClosedTab() },
            action("Screen Time", "hourglass") { [unowned self] in windowToOpen = "screen-time" },
            action("Memory", "memorychip") { [unowned self] in windowToOpen = MemoryMonitor.windowID },
        if let tab = selectedTab {
            list += [
                action("Copy URL", "link") { [unowned self] in copyCurrentURL() },
                action("Rename Tab", "pencil") { [unowned self] in startRename(tab) },
                action("Reload", "arrow.clockwise") { tab.webView?.reload() },
                action(tab.isMuted ? "Unmute Tab" : "Mute Tab", "speaker.slash") { tab.setMuted(!tab.isMuted) },
                action("Picture in Picture", "pip.enter") { tab.pictureInPicture(true) },
                action("Duplicate Tab", "square.on.square") { [unowned self] in duplicate(tab) },
            ]
            if tab.isPDF {
                list.append(action("Go to Page", "doc.text.magnifyingglass") { [unowned self] in showGoToPage() })
            }
            if homeSpace(of: tab)?.schoolClass(of: tab) == nil {
                list.append(action(tab.isPinned ? "Unpin Tab" : "Pin Tab", "pin") { [unowned self] in togglePin(tab) })
            }
            for other in spaces where other !== space {
                list.append(action("Move Tab to \(other.name)", "arrow.right.square") { [unowned self] in move(tab, toSpace: other) })
            }
        }
        return list
    }

    /// History matches for the typed text, computed once per query (the bar redraws on every
    /// hover and arrow key; searching up to 5,000 entries each time would make typing lag).
    private func cachedHistorySearch(_ text: String) -> [History.Entry] {
        if let cached = historyCache, cached.query == text, cached.profile == space.profile.id { return cached.results }
        let results = history(for: space.profile).search(text, limit: 8)
        historyCache = (text, space.profile.id, results)
        return results
    }

    func startRename(_ tab: Tab) {
        // Make sure the row is on screen: open its folder and show the sidebar if hidden.
        reveal(tab)
        if !sidebarVisible { sidebarPeek = true }
        renameText = tab.displayTitle
        renamingID = tab.id
    }

    func startRename(_ folder: Folder) {
        renameText = folder.name
        renamingID = folder.id
    }
}

/// The floating bar. ⌘T: centered over the page. ⌘L: anchored where the sidebar's URL bar is.
struct CommandBar: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.spaceDye) private var dye
    @FocusState private var focused: Bool
    /// The dim over the window while the bar is open: the dark desk colour, thinly, in both modes.
    private static let scrim = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(hex: "#19191A").withAlphaComponent(isDark ? 0.30 : 0.12)
    })

    var body: some View {
        let model = browser.commandModel
        let results = browser.commandResults()
        let selection = min(model.selection, max(results.count - 1, 0))

        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                Self.scrim
                    .contentShape(Rectangle())
                    .onTapGesture { browser.commandBar = nil }

                panel(results: results, selection: selection)
                    .frame(width: browser.commandBar == .editCurrent ? 560 : min(640, geometry.size.width - 80))
                    .offset(x: browser.commandBar == .editCurrent ? 8 : (geometry.size.width - min(640, geometry.size.width - 80)) / 2,
                            y: browser.commandBar == .editCurrent ? 42 : geometry.size.height * 0.18)
            }
        }
        .ignoresSafeArea()
        .focusOnAppear($focused)
    }

    private func panel(results: [CommandResult], selection: Int) -> some View {
        let model = browser.commandModel
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.Spacing.l) {
                Image(systemName: browser.commandBar == .editCurrent ? "globe"
                      : browser.commandBar == .split ? "rectangle.split.2x1" : "magnifyingglass")
                    .font(Theme.Fonts.input)
                    .fontWeight(Theme.Icons.weight)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityHidden(true)
                let site = model.keyword.flatMap { SearchEngine.site(forKeyword: $0, in: browser.settings.keywords) }
                if let site {
                    // The site chip: a small raised key.
                    HStack(spacing: Theme.Spacing.s) {
                        Favicon(url: site.home, isLoading: false)
                        Text(site.name).font(Theme.Fonts.rowEmphasis).foregroundStyle(Theme.text)
                    }
                    .padding(.horizontal, Theme.Spacing.m)
                    .frame(height: Theme.Spacing.rowHeight - Theme.Spacing.xxs)
                    .keySurface(radius: Theme.Radius.control)
                    .onTapGesture { model.keyword = nil }
                    .help("Searching \(site.name). Delete to search everywhere.")
                }
                TextField(site.map { "Search \($0.name)" }
                          ?? (browser.commandBar == .split ? "Open in new pane…" : "Search or Enter URL…"),
                          text: Binding(get: { model.text }, set: { model.type($0) }))
                    .textFieldStyle(.plain)
                    .font(Theme.Fonts.input)
                    .foregroundStyle(Theme.text)
                    .focused($focused)
                    .onSubmit {
                        // Read the list and highlight as they are now; this closure can be from an older render.
                        let current = browser.commandResults()
                        let index = min(max(model.selection, 0), current.count - 1)
                        if current.indices.contains(index) { current[index].perform() }
                    }
                    .onKeyPress(.downArrow) {
                        let count = browser.commandResults().count
                        model.selection = max(min(model.selection + 1, count - 1), 0)
                        model.mouseAtLastKey = NSEvent.mouseLocation
                        return .handled
                    }
                    .onKeyPress(.tab) {
                        // A bare keyword ("amz") becomes its pill; otherwise accept the history completion.
                        let typed = model.text.trimmingCharacters(in: .whitespaces)
                        guard model.keyword == nil else { return .ignored }
                        if SearchEngine.site(forKeyword: typed, in: browser.settings.keywords) != nil {
                            model.type(typed + " ")
                            return .handled
                        }
                        guard let host = browser.history(for: browser.space.profile).completion(for: typed),
                              host.lowercased() != typed.lowercased() else { return .ignored }
                        model.text = host
                        return .handled
                    }
                    .onKeyPress(.delete) {
                        // Backspace at the start drops the pill.
                        guard model.keyword != nil, model.text.isEmpty else { return .ignored }
                        model.keyword = nil
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        model.selection = max(model.selection - 1, 0)
                        model.mouseAtLastKey = NSEvent.mouseLocation
                        return .handled
                    }
                    .onExitCommand { browser.cancelSplitPick(); browser.commandBar = nil }
            }
            .padding(.horizontal, Theme.Spacing.xl)
            .frame(height: 52)

            if !results.isEmpty {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                VStack(spacing: Theme.Spacing.xxs) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                        row(result, isSelected: index == selection)
                            .onTapGesture { result.perform() }
                            .onHover { inside in
                                if inside && NSEvent.mouseLocation != model.mouseAtLastKey { model.selection = index }
                            }
                    }
                }
                .padding(Theme.Spacing.s)
                // The results sit in a well inside the panel so the highlighted key stands out from it.
                .background {
                    UnevenRoundedRectangle(bottomLeadingRadius: Theme.Radius.sheet,
                                           bottomTrailingRadius: Theme.Radius.sheet, style: .continuous)
                        .fill(Theme.well(dye, scheme))
                }
            }
        }
        // A high panel: its shadow belongs to the background shape, not the rows.
        .panelSurface(radius: Theme.Radius.sheet, elevation: 2)
    }

    private func row(_ result: CommandResult, isSelected: Bool) -> some View {
        HStack(spacing: Theme.Spacing.l) {
            switch result.icon {
            case .symbol(let name):
                Image(systemName: name)
                    .font(Theme.Icons.font)
                    .frame(width: Theme.Spacing.xl)
                    .foregroundStyle(isSelected ? Theme.mark(browser.space.color, scheme) : Theme.textSecondary)
            case .site(let url):
                Favicon(url: url, isLoading: false)
            }
            Text(result.title)
                .font(isSelected ? Theme.Fonts.rowEmphasis : Theme.Fonts.row)
                .lineLimit(1)
            Spacer()
            if !result.detail.isEmpty {
                Text(result.detail).font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary)
            }
            if isSelected {
                Keycap(text: "↩")
                    .accessibilityLabel("Return")
            }
        }
        .foregroundStyle(Theme.text)
        .padding(.horizontal, Theme.Spacing.m + Theme.Spacing.xxs)
        .frame(height: 36)
        // The highlighted row stands up as a key (neutral; only its icon takes the Space's mark).
        .background {
            // On the results well, a raised key is clearly lighter (dark) or white over grey (light).
            KeySurface(raised: isSelected, radius: Theme.Radius.key)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}
