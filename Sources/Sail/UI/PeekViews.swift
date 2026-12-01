import SwiftUI
import WebKit

/// The Peek (PLAN.md 60): the shift-clicked page in a card floating over the window, the window
/// dimmed behind it. Clicking the dimmed part closes it. Its bar shows where it is, back and
/// forward, and at the top right (where Arc has them) Open as Tab and close.
struct PeekOverlay: View {
    @Environment(Browser.self) private var browser
    /// The window dimmed behind the card: the dark desk colour, thinly, so it darkens in both modes.
    private static let scrim = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(hex: "#19191A").withAlphaComponent(isDark ? 0.45 : 0.18)
    })

    var body: some View {
        ZStack {
            if let tab = browser.linkPeek {
                Self.scrim
                    .contentShape(Rectangle())
                    .onTapGesture { browser.closePeek() }
                    .transition(.opacity)
                GeometryReader { geometry in
                    PeekCard(tab: tab) {
                        if let webView = tab.webView {
                            WebViewHost(webView: webView, takesFocus: browser.commandBar == nil)
                        } else {
                            Theme.page
                        }
                    }
                    .frame(width: PeekLayout.size(in: geometry.size).width, height: PeekLayout.size(in: geometry.size).height)
                    .position(x: geometry.size.width / 2, y: geometry.size.height / 2 + 4)
                }
                .transition(.opacity)
            }
        }
        // While it fades out it's already gone: clicks go to the page under it.
        .allowsHitTesting(browser.linkPeek != nil)
        .animation(Theme.Motion.enter, value: browser.linkPeek?.id)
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
        // A piece of desk floating over the window, with the page lying in it as a sheet.
        let outer = RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous)
        VStack(spacing: 0) {
            bar
            page()
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: Theme.Radius.key, bottomTrailingRadius: Theme.Radius.key,
                                                  style: .continuous))
                .padding([.horizontal, .bottom], Theme.Spacing.xs)
        }
        .background(Theme.desk)
        .clipShape(outer)
        .overlay(outer.strokeBorder(Theme.hairline, lineWidth: 1))
        // The shadow belongs to the card's shape, not to everything drawn in it.
        .background { PanelSurface(radius: Theme.Radius.sheet, elevation: 2) }
    }

    private var bar: some View {
        HStack(spacing: Theme.Spacing.xs) {
            barButton("chevron.left", help: "Back", enabled: tab.canGoBack) { tab.webView?.goBack() }
            barButton("chevron.right", help: "Forward", enabled: tab.canGoForward) { tab.webView?.goForward() }
            Group {
                if let icon = browser.favicons.image(for: tab.url) {
                    Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                } else {
                    Image(systemName: "globe").font(Theme.Icons.font).foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(.leading, Theme.Spacing.s)
            Text(tab.displayTitle)
                .font(Theme.Fonts.rowEmphasis)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            Text(tab.url?.host()?.replacingOccurrences(of: "www.", with: "") ?? "")
                .font(Theme.Fonts.detail)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .layoutPriority(-1)
            if tab.isLoading { ProgressView().controlSize(.mini).padding(.leading, Theme.Spacing.xxs) }
            Spacer(minLength: Theme.Spacing.m)
            Button {
                browser.promotePeek()
            } label: {
                Label("Open as Tab", systemImage: "arrow.up.left.and.arrow.down.right")
                    .font(Theme.Fonts.rowEmphasis)
            }
            .buttonStyle(KeyButtonStyle(radius: Theme.Radius.control))
            .help("Open as Tab (⌘↩ or ⌘O)")
            barButton("xmark", help: "Close (Esc)", enabled: true) { browser.closePeek() }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .frame(height: 36)
        .foregroundStyle(Theme.text)
    }

    private func barButton(_ symbol: String, help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Theme.Icons.font)
                .frame(width: Theme.Icons.button - Theme.Spacing.xs, height: Theme.Icons.button - Theme.Spacing.xs)
                .contentShape(Rectangle())
        }
        .buttonStyle(.hover)
        .foregroundStyle(enabled ? Theme.text : Theme.textTertiary)
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(help)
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
                    .transition(.opacity)
                    .id(preview.id)
            }
        }
        .allowsHitTesting(false)
        .animation(Theme.Motion.hover, value: browser.hoverPreview?.id)
    }
}

struct HoverPreviewCard: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    static let width: CGFloat = 330
    let preview: HoverPreview

    var body: some View {
        let facts = preview.facts
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(spacing: Theme.Spacing.s) {
                if let icon = browser.favicons.image(for: preview.url) {
                    Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                } else {
                    Image(systemName: facts?.kind == .product ? "bag" : facts?.kind == .file ? "doc" : "globe")
                        .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                }
                Text(facts?.site.isEmpty == false ? facts!.site : preview.url.host() ?? "")
                    .font(Theme.Fonts.caption.weight(.medium))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            if let facts {
                Text(facts.kind == .product && !facts.productName.isEmpty ? facts.productName : facts.title)
                    .font(Theme.Fonts.row.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                if facts.kind == .product { productFacts(facts) }
                if !facts.byline.isEmpty {
                    Text(facts.byline).font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                }
                if !preview.summary.isEmpty {
                    Text(preview.summary)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                } else if preview.bullets.isEmpty && preview.partial.isEmpty && !facts.description.isEmpty && facts.kind != .product {
                    Text(facts.description)
                        .font(Theme.Fonts.detail)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(preview.url.absoluteString).font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary).lineLimit(2)
                // Placeholder lines while the page is read: shallow wells.
                WellSurface(radius: Theme.Radius.small).frame(height: 10)
                WellSurface(radius: Theme.Radius.small).frame(width: 200, height: 10)
            }
            if !preview.bullets.isEmpty || !preview.partial.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    ForEach(Array(preview.bullets.enumerated()), id: \.offset) { _, bullet in
                        bulletRow(bullet)
                    }
                    if !preview.partial.isEmpty { bulletRow(preview.partial).opacity(0.6) }
                }
            }
            footer
        }
        .padding(Theme.Spacing.l)
        .panelSurface(radius: Theme.Radius.panel, elevation: 1)
    }

    @ViewBuilder private func productFacts(_ facts: LinkFacts) -> some View {
        if !facts.price.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
                Text(facts.price).font(Theme.Fonts.display(17)).foregroundStyle(Theme.text)
                if !facts.listPrice.isEmpty {
                    Text(facts.listPrice).font(Theme.Fonts.detail).strikethrough().foregroundStyle(Theme.textSecondary)
                        .monospacedDigit()
                }
                if !facts.discount.isEmpty {
                    // A pill-shaped status: the saving, in the success colour on a faint wash of it.
                    Text(facts.discount)
                        .font(Theme.Fonts.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.success)
                        .padding(.horizontal, Theme.Spacing.s).padding(.vertical, Theme.Spacing.xxs)
                        .background(Theme.success.opacity(0.14), in: Capsule())
                }
            }
        }
        let details = [facts.availability, facts.rating, facts.brand.isEmpty ? "" : "by \(facts.brand)"].filter { !$0.isEmpty }
        if !details.isEmpty {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(Array(details.enumerated()), id: \.offset) { index, detail in
                    if index > 0 { Text("·").foregroundStyle(Theme.textTertiary) }
                    Text(detail)
                        .foregroundStyle(index == 0 && !facts.availability.isEmpty
                                         ? (facts.inStock == false ? Theme.warning : Theme.success) : Theme.textSecondary)
                }
            }
            .font(Theme.Fonts.caption.weight(.medium))
            .lineLimit(1)
        }
    }

    private func bulletRow(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.s) {
            Circle().fill(Theme.mark(browser.space.color, scheme)).frame(width: 4, height: 4).offset(y: -2)
            Text(text).font(Theme.Fonts.detail).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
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
        HStack(spacing: Theme.Spacing.xs) {
            if spinning { ProgressView().controlSize(.mini) }
            if let symbol { Image(systemName: symbol) }
            Text(text).lineLimit(2)
        }
        .font(Theme.Fonts.caption)
        .foregroundStyle(Theme.textSecondary)
    }
}
