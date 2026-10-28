import SwiftUI
import AppKit

// The challenge ("gauntlet") before an unplanned break or ending a focus early: intention, math,
// reading, a written answer, chores, then a breathing minute. The rules are in FocusGauntlet; this
// is how it looks. Opened by `browser.focusChallenge` (Browser+Focus.swift), closed by Esc /
// "Never mind" (`cancelFocusChallenge`, progress discarded), by passing (`FocusGauntlet.finish`),
// or by a planned break or the end arriving meanwhile. Dev: SAIL_FOCUS_SKIP_CHALLENGE=1 adds "Skip".

/// The challenge over the whole window: dims everything; clicking outside does nothing.
struct FocusChallengeOverlay: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        if let gauntlet = browser.focusGauntlet, browser.focusChallenge == gauntlet.kind {
            ZStack {
                Color.black.opacity(0.32)
                    .contentShape(Rectangle())
                    .onTapGesture {}
                // A short window scrolls the card instead of cutting it off.
                GeometryReader { geometry in
                    ScrollView {
                        FocusChallengeCard(gauntlet: gauntlet)
                            .padding(24)
                            .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                    }
                    .scrollIndicators(.never)
                }
            }
            .ignoresSafeArea()
            .transition(.opacity.combined(with: .scale(scale: 0.98)))
        }
    }
}

extension Browser {
    /// The challenge opened, closed, or switched between a break and ending: start a fresh run
    /// (or drop the old one), and own Esc and the arrow keys while it's open.
    func focusChallengeChanged() {
        focusGauntlet?.stop()
        guard let kind = focusChallenge else {
            focusGauntlet = nil
            focusChallengeKeys?.remove()
            focusChallengeKeys = nil
            focusPage()  // closed (Never mind, passed, or a planned break came): the page gets the keys back
            return
        }
        let gauntlet = FocusGauntlet(kind: kind, browser: self)
        focusGauntlet = gauntlet
        gauntlet.start()
        if focusChallengeKeys == nil {
            focusChallengeKeys = FocusChallengeKeys()
            focusChallengeKeys?.install(browser: self)
        }
    }
}

/// Keys the challenge owns while it's open, whatever has the keyboard: Esc leaves it, and the
/// arrow keys walk the maze (they'd otherwise scroll, or go nowhere).
@MainActor final class FocusChallengeKeys {
    enum Action: Equatable { case cancel, handled, pass }

    private var monitor: Any?

    func install(browser: Browser) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak browser] event in
            guard let browser, browser.focusChallenge != nil, browser.commandBar == nil,
                  let window = event.window, window.isBrowserWindow, window.attachedSheet == nil else { return event }
            // Mid-composition (Pinyin, Kana…), Esc and the arrows belong to the input method. Not
            // in a field that can't compose any more (a chore just done): its marked text stays.
            // An Esc the input method passes on still closes the challenge (NoPasteField.onCancel).
            if let text = window.firstResponder as? NSTextView, text.isEditable, text.inputContext != nil,
               text.hasMarkedText() { return event }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            switch Self.action(keyCode: event.keyCode, modifiers: modifiers, gauntlet: browser.focusGauntlet) {
            case .cancel:
                browser.cancelFocusChallenge()
                return nil
            case .handled:
                return nil
            case .pass:
                return event
            }
        }
    }

    func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    static func action(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, gauntlet: FocusGauntlet?) -> Action {
        guard modifiers.isEmpty else { return .pass }
        if keyCode == 53 { return .cancel }
        if let gauntlet, gauntlet.handleKey(keyCode) { return .handled }
        return .pass
    }
}

// MARK: - The card

struct FocusChallengeCard: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let gauntlet: FocusGauntlet

    static let width: CGFloat = 540

    var body: some View {
        let hue = FocusStyle.hue(for: browser.focus?.icon ?? FocusStyle.icons[0])
        VStack(alignment: .leading, spacing: 22) {
            header(hue)
            stage(hue)
                .modifier(FocusShake(shakes: CGFloat(gauntlet.mistakes)))
                .animation(.linear(duration: 0.42), value: gauntlet.mistakes)
                .id(gauntlet.stage)
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 24)), removal: .opacity))
            // The cooldown has its own way back (and, at the end, a big one).
            if gauntlet.stage != .cooldown { footer }
        }
        .padding(26)
        .frame(width: Self.width)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(FocusStyle.surface(scheme))
                .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.22), radius: 30, y: 14)
        }
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.primary.opacity(scheme == .dark ? 0.1 : 0.05)))
        .fontDesign(.rounded)
        .animation(FocusStyle.spring, value: gauntlet.stage)
        .tint(hue.accent(scheme))
    }

    private func header(_ hue: FocusStyle.Hue) -> some View {
        let stages = FocusGauntlet.Stage.allCases
        let current = gauntlet.stage.rawValue
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: browser.focus?.icon ?? FocusStyle.icons[0])
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(hue.accent(scheme))
                    .frame(width: 44, height: 44)
                    .background(hue.fill(scheme), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(gauntlet.kind == .endEarly ? "Before you end this focus" : "Before your break")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                    Text("Step \(current + 1) of \(stages.count) · \(gauntlet.stage.title)")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            // The stages as dots; the one you're on stretches into a pill. Not buttons: no skipping.
            HStack(spacing: 6) {
                ForEach(stages, id: \.self) { stage in
                    let index = stage.rawValue
                    Capsule()
                        .fill(index <= current ? hue.accent(scheme) : hue.track(scheme))
                        .opacity(index < current ? 0.55 : 1)
                        .frame(width: index == current ? 34 : 10, height: 10)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement()
            .accessibilityLabel("Step \(current + 1) of \(stages.count): \(gauntlet.stage.title)")
        }
    }

    @ViewBuilder
    private func stage(_ hue: FocusStyle.Hue) -> some View {
        switch gauntlet.stage {
        case .intention: IntentionStage(gauntlet: gauntlet, hue: hue)
        case .math: MathStage(gauntlet: gauntlet, hue: hue)
        case .reading: ReadingStage(gauntlet: gauntlet, hue: hue)
        case .writing: WritingStage(gauntlet: gauntlet, hue: hue)
        case .chores: ChoresStage(gauntlet: gauntlet, hue: hue)
        case .cooldown: CooldownStage(gauntlet: gauntlet, hue: hue)
        }
    }

    static func neverMind(_ browser: Browser, scheme: ColorScheme) -> some View {
        Button { browser.cancelFocusChallenge() } label: {
            HStack(spacing: 7) {
                Text("Never mind, back to focus")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                Text("esc")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .background(FocusStyle.well(scheme), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .foregroundStyle(.secondary)
        }
        .buttonStyle(FocusPressStyle())
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Spacer()
            Self.neverMind(browser, scheme: scheme)
            if browser.store.isTestStore, ProcessInfo.processInfo.environment["SAIL_FOCUS_SKIP_CHALLENGE"] != nil {
                Button("Skip (dev)") { browser.passFocusChallenge() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
    }
}

// MARK: - Shared pieces

/// A soft side-to-side shake (wrong answers): one wobble per step of `shakes`.
struct FocusShake: GeometryEffect {
    var shakes: CGFloat
    var animatableData: CGFloat {
        get { shakes }
        set { shakes = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 7 * sin(shakes * .pi * 4), y: 0))
    }
}

/// A small spinning arc (ProgressView can't be drawn into the design renders).
struct FocusSpinner: View {
    var color: Color

    var body: some View {
        TimelineView(.animation) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            Circle()
                .trim(from: 0.1, to: 0.78)
                .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(turn * 360))
                .frame(width: 15, height: 15)
        }
    }
}

/// Stage title and one line of what to do.
struct ChallengeTitle: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 17, weight: .bold, design: .rounded))
            Text(detail)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The big rounded button (`prominent`) or its quiet sibling.
struct ChallengeButton: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    var symbol: String?
    let hue: FocusStyle.Hue
    var prominent = true
    var enabled = true
    var height: CGFloat = 44
    /// Return presses it. Only where no text box is taking Return at the same time.
    var returnKey = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let symbol { Image(systemName: symbol).font(.system(size: 13, weight: .bold)) }
                Text(title).font(.system(size: 15, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(prominent ? hue.onAccent(scheme) : Color.primary.opacity(0.85))
            .padding(.horizontal, 20)
            .frame(height: height)
            .background(prominent ? hue.accent(scheme) : FocusStyle.well(scheme),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: hue.deep.opacity(prominent && enabled && scheme == .light ? 0.25 : 0), radius: 6, y: 3)
        }
        .buttonStyle(FocusPressStyle())
        .keyboardShortcut(returnKey ? .defaultAction : nil)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }
}

/// Progress as chunky pips: done ones solid, the rest a soft track. Grows when a miss adds one.
struct ChallengePips: View {
    @Environment(\.colorScheme) private var scheme
    let done: Int
    let total: Int
    let hue: FocusStyle.Hue

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<max(total, 1), id: \.self) { index in
                Capsule()
                    .fill(index < done ? hue.accent(scheme) : hue.track(scheme))
                    .frame(height: 8)
            }
        }
        .frame(maxWidth: 220)
        .animation(FocusStyle.spring, value: total)
        .animation(FocusStyle.spring, value: done)
    }
}

/// A soft note: mint for good news, rose for a miss, a quiet well otherwise.
struct ChallengeNote: View {
    @Environment(\.colorScheme) private var scheme
    enum Tone { case good, miss, plain }
    let tone: Tone
    var symbol: String?
    let text: String
    var detail: String?

    var body: some View {
        let hue = tone == .good ? FocusStyle.mint : FocusStyle.rose
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(tone == .plain ? Color.secondary : hue.accent(scheme))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                if let detail {
                    Text(detail)
                        .font(.system(size: 13, weight: .regular, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(tone == .plain ? FocusStyle.well(scheme) : hue.fill(scheme).opacity(scheme == .dark ? 0.9 : 0.75),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// A rounded well around an answer field; outlined in the task colour once the answer is right.
struct ChallengeWell<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    var height: CGFloat?
    var outline: Color?
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(height: height)
            .background(FocusStyle.well(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(outline ?? .clear, lineWidth: 1.5))
    }
}

/// `target` with what's been typed so far coloured in: right characters in the task colour, the
/// first wrong one marked in rose, the rest waiting.
func typedProgress(_ target: String, correct: Int, typed: Int, hue: FocusStyle.Hue, scheme: ColorScheme) -> AttributedString {
    var result = AttributedString()
    for (index, character) in target.enumerated() {
        var piece = AttributedString(String(character))
        if index < correct {
            piece.foregroundColor = hue.accent(scheme)
        } else if index == correct, typed > correct {
            piece.foregroundColor = FocusStyle.rose.accent(scheme)
            piece.backgroundColor = FocusStyle.rose.fill(scheme)
        } else {
            piece.foregroundColor = Color.primary.opacity(0.55)
        }
        result += piece
    }
    return result
}

// MARK: - 1. Intention

struct IntentionStage: View {
    @Environment(\.colorScheme) private var scheme
    @Bindable var gauntlet: FocusGauntlet
    let hue: FocusStyle.Hue

    var body: some View {
        let typed = gauntlet.intentionText.count
        let correct = gauntlet.intentionCorrectPrefix
        VStack(alignment: .leading, spacing: 14) {
            ChallengeTitle(title: "Say it first", detail: "Type this sentence exactly, letter for letter. Pasting is off.")
            Text(typedProgress(gauntlet.sentence, correct: correct, typed: typed, hue: hue, scheme: scheme))
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(hue.fill(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            ChallengeWell(height: 76, outline: gauntlet.intentionMatches ? hue.accent(scheme) : nil) {
                ChallengeInput(text: $gauntlet.intentionText, placeholder: "Start typing…", fontSize: 16,
                               caret: hue.accent(scheme)) { gauntlet.submitIntention() }
            }
            HStack {
                if gauntlet.intentionMatches {
                    Label("That's it", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(FocusStyle.mint.accent(scheme))
                } else if typed > correct {
                    Label(correct == gauntlet.sentence.count ? "Remove the extra letters at the end" : "Check the highlighted letter",
                          systemImage: "exclamationmark.circle")
                        .foregroundStyle(FocusStyle.rose.accent(scheme))
                } else if gauntlet.intentionNudge {
                    Text("Not finished yet").foregroundStyle(.secondary)
                } else {
                    Text("\(correct) of \(gauntlet.sentence.count) characters").foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                ChallengeButton(title: "Continue", symbol: "arrow.right", hue: hue, enabled: gauntlet.intentionMatches) {
                    gauntlet.submitIntention()
                }
            }
            .font(.system(size: 13, weight: .medium, design: .rounded))
        }
    }
}

// MARK: - 2. Math

struct MathStage: View {
    @Environment(\.colorScheme) private var scheme
    @Bindable var gauntlet: FocusGauntlet
    let hue: FocusStyle.Hue

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                ChallengeTitle(title: "Math", detail: "Get \(gauntlet.mathRequired) right. Type the number"
                               + (gauntlet.mathRequired < FocusGauntlet.mathCap ? "; a miss adds one more." : "."))
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    Text("\(gauntlet.mathCorrect) of \(gauntlet.mathRequired)")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    ChallengePips(done: gauntlet.mathCorrect, total: gauntlet.mathRequired, hue: hue)
                        .frame(width: 120)
                }
            }
            let problem = gauntlet.mathMissed ?? gauntlet.mathProblem
            VStack(alignment: .leading, spacing: 10) {
                Text(problem.topic.uppercased())
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .kerning(0.5)
                    .foregroundStyle(hue.accent(scheme))
                Text(problem.prompt)
                    .font(.system(size: 17, weight: .medium, design: .rounded))
                    .lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FocusStyle.well(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            if let missed = gauntlet.mathMissed {
                ChallengeNote(tone: .miss, symbol: "arrow.uturn.left.circle.fill",
                              text: "Not quite. The answer is \(missed.answer.text).", detail: missed.explanation)
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    HStack {
                        if gauntlet.mathLocked, let until = gauntlet.mathLockedUntil {
                            Label("Two misses in a row. Take a breath: \(FocusStyle.countdown(until.timeIntervalSince(gauntlet.clock())))",
                                  systemImage: "wind")
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Spacer()
                        ChallengeButton(title: "Next problem", symbol: "arrow.right", hue: hue, enabled: !gauntlet.mathLocked,
                                        returnKey: true) {
                            gauntlet.nextMath()
                        }
                    }
                }
            } else {
                HStack(spacing: 10) {
                    ChallengeWell(height: 46) {
                        ChallengeInput(text: $gauntlet.mathInput, placeholder: "Your answer", monospaced: true, fontSize: 17,
                                       caret: hue.accent(scheme), focusToken: gauntlet.mathCorrect * 100 + gauntlet.mathRequired) {
                            gauntlet.submitMath()
                        }
                    }
                    ChallengeButton(title: "Check", hue: hue, enabled: gauntlet.mathInput.contains(where: \.isNumber), height: 46) {
                        gauntlet.submitMath()
                    }
                }
                Group {
                    if let cheer = gauntlet.mathCheer {
                        Label(cheer, systemImage: "sparkles").foregroundStyle(FocusStyle.mint.accent(scheme))
                    } else {
                        Text("Fractions (3/4) and decimals (0.75) both work.").foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 13, weight: .medium, design: .rounded))
            }
        }
    }
}

// MARK: - 3. Reading & Writing

struct ReadingStage: View {
    @Environment(\.colorScheme) private var scheme
    let gauntlet: FocusGauntlet
    let hue: FocusStyle.Hue

    var body: some View {
        let question = gauntlet.reading
        let pick = gauntlet.readingPick
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                ChallengeTitle(title: "Reading & Writing", detail: "Answer \(gauntlet.readingRequired) right."
                               + (gauntlet.readingRequired < FocusGauntlet.readingCap ? " A miss adds one more." : ""))
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    Text("\(gauntlet.readingCorrect) of \(gauntlet.readingRequired)")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    ChallengePips(done: gauntlet.readingCorrect, total: gauntlet.readingRequired, hue: hue)
                        .frame(width: 120)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(question.kind.rawValue.uppercased())
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .kerning(0.5)
                    .foregroundStyle(hue.accent(scheme))
                Text(question.passage)
                    .font(.system(size: 15, weight: .regular, design: .serif))
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FocusStyle.well(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(question.question)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 6) {
                ForEach(Array(question.choices.enumerated()), id: \.offset) { index, choice in
                    choiceRow(index, choice, question: question, pick: pick)
                }
            }
            if let pick {
                let right = pick == question.correctIndex
                ChallengeNote(tone: right ? .good : .miss, symbol: right ? "checkmark.circle.fill" : "arrow.uturn.left.circle.fill",
                              text: right ? "Nice." : gauntlet.readingAdded ? "Not this time. One more question added." : "Not this time.",
                              detail: question.explanation)
                HStack {
                    Spacer()
                    ChallengeButton(title: gauntlet.readingCorrect >= gauntlet.readingRequired ? "Continue" : "Next question",
                                    symbol: "arrow.right", hue: hue, returnKey: true) { gauntlet.nextReading() }
                }
            }
        }
    }

    private func choiceRow(_ index: Int, _ choice: String, question: ReadingQuestion, pick: Int?) -> some View {
        let letter = String(UnicodeScalar(UInt8(65 + index)))
        let answered = pick != nil
        let isRight = index == question.correctIndex
        let isPick = index == pick
        let tint: FocusStyle.Hue? = answered ? (isRight ? FocusStyle.mint : isPick ? FocusStyle.rose : nil) : nil
        return Button { gauntlet.pickReading(index) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 11) {
                Text(letter)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(tint.map { $0.onAccent(scheme) } ?? Color.secondary)
                    .frame(width: 24, height: 24)
                    .background(tint.map { $0.accent(scheme) } ?? FocusStyle.onTint(scheme), in: Circle())
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 7 }
                Text(choice)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(tint.map { $0.fill(scheme) } ?? FocusStyle.well(scheme), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .opacity(answered && tint == nil ? 0.5 : 1)
        }
        .buttonStyle(FocusPressStyle())
        .disabled(answered)
    }
}

// MARK: - 4. Written answer

struct WritingStage: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(Browser.self) private var browser
    @Bindable var gauntlet: FocusGauntlet
    let hue: FocusStyle.Hue

    var body: some View {
        let minWords = gauntlet.writingPrompt?.minWords ?? 60
        let words = gauntlet.wordCount
        let passed = gauntlet.grade?.pass == true
        VStack(alignment: .leading, spacing: 14) {
            ChallengeTitle(title: "A short answer",
                           detail: "At least \(minWords) words, typed by you. "
                               + (gauntlet.claudeWillGrade ? "Claude grades it." : "Sail grades it."))
            Group {
                if let prompt = gauntlet.writingPrompt {
                    VStack(alignment: .leading, spacing: 8) {
                        if gauntlet.writingFromClaude {
                            Label("Written by Claude", systemImage: "sparkles")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .foregroundStyle(hue.accent(scheme))
                        }
                        Text(prompt.prompt)
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack(spacing: 10) {
                        FocusSpinner(color: hue.accent(scheme))
                        Text("Claude is writing your question…")
                            .font(.system(size: 14, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hue.fill(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            ChallengeWell(height: 170, outline: passed ? FocusStyle.mint.accent(scheme) : nil) {
                ChallengeInput(text: $gauntlet.writingText, placeholder: "Your answer, with a specific example…", multiline: true,
                               fontSize: 15, editable: !gauntlet.grading && !passed && gauntlet.writingPrompt != nil,
                               caret: hue.accent(scheme), focusToken: gauntlet.writingPrompt == nil ? 0 : 1)
            }
            HStack(spacing: 10) {
                Text("\(words) / \(minWords) words")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(words >= minWords ? FocusStyle.mint.accent(scheme) : Color.secondary)
                Spacer()
                if gauntlet.grading {
                    FocusSpinner(color: hue.accent(scheme))
                    Text("Grading…")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                } else if passed {
                    ChallengeButton(title: "Continue", symbol: "arrow.right", hue: hue) { gauntlet.continueFromWriting() }
                } else {
                    ChallengeButton(title: gauntlet.grade == nil ? "Submit" : "Try again", hue: hue,
                                    enabled: gauntlet.writingPrompt != nil && words > 0) { gauntlet.submitWriting() }
                }
            }
            if let grade = gauntlet.grade, !gauntlet.grading {
                ChallengeNote(tone: grade.pass ? .good : .miss,
                              symbol: grade.pass ? "checkmark.circle.fill" : "pencil.circle.fill",
                              text: grade.pass ? "Passed · \(grade.score)/10" : "Not yet · \(grade.score)/10",
                              detail: (gauntlet.gradedByClaude ? "Claude: " : gauntlet.claudeSkipped ? "Claude couldn't grade it, so Sail did. " : "")
                                  + grade.feedback)
            }
        }
    }
}

// MARK: - 6. Cooldown

struct CooldownStage: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(Browser.self) private var browser
    let gauntlet: FocusGauntlet
    let hue: FocusStyle.Hue

    var body: some View {
        let breakMinutes = Settings.clampUnplannedBreak(browser.settings.focusUnplannedBreakMinutes)
        VStack(spacing: 18) {
            ChallengeTitle(title: "Breathe for a minute",
                           detail: gauntlet.kind == .endEarly ? "Then decide: end this focus, or keep going."
                                                              : "Then decide: take the break, or keep going.")
                .frame(maxWidth: .infinity, alignment: .leading)
            TimelineView(.animation(minimumInterval: 1 / 30)) { _ in
                let left = gauntlet.cooldownLeft
                let elapsed = FocusGauntlet.cooldownLength - left
                // Four seconds in, four out, eased.
                let cycle = elapsed.truncatingRemainder(dividingBy: 8)
                let inhale = cycle < 4
                let t = inhale ? cycle / 4 : 1 - (cycle - 4) / 4
                let eased = 0.5 - cos(t * .pi) / 2
                let scale = left > 0 ? 0.62 + 0.38 * eased : 1
                ZStack {
                    Circle()
                        .fill(hue.fill(scheme))
                        .frame(width: 200, height: 200)
                        .scaleEffect(scale)
                    Circle()
                        .stroke(hue.accent(scheme).opacity(0.35), lineWidth: 2)
                        .frame(width: 200, height: 200)
                        .scaleEffect(scale)
                    Circle()
                        .stroke(hue.track(scheme), lineWidth: 5)
                        .frame(width: 222, height: 222)
                    Circle()
                        .trim(from: 0, to: CGFloat(elapsed / FocusGauntlet.cooldownLength))
                        .stroke(hue.accent(scheme), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 222, height: 222)
                    VStack(spacing: 4) {
                        Text(left > 0 ? (inhale ? "Breathe in…" : "Breathe out…") : "Still sure?")
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                        if left > 0 {
                            Text(FocusStyle.countdown(left))
                                .font(.system(size: 13, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 230, height: 230)
                .frame(maxWidth: .infinity)
            }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                if gauntlet.cooldownLeft <= 0 {
                    VStack(spacing: 8) {
                        // Keeping going is the easy, emphasised choice.
                        Button { browser.cancelFocusChallenge() } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "leaf.fill").font(.system(size: 14, weight: .semibold))
                                Text("Back to focus").font(.system(size: 16, weight: .semibold, design: .rounded))
                            }
                            .foregroundStyle(hue.onAccent(scheme))
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(hue.accent(scheme), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .shadow(color: hue.deep.opacity(scheme == .dark ? 0 : 0.3), radius: 8, y: 4)
                        }
                        .buttonStyle(FocusPressStyle())
                        .keyboardShortcut(.defaultAction)
                        Button { gauntlet.finish() } label: {
                            Text(gauntlet.kind == .endEarly ? "End my focus" : "Take my \(breakMinutes) minutes")
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 38)
                        }
                        .buttonStyle(FocusPressStyle())
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else {
                    VStack(spacing: 14) {
                        Text("Your choices appear when the minute is up.")
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                            .foregroundStyle(.tertiary)
                        FocusChallengeCard.neverMind(browser, scheme: scheme)
                    }
                    .frame(height: 94)
                }
            }
        }
    }
}
