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
        VStack(alignment: .leading, spacing: 20) {
            header(hue: hue)
            taskSection(draft, hue: hue)
            plannerSection(draft, hue: hue)
            durationSection(draft, hue: hue)
            breaksSection(draft, hue: hue)
            preview(draft, hue: hue)
            sitesSection(draft, hue: hue)
            startButton(draft, hue: hue)
        }
        .padding(26)
        .frame(width: 468)
        .background {
            // The shadow on the card's shape only (on the whole card, every chip would get one).
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(FocusStyle.surface(scheme))
                .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.2), radius: 30, y: 14)
        }
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.primary.opacity(scheme == .dark ? 0.1 : 0.05)))
        .fontDesign(.rounded)
        // Sections opening and closing spring; typing doesn't animate.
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
                .font(.system(size: 22, weight: .bold, design: .rounded))
            Spacer()
            let today = browser.focusedToday()
            if today >= 60 {
                Label("Today: \(FocusLog.duration(today)) focused", systemImage: "sparkles")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func taskSection(_ draft: FocusDraft, hue: FocusStyle.Hue) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                ForEach(FocusStyle.icons, id: \.self) { icon in
                    let selected = icon == draft.icon
                    let iconHue = FocusStyle.hue(for: icon)
                    Button { browser.focusSetup?.icon = icon } label: {
                        Image(systemName: icon)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(selected ? iconHue.accent(scheme) : .secondary)
                            .frame(width: 38, height: 38)
                            .background(selected ? iconHue.fill(scheme) : .clear, in: Circle())
                            .overlay(Circle().stroke(selected ? iconHue.accent(scheme).opacity(0.7) : .clear, lineWidth: 1.5))
                            .scaleEffect(selected ? 1.06 : 1)
                    }
                    .buttonStyle(FocusPressStyle())
                }
            }
            HStack(spacing: 10) {
                Image(systemName: draft.icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(hue.accent(scheme))
                // With tasks ticked and nothing typed, they're the focus: the placeholder says so.
                let placeholder = draft.tasks.isEmpty ? "What are you focusing on?" : FocusSession.label(typed: "", tasks: draft.tasks)
                if snapshot {
                    Text(draft.task.isEmpty ? placeholder : draft.task)
                        .foregroundStyle(draft.task.isEmpty ? .tertiary : .primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    TextField(placeholder, text: browser.focusDraft(\.task))
                        .textFieldStyle(.plain)
                        .focused($taskFocused)
                        .onSubmit { start(draft) }
                        .onExitCommand { browser.focusSetup = nil }
                }
            }
            .font(.system(size: 17, weight: .medium, design: .rounded))
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background(FocusStyle.well(scheme), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func durationSection(_ draft: FocusDraft, hue: FocusStyle.Hue) -> some View {
        section("How long") {
            HStack(spacing: 6) {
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
                HStack(spacing: 10) {
                    stepButton("minus", hue: hue) { browser.focusSetup?.minutes = max(10, draft.minutes - 5) }
                    Text(FocusStyle.length(minutes: draft.minutes))
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .frame(minWidth: 84)
                    stepButton("plus", hue: hue) { browser.focusSetup?.minutes = min(240, draft.minutes + 5) }
                }
                .padding(.top, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func stepButton(_ symbol: String, hue: FocusStyle.Hue, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(hue.accent(scheme))
                .frame(width: 30, height: 30)
                .background(hue.fill(scheme), in: Circle())
        }
        .buttonStyle(FocusPressStyle())
    }

    private func breaksSection(_ draft: FocusDraft, hue: FocusStyle.Hue) -> some View {
        section("Breaks") {
            HStack(spacing: 6) {
                ForEach(FocusStyle.breakChoices, id: \.self) { every in
                    FocusChip(title: every == 0 ? "No breaks" : "Every \(every)", selected: draft.breakEvery == every,
                              hue: FocusStyle.breakHue) {
                        browser.focusSetup?.breakEvery = every
                    }
                }
            }
            if draft.breakEvery > 0 {
                HStack(spacing: 6) {
                    Text("Length")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 4)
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
            VStack(alignment: .leading, spacing: 8) {
                FocusTimelineBar(segments: segments, hue: hue, height: 14, planned: true)
                HStack {
                    Text(Browser.focusTime(session.start))
                    Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary)
                    Text(Browser.focusTime(session.end()))
                    Spacer()
                    Text(breaks == 0 ? "No breaks" : breaks == 1 ? "1 break" : "\(breaks) breaks")
                        .foregroundStyle(.secondary)
                }
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
            }
            .padding(14)
            .background(FocusStyle.well(scheme), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func sitesSection(_ draft: FocusDraft, hue: FocusStyle.Hue) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { browser.focusSetup?.showsSites.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "moon.fill").foregroundStyle(FocusStyle.lavender.accent(scheme))
                    Text(draft.blocklist.isEmpty ? "No sites resting"
                         : draft.blocklist.count == 1 ? "Blocking 1 site" : "Blocking \(draft.blocklist.count) sites")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(draft.showsSites ? 90 : 0))
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(FocusPressStyle())
            if draft.showsSites {
                FlowLayout(spacing: 6) {
                    ForEach(draft.offeredSites, id: \.self) { site in
                        let on = draft.blocklist.contains(site)
                        Button {
                            if on { browser.focusSetup?.blocklist.removeAll { $0 == site } } else { browser.focusSetup?.blocklist.append(site) }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: on ? "moon.fill" : "circle")
                                    .font(.system(size: 9, weight: .bold))
                                Text(site)
                            }
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(on ? FocusStyle.lavender.accent(scheme) : .secondary)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(on ? FocusStyle.lavender.fill(scheme) : FocusStyle.well(scheme), in: Capsule())
                        }
                        .buttonStyle(FocusPressStyle())
                    }
                    addSiteField(draft)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func addSiteField(_ draft: FocusDraft) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "plus").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
            if snapshot {
                Text("add site").foregroundStyle(.tertiary)
            } else {
                TextField("add site", text: browser.focusDraft(\.newSite))
                    .textFieldStyle(.plain)
                    .frame(width: 96)
                    .onSubmit { addSite() }
            }
        }
        .font(.system(size: 12, weight: .medium, design: .rounded))
        .padding(.horizontal, 10)
        .frame(height: 26)
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
    }

    private func addSite() {
        guard let site = FocusSession.normalizedSite(browser.focusSetup?.newSite ?? "") else { return }
        if browser.focusSetup?.offeredSites.contains(site) == false { browser.focusSetup?.offeredSites.append(site) }
        if browser.focusSetup?.blocklist.contains(site) == false { browser.focusSetup?.blocklist.append(site) }
        browser.focusSetup?.newSite = ""
    }

    private func startButton(_ draft: FocusDraft, hue: FocusStyle.Hue) -> some View {
        Button { start(draft) } label: {
            HStack(spacing: 8) {
                Image(systemName: "leaf.fill").font(.system(size: 14, weight: .semibold))
                Text("Start Focus").font(.system(size: 16, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(hue.onAccent(scheme))
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(hue.accent(scheme), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .shadow(color: hue.deep.opacity(scheme == .dark ? 0 : 0.3), radius: 8, y: 4)
        }
        .buttonStyle(FocusPressStyle())
        // No default-button Return: it would beat the add-site field's own Return and start at once.
        // Return in the task field starts (its onSubmit).
    }

    private func start(_ draft: FocusDraft) {
        // A site typed in the add field but not yet added counts too.
        if !draft.newSite.isEmpty { addSite() }
        browser.startFocus(browser.focusSetup ?? draft)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .kerning(0.4)
            content()
        }
    }
}

