import SwiftUI

/// "Start Focus" (⇧⌘F, the Focus menu, or "focus" in ⌘T): a card over the window. Pick an icon
/// which sites rest; the timeline shows the plan as you go. Return starts, Esc (or a click outside) closes.
struct FocusSetupOverlay: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        ZStack {
            Color.black.opacity(0.18)
                .contentShape(Rectangle())
                .onTapGesture { browser.focusSetup = nil }
            // A short window scrolls the card instead of cutting it off.
            ViewThatFits(in: .vertical) {
                FocusSetupCard().padding(24)
                ScrollView { FocusSetupCard().padding(24) }.scrollIndicators(.never)
            }
        }
        .ignoresSafeArea()
    }
}

struct FocusSetupCard: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.focusSnapshot) private var snapshot
    @FocusState private var taskFocused: Bool

    var body: some View {
        let draft = browser.focusSetup ?? FocusDraft()
        let hue = FocusStyle.hue(for: draft.icon)
        VStack(alignment: .leading, spacing: Theme.Spacing.xl + Theme.Spacing.xs) {
            header(hue: hue)
            taskSection(draft, hue: hue)
            plannerSection(draft, hue: hue)
            durationSection(draft, hue: hue)
            breaksSection(draft, hue: hue)
            preview(draft, hue: hue)
            sitesSection(draft, hue: hue)
            startButton(draft, hue: hue)
        }
        .padding(Theme.Spacing.xxl + Theme.Spacing.xxs)
        .frame(width: 468)
        // A floating sheet: the shadow is on the panel's shape only (on the whole card, every chip would get one).
        .panelSurface(radius: Theme.Radius.sheet, elevation: 2)
        // Sections opening and closing ease in; typing doesn't animate.
        .animation(FocusStyle.spring, value: draft.icon)
        .onAppear { if !snapshot { focusTask() } }
    }

    private func focusTask() {
        taskFocused = true
        Task { @MainActor in
            for delay in [50, 150, 300] {
                try? await Task.sleep(for: .milliseconds(delay))
                if !taskFocused { taskFocused = true }
            }
        }
    }

    private func header(hue: FocusStyle.Hue) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("New focus")
                .font(Theme.Fonts.display(22))
                .foregroundStyle(Theme.text)
            Spacer()
            let today = browser.focusedToday()
            if today >= 60 {
                Label("Today: \(FocusLog.duration(today)) focused", systemImage: "sparkles")
                    .font(Theme.Fonts.detail)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func taskSection(_ draft: FocusDraft, hue: FocusStyle.Hue) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            HStack(spacing: Theme.Spacing.xs) {
                ForEach(FocusStyle.icons, id: \.self) { icon in
                    let selected = icon == draft.icon
                    let iconHue = FocusStyle.hue(for: icon)
                    Button { browser.focusSetup?.icon = icon } label: {
                        Image(systemName: icon)
                            .font(Theme.Fonts.input)
                            .foregroundStyle(selected ? iconHue.accent(scheme) : Theme.textSecondary)
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(FocusKeyStyle(face: selected ? .key : .flat))
                    .accessibilityLabel(Text(icon.replacingOccurrences(of: ".", with: " ")))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            HStack(spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
                Image(systemName: draft.icon)
                    .font(Theme.Fonts.input)
                    .foregroundStyle(hue.accent(scheme))
                // With tasks ticked and nothing typed, they're the focus: the placeholder says so.
                let placeholder = draft.tasks.isEmpty ? "What are you focusing on?" : FocusSession.label(typed: "", tasks: draft.tasks)
                if snapshot {
                    Text(draft.task.isEmpty ? placeholder : draft.task)
                        .foregroundStyle(draft.task.isEmpty ? Theme.textTertiary : Theme.text)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField(placeholder, text: browser.focusDraft(\.task))
                        .textFieldStyle(.plain)
                        .foregroundStyle(Theme.text)
                        .focused($taskFocused)
                        .onSubmit { start(draft) }
                        .onExitCommand { browser.focusSetup = nil }
                }
            }
            .font(Theme.Fonts.input)
            .padding(.horizontal, Theme.Spacing.l + Theme.Spacing.xxs)
            .frame(height: 48)
            .wellSurface(radius: Theme.Radius.panel)
        }
    }

    private func durationSection(_ draft: FocusDraft, hue: FocusStyle.Hue) -> some View {
        section("How long") {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(FocusStyle.durationChoices, id: \.self) { minutes in
                    FocusChip(title: "\(minutes) min", selected: !draft.customMinutes && draft.minutes == minutes, hue: hue) {
                        browser.focusSetup?.customMinutes = false
                        browser.focusSetup?.minutes = minutes
                    }
                }
                FocusChip(title: "Custom", selected: draft.customMinutes, hue: hue) {
                    browser.focusSetup?.customMinutes = true
                }
            }
            if draft.customMinutes {
                HStack(spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
                    stepButton("minus", label: "5 minutes shorter", hue: hue) { browser.focusSetup?.minutes = max(10, draft.minutes - 5) }
                    Text(FocusStyle.length(minutes: draft.minutes))
                        .font(Theme.Fonts.heading)
                        .monospacedDigit()
                        .foregroundStyle(Theme.text)
                        .frame(minWidth: 84)
                    stepButton("plus", label: "5 minutes longer", hue: hue) { browser.focusSetup?.minutes = min(240, draft.minutes + 5) }
                }
                .padding(.top, Theme.Spacing.xxs)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func stepButton(_ symbol: String, label: String, hue: FocusStyle.Hue, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Theme.Icons.small)
                .foregroundStyle(hue.accent(scheme))
                .frame(width: 30, height: 30)
        }
        .buttonStyle(FocusKeyStyle(face: .key))
        .accessibilityLabel(label)
    }

    private func breaksSection(_ draft: FocusDraft, hue: FocusStyle.Hue) -> some View {
        section("Breaks") {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(FocusStyle.breakChoices, id: \.self) { every in
                    FocusChip(title: every == 0 ? "No breaks" : "Every \(every)", selected: draft.breakEvery == every,
                              hue: FocusStyle.breakHue) {
                        browser.focusSetup?.breakEvery = every
                    }
                }
            }
            if draft.breakEvery > 0 {
                HStack(spacing: Theme.Spacing.s) {
                    Text("Length")
                        .font(Theme.Fonts.detail)
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.trailing, Theme.Spacing.xs)
                    ForEach(FocusStyle.breakLengths, id: \.self) { minutes in
                        FocusChip(title: "\(minutes) min", selected: draft.breakMinutes == minutes, hue: FocusStyle.breakHue) {
                            browser.focusSetup?.breakMinutes = minutes
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func preview(_ draft: FocusDraft, hue: FocusStyle.Hue) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let session = draft.session(start: browser.focusClock())
            let segments = session.segments()
            let breaks = segments.filter { $0.kind == .plannedBreak }.count
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                FocusTimelineBar(segments: segments, hue: hue, height: 14, planned: true)
                HStack {
                    Text(Browser.focusTime(session.start))
                    Image(systemName: "arrow.right").font(Theme.Icons.small).foregroundStyle(Theme.textTertiary)
                    Text(Browser.focusTime(session.end()))
                    Spacer()
                    Text(breaks == 0 ? "No breaks" : breaks == 1 ? "1 break" : "\(breaks) breaks")
                        .foregroundStyle(Theme.textSecondary)
                }
                .font(Theme.Fonts.rowEmphasis.weight(.semibold))
                .foregroundStyle(Theme.text)
                .monospacedDigit()
            }
            .padding(Theme.Spacing.l + Theme.Spacing.xxs)
            .traySurface(radius: Theme.Radius.panel)
        }
    }

    private func sitesSection(_ draft: FocusDraft, hue: FocusStyle.Hue) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
            Button { browser.focusSetup?.showsSites.toggle() } label: {
                HStack(spacing: Theme.Spacing.m) {
                    Image(systemName: "moon.fill").font(Theme.Icons.font).foregroundStyle(FocusStyle.lavender.accent(scheme))
                    Text(draft.blocklist.isEmpty ? "No sites resting"
                         : draft.blocklist.count == 1 ? "Blocking 1 site" : "Blocking \(draft.blocklist.count) sites")
                        .font(Theme.Fonts.rowEmphasis.weight(.semibold))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(Theme.Icons.small)
                        .foregroundStyle(Theme.textTertiary)
                        .rotationEffect(.degrees(draft.showsSites ? 90 : 0))
                }
                .foregroundStyle(Theme.text)
            }
            .buttonStyle(FocusPressStyle())
            if draft.showsSites {
                FlowLayout(spacing: Theme.Spacing.s) {
                    ForEach(draft.offeredSites, id: \.self) { site in
                        let on = draft.blocklist.contains(site)
                        Button {
                            if on { browser.focusSetup?.blocklist.removeAll { $0 == site } } else { browser.focusSetup?.blocklist.append(site) }
                        } label: {
                            HStack(spacing: Theme.Spacing.xs) {
                                Image(systemName: on ? "moon.fill" : "circle")
                                    .font(Theme.Icons.small)
                                    .foregroundStyle(on ? FocusStyle.lavender.accent(scheme) : Theme.textSecondary)
                                Text(site)
                                    .foregroundStyle(on ? Theme.text : Theme.textSecondary)
                            }
                            .font(Theme.Fonts.detail.weight(.medium))
                            .padding(.horizontal, Theme.Spacing.m + Theme.Spacing.xxs)
                            .frame(height: 26)
                        }
                        .buttonStyle(FocusKeyStyle(face: on ? .key : .well, radius: Theme.Radius.control))
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                    addSiteField(draft)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func addSiteField(_ draft: FocusDraft) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            Image(systemName: "plus").font(Theme.Icons.small).foregroundStyle(Theme.textSecondary)
            if snapshot {
                Text("add site").foregroundStyle(Theme.textTertiary)
            } else {
                TextField("add site", text: browser.focusDraft(\.newSite))
                    .textFieldStyle(.plain)
                    .foregroundStyle(Theme.text)
                    .frame(width: 96)
                    .onSubmit { addSite() }
            }
        }
        .font(Theme.Fonts.detail.weight(.medium))
        .padding(.horizontal, Theme.Spacing.m + Theme.Spacing.xxs)
        .frame(height: 26)
        .wellSurface(radius: Theme.Radius.control)
    }

    private func addSite() {
        guard let site = FocusSession.normalizedSite(browser.focusSetup?.newSite ?? "") else { return }
        if browser.focusSetup?.offeredSites.contains(site) == false { browser.focusSetup?.offeredSites.append(site) }
        if browser.focusSetup?.blocklist.contains(site) == false { browser.focusSetup?.blocklist.append(site) }
        browser.focusSetup?.newSite = ""
    }

    private func startButton(_ draft: FocusDraft, hue: FocusStyle.Hue) -> some View {
        Button { start(draft) } label: {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: "leaf.fill").font(Theme.Icons.font)
                Text("Start Focus").font(Theme.Fonts.heading)
            }
            .foregroundStyle(hue.onAccent(scheme))
            .frame(maxWidth: .infinity)
            .frame(height: 48)
        }
        .buttonStyle(FocusKeyStyle(face: .prominent(hue), radius: Theme.Radius.panel))
        // No default-button Return: it would beat the add-site field's own Return and start at once.
        // Return in the task field starts (its onSubmit).
    }

    private func start(_ draft: FocusDraft) {
        // A site typed in the add field but not yet added counts too.
        if !draft.newSite.isEmpty { addSite() }
        browser.startFocus(browser.focusSetup ?? draft)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text(title)
                .sectionLabel()
            content()
        }
    }
}

