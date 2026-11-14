import SwiftUI
import WebKit

/// The Peek (PLAN.md 60): the shift-clicked page in a card floating over the window, the window
/// dimmed behind it. Clicking the dimmed part closes it. Its bar shows where it is, back and
/// forward, and at the top right (where Arc has them) Open as Tab and close.
struct PeekOverlay: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        ZStack {
            if let tab = browser.linkPeek {
                Color.black.opacity(0.22)
                    .contentShape(Rectangle())
                    .onTapGesture { browser.closePeek() }
                    .transition(.opacity)
                GeometryReader { geometry in
                    PeekCard(tab: tab) {
                        if let webView = tab.webView {
                            WebViewHost(webView: webView, takesFocus: browser.commandBar == nil)
                        } else {
                            Color(nsColor: .controlBackgroundColor)
                        }
                    }
                    .frame(width: PeekLayout.size(in: geometry.size).width, height: PeekLayout.size(in: geometry.size).height)
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2 + 4)
                }
                .transition(.scale(scale: 0.94).combined(with: .opacity))
            }
        }
        // While it fades out it's already gone: clicks go to the page under it.
        .allowsHitTesting(browser.linkPeek != nil)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: browser.linkPeek?.id)
    }
}

enum PeekLayout {
    /// Most of the window, leaving the page behind visible all round (as Arc's Peek does).
    static func size(in window: CGSize) -> CGSize {
        CGSize(width: max(min(window.width - 120, 1180), min(window.width - 24, 420)),
               height: max(window.height - 72, min(window.height - 24, 320)))
    }
}

/// The card around the Peek's page (its own view so design renders can put a stand-in page in).
struct PeekCard<Page: View>: View {
    @Environment(Browser.self) private var browser
    let tab: Tab
    @ViewBuilder let page: () -> Page

    var body: some View {
        VStack(spacing: 0) {
            bar
            page()
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: Layout.pageCorner - 2, bottomTrailingRadius: Layout.pageCorner - 2,
                                                  style: .continuous))
                .padding([.horizontal, .bottom], 5)
        }
        .background(browser.space.color.opacity(0.18))
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: Layout.pageCorner + 3, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Layout.pageCorner + 3, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        // The shadow belongs to the card's shape, not to everything drawn in it.
        .background(RoundedRectangle(cornerRadius: Layout.pageCorner + 3, style: .continuous)
            .fill(Color(nsColor: .windowBackgroundColor))
            .shadow(color: .black.opacity(0.3), radius: 30, y: 12))
    }

    private var bar: some View {
        HStack(spacing: 4) {
            barButton("chevron.left", help: "Back", enabled: tab.canGoBack) { tab.webView?.goBack() }
            barButton("chevron.right", help: "Forward", enabled: tab.canGoForward) { tab.webView?.goForward() }
            Group {
                if let icon = browser.favicons.image(for: tab.url) {
                    Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                } else {
                    Image(systemName: "globe").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 6)
            Text(tab.displayTitle)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            Text(tab.url?.host()?.replacingOccurrences(of: "www.", with: "") ?? "")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(-1)
            if tab.isLoading { ProgressView().controlSize(.mini).padding(.leading, 2) }
            Spacer(minLength: 8)
            Button {
                browser.promotePeek()
            } label: {
                Label("Open as Tab", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.07), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Open as Tab (⌘↩ or ⌘O)")
            barButton("xmark", help: "Close (Esc)", enabled: true) { browser.closePeek() }
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .foregroundStyle(.primary)
    }

    private func barButton(_ symbol: String, help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? .primary : .tertiary)
        .disabled(!enabled)
        .help(help)
    }
}

/// The shift-hover preview card, beside the mouse: below and to the right of it, flipped to stay
/// in the window. It never takes clicks (the mouse passes through to the page).
struct HoverPreviewLayer: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        GeometryReader { geometry in
            if let preview = browser.hoverPreview {
                let width = HoverPreviewCard.width
                let anchor = preview.anchor
                let right = anchor.x + 16 + width <= geometry.size.width - 8
                let x = right ? anchor.x + 16 : max(8, anchor.x - 16 - width)
                let below = anchor.y < geometry.size.height * 0.55
                HoverPreviewCard(preview: preview)
                    .frame(width: width)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: geometry.size.width, height: geometry.size.height,
                           alignment: below ? .topLeading : .bottomLeading)
                    .offset(x: x, y: below ? anchor.y + 18 : -(geometry.size.height - anchor.y + 14))
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: below ? .topLeading : .bottomLeading)))
                    .id(preview.id)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.12), value: browser.hoverPreview?.id)
    }
}

struct HoverPreviewCard: View {
    @Environment(Browser.self) private var browser
    static let width: CGFloat = 330
    let preview: HoverPreview

    var body: some View {
        let facts = preview.facts
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let icon = browser.favicons.image(for: preview.url) {
                    Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                } else {
                    Image(systemName: facts?.kind == .product ? "bag" : facts?.kind == .file ? "doc" : "globe")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Text(facts?.site.isEmpty == false ? facts!.site : preview.url.host() ?? "")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            if let facts {
                Text(facts.kind == .product && !facts.productName.isEmpty ? facts.productName : facts.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if facts.kind == .product { productFacts(facts) }
                if !facts.byline.isEmpty {
                    Text(facts.byline).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if !preview.summary.isEmpty {
                    Text(preview.summary)
                        .font(.system(size: 12.5))
                        .fixedSize(horizontal: false, vertical: true)
                } else if preview.bullets.isEmpty && preview.partial.isEmpty && !facts.description.isEmpty && facts.kind != .product {
                    Text(facts.description)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(preview.url.absoluteString).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.08)).frame(height: 10)
                RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.08)).frame(width: 200, height: 10)
            }
            if !preview.bullets.isEmpty || !preview.partial.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(preview.bullets.enumerated()), id: \.offset) { _, bullet in
                        bulletRow(bullet)
                    }
                    if !preview.partial.isEmpty { bulletRow(preview.partial).opacity(0.6) }
                }
            }
            footer
        }
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .windowBackgroundColor))
            .shadow(color: .black.opacity(0.22), radius: 14, y: 6))
    }

    @ViewBuilder private func productFacts(_ facts: LinkFacts) -> some View {
        if !facts.price.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(facts.price).font(.system(size: 17, weight: .bold)).monospacedDigit()
                if !facts.listPrice.isEmpty {
                    Text(facts.listPrice).font(.system(size: 12)).strikethrough().foregroundStyle(.secondary)
                }
                if !facts.discount.isEmpty {
                    Text(facts.discount)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.green.opacity(0.85), in: Capsule())
                }
            }
        }
        let details = [facts.availability, facts.rating, facts.brand.isEmpty ? "" : "by \(facts.brand)"].filter { !$0.isEmpty }
        if !details.isEmpty {
            HStack(spacing: 6) {
                ForEach(Array(details.enumerated()), id: \.offset) { index, detail in
                    if index > 0 { Text("·").foregroundStyle(.tertiary) }
                    Text(detail)
                        .foregroundStyle(index == 0 && !facts.availability.isEmpty
                                         ? (facts.inStock == false ? Color.orange : Color.green) : Color.secondary)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
        }
    }

    private func bulletRow(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(browser.space.color).frame(width: 4, height: 4).offset(y: -2)
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var footer: some View {
        switch preview.phase {
        case .fetching:
            status("Reading the page…", spinning: true)
        case .summarizing:
            status("Summarizing on this Mac…", spinning: true)
        case .done:
            status(preview.summarized ? "Summarized on this Mac" : "From the page's own details", symbol: preview.summarized ? "sparkle" : "doc.text")
        case .failed(let why):
            status(why, symbol: "exclamationmark.circle")
        }
    }

    private func status(_ text: String, spinning: Bool = false, symbol: String? = nil) -> some View {
        HStack(spacing: 5) {
            if spinning { ProgressView().controlSize(.mini) }
            if let symbol { Image(systemName: symbol) }
            Text(text).lineLimit(2)
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.tertiary)
    }
}
