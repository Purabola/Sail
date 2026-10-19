import SwiftUI
import WebKit

struct BrowserView: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        HStack(spacing: 0) {
            if browser.sidebarVisible {
                Sidebar()
                    .frame(width: 250)
                    .transition(.move(edge: .leading))
            }
            content
                .overlay(alignment: .topTrailing) {
                    if browser.isFinding { FindBar() }
                }
                .padding(EdgeInsets(top: 8, leading: browser.sidebarVisible ? 0 : 8, bottom: 8, trailing: 8))
        }
        // Flat tint in the Space's color (no blur; cheaper to draw).
        .background(browser.space.color.opacity(0.22))
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .leading) { hiddenSidebarReveal }
        .overlay {
            if browser.commandBar != nil {
                CommandBar()
            }
        }
        .ignoresSafeArea()
        .animation(.easeOut(duration: 0.18), value: browser.sidebarVisible)
        .animation(.easeOut(duration: 0.15), value: browser.sidebarPeek)
        .sheet(isPresented: Binding(
            get: { browser.editingSpaceID != nil },
            set: { if !$0 { browser.editingSpaceID = nil } }
        )) {
            if let space = browser.spaces.first(where: { $0.id == browser.editingSpaceID }) {
                SpaceEditor(space: space)
            }
        }
        .onAppear {
            SpaceSwipe.install(for: browser)
            browser.installPaneFocusMonitor()
        }
    }

    @ViewBuilder private var content: some View {
        if let split = browser.currentSplit {
            SplitContent(split: split)
        } else if let webView = browser.selectedTab?.webView {
            WebViewHost(webView: webView)
                .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
        } else {
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .controlBackgroundColor))
                .overlay {
                    VStack(spacing: 6) {
                        Text("No tab open").font(.headline)
                        Text("Press ⌘T to search or open a site").foregroundStyle(.secondary)
                    }
                }
        }
    }

    /// With the sidebar hidden, touching the left edge slides it in over the page until the mouse leaves.
    @ViewBuilder private var hiddenSidebarReveal: some View {
        if !browser.sidebarVisible {
            if browser.sidebarPeek {
                Sidebar()
                    .frame(width: 250)
                    .background(browser.space.color.opacity(0.22))
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .shadow(color: .black.opacity(0.25), radius: 16, x: 4)
                    .padding(.vertical, 6)
                    .padding(.leading, 6)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .onHover { if !$0 { browser.sidebarPeek = false } }
            } else {
                Color.clear
                    .frame(width: 8)
                    .contentShape(Rectangle())
                    .onHover { if $0 { browser.sidebarPeek = true } }
            }
        }
    }
}

/// Puts a tab's WKWebView into the window, swapping it when the tab changes.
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

/// Two-finger horizontal swipe on the sidebar switches Spaces.
@MainActor
enum SpaceSwipe {
    private static var accumulated: CGFloat = 0
    private static var tracking = false

    static func install(for browser: Browser) {
        guard browser.swipeMonitor == nil else { return }
        browser.swipeMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak browser] event in
            guard let browser, event.hasPreciseScrollingDeltas, isOverSidebar(event, browser) else { return event }
            switch event.phase {
            case .began:
                tracking = true
                accumulated = 0
            case .changed where tracking:
                accumulated += event.scrollingDeltaX
                // Mostly horizontal and far enough: switch once per gesture.
                if abs(accumulated) > 70, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
                    tracking = false
                    withAnimation(.easeOut(duration: 0.2)) {
                        browser.switchSpace(offset: accumulated < 0 ? 1 : -1)
                    }
                    return nil
                }
            case .ended, .cancelled:
                tracking = false
            default:
                break
            }
            return event
        }
    }

    private static func isOverSidebar(_ event: NSEvent, _ browser: Browser) -> Bool {
        guard browser.sidebarVisible || browser.sidebarPeek,
              let height = event.window?.contentView?.bounds.height else { return false }
        // AppKit measures from the bottom of the window, SwiftUI from the top.
        let point = CGPoint(x: event.locationInWindow.x, y: height - event.locationInWindow.y)
        return browser.sidebarFrame.contains(point)
    }
}

/// 2–4 panes with draggable dividers. Four panes can be columns or a 2×2 grid.
struct SplitContent: View {
    @Environment(Browser.self) private var browser
    let split: SplitGroup

    var body: some View {
        let tabs = browser.space.tabs(in: split)
        if split.layout == .grid && tabs.count == 4 {
            VSplitView {
                HSplitView { pane(tabs[0]); pane(tabs[1]) }
                HSplitView { pane(tabs[2]); pane(tabs[3]) }
            }
        } else {
            HSplitView {
                ForEach(tabs) { tab in pane(tab) }
            }
        }
    }

    private func pane(_ tab: Tab) -> some View {
        let isFocused = tab === browser.selectedTab
        return ZStack {
            if let webView = tab.webView {
                WebViewHost(webView: webView)
            } else {
                RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor))
            }
        }
        .overlay {
            // The focused pane gets an outline in the Space's color.
            RoundedRectangle(cornerRadius: 10)
                .stroke(isFocused ? browser.space.color : .clear, lineWidth: 2)
        }
        .overlay(alignment: .topTrailing) {
            if browser.hoveredPaneID == tab.id {
                HStack(spacing: 2) {
                    if split.tabIDs.count == 4 {
                        IconButton(symbol: split.layout == .grid ? "rectangle.split.3x1" : "square.grid.2x2",
                                   help: "Switch Layout") { browser.toggleSplitLayout() }
                    }
                    IconButton(symbol: "rectangle.badge.minus", help: "Remove from Split View") {
                        browser.removeFromSplit(tab)
                    }
                }
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(8)
            }
        }
        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
        .padding(3)
        .frame(minWidth: 200, minHeight: 150)
        .onHover { inside in
            if inside { browser.hoveredPaneID = tab.id } else if browser.hoveredPaneID == tab.id { browser.hoveredPaneID = nil }
        }
    }
}
