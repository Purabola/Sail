import SwiftUI
import AppKit

/// Where the running focus is at `now`: the phase, the stretch of timeline it's in, and its colour.
struct FocusMoment {
    let session: FocusSession
    let now: Date
    let phase: FocusPhase
    let segments: [FocusSegment]
    let segment: FocusSegment?

    init(_ session: FocusSession, now: Date) {
        self.session = session
        self.now = now
        phase = session.phase(at: now)
        segments = session.segments()
        segment = segments.first { now >= $0.start && now < $0.end }
    }

    var taskHue: FocusStyle.Hue { FocusStyle.hue(for: session.icon) }

    var hue: FocusStyle.Hue {
        switch phase {
        case .plannedBreak: FocusStyle.breakHue
        case .unplannedBreak: FocusStyle.unplannedHue
        default: taskHue
        }
    }

    var remaining: TimeInterval { (phase.until ?? now).timeIntervalSince(now) }

    /// How far through the current stretch (for the ring).
    var progress: Double {
        guard let segment else { return 1 }
        let length = segment.end.timeIntervalSince(segment.start)
        return length > 0 ? min(1, max(0, now.timeIntervalSince(segment.start) / length)) : 1
    }

    var caption: String {
        switch phase {
        case .focus(let block, let count, _): count > 1 ? "Focus · \(block) of \(count)" : "Focus"
        case .plannedBreak(let until): "Break · back at \(Browser.focusTime(until))"
        case .unplannedBreak: "Unplanned break"
        case .finished: "Done"
        }
    }

    /// The caption, then shorter ones for a narrow sidebar.
    var captions: [String] {
        switch phase {
        case .plannedBreak(let until): [caption, "Back at \(Browser.focusTime(until))", "Break"]
        case .focus(let block, let count, _) where count > 1: [caption, "\(block) of \(count)"]
        default: [caption]
        }
    }

    var shortCaption: String {
        switch phase {
        case .focus: session.task
        case .plannedBreak: "Break"
        case .unplannedBreak: "Unplanned break"
        case .finished: "Done"
        }
    }
}

/// The timer, at the bottom of the sidebar (it pushes the tab list up; the list scrolls). Icon,
/// task, countdown, where you are in the plan, and Break / ••• End Focus.
struct FocusSidebarCard: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        if let session = browser.focus {
            // browser.focusNow changes once a second (focusTick): the one clock for card and pill.
            FocusRunningCard(moment: FocusMoment(session, now: browser.focusNow))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let entry = browser.focusSummary {
            FocusSummaryCard(entry: entry)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if browser.space.showsFocusStart {
            FocusStartCard()
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// No focus running, in a Space that keeps one handy: last time's task, and Start, which opens
/// the setup sheet filled in the same way. The whole card is a key: it sinks while pressed.
struct FocusStartCard: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let hue = FocusStyle.hue(for: browser.settings.focusLastIcon)
        Button { browser.openFocusSetup() } label: {
            // A narrow sidebar keeps room for the task: just the play button.
            ViewThatFits(in: .horizontal) {
                row(hue: hue, titled: true)
                row(hue: hue, titled: false)
            }
            .padding(Theme.Spacing.m + Theme.Spacing.xxs)
        }
        .buttonStyle(FocusKeyStyle(face: .key, radius: Theme.Radius.panel))
        .help(browser.help("Start Focus", .startFocus))
        .accessibilityLabel("Start Focus")
    }

    private func row(hue: FocusStyle.Hue, titled: Bool) -> some View {
        let task = browser.settings.focusLastTask
        return HStack(spacing: Theme.Spacing.m) {
            FocusIconTile(symbol: browser.settings.focusLastIcon, hue: hue)
            VStack(alignment: .leading, spacing: 1) {
                Text(task.isEmpty ? "Start a focus" : task)
                    .font(Theme.Fonts.rowEmphasis)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(FocusStyle.length(minutes: browser.settings.focusMinutes))
                    .font(Theme.Fonts.detail)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            // Asks for 100 pt for the task, so a long one doesn't force the short button.
            .frame(minWidth: 0, idealWidth: 100, maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Theme.Spacing.xs) {
                Image(systemName: "play.fill").font(Theme.Icons.small)
                if titled { Text("Start").font(Theme.Fonts.detail.weight(.semibold)) }
            }
            .foregroundStyle(hue.onAccent(scheme))
            .padding(.horizontal, titled ? Theme.Spacing.m + Theme.Spacing.xxs : 0)
            .frame(width: titled ? nil : 26, height: 26)
            .background(hue.accent(scheme), in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            .fixedSize()
        }
    }
}

/// A task's icon on a small tile washed with its colour (cards, the summary).
struct FocusIconTile: View {
    @Environment(\.colorScheme) private var scheme
    let symbol: String
    let hue: FocusStyle.Hue
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .font(Theme.Icons.font)
            .foregroundStyle(hue.accent(scheme))
            .frame(width: size, height: size)
            .background(hue.fill(scheme), in: RoundedRectangle(cornerRadius: Theme.Radius.key, style: .continuous))
    }
}

struct FocusRunningCard: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let moment: FocusMoment

    var body: some View {
        let hue = moment.hue
        VStack(alignment: .leading, spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
            HStack(spacing: Theme.Spacing.m) {
                FocusIconTile(symbol: moment.session.icon, hue: hue)
                VStack(alignment: .leading, spacing: 1) {
                    Text(moment.session.task)
                        .font(Theme.Fonts.rowEmphasis)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    // A narrow sidebar gets a shorter caption rather than a cut-off one.
                    ViewThatFits(in: .horizontal) {
                        ForEach(moment.captions, id: \.self) { caption in
                            Text(caption).lineLimit(1).fixedSize()
                        }
                    }
                    .font(Theme.Fonts.detail)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 0)
                moreButton(hue: hue)
            }
            if moment.session.listsTasks {
            }
            HStack(alignment: .center, spacing: Theme.Spacing.s) {
                Text(FocusStyle.countdown(moment.remaining))
                    .font(Theme.Fonts.display(30))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: Theme.Spacing.xs)
                actionButton(hue: hue)
            }
            FocusTimelineBar(segments: moment.segments, hue: moment.taskHue, now: moment.now, height: 8)
            if let bank = browser.appGate.bankStatus() {
                FocusBankRow(balance: bank.balance, whole: bank.whole, hue: moment.taskHue)
            }
        }
        .padding(Theme.Spacing.l)
        .panelSurface(radius: Theme.Radius.panel, elevation: 0)
        .animation(FocusStyle.spring, value: moment.phase.isFocus)
    }

    @ViewBuilder private func actionButton(hue: FocusStyle.Hue) -> some View {
        if moment.phase.isBreak {
            ViewThatFits(in: .horizontal) {
                pill("Back to focus", symbol: "arrow.uturn.backward", hue: hue) { browser.endBreakEarly() }
                pill("Back", symbol: "arrow.uturn.backward", hue: hue) { browser.endBreakEarly() }
            }
            .help("End the break now and get back to it")
        } else {
            pill("Break", symbol: "cup.and.saucer.fill", hue: hue) { browser.requestFocusBreak() }
                .help(browser.help("Take an unplanned break (after a short challenge)", .focusBreak))
        }
    }

    private func pill(_ title: String, symbol: String, hue: FocusStyle.Hue, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.xs) {
                Image(systemName: symbol).font(Theme.Icons.small).foregroundStyle(hue.accent(scheme))
                Text(title).font(Theme.Fonts.detail.weight(.semibold)).foregroundStyle(Theme.text)
            }
            .padding(.horizontal, Theme.Spacing.m + Theme.Spacing.xxs)
            .frame(height: 26)
            .fixedSize()
        }
        .buttonStyle(FocusKeyStyle(face: .key))
    }

    private func moreButton(hue: FocusStyle.Hue) -> some View {
        Button { showMenu() } label: {
            Image(systemName: "ellipsis")
                .font(Theme.Icons.font)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 24, height: 24)
        }
        .buttonStyle(FocusKeyStyle(face: .flat))
        .help("More")
        .accessibilityLabel("More")
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.addItem(FocusMenuItem(title: "End Focus…") { [weak browser] in browser?.requestEndFocus() })
        // The peeked sidebar stays open while the menu is.
        browser.focusMenuOpen = true
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        browser.focusMenuOpen = false
    }
}

/// A menu item that runs a closure.
final class FocusMenuItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func runAction() { run() }
}

/// After a focus: how it went, until you dismiss it.
struct FocusSummaryCard: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let entry: FocusLog.Entry

    var body: some View {
        let hue = FocusStyle.breakHue
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(spacing: Theme.Spacing.m) {
                FocusIconTile(symbol: entry.endedEarly ? entry.icon : "checkmark", hue: hue)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.endedEarly ? "Focus ended" : "Nice work")
                        .font(Theme.Fonts.rowEmphasis)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    // Not "· done" after tasks: it would read as the tasks being done, above the
                    // checkboxes asking whether they are.
                    Text(entry.endedEarly || !entry.tasks.isEmpty ? entry.task : "\(entry.task) · done")
                        .font(Theme.Fonts.detail)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button { browser.dismissFocusSummary() } label: {
                    Image(systemName: "xmark")
                        .font(Theme.Icons.small)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(FocusKeyStyle(face: .flat))
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
            HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.xs) {
                Text(FocusLog.duration(entry.focusedSeconds))
                    .font(Theme.Fonts.display(22))
                    .foregroundStyle(Theme.text)
                Text("focused")
                    .font(Theme.Fonts.detail)
                    .foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 0)
            }
            Text("Today: \(FocusLog.duration(browser.focusedToday()))")
                .font(Theme.Fonts.detail)
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
            if let time = entry.screenTime { breakdown(time, hue: hue) }
        }
        .padding(Theme.Spacing.l)
        .panelSurface(radius: Theme.Radius.panel, elevation: 0)
    }

    /// Where the focus's time went, to look back on: Sail, other apps, away, the top sites.
    private func breakdown(_ time: FocusScreenTime, hue: FocusStyle.Hue) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack(spacing: 0) {
                stat("Sail", time.sail)
                stat("Other apps", time.otherApps)
                stat("Away", time.away)
            }
            ForEach(time.topSites.prefix(3), id: \.site) { site in
                HStack(spacing: Theme.Spacing.s) {
                    Favicon(url: URL(string: "https://\(site.site)"), isLoading: false)
                        .frame(width: 14, height: 14)
                    Text(site.site).lineLimit(1).foregroundStyle(Theme.text)
                    Spacer(minLength: Theme.Spacing.xs)
                    Text(ScreenTimeModel.duration(site.seconds)).monospacedDigit().foregroundStyle(Theme.textSecondary)
                }
                .font(Theme.Fonts.caption)
            }
            let notes = [time.resting >= 60 ? "Resting sites \(ScreenTimeModel.duration(time.resting)) (breaks)" : nil,
                         entry.unplannedBreaks > 0 ? "\(entry.unplannedBreaks) unplanned break\(entry.unplannedBreaks == 1 ? "" : "s")" : nil,
                         entry.gateSummary.map { "Other apps: \($0)" }]
                .compactMap { $0 }
            ForEach(notes, id: \.self) { note in
                Text(note)
                    .font(Theme.Fonts.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Button("Screen Time") { browser.windowToOpen = "screen-time" }
                .buttonStyle(.link)
                .font(Theme.Fonts.caption.weight(.semibold))
        }
    }

    private func stat(_ title: String, _ seconds: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(ScreenTimeModel.duration(seconds))
                .font(Theme.Fonts.rowEmphasis.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Over a tab on a resting site during focus: when it opens again, and a way out. One of Sail's own
/// pages: the page colour, a quiet leaf tile, the title in the display face, keys to leave.
struct FocusBlockedPage: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let tab: Tab

    var body: some View {
        if let url = tab.focusBlockedURL {
            let _ = browser.focusPhase  // redraws at a phase change ("opens at your break…")
            let site = ContentBlocker.siteKey(url) ?? "This site"
            let opens = browser.focusSitesOpen()
            let hue = FocusStyle.breakHue
            VStack(spacing: 0) {
                Image(systemName: "leaf")
                    .font(Theme.Fonts.display(44).weight(.regular))
                    .foregroundStyle(hue.accent(scheme))
                    .frame(width: 112, height: 112)
                    .background(hue.fill(scheme), in: RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous))
                    .padding(.bottom, Theme.Spacing.xxl)
                Text("\(site) is resting")
                    .font(Theme.Fonts.display(24))
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center)
                    .padding(.bottom, Theme.Spacing.m)
                Text(opens.isBreak ? "It opens again at your break at \(Browser.focusTime(opens.date))."
                                   : "It opens again when your focus ends at \(Browser.focusTime(opens.date)).")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                if let session = browser.focus {
                    let taskHue = FocusStyle.hue(for: session.icon)
                    HStack(spacing: Theme.Spacing.s) {
                        Text("You're focusing on").foregroundStyle(Theme.textSecondary)
                        HStack(spacing: Theme.Spacing.xs) {
                            Image(systemName: session.icon).font(Theme.Icons.font)
                            Text(session.task).lineLimit(1)
                        }
                        .foregroundStyle(taskHue.accent(scheme))
                        .padding(.horizontal, Theme.Spacing.m + Theme.Spacing.xxs)
                        .frame(height: 26)
                        .background(taskHue.fill(scheme), in: Capsule())
                    }
                    .font(Theme.Fonts.rowEmphasis)
                    .padding(.top, Theme.Spacing.xl + Theme.Spacing.xxs)
                }
                // Back to the nearest earlier page that isn't resting too (one that is would be refused).
                let back = tab.canGoBack ? tab.webView?.backForwardList.backList.last { !browser.isBlocking($0.url) } : nil
                HStack(spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
                    if let back {
                        pageButton("Go Back", symbol: "chevron.left", primary: true) { tab.webView?.go(to: back) }
                    }
                    pageButton("Close Tab", symbol: "xmark", primary: back == nil) { browser.close(tab) }
                }
                .padding(.top, Theme.Spacing.xxl + Theme.Spacing.xxs)
            }
            .padding(Theme.Spacing.xxl + Theme.Spacing.s)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.page)
            .clipShape(RoundedRectangle(cornerRadius: Layout.pageCorner, style: .continuous))
        }
    }

    private func pageButton(_ title: String, symbol: String, primary: Bool, action: @escaping () -> Void) -> some View {
        let hue = FocusStyle.breakHue
        return Button(action: action) {
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: symbol).font(Theme.Icons.small)
                Text(title).font(Theme.Fonts.rowEmphasis.weight(.semibold))
            }
            .foregroundStyle(primary ? hue.onAccent(scheme) : Theme.text)
            .padding(.horizontal, Theme.Spacing.xl + Theme.Spacing.xxs)
            .frame(height: 38)
        }
        .buttonStyle(FocusKeyStyle(face: primary ? .prominent(hue) : .key))
    }
}

/// The floating timer shown over other apps: icon in a progress ring, countdown, phase.
struct FocusPill: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        if let session = browser.focus {
            // In a gated app (§70): the bank draining, or its pass running down, instead.
            // Redrawn each second through browser.focusNow (focusTick), not a timer of its own.
            FocusPillContent(moment: FocusMoment(session, now: browser.focusNow), meter: browser.appGate.meter())
        }
    }
}

/// A pill-shaped status on a flat panel colour with a hairline rim. No SwiftUI shadow: the panel
/// is sized to fit, so one would be cut off; the window draws its own.
struct FocusPillContent: View {
    @Environment(\.colorScheme) private var scheme
    let moment: FocusMoment
    var meter: AppGateController.Meter? = nil

    var body: some View {
        let hue = moment.hue
        let ringColor = meter.map { $0.isPass ? hue.accent(scheme) : Theme.warning } ?? hue.accent(scheme)
        let ring = meter?.fraction ?? moment.progress
        HStack(spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
            ZStack {
                Circle().stroke(hue.track(scheme), lineWidth: 3.5)
                Circle()
                    .trim(from: 0, to: ring)
                    .stroke(ringColor, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: meter == nil ? moment.session.icon : meter!.isPass ? "lock.open" : "hourglass")
                    .font(Theme.Icons.font)
                    .foregroundStyle(ringColor)
            }
            .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 0) {
                Text(FocusStyle.countdown(meter?.seconds ?? moment.remaining))
                    .font(Theme.Fonts.display(18))
                    .monospacedDigit()
                    .foregroundStyle(meter.map { !$0.isPass && $0.seconds < 30 } == true ? Theme.warning : Theme.text)
                Text(meter.map { $0.isPass ? "\($0.app) pass" : "Bank · \($0.app)" + ($0.rate > 1 ? " 2×" : "") } ?? moment.shortCaption)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            // A fixed width, so the panel never resizes as the phase changes.
            .frame(width: 104, alignment: .leading)
        }
        .padding(.leading, Theme.Spacing.m)
        .padding(.trailing, Theme.Spacing.xl)
        .frame(height: 50)
        .background(Theme.panel, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
        .fixedSize()
    }
}


/// The time bank on the sidebar card (§70): what you can spend in other apps now, filling as you
/// focus, against the most it can reach this focus.
struct FocusBankRow: View {
    @Environment(\.colorScheme) private var scheme
    let balance: TimeInterval
    let whole: TimeInterval
    let hue: FocusStyle.Hue

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "hourglass")
                .font(Theme.Icons.small)
                .foregroundStyle(hue.accent(scheme))
            Text("Bank \(FocusStyle.countdown(balance))")
                .font(Theme.Fonts.detail.weight(.semibold))
                .foregroundStyle(Theme.text)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(hue.track(scheme))
                    Capsule().fill(hue.accent(scheme))
                        .frame(width: whole > 0 ? geometry.size.width * min(1, balance / whole) : 0)
                }
            }
            .frame(height: 4)
            Text("of \(FocusStyle.countdown(whole))")
                .font(Theme.Fonts.detail)
                .foregroundStyle(Theme.textTertiary)
        }
        .monospacedDigit()
        .lineLimit(1)
        .help("Time you can spend in other apps. It fills with a share of your focus time and drains while you use them.")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Bank \(FocusStyle.countdown(balance)) of \(FocusStyle.countdown(whole))")
    }
}
