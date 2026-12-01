import SwiftUI
import AppKit

/// The Memory window's state (owned by Browser: this toolchain has no `@State`). It reads the
/// processes every 2 s while the window is on screen, and not at all otherwise: the loop starts
/// when the window appears, waits for it to be uncovered while it's hidden, and ends with it.
@MainActor @Observable
final class MemoryMonitor {
    var snapshot: MemorySnapshot?
    /// What the last action did, shown under the buttons.
    var status: Status?
    /// An action running now ("Putting 3 tabs to sleep…"); the buttons wait for it.
    var working: String?
    var showsAsleep = false
    /// Design renders: a made-up snapshot that the loop mustn't replace.
    @ObservationIgnored var frozen = false
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// Every refresh, for the self-test (it checks the window only reads while it's visible).
    @ObservationIgnored private(set) var refreshCount = 0
    static let interval: Duration = .seconds(2)
    static let windowID = "memory"

    struct Status: Equatable {
        var text: String
        var detail: String?
        var symbol = "checkmark.circle.fill"
    }

    var isRunning: Bool { loop != nil }

    func start(_ browser: Browser) {
        guard !frozen, loop == nil else { return }
        loop = Task { @MainActor [weak self, weak browser] in
            while !Task.isCancelled, let self, let browser {
                if Self.windowIsVisible {
                    self.refresh(browser)
                    try? await Task.sleep(for: Self.interval)
                } else {
                    // Hidden (minimized, covered, another Space): nothing until that changes.
                    await self.untilVisible()
                }
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        wakeLoop?()
    }

    @ObservationIgnored private var wakeLoop: (() -> Void)?

    /// Returns once the window can be seen again (or the loop is stopped). The observer goes in
    /// before the check, so a change between the two isn't missed.
    private func untilVisible() async {
        var observer: NSObjectProtocol?
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            let resume = { [weak self] in
                guard !resumed else { return }
                resumed = true
                self?.wakeLoop = nil
                continuation.resume()
            }
            wakeLoop = resume
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { if Self.windowIsVisible { resume() } }
            }
            if Self.windowIsVisible || loop == nil { resume() }
        }
        observer.map(NotificationCenter.default.removeObserver)
    }

    func refresh(_ browser: Browser) {
        guard !frozen else { return }
        refreshCount += 1
        snapshot = MemorySnapshot.take(browser)
    }

    static var window: NSWindow? {
        NSApp?.windows.first { $0.identifier?.rawValue.hasPrefix(windowID) == true }
    }

    static var windowIsVisible: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    // MARK: Actions

    func sleepOldest(_ count: Int?, _ browser: Browser) {
        run(count.map { "Putting the \($0) oldest tabs to sleep…" } ?? "Putting every background tab to sleep…", browser) {
            await browser.sleepOldestTabs(count)
        }
    }

    func sleep(_ tabs: [Tab], _ browser: Browser) {
        guard let first = tabs.first else { return }
        run("Putting \(first.displayTitle) to sleep…", browser) { await browser.sleepTabsFreeingMemory(tabs) }
    }

    func reload(_ tab: Tab, _ browser: Browser) {
        let title = tab.displayTitle
        run("Reloading \(title) in a fresh process…", browser) {
            await browser.reloadInFreshProcess(tab)
        } describe: { result in
            Status(text: result.freed > 0 ? "Reloaded \(title): freed \(ProcessMemory.format(result.freed))" : "Reloaded \(title)",
                   detail: result.stillClosing > 0 ? "Its old process is still closing." : "It starts again from what it needs now.")
        }
    }

    private func run(_ message: String, _ browser: Browser, _ action: @escaping () async -> Browser.MemoryResult,
                     describe: ((Browser.MemoryResult) -> Status)? = nil) {
        guard working == nil else { return }
        working = message
        status = nil
        Task { @MainActor in
            let result = await action()
            working = nil
            status = describe?(result) ?? Self.describe(result, browser)
            refresh(browser)
        }
    }

    static func describe(_ result: Browser.MemoryResult, _ browser: Browser) -> Status {
        let names = { (ids: [UUID]) in ids.compactMap { id in browser.allTabs.first { $0.id == id }?.displayTitle } }
        let kept = result.kept.compactMap { item in
            browser.allTabs.first { $0.id == item.id }.map { "\($0.displayTitle) (\(item.reason))" }
        }
        let keptLine = kept.isEmpty ? nil : "Kept awake: " + kept.prefix(4).joined(separator: ", ") + (kept.count > 4 ? ", and \(kept.count - 4) more" : "")
        guard !result.slept.isEmpty else {
            return Status(text: "Nothing to put to sleep", detail: keptLine ?? "Every background tab is already asleep.", symbol: "moon.zzz")
        }
        let tabs = result.slept.count == 1 ? (names(result.slept).first ?? "1 tab") : "\(result.slept.count) tabs"
        var text = "Put \(tabs) to sleep"
        if result.freed > 0 { text += ": freed \(ProcessMemory.format(result.freed))" }
        var detail = [String]()
        if result.stillClosing > 0 { detail.append("\(result.stillClosing) page \(result.stillClosing == 1 ? "process is" : "processes are") still closing.") }
        if let keptLine { detail.append(keptLine) }
        return Status(text: text, detail: detail.isEmpty ? nil : detail.joined(separator: " "))
    }
}

/// Window › Memory (also ⌘T "Memory"): every live page with its
/// tab, title and Space and the memory its process uses, WebKit's own processes, and buttons
/// that put the oldest background tabs to sleep. PLAN.md section 58.
struct MemoryView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.focusSnapshot) private var isRender
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let monitor = browser.memory
        Group {
            if let snapshot = monitor.snapshot {
                if isRender {
                    content(snapshot, monitor)  // design renders can't draw a scroll view
                } else {
                    VStack(spacing: 0) {
                        header(snapshot, monitor).padding([.horizontal, .top], Theme.Spacing.xl).padding(.bottom, Theme.Spacing.l)
                        MemoryHairline()
                        ScrollView { list(snapshot, monitor).padding(.horizontal, Theme.Spacing.l).padding(.vertical, Theme.Spacing.m) }
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 440, minHeight: isRender ? nil : 420)
        .foregroundStyle(Theme.text)
        .background(Theme.desk)
        .onAppear {
            monitor.refresh(browser)
            monitor.start(browser)
        }
        .onDisappear { monitor.stop() }
    }

    private func content(_ snapshot: MemorySnapshot, _ monitor: MemoryMonitor) -> some View {
        VStack(spacing: 0) {
            header(snapshot, monitor).padding([.horizontal, .top], Theme.Spacing.xl).padding(.bottom, Theme.Spacing.l)
            MemoryHairline()
            list(snapshot, monitor).padding(.horizontal, Theme.Spacing.l).padding(.vertical, Theme.Spacing.m)
        }
    }

    // MARK: Total and buttons

    private func header(_ snapshot: MemorySnapshot, _ monitor: MemoryMonitor) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
                Text(ProcessMemory.format(snapshot.total))
                    .font(Theme.Fonts.display(30))
                    .foregroundStyle(Theme.text)
                Text("in use by Sail").font(Theme.Fonts.rowEmphasis).foregroundStyle(Theme.textSecondary)
                Spacer()
                Text(summary(snapshot)).font(Theme.Fonts.caption).monospacedDigit().foregroundStyle(Theme.textSecondary)
            }
            UsageBar(snapshot: snapshot, scheme: scheme)
            actions(snapshot, monitor)
            if let working = monitor.working {
                HStack(spacing: Theme.Spacing.s) {
                    ProgressView().controlSize(.small)
                    Text(working).font(Theme.Fonts.body).foregroundStyle(Theme.text)
                }
            } else if let status = monitor.status {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
                    Image(systemName: status.symbol)
                        .font(Theme.Icons.font)
                        .foregroundStyle(status.symbol == "moon.zzz" ? Theme.textSecondary : Theme.success)
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        Text(status.text).font(Theme.Fonts.rowEmphasis).foregroundStyle(Theme.text)
                        if let detail = status.detail {
                            Text(detail).font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private func summary(_ snapshot: MemorySnapshot) -> String {
        let awake = snapshot.pages.reduce(0) { $0 + $1.tabs.count } + snapshot.unmapped.count
        return "\(awake) awake · \(snapshot.asleep.count) asleep"
    }

    private func actions(_ snapshot: MemorySnapshot, _ monitor: MemoryMonitor) -> some View {
        let candidates = isRender ? renderCandidates(snapshot) : browser.sleepCandidates()
        let busy = monitor.working != nil
        return HStack(spacing: Theme.Spacing.s) {
            Text("Sleep oldest").sectionLabel().padding(.trailing, Theme.Spacing.xxs)
            ForEach([3, 5, 10], id: \.self) { count in
                Button("\(count)") { monitor.sleepOldest(count, browser) }
                    .monospacedDigit()
                    .help(help(Array(candidates.prefix(count)), snapshot, count: count))
                    .disabled(busy || candidates.isEmpty)
            }
            Spacer(minLength: Theme.Spacing.m)
            Button("Sleep All Background") { monitor.sleepOldest(nil, browser) }
                .help(help(candidates, snapshot, count: nil))
                .disabled(busy || candidates.isEmpty)
        }
        .buttonStyle(PillButtonStyle())
    }

    /// "Sleep YouTube, Docs and Reddit: about 1.6 GB."
    private func help(_ tabs: [Tab], _ snapshot: MemorySnapshot, count: Int?) -> String {
        guard !tabs.isEmpty else { return "No background tab can sleep right now (on screen, playing sound, or in picture in picture)." }
        let names = tabs.prefix(3).map(\.displayTitle).joined(separator: ", ") + (tabs.count > 3 ? " and \(tabs.count - 3) more" : "")
        let bytes = estimate(tabs, snapshot)
        let lead = count.map { tabs.count < $0 ? "Only \(tabs.count) can sleep. Sleep " : "Sleep " } ?? "Sleep "
        return lead + names + (bytes > 0 ? ": about \(ProcessMemory.format(bytes))" : "") + ". Not tabs on screen, playing sound, in picture in picture or full screen."
    }

    private func estimate(_ tabs: [Tab], _ snapshot: MemorySnapshot) -> UInt64 {
        snapshot.pages.filter { page in page.tabs.allSatisfy { tab in tabs.contains { $0 === tab } } }
            .reduce(0) { $0 + $1.process.footprint }
    }

    private func renderCandidates(_ snapshot: MemorySnapshot) -> [Tab] {
        snapshot.pages.flatMap(\.tabs).filter { tab in !browser.visibleTabs.contains { $0 === tab } }.sorted { $0.lastActive < $1.lastActive }
    }

    // MARK: Rows

    private func list(_ snapshot: MemorySnapshot, _ monitor: MemoryMonitor) -> some View {
        let largest = max(snapshot.pages.map(\.process.footprint).max() ?? 1, 1)
        let hasSailRows = snapshot.app != nil || !snapshot.gpu.isEmpty || !snapshot.networking.isEmpty || !snapshot.helpers.isEmpty
        return VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            sectionTitle("Pages", ProcessMemory.format(snapshot.pagesTotal))
            if !ProcessMemory.canMapTabs {
                Text("This version of WebKit doesn't say which tab is in which process, so pages are listed by process.")
                    .font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, Theme.Spacing.m).padding(.bottom, Theme.Spacing.xs)
            }
            if !snapshot.pages.isEmpty || !snapshot.unmapped.isEmpty || !snapshot.otherPages.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(snapshot.pages.enumerated()), id: \.element.id) { index, page in
                        if index > 0 { MemoryHairline(inset: true) }
                        PageRow(page: page, large: snapshot.isLarge(page), share: Double(page.process.footprint) / Double(largest),
                                now: snapshot.taken, monitor: monitor)
                    }
                    ForEach(Array(snapshot.unmapped.enumerated()), id: \.element.id) { index, tab in
                        if index > 0 || !snapshot.pages.isEmpty { MemoryHairline(inset: true) }
                        ProcessRow(symbol: nil, tab: tab, title: tab.displayTitle, detail: place(tab) + " · memory not known", bytes: nil)
                    }
                    if !snapshot.otherPages.isEmpty {
                        if !snapshot.pages.isEmpty || !snapshot.unmapped.isEmpty { MemoryHairline(inset: true) }
                        ProcessRow(symbol: "square.stack", title: snapshot.otherPages.count == 1 ? "1 page process without a tab" : "\(snapshot.otherPages.count) page processes without a tab",
                                   detail: "Closing, prewarmed, or an extension's page",
                                   bytes: snapshot.otherPages.reduce(0) { $0 + $1.footprint })
                    }
                }
                .padding(Theme.Spacing.xs)
                .traySurface()
            }

            sectionTitle("Sail and WebKit", nil).padding(.top, Theme.Spacing.m)
            if hasSailRows {
                VStack(spacing: 0) {
                    if let app = snapshot.app {
                        ProcessRow(symbol: "sailboat", title: "Sail", detail: "The app: windows, sidebar, tab list", bytes: app.footprint)
                    }
                    ForEach(Array(snapshot.gpu.enumerated()), id: \.offset) { index, process in
                        if index > 0 || snapshot.app != nil { MemoryHairline(inset: true) }
                        ProcessRow(symbol: "display", title: "Graphics", detail: "WebKit's GPU process: video, canvas, drawing", bytes: process.footprint)
                    }
                    ForEach(Array(snapshot.networking.enumerated()), id: \.offset) { index, process in
                        if index > 0 || snapshot.app != nil || !snapshot.gpu.isEmpty { MemoryHairline(inset: true) }
                        ProcessRow(symbol: "network", title: "Networking", detail: "WebKit's network process: downloads, cache, cookies", bytes: process.footprint)
                    }
                    if !snapshot.helpers.isEmpty {
                        if snapshot.app != nil || !snapshot.gpu.isEmpty || !snapshot.networking.isEmpty { MemoryHairline(inset: true) }
                        ProcessRow(symbol: "gearshape.2", title: "Other helpers",
                                   detail: snapshot.helpers.prefix(2).map { Self.helperName($0.name) }.joined(separator: ", ") + (snapshot.helpers.count > 2 ? ", …" : ""),
                                   bytes: snapshot.helpers.reduce(0) { $0 + $1.footprint })
                    }
                }
                .padding(Theme.Spacing.xs)
                .traySurface()
            }

            if !snapshot.asleep.isEmpty {
                Button {
                    monitor.showsAsleep.toggle()
                } label: {
                    HStack(spacing: Theme.Spacing.xs) {
                        Image(systemName: "chevron.right").font(Theme.Icons.small)
                            .foregroundStyle(Theme.textSecondary)
                            .rotationEffect(.degrees(monitor.showsAsleep ? 90 : 0))
                        sectionTitle("Asleep", "\(snapshot.asleep.count) tabs, 0 MB")
                    }
                    .padding(.leading, Theme.Spacing.xs)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, Theme.Spacing.m)
                if monitor.showsAsleep {
                    VStack(spacing: 0) {
                        ForEach(Array(snapshot.asleep.enumerated()), id: \.element.id) { index, tab in
                            if index > 0 { MemoryHairline(inset: true) }
                            ProcessRow(symbol: nil, tab: tab, title: tab.displayTitle, detail: place(tab) + " · " + Self.lastUsed(tab, browser: browser, now: snapshot.taken),
                                       bytes: nil, asleep: true)
                        }
                    }
                    .padding(Theme.Spacing.xs)
                    .traySurface()
                }
            }
        }
    }

    private func sectionTitle(_ title: String, _ trailing: String?) -> some View {
        HStack {
            Text(title).sectionLabel()
            Spacer()
            if let trailing { Text(trailing).font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary).monospacedDigit() }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.xs)
    }

    private func place(_ tab: Tab) -> String { browser.homeSpace(of: tab)?.name ?? "No Space" }

    private static func helperName(_ name: String) -> String {
        name.replacingOccurrences(of: "com.apple.", with: "")
    }

    /// "on screen", "used just now", "used 12 min ago", "used 3 h ago", "used 2 days ago".
    static func lastUsed(_ tab: Tab, browser: Browser, now: Date) -> String {
        if browser.visibleTabs.contains(where: { $0 === tab }) { return "on screen" }
        let seconds = max(0, now.timeIntervalSince(tab.lastActive))
        switch seconds {
        case ..<60: return "used just now"
        case ..<3600: return "used \(Int(seconds / 60)) min ago"
        case ..<86_400: return "used \(Int(seconds / 3600)) h ago"
        default:
            let days = Int(seconds / 86_400)
            return days == 1 ? "used yesterday" : "used \(days) days ago"
        }
    }
}

/// A hairline rule: between the header and the list, and between rows in a tray (inset past the icon).
private struct MemoryHairline: View {
    var inset = false

    var body: some View {
        Rectangle().fill(Theme.hairline).frame(height: 1)
            .padding(.leading, inset ? Theme.Spacing.m + 16 + Theme.Spacing.m : 0)
            .padding(.trailing, inset ? Theme.Spacing.m : 0)
    }
}

/// One page process: its tab (or tabs), Space, when it was last used and its memory, with
/// a Sleep button. A process far bigger than the rest is orange and offers Reload.
private struct PageRow: View {
    @Environment(Browser.self) private var browser
    @Environment(\.focusSnapshot) private var isRender
    @Environment(\.colorScheme) private var scheme
    let page: MemorySnapshot.Page
    let large: Bool
    let share: Double
    let now: Date
    let monitor: MemoryMonitor

    var body: some View {
        let tab = page.tabs[0]
        let onScreen = page.tabs.contains { tab in browser.visibleTabs.contains { $0 === tab } }
        let busy = monitor.working != nil
        let title = tab.displayTitle + (page.tabs.count > 1 ? " and \(page.tabs.count - 1) more" : "")
        HStack(spacing: Theme.Spacing.m) {
            Favicon(url: tab.url, isLoading: false)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.Fonts.row).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
                Text((browser.homeSpace(of: tab)?.name ?? "No Space") + " · " + MemoryView.lastUsed(tab, browser: browser, now: now)
                     + (large ? " · unusually large" : ""))
                    .font(Theme.Fonts.detail).foregroundStyle(large ? Theme.warning : Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: Theme.Spacing.s)
            if large {
                Button("Reload") { monitor.reload(tab, browser) }
                    .buttonStyle(PillButtonStyle(tint: Theme.warning))
                    .help("Reload \(tab.displayTitle) in a fresh page process (keeps its history and place).")
                    .disabled(busy)
            }
            iconButton("moon.zzz", help: onScreen ? "On screen: it stays awake" : "Put to sleep (frees its memory; it reloads when you go back)") {
                if !busy, !onScreen { monitor.sleep(page.tabs, browser) }
            }
            .accessibilityLabel(onScreen ? "On screen: it stays awake" : "Put to sleep")
            .opacity(onScreen ? 0.35 : 1)
            Text(ProcessMemory.format(page.process.footprint))
                .font(Theme.Fonts.rowEmphasis)
                .monospacedDigit()
                .foregroundStyle(large ? Theme.warning : Theme.text)
                .frame(minWidth: 58, alignment: .trailing)
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .background(alignment: .leading) {
            // How it compares with the biggest page: a bar behind the row (the Space's colour as a mark).
            GeometryReader { proxy in
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                    .fill(large ? Theme.warning.opacity(0.16)
                                : Theme.mark(browser.homeSpace(of: tab)?.color ?? Theme.textSecondary, scheme).opacity(0.12))
                    .frame(width: max(6, proxy.size.width * share))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { show(tab) }
        .contextMenu {
            Button("Show Tab") { show(tab) }
            Button("Put to Sleep") { monitor.sleep(page.tabs, browser) }.disabled(onScreen || busy)
            if large { Button("Reload in a Fresh Process") { monitor.reload(tab, browser) }.disabled(busy) }
        }
        .help("Double-click to show this tab. Process \(page.process.pid).")
    }

    /// The sidebar's small row button; in design renders just its icon (ImageRenderer can't draw
    /// the AppKit view that gives it its hover).
    @ViewBuilder private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        if isRender {
            Image(systemName: symbol).font(Theme.Icons.small).foregroundStyle(Theme.textSecondary).frame(width: 20, height: 20)
        } else {
            RowButton(symbol: symbol, help: help, action: action)
        }
    }

    private func show(_ tab: Tab) {
        if let space = browser.homeSpace(of: tab), space !== browser.space { browser.switchSpace(to: space) }
        browser.select(tab)
        NSApp.windows.first(where: \.isBrowserWindow)?.makeKeyAndOrderFront(nil)
    }
}

/// A row without actions: WebKit's processes, Sail, or an asleep tab ("asleep, 0 MB").
private struct ProcessRow: View {
    let symbol: String?
    var tab: Tab?
    let title: String
    let detail: String
    let bytes: UInt64?
    var asleep = false

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            if let symbol {
                Image(systemName: symbol).font(Theme.Icons.font).foregroundStyle(Theme.textSecondary).frame(width: 16, height: 16)
            } else {
                Favicon(url: tab?.url, isLoading: false).opacity(asleep ? 0.5 : 1)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.Fonts.row).lineLimit(1).foregroundStyle(asleep ? Theme.textSecondary : Theme.text)
                Text(detail).font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: Theme.Spacing.s)
            Text(asleep ? "asleep, 0 MB" : bytes.map(ProcessMemory.format) ?? "–")
                .font(asleep ? Theme.Fonts.row : Theme.Fonts.rowEmphasis)
                .monospacedDigit()
                .foregroundStyle(asleep ? Theme.textSecondary : Theme.text)
                .frame(minWidth: 58, alignment: .trailing)
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
    }
}

/// The total split by where it goes: pages (each one a segment, the large ones orange), Sail,
/// graphics, networking and the rest. A well with the segments set into it.
private struct UsageBar: View {
    let snapshot: MemorySnapshot
    let scheme: ColorScheme

    /// The bar's data series: distinct hues, lifted for the dark desk and deepened for the light one
    /// (each ≥3:1 against the well). Large pages use the warning colour, helpers a neutral.
    private enum Series {
        static let page = Color(nsColor: Theme.dynamic(dark: "#5E93F0", light: "#2F6AD0"))
        static let app = Color(nsColor: Theme.dynamic(dark: "#AE8BEB", light: "#7448C8"))
        static let gpu = Color(nsColor: Theme.dynamic(dark: "#4FBDB4", light: "#17807A"))
    }

    private var parts: [(bytes: UInt64, color: Color)] {
        var parts: [(bytes: UInt64, color: Color)] = snapshot.pages.map { page in
            (page.process.footprint, snapshot.isLarge(page) ? Theme.warning : Series.page)
        }
        let sum = { (list: [ProcessMemory.Process]) -> UInt64 in list.reduce(0) { $0 + $1.footprint } }
        parts.append((sum(snapshot.otherPages), Series.page.opacity(0.5)))
        parts.append((snapshot.app?.footprint ?? 0, Series.app))
        parts.append((sum(snapshot.gpu), Series.gpu))
        parts.append((sum(snapshot.networking), Theme.success))
        parts.append((sum(snapshot.helpers), Theme.textTertiary))
        return parts
    }

    var body: some View {
        let total = max(Double(snapshot.total), 1)
        let shown = parts.filter { $0.bytes > 0 }
        GeometryReader { proxy in
            let room = proxy.size.width - 1.5 * Double(shown.count)
            HStack(spacing: 1.5) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, part in
                    let width: Double = max(2, room * Double(part.bytes) / total)
                    part.color.frame(width: width)
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 8)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small / 2, style: .continuous))
        .padding(Theme.Spacing.xxs)
        .wellSurface(radius: Theme.Radius.small)
    }
}

/// A small key drawn in SwiftUI (so design renders show it too): raised at rest, sinks while
/// pressed; tinted text for Reload.
private struct PillButtonStyle: ButtonStyle {
    var tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, tint: tint)
    }

    private struct Pill: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration
        let tint: Color?

        var body: some View {
            configuration.label
                .font(Theme.Fonts.rowEmphasis)
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.vertical, Theme.Spacing.xs)
                .foregroundStyle(tint ?? Theme.text)
                .background {
                    KeySurface(raised: true, pressed: configuration.isPressed, radius: Theme.Radius.control)
                }
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                .opacity(isEnabled ? 1 : 0.45)
                .animation(Theme.Motion.press, value: configuration.isPressed)
        }
    }
}
