import SwiftUI
import AppKit

/// The app gate's card over the browser window (PLAN.md section 70): what's resting, what the
/// bank holds, and the one step the ladder offers now: the pause, Ask, or the appeal.
struct AppGateOverlay: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        if let prompt = browser.appGate.prompt, browser.focusChallenge == nil {
            ZStack {
                Color.black.opacity(0.32)
                    .contentShape(Rectangle())
                    .onTapGesture {}
                AppGateCard(prompt: prompt)
                    .padding(24)
            }
            .ignoresSafeArea()
            .transition(.opacity)
            .onExitCommand { browser.appGate.back() }
        }
    }
}

struct AppGateCard: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let prompt: GatePrompt

    var body: some View {
        let hue = FocusStyle.hue(for: browser.focus?.icon ?? FocusStyle.icons[0])
        VStack(alignment: .leading, spacing: Theme.Spacing.xl + Theme.Spacing.xxs) {
            header(hue)
            bankLine
            step(hue)
        }
        .padding(Theme.Spacing.xxl)
        .frame(width: 440)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous).strokeBorder(Theme.hairline))
        .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
        .tint(hue.accent(scheme))
    }

    private func header(_ hue: FocusStyle.Hue) -> some View {
        HStack(spacing: Theme.Spacing.l) {
            AppIcon(bundleID: prompt.app.bundleID)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(prompt.step == .browser ? "\(prompt.app.name) stays closed" : "\(prompt.app.name) is resting")
                    .font(Theme.Fonts.display(20))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let focus = browser.focus {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let left = max(0, (browser.focusPhase?.until ?? focus.end()).timeIntervalSince(browser.focusClock()))
                        Text("\(focus.task) · \(FocusStyle.countdown(left)) left in this block")
                            .font(Theme.Fonts.body)
                            .monospacedDigit()
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var bankLine: some View {
        if prompt.step != .browser {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let balance = browser.appGate.balance()
                HStack(spacing: Theme.Spacing.s) {
                    Image(systemName: "hourglass").font(Theme.Icons.small)
                    Text(balance >= 1 ? "Bank: \(FocusStyle.countdown(balance))" : "Bank empty")
                        .monospacedDigit()
                    Text("· \(prompt.group == .hard ? "spends at 2×" : "spends at 1×") · fills with \(browser.focus?.gate?.percent ?? 15) % of focus")
                        .foregroundStyle(Theme.textTertiary)
                }
                .font(Theme.Fonts.detail)
                .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    @ViewBuilder private func step(_ hue: FocusStyle.Hue) -> some View {
        switch prompt.step {
        case .pass:
            EmptyView()
        case .pause:
            pause(hue)
        case .ask:
            ask(hue)
        case .appeal, .browser:
            appeal(hue)
        }
    }

    private func pause(_ hue: FocusStyle.Hue) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            TimelineView(.animation(minimumInterval: 1 / 30)) { _ in
                let total = Double(AppGate.pauseSeconds)
                let left = max(0, (prompt.pauseEnds ?? .now).timeIntervalSince(browser.focusClock()))
                HStack(spacing: Theme.Spacing.l) {
                    ZStack {
                        Circle().stroke(hue.track(scheme), lineWidth: 4)
                        Circle()
                            .trim(from: 0, to: Theme.Motion.reduce ? 1 : CGFloat(left / total))
                            .stroke(hue.accent(scheme), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(Int(left.rounded(.up)))")
                            .font(Theme.Fonts.heading)
                            .monospacedDigit()
                    }
                    .frame(width: 40, height: 40)
                    Text("Opening \(prompt.app.name) from your bank. Still want it?")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            backButton(hue, prominent: true)
        }
    }

    private func ask(_ hue: FocusStyle.Hue) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            Text("Your bank is empty. Why do you need \(prompt.app.name) right now?")
                .font(Theme.Fonts.rowEmphasis)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Reason", text: Bindable(prompt).reason, prompt: Text("Be specific: who, what, and why it can't wait"), axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.Fonts.body)
                .lineLimit(3...5)
                .padding(Theme.Spacing.m)
                .background { WellSurface(radius: Theme.Radius.control) }
                .disabled(prompt.asking)
                .onSubmit { browser.appGate.ask() }
            if let error = prompt.error {
                Text(error).font(Theme.Fonts.caption).foregroundStyle(Theme.danger)
            }
            HStack(spacing: Theme.Spacing.m) {
                backButton(hue, prominent: false)
                Button { browser.appGate.ask() } label: {
                    HStack(spacing: Theme.Spacing.s) {
                        if prompt.asking { ProgressView().controlSize(.small) }
                        Text(prompt.asking ? "Asking…" : "Ask").font(Theme.Fonts.rowEmphasis.weight(.semibold))
                    }
                    .foregroundStyle(hue.onAccent(scheme))
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                }
                .buttonStyle(FocusKeyStyle(face: .prominent(hue), radius: Theme.Radius.panel))
                .disabled(prompt.asking || prompt.reason.trimmingCharacters(in: .whitespacesAndNewlines).count < AppGateController.minimumReason)
                .keyboardShortcut(.defaultAction)
            }
            appealLink
        }
    }

    private func appeal(_ hue: FocusStyle.Hue) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            if let verdict = prompt.verdict {
                Text("“\(verdict.reason)”")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(Theme.Spacing.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background { WellSurface(radius: Theme.Radius.control) }
            } else if let error = prompt.error {
                Text("\(error) That's not a yes.").font(Theme.Fonts.body).foregroundStyle(Theme.textSecondary)
            } else if prompt.step == .browser {
                Text("Other browsers stay closed during focus blocks. Open the page in Sail, or wait for your break.")
                    .font(Theme.Fonts.body).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Your bank is empty. Set an OpenAI key in Settings › Focus to ask the agent, or wait for your break.")
                    .font(Theme.Fonts.body).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            backButton(hue, prominent: true)
            appealLink
        }
    }

    private func backButton(_ hue: FocusStyle.Hue, prominent: Bool) -> some View {
        Button { browser.appGate.back() } label: {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: "leaf.fill").font(Theme.Icons.font)
                Text("Back to focus").font(prominent ? Theme.Fonts.heading : Theme.Fonts.rowEmphasis.weight(.semibold))
            }
            .foregroundStyle(prominent ? hue.onAccent(scheme) : Theme.text)
            .frame(maxWidth: .infinity)
            .frame(height: prominent ? 44 : 38)
        }
        .buttonStyle(FocusKeyStyle(face: prominent ? .prominent(hue) : .key, radius: Theme.Radius.panel))
        .keyboardShortcut(prominent ? .defaultAction : .cancelAction)
    }

    private var appealLink: some View {
        Button { browser.appGate.appeal() } label: {
            Text("Take the challenge to open it for \(AppGate.appealMinutes) minutes")
                .font(Theme.Fonts.caption.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
        }
        .buttonStyle(FocusKeyStyle(face: .flat, radius: Theme.Radius.control))
        .disabled(prompt.asking)
    }
}

/// An app's icon from its bundle, or a plain symbol when it can't be found.
private struct AppIcon: View {
    let bundleID: String

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .interpolation(.high)
        } else {
            Image(systemName: "app.dashed")
                .font(Theme.Fonts.input)
                .foregroundStyle(Theme.textSecondary)
        }
    }
}
