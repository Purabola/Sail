import SwiftUI

/// ⌘F bar in the top-right of the page. Enter / ⌘G: next, ⇧Enter / ⇧⌘G: previous, Escape: close.
struct FindBar: View {
    @Environment(Browser.self) private var browser
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find on page", text: Bindable(browser).findText)
                .textFieldStyle(.plain)
                .frame(width: 180)
                .focused($focused)
                .onSubmit { browser.find(backwards: NSEvent.modifierFlags.contains(.shift)) }
                .onChange(of: browser.findText) { _, _ in browser.find() }
                .onExitCommand { browser.closeFind() }
            if !browser.findFoundMatch && !browser.findText.isEmpty {
                Text("Not found").font(.caption).foregroundStyle(.red)
            }
            IconButton(symbol: "chevron.up", help: browser.help("Previous", .findPrevious)) { browser.find(backwards: true) }
            IconButton(symbol: "chevron.down", help: browser.help("Next", .findNext)) { browser.find() }
            IconButton(symbol: "xmark", help: "Close (Esc)") { browser.closeFind() }
        }
        .padding(.leading, 10)
        .padding(.vertical, 2)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
        .padding(14)
        .focusOnAppear($focused)
        .onChange(of: browser.findFocusRequest) { _, _ in focused = true }
    }
}

/// ⌥⌘G bar in a PDF, where the find bar goes: type a page, Enter jumps to it, Escape closes.
struct PageBar: View {
    @Environment(Browser.self) private var browser
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.text").foregroundStyle(.secondary)
            Text("Page").foregroundStyle(.secondary)
            TextField(browser.pdfPageCount.map { "1–\($0)" } ?? "", text: Bindable(browser).pageText)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .frame(width: 54)
                .padding(.vertical, 2)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                .focused($focused)
                .onSubmit { go() }
                .onChange(of: browser.pageText) { _, text in
                    let digits = text.filter(\.isNumber)
                    if digits != text { browser.pageText = digits }
                    browser.pageInvalid = false
                }
                .onExitCommand { browser.closeGoToPage() }
            if let count = browser.pdfPageCount {
                Text("of \(count)").foregroundStyle(.secondary).monospacedDigit()
            }
            if browser.pageInvalid {
                Text("No such page").font(.caption).foregroundStyle(.red)
            }
            IconButton(symbol: "arrow.right", help: "Go (Return)") { go() }
            IconButton(symbol: "xmark", help: "Close (Esc)") { browser.closeGoToPage() }
        }
        .padding(.leading, 10)
        .padding(.vertical, 2)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
        .padding(14)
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
            .popover(isPresented: Bindable(downloads).isShowingList, arrowEdge: .top) {
                DownloadsList()
                    .environment(browser)
            }
    }
}

private struct DownloadsList: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let downloads = browser.downloads
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Downloads").font(.headline)
                Spacer()
                Button("Downloads Folder") {
                    NSWorkspace.shared.open(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0])
                }
                .controlSize(.small)
                Button("Clear") { downloads.clearFinished() }.controlSize(.small)
            }
            if downloads.items.isEmpty {
                Text("No recent downloads").foregroundStyle(.secondary).font(.callout)
            }
            ForEach(downloads.items.prefix(20)) { item in
                HStack(spacing: 8) {
                    Image(systemName: item.state == .failed ? "exclamationmark.triangle" : "doc")
                        .foregroundStyle(item.state == .failed ? .red : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.filename).lineLimit(1).truncationMode(.middle)
                        if item.state == .running {
                            ProgressView(value: item.progress).controlSize(.small)
                        } else {
                            Text(item.isMissing ? "Moved or deleted"
                                 : item.state == .finished && item.toClipboard ? "On the clipboard"
                                 : item.state == .finished ? item.date.formatted(.relative(presentation: .named)) : "Failed or cancelled")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    // To the clipboard: when it's done, or now, from wherever it's been filed since (PLAN.md 64).
                    if item.state != .failed && !item.toClipboard {
                        RowButton(symbol: "doc.on.clipboard", help: "Move to Clipboard") { downloads.moveToClipboard(item) }
                    } else if item.state == .finished && !item.isMissing {
                        RowButton(symbol: "doc.on.clipboard", help: "Copy Again") { downloads.moveToClipboard(item) }
                    }
                    if item.state == .running {
                        RowButton(symbol: "xmark", help: "Cancel") { downloads.cancel(item) }
                    } else if item.state == .finished && !item.isMissing {
                        RowButton(symbol: "magnifyingglass", help: "Show in Finder") { downloads.reveal(item) }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { downloads.open(item) }
            }
        }
        .padding(14)
        .frame(width: 320)
    }
}
