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
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                FocusRunningCard(moment: FocusMoment(session, now: browser.focusClock()))
            }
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
/// the setup sheet filled in the same way.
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
            .padding(10)
            .background(hue.fill(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(FocusPressStyle())
        .help(browser.help("Start Focus", .startFocus))
        .accessibilityLabel("Start Focus")
    }

    private func row(hue: FocusStyle.Hue, titled: Bool) -> some View {
        let task = browser.settings.focusLastTask
        return HStack(spacing: 9) {
            Image(systemName: browser.settings.focusLastIcon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hue.accent(scheme))
                .frame(width: 30, height: 30)
                .background(FocusStyle.onTint(scheme), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(task.isEmpty ? "Start a focus" : task)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                Text(FocusStyle.length(minutes: browser.settings.focusMinutes))
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // Asks for 100 pt for the task, so a long one doesn't force the short button.
            .frame(minWidth: 0, idealWidth: 100, maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                Image(systemName: "play.fill").font(.system(size: 9, weight: .bold))
                if titled { Text("Start").font(.system(size: 12, weight: .semibold, design: .rounded)) }
            }
            .foregroundStyle(hue.onAccent(scheme))
            .padding(.horizontal, titled ? 10 : 0)
            .frame(width: titled ? nil : 26, height: 26)
            .background(hue.accent(scheme), in: Capsule())
            .fixedSize()
        }
    }
}

struct FocusRunningCard: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let moment: FocusMoment

    var body: some View {
        let hue = moment.hue
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: moment.session.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(hue.accent(scheme))
                    .frame(width: 30, height: 30)
                    .background(FocusStyle.onTint(scheme), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(moment.session.task)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                    // A narrow sidebar gets a shorter caption rather than a cut-off one.
                    ViewThatFits(in: .horizontal) {
                        ForEach(moment.captions, id: \.self) { caption in
                            Text(caption).lineLimit(1).fixedSize()
                        }
                    }
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                moreButton(hue: hue)
            }
            if moment.session.listsTasks {
            }
            HStack(alignment: .center, spacing: 6) {
                Text(FocusStyle.countdown(moment.remaining))
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(hue.accent(scheme))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                actionButton(hue: hue)
            }
            FocusTimelineBar(segments: moment.segments, hue: moment.taskHue, now: moment.now, height: 8)
        }
        .padding(12)
        .background(hue.fill(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                Text(title).font(.system(size: 12, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(hue.accent(scheme))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(FocusStyle.onTint(scheme), in: Capsule())
            .fixedSize()
        }
        .buttonStyle(FocusPressStyle())
    }

    private func moreButton(hue: FocusStyle.Hue) -> some View {
        Button { showMenu() } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(FocusStyle.onTint(scheme).opacity(0.7), in: Circle())
        }
        .buttonStyle(FocusPressStyle())
        .help("More")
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: entry.endedEarly ? entry.icon : "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(hue.accent(scheme))
                    .frame(width: 30, height: 30)
                    .background(FocusStyle.onTint(scheme), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.endedEarly ? "Focus ended" : "Nice work")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                    // Not "· done" after tasks: it would read as the tasks being done, above the
                    // checkboxes asking whether they are.
                    Text(entry.endedEarly || !entry.tasks.isEmpty ? entry.task : "\(entry.task) · done")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button { browser.dismissFocusSummary() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(FocusStyle.onTint(scheme).opacity(0.7), in: Circle())
                }
                .buttonStyle(FocusPressStyle())
                .help("Dismiss")
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(FocusLog.duration(entry.focusedSeconds))
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .foregroundStyle(hue.accent(scheme))
                Text("focused")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            Text("Today: \(FocusLog.duration(browser.focusedToday()))")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
            if let time = entry.screenTime { breakdown(time, hue: hue) }
        }
        .padding(12)
        .background(hue.fill(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// Where the focus's time went, to look back on: Sail, other apps, away, the top sites.
    private func breakdown(_ time: FocusScreenTime, hue: FocusStyle.Hue) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Rectangle().fill(hue.track(scheme)).frame(height: 1)
            HStack(spacing: 0) {
                stat("Sail", time.sail)
                stat("Other apps", time.otherApps)
                stat("Away", time.away)
            }
            ForEach(time.topSites.prefix(3), id: \.site) { site in
                HStack(spacing: 6) {
                    Favicon(url: URL(string: "https://\(site.site)"), isLoading: false)
                        .frame(width: 14, height: 14)
                    Text(site.site).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(ScreenTimeModel.duration(site.seconds)).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.system(size: 11, weight: .medium, design: .rounded))
            }
            let notes = [time.resting >= 60 ? "Resting sites \(ScreenTimeModel.duration(time.resting)) (breaks)" : nil,
                         entry.unplannedBreaks > 0 ? "\(entry.unplannedBreaks) unplanned break\(entry.unplannedBreaks == 1 ? "" : "s")" : nil]
                .compactMap { $0 }
            ForEach(notes, id: \.self) { note in
                Text(note)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Button("Screen Time") { browser.windowToOpen = "screen-time" }
                .buttonStyle(.link)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
        }
    }

    private func stat(_ title: String, _ seconds: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(ScreenTimeModel.duration(seconds))
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Over a tab on a resting site during focus: when it opens again, and a way out.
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
                    .font(.system(size: 44, weight: .medium))
                    .foregroundStyle(hue.accent(scheme))
                    .frame(width: 112, height: 112)
                    .background(hue.fill(scheme), in: Circle())
                    .padding(.bottom, 22)
                Text("\(site) is resting")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 8)
                Text(opens.isBreak ? "It opens again at your break at \(Browser.focusTime(opens.date))."
                                   : "It opens again when your focus ends at \(Browser.focusTime(opens.date)).")
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                if let session = browser.focus {
                    HStack(spacing: 6) {
                        Text("You're focusing on").foregroundStyle(.secondary)
                        HStack(spacing: 5) {
                            Image(systemName: session.icon)
                            Text(session.task).lineLimit(1)
                        }
                        .foregroundStyle(FocusStyle.hue(for: session.icon).accent(scheme))
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(FocusStyle.hue(for: session.icon).fill(scheme), in: Capsule())
                    }
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .padding(.top, 18)
                }
                // Back to the nearest earlier page that isn't resting too (one that is would be refused).
                let back = tab.canGoBack ? tab.webView?.backForwardList.backList.last { !browser.isBlocking($0.url) } : nil
                HStack(spacing: 10) {
                    if let back {
                        pageButton("Go Back", symbol: "chevron.left", primary: true) { tab.webView?.go(to: back) }
                    }
                    pageButton("Close Tab", symbol: "xmark", primary: back == nil) { browser.close(tab) }
                }
                .padding(.top, 26)
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(FocusStyle.surface(scheme).opacity(scheme == .dark ? 1 : 0.6))
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: Layout.pageCorner, style: .continuous))
            .fontDesign(.rounded)
        }
    }

    private func pageButton(_ title: String, symbol: String, primary: Bool, action: @escaping () -> Void) -> some View {
        let hue = FocusStyle.breakHue
        return Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11, weight: .bold))
                Text(title).font(.system(size: 14, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(primary ? hue.onAccent(scheme) : Color.primary.opacity(0.75))
            .padding(.horizontal, 18)
            .frame(height: 38)
            .background(primary ? hue.accent(scheme) : FocusStyle.well(scheme), in: Capsule())
        }
        .buttonStyle(FocusPressStyle())
    }
}

/// The floating timer shown over other apps: icon in a progress ring, countdown, phase.
struct FocusPill: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        if let session = browser.focus {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                FocusPillContent(moment: FocusMoment(session, now: browser.focusClock()))
            }
        }
    }
}

struct FocusPillContent: View {
    @Environment(\.colorScheme) private var scheme
    let moment: FocusMoment

    var body: some View {
        let hue = moment.hue
        HStack(spacing: 10) {
            ZStack {
                Circle().stroke(hue.track(scheme), lineWidth: 3.5)
                Circle()
                    .trim(from: 0, to: moment.progress)
                    .stroke(hue.accent(scheme), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: moment.session.icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(hue.accent(scheme))
            }
            .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 0) {
                Text(FocusStyle.countdown(moment.remaining))
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(hue.accent(scheme))
                Text(moment.shortCaption)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            // A fixed width, so the panel never resizes as the phase changes.
            .frame(width: 104, alignment: .leading)
        }
        .padding(.leading, 8)
        .padding(.trailing, 16)
        .frame(height: 50)
        .background(hue.fill(scheme), in: Capsule())
        .background(FocusStyle.surface(scheme), in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(scheme == .dark ? 0.12 : 0.06)))
        .fixedSize()
    }
}
