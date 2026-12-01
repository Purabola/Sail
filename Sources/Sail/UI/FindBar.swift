import SwiftUI

/// ⌘F bar in the top-right of the page. Enter / ⌘G: next, ⇧Enter / ⇧⌘G: previous, Escape: close.
struct FindBar: View {
    @Environment(Browser.self) private var browser
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            // The field is set into the panel (a well).
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: "magnifyingglass")
                    .font(Theme.Icons.font)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityHidden(true)
                TextField("Find on page", text: Bindable(browser).findText)
                    .textFieldStyle(.plain)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.text)
                    .frame(width: 180)
                    .focused($focused)
                    .onSubmit { browser.find(backwards: NSEvent.modifierFlags.contains(.shift)) }
                    .onChange(of: browser.findText) { _, _ in browser.find() }
                    .onExitCommand { browser.closeFind() }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .frame(height: FindBarMetrics.fieldHeight)
            .wellSurface(radius: Theme.Radius.control)
            if !browser.findFoundMatch && !browser.findText.isEmpty {
                Text("Not found").font(Theme.Fonts.caption).foregroundStyle(Theme.danger)
            }
            IconButton(symbol: "chevron.up", help: browser.help("Previous", .findPrevious)) { browser.find(backwards: true) }
            IconButton(symbol: "chevron.down", help: browser.help("Next", .findNext)) { browser.find() }
            IconButton(symbol: "xmark", help: "Close (Esc)") { browser.closeFind() }
        }
        .padding(.leading, Theme.Spacing.xs)
        .padding(.trailing, Theme.Spacing.xxs)
        .padding(.vertical, Theme.Spacing.xxs)
        .panelSurface(radius: Theme.Radius.panel, elevation: 1)
        .padding(Theme.Spacing.l)
        .focusOnAppear($focused)
        .onChange(of: browser.findFocusRequest) { _, _ in focused = true }
    }
}

/// ⌥⌘G bar in a PDF, where the find bar goes: type a page, Enter jumps to it, Escape closes.
struct PageBar: View {
    @Environment(Browser.self) private var browser
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "doc.text")
                .font(Theme.Icons.font)
                .foregroundStyle(Theme.textSecondary)
                .accessibilityHidden(true)
            Text("Page").font(Theme.Fonts.body).foregroundStyle(Theme.textSecondary)
            TextField(browser.pdfPageCount.map { "1–\($0)" } ?? "", text: Bindable(browser).pageText)
                .textFieldStyle(.plain)
                .font(Theme.Fonts.body.monospacedDigit())
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
                .frame(width: 56)
                .frame(height: FindBarMetrics.fieldHeight)
                .wellSurface(radius: Theme.Radius.control)
                .focused($focused)
                .onSubmit { go() }
                .onChange(of: browser.pageText) { _, text in
                    let digits = text.filter(\.isNumber)
                    if digits != text { browser.pageText = digits }
                    browser.pageInvalid = false
                }
                .onExitCommand { browser.closeGoToPage() }
            if let count = browser.pdfPageCount {
                Text("of \(count)").font(Theme.Fonts.body).foregroundStyle(Theme.textSecondary).monospacedDigit()
            }
            if browser.pageInvalid {
                Text("No such page").font(Theme.Fonts.caption).foregroundStyle(Theme.danger)
            }
            IconButton(symbol: "arrow.right", help: "Go (Return)") { go() }
            IconButton(symbol: "xmark", help: "Close (Esc)") { browser.closeGoToPage() }
        }
        .padding(.leading, Theme.Spacing.l)
        .padding(.trailing, Theme.Spacing.xxs)
        .padding(.vertical, Theme.Spacing.xxs)
        .panelSurface(radius: Theme.Radius.panel, elevation: 1)
        .padding(Theme.Spacing.l)
        .focusOnAppear($focused)
        .onChange(of: browser.pageFocusRequest) { _, _ in focused = true }
    }

    private func go() { browser.goToTypedPage() }
}

/// Bottom-of-sidebar button that appears once something downloads, with the list in a popover.
struct DownloadsButton: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let downloads = browser.downloads
        // Always there (like the Archive button), so recent downloads are one click away.
        IconButton(symbol: downloads.activeCount > 0 ? "arrow.down.circle.dotted" : "arrow.down.circle",
                   help: "Downloads") { downloads.isShowingList.toggle() }
            .accessibilityLabel("Downloads")
            .popover(isPresented: Bindable(downloads).isShowingList, arrowEdge: .top) {
                DownloadsList()
                    .environment(browser)
                    // A flat panel, not the system's vibrant popover material.
                    .presentationBackground(Theme.panel)
            }
    }
}

private struct DownloadsList: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let downloads = browser.downloads
        let items = Array(downloads.items.prefix(20))
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(spacing: Theme.Spacing.s) {
                Text("Downloads").font(Theme.Fonts.heading).foregroundStyle(Theme.text)
                Spacer()
                Button("Downloads Folder") {
                    NSWorkspace.shared.open(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0])
                }
                .buttonStyle(KeyButtonStyle(radius: Theme.Radius.control))
                Button("Clear") { downloads.clearFinished() }
                    .buttonStyle(KeyButtonStyle(radius: Theme.Radius.control))
            }
            if downloads.items.isEmpty {
                Text("No recent downloads").foregroundStyle(Theme.textSecondary).font(Theme.Fonts.body)
            }
            if !items.isEmpty {
                // The rows sit in a recessed tray, a hairline between each.
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            Rectangle().fill(Theme.hairline).frame(height: 1)
                                .padding(.leading, Theme.Spacing.m + Theme.Icons.size + Theme.Spacing.m)
                        }
                        row(item, downloads: downloads)
                    }
                }
                .traySurface()
            }
        }
        .padding(Theme.Spacing.l + Theme.Spacing.xxs)
        .frame(width: 320)
    }

    private func row(_ item: Downloads.Item, downloads: Downloads) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: item.state == .failed ? "exclamationmark.triangle" : "doc")
                .font(Theme.Icons.font)
                .foregroundStyle(item.state == .failed ? Theme.danger : Theme.textSecondary)
                .frame(width: Theme.Icons.size)
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(item.filename).font(Theme.Fonts.row).foregroundStyle(Theme.text)
                    .lineLimit(1).truncationMode(.middle)
                if item.state == .running {
                    ProgressTrack(value: item.progress, color: Theme.mark(browser.space.color, scheme))
                } else {
                    Text(item.isMissing ? "Moved or deleted"
                         : item.state == .finished && item.toClipboard ? "On the clipboard"
                         : item.state == .finished ? item.date.formatted(.relative(presentation: .named)) : "Failed or cancelled")
                        .font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary).monospacedDigit()
                }
            }
            Spacer()
            // To the clipboard: when it's done, or now, from wherever it's been filed since (PLAN.md 64).
            if item.state != .failed && !item.toClipboard {
                SmallKey(symbol: "doc.on.clipboard", help: "Move to Clipboard") { downloads.moveToClipboard(item) }
            } else if item.state == .finished && !item.isMissing {
                SmallKey(symbol: "doc.on.clipboard", help: "Copy Again") { downloads.moveToClipboard(item) }
            }
            if item.state == .running {
                SmallKey(symbol: "xmark", help: "Cancel") { downloads.cancel(item) }
            } else if item.state == .finished && !item.isMissing {
                SmallKey(symbol: "magnifyingglass", help: "Show in Finder") { downloads.reveal(item) }
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.m)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { downloads.open(item) }
    }
}

private enum FindBarMetrics {
    /// The find and page fields' well: a key's height less the panel's inset.
    static let fieldHeight: CGFloat = Theme.Icons.button - Theme.Spacing.xs
}

/// A download's progress: a thin well with the Space's mark filling it (not colour alone: the
/// value is also read out to VoiceOver).
private struct ProgressTrack: View {
    let value: Double
    let color: Color

    var body: some View {
        WellSurface(radius: Theme.Radius.small)
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule()
                        .fill(color)
                        .frame(width: max(geometry.size.width * min(max(value, 0), 1), 0))
                }
            }
            .frame(height: Theme.Spacing.xs)
            .accessibilityElement()
            .accessibilityLabel("Progress")
            .accessibilityValue("\(Int((min(max(value, 0), 1) * 100).rounded())) percent")
    }
}

/// A small icon key in a download row (clipboard, reveal, cancel): raised, sinks when pressed.
private struct SmallKey: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Theme.Icons.small)
                .frame(width: Theme.Spacing.xl + Theme.Spacing.s, height: Theme.Spacing.xl + Theme.Spacing.xs)
                .contentShape(Rectangle())
        }
        .buttonStyle(SmallKeyStyle())
        .foregroundStyle(Theme.textSecondary)
        .help(help)
        .accessibilityLabel(help)
    }

    private struct SmallKeyStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .background { KeySurface(raised: true, pressed: configuration.isPressed, radius: Theme.Radius.control) }
                .animation(Theme.Motion.press, value: configuration.isPressed)
        }
    }
}
