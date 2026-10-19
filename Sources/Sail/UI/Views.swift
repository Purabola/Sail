import SwiftUI
import WebKit

struct BrowserView: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        HStack(spacing: 0) {
            if browser.sidebarVisible {
                Sidebar()
                    .frame(width: 240)
                    .transition(.move(edge: .leading))
            }
            content
                .padding(browser.sidebarVisible ? EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 8)
                                                : EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
        }
        // Flat tint in the Space's color (no blur; cheaper to draw).
        .background(browser.space.color.opacity(0.22))
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea()
        .overlay {
            if browser.commandBar != nil {
                CommandBar()
            }
        }
        .animation(.easeOut(duration: 0.18), value: browser.sidebarVisible)
    }

    @ViewBuilder private var content: some View {
        if let webView = browser.selectedTab?.webView {
            WebViewHost(webView: webView)
                .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
        } else {
            RoundedRectangle(cornerRadius: 10)
                .fill(.background)
                .overlay {
                    VStack(spacing: 6) {
                        Text("No tabs open").font(.headline)
                        Text("Press ⌘T to open one").foregroundStyle(.secondary)
                    }
                }
        }
    }
}

/// Puts a tab's existing WKWebView into the window, swapping it when the tab changes.
struct WebViewHost: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.cornerRadius = 10
        container.layer?.masksToBounds = true
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        guard webView.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }
}

struct Sidebar: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let tab = browser.selectedTab
        VStack(alignment: .leading, spacing: 10) {
            // Room for the window's close/minimise/zoom buttons, plus navigation.
            HStack(spacing: 2) {
                Spacer()
                ExtensionButtons()
                IconButton(symbol: "chevron.left", disabled: !(tab?.canGoBack ?? false)) { tab?.webView?.goBack() }
                IconButton(symbol: "chevron.right", disabled: !(tab?.canGoForward ?? false)) { tab?.webView?.goForward() }
                IconButton(symbol: tab?.isLoading == true ? "xmark" : "arrow.clockwise", disabled: tab == nil) {
                    if tab?.isLoading == true { tab?.webView?.stopLoading() } else { tab?.webView?.reload() }
                }
            }
            .frame(height: 28)
            .padding(.top, 6)

            Button { browser.commandBar = .editCurrent } label: {
                HStack {
                    Text(tab?.url?.host() ?? "Search or enter URL")
                        .lineLimit(1)
                        .foregroundStyle(tab == nil ? .secondary : .primary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button { browser.commandBar = .newTab } label: {
                Label("New Tab", systemImage: "plus")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ScrollView {
                VStack(spacing: 2) {
                    // Pinned tabs (folders get their own UI in Phase 1; for now they're flattened).
                    ForEach(browser.space.pinnedTabs) { tab in
                        TabRow(tab: tab, isSelected: tab.id == browser.space.selectedTabID)
                    }
                    if !browser.space.pinnedTabs.isEmpty {
                        Divider().padding(.vertical, 6)
                    }
                    ForEach(browser.space.today) { tab in
                        TabRow(tab: tab, isSelected: tab.id == browser.space.selectedTabID)
                    }
                }
            }

            SpaceSwitcher()
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }
}

struct TabRow: View {
    @Environment(Browser.self) private var browser
    let tab: Tab
    let isSelected: Bool
    private var hovering: Bool { browser.hoveredTabID == tab.id }

    var body: some View {
        HStack(spacing: 8) {
            Favicon(tab: tab)
            Text(tab.displayTitle)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            if hovering || isSelected {
                Button { browser.close(tab) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? AnyShapeStyle(.background) : AnyShapeStyle(.primary.opacity(hovering ? 0.06 : 0)))
                .shadow(color: .black.opacity(isSelected ? 0.08 : 0), radius: 1, y: 1)
        }
        .contentShape(Rectangle())
        .onTapGesture { browser.select(tab) }
        .contextMenu {
            if tab.isPinned {
                Button("Unpin Tab") { browser.unpin(tab) }
            } else {
                Button("Pin Tab") { browser.pin(tab) }
            }
            Button(tab.isPinned ? "Close (Sleep) Tab" : "Close Tab") { browser.close(tab) }
        }
        .onHover { inside in
            if inside { browser.hoveredTabID = tab.id }
            else if browser.hoveredTabID == tab.id { browser.hoveredTabID = nil }
        }
    }
}

/// The site's first letter on a small coloured tile, or a spinner while loading.
struct Favicon: View {
    let tab: Tab

    var body: some View {
        ZStack {
            if tab.isLoading {
                ProgressView().controlSize(.mini)
            } else {
                let host = tab.url?.host()?.replacingOccurrences(of: "www.", with: "") ?? "?"
                RoundedRectangle(cornerRadius: 4)
                    .fill(.secondary.opacity(0.25))
                    .overlay {
                        Text(host.prefix(1).uppercased())
                            .font(.system(size: 10, weight: .bold))
                    }
            }
        }
        .frame(width: 16, height: 16)
        // Faded while asleep: a quick visual check that sleeping works (may be dropped later).
        .opacity(tab.isAwake ? 1 : 0.45)
    }
}

struct SpaceSwitcher: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        HStack(spacing: 8) {
            Text(browser.space.name)
                .font(.callout.weight(.medium))
            Spacer()
            ForEach(browser.spaces) { space in
                Button { browser.switchSpace(to: space) } label: {
                    Circle()
                        .fill(space.color)
                        .frame(width: 10, height: 10)
                        .overlay {
                            Circle().stroke(.primary.opacity(space.id == browser.currentSpaceID ? 0.6 : 0), lineWidth: 1.5)
                                .padding(-3)
                        }
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(space.name)
            }
        }
        .padding(.horizontal, 6)
    }
}

struct IconButton: View {
    let symbol: String
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(disabled ? .tertiary : .secondary)
        .disabled(disabled)
    }
}

/// Arc-style ⌘T / ⌘L bar: type a URL or search, or jump to an open tab.
struct CommandBar: View {
    @Environment(Browser.self) private var browser
    @FocusState private var focused: Bool

    private var matches: [Tab] {
        let query = browser.commandText.lowercased()
        guard !query.isEmpty, browser.commandBar == .newTab else { return [] }
        return browser.space.allTabs.filter {
            $0.displayTitle.lowercased().contains(query) || ($0.url?.absoluteString.lowercased().contains(query) ?? false)
        }
        .prefix(5).map { $0 }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.15)
                .ignoresSafeArea()
                .onTapGesture { browser.commandBar = nil }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search or enter URL", text: Bindable(browser).commandText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 18))
                        .focused($focused)
                        .onSubmit { browser.submit(browser.commandText) }
                        .onExitCommand { browser.commandBar = nil }
                }
                .padding(16)

                if !matches.isEmpty {
                    Divider()
                    ForEach(matches) { tab in
                        Button {
                            browser.select(tab)
                            browser.commandBar = nil
                        } label: {
                            HStack(spacing: 10) {
                                Favicon(tab: tab)
                                Text(tab.displayTitle).lineLimit(1)
                                Spacer()
                                Text("Switch to tab").font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 36)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.bottom, 6)
                }
            }
            .frame(width: 560)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.25), radius: 30, y: 10)
            .padding(.top, 120)
        }
        .onAppear { focused = true }
    }
}
