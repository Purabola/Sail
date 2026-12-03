import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Settings › Focus: how a new focus starts, the resting sites, the challenge, the floating timer.
struct FocusSettings: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        Form {
            Section {
                Picker("Focus for", selection: browser.setting(\.focusMinutes)) {
                    ForEach(minuteChoices, id: \.self) { Text(FocusStyle.length(minutes: $0)).tag($0) }
                }
                .settingsPickerRow("Focus for")
                Picker("Planned breaks", selection: browser.setting(\.focusBreakEvery)) {
                    Text("No breaks").tag(0)
                    ForEach([25, 45, 60], id: \.self) { Text("Every \($0) minutes").tag($0) }
                }
                .settingsPickerRow("Planned breaks")
                Picker("Break length", selection: browser.setting(\.focusBreakMinutes)) {
                    ForEach(FocusStyle.breakLengths, id: \.self) { Text("\($0) minutes").tag($0) }
                }
                .settingsPickerRow("Break length")
                .disabled(browser.settings.focusBreakEvery == 0)
            } header: {
                Text("New Focus")
            } footer: {
                Text("Start Focus (\(browser.binding(.startFocus)?.display ?? "Focus menu"), or type “focus” in a new tab) starts with these. It remembers what you pick there, so they follow your last focus.")
                    .foregroundStyle(Theme.textSecondary)
            }

            Section {
                Picker("Unplanned break", selection: browser.setting(\.focusUnplannedBreakMinutes)) {
                    ForEach([3, 5, 10], id: \.self) { Text("\($0) minutes").tag($0) }
                }
                .settingsPickerRow("Unplanned break")
            } header: {
                Text("Strict Mode")
            } footer: {
                Text("A focus can't be dodged: quitting or restarting Sail picks it up where it was. Planned breaks are free. An unplanned break, or ending early, takes a short challenge first (a little math, reading, a written answer and a couple of chores), with a minute to breathe at the end.")
                    .foregroundStyle(Theme.textSecondary)
            }

            FocusOtherAppsSection()

            Section {
                ForEach(browser.settings.focusBlocklist, id: \.self) { site in
                    HStack(spacing: Theme.Spacing.m) {
                        Favicon(url: URL(string: "https://\(site)"), isLoading: false)
                        Text(site)
                        Spacer()
                        Button {
                            browser.settings.focusBlocklist.removeAll { $0 == site }
                            browser.settings.focusOfferedSites.removeAll { $0 == site }
                            browser.markDirty()
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(Theme.Icons.font)
                                .foregroundStyle(Theme.textSecondary)
                                .frame(width: FocusSettingsLayout.iconButton, height: FocusSettingsLayout.iconButton)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.hover)
                        .help("Stop resting \(site) during focus")
                        .accessibilityLabel("Stop resting \(site) during focus")
                    }
                }
                HStack(spacing: Theme.Spacing.m) {
                    // The field's title as the row's label, as the grouped Form showed it.
                    Text("Add a site")
                    TextField("Add a site", text: Bindable(browser.focusSiteField).text, prompt: Text("example.com"))
                        .labelsHidden()
                        .settingsField()
                        .onSubmit { addSite() }
                    Button("Add") { addSite() }
                        .disabled(FocusSession.normalizedSite(browser.focusSiteField.text) == nil)
                }
                if !browser.focusSiteField.text.isEmpty, FocusSession.normalizedSite(browser.focusSiteField.text) == nil {
                    Text("Type a site's address, like youtube.com.")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                if browser.settings.focusBlocklist != FocusSession.defaultBlocklist {
                    Button("Restore Defaults") {
                        browser.settings.focusBlocklist = FocusSession.defaultBlocklist
                        browser.settings.focusOfferedSites = []
                        browser.markDirty()
                    }
                }
            } header: {
                Text("Sites That Rest During Focus")
            } footer: {
                Text("Their subdomains rest too (m.youtube.com). They open again in breaks and when the focus ends. Changes in the Start Focus sheet are saved here too; sites you switch off there stay offered, unchecked. A focus already running keeps the list it started with.")
                    .foregroundStyle(Theme.textSecondary)
            }

            if Edition.hasClaude { Section {
                Toggle("Use Claude to write and grade the written answer", isOn: browser.setting(\.focusUseClaude))
                if let claude = ClaudeCLI.locate() {
                    Label {
                        Text("Found Claude at \((claude.path as NSString).abbreviatingWithTildeInPath)")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                    }
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Label("Claude not found — offline questions only", systemImage: "info.circle")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            } header: {
                Text("Challenge")
            } footer: {
                Text("Only the question and your answer go to Claude. If it's off, missing or slow, Sail uses its own questions and grader.")
                    .foregroundStyle(Theme.textSecondary)
            } }

            Section {
                Picker("Corner", selection: browser.setting(\.focusPanelCorner)) {
                    ForEach(FocusPanelCorner.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .settingsPickerRow("Corner")
            } header: {
                Text("Floating Timer")
            } footer: {
                Text("While you're in another app, the timer floats in this corner of the screen. Drag it to another corner, or click it to come back to Sail.")
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .settingsPage()
    }

    /// The usual lengths, plus whatever is set now if it's something else (from Custom).
    private var minuteChoices: [Int] {
        let usual = [25, 45, 50, 60, 90, 120]
        let current = browser.settings.focusMinutes
        return usual.contains(current) ? usual : (usual + [current]).sorted()
    }

    private func addSite() {
        guard let site = FocusSession.normalizedSite(browser.focusSiteField.text) else { return }
        if !browser.settings.focusBlocklist.contains(site) {
            browser.settings.focusBlocklist.append(site)
            browser.settings.focusOfferedSites.removeAll { $0 == site }
            browser.markDirty()
        }
        browser.focusSiteField.text = ""
    }
}

/// Settings › Focus › Other Apps (PLAN.md section 70): the gate, the bank's share, the agent's key
/// and your group for each app the gate has met.
struct FocusOtherAppsSection: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let gate = browser.appGate
        // A running focus keeps what it started with; editing here mid-focus would only look
        // like a way out, so the rules are locked until it ends.
        let locked = browser.focus != nil
        Section {
            if locked {
                Label("Locked until this focus ends", systemImage: "lock.fill")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
            Toggle("Gate other apps during focus", isOn: browser.setting(\.focusGateApps))
                .disabled(locked)
            Picker("Time bank", selection: browser.setting(\.focusGatePercent)) {
                ForEach([5, 10, 15, 20, 25], id: \.self) { Text("\($0) % of focus time").tag($0) }
            }
            .settingsPickerRow("Time bank")
            .disabled(!browser.settings.focusGateApps || locked)
            HStack(spacing: Theme.Spacing.m) {
                Text("OpenAI key")
                if gate.hasAgent {
                    Label("Saved in the Keychain", systemImage: "checkmark.circle.fill")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Button("Remove") { gate.deleteKey() }
                } else {
                    SecureField("OpenAI key", text: Bindable(gate.keyField).text, prompt: Text("sk-…"))
                        .labelsHidden()
                        .settingsField()
                        .onSubmit { saveKey() }
                    Button("Save") { saveKey() }
                        .disabled(gate.keyField.text.trimmingCharacters(in: .whitespacesAndNewlines).count < 20)
                }
            }
            let seen = browser.settings.focusSeenApps.sorted { $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending }
            ForEach(seen, id: \.key) { item in
                HStack(spacing: Theme.Spacing.m) {
                    Picker(item.value, selection: groupBinding(item.key, name: item.value)) {
                        ForEach(AppGroup.allCases) { Text($0.title).tag($0) }
                    }
                    .settingsPickerRow(item.value)
                    Button {
                        browser.settings.focusSeenApps[item.key] = nil
                        browser.settings.focusAppGroups[item.key] = nil
                        browser.markDirty()
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(Theme.Icons.font)
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: FocusSettingsLayout.iconButton, height: FocusSettingsLayout.iconButton)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.hover)
                    .help("Remove \(item.value) from the list (it goes back to Sail's default)")
                    .accessibilityLabel("Remove \(item.value)")
                }
                .disabled(locked)
            }
            Button("Add App…") { addApps() }
                .disabled(locked)
        } header: {
            Text("Other Apps")
        } footer: {
            Text("During focus blocks, apps that aren't for work are hidden when they come to the front. The bank starts with 2 minutes and fills with a share of your focus time. After a 5-second pause, Messages spends it at 1× and games at 2×. When it's empty, tell the agent (\(OpenAIGateJudge.model)) why you need the app; if it says no, the challenge can open it for 5 minutes. Other browsers open only through the challenge. Only the app's name, your focus and what you type go to OpenAI, and only when you press Ask. Apps appear below once the gate meets them; they can't be changed while a focus runs.")
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private func saveKey() {
        let gate = browser.appGate
        guard gate.saveKey(gate.keyField.text) else { return }
        gate.keyField.text = ""
    }

    /// Pick apps from /Applications to set their group before a focus. One Sail would let through
    /// (Free) starts as Soft, since adding it means you want it gated; others start at their default.
    private func addApps() {
        let panel = NSOpenPanel()
        panel.title = "Add Apps to Gate"
        panel.prompt = "Add"
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let app = AppGate.installedApp(at: url) else { continue }
            browser.settings.focusSeenApps[app.bundleID] = app.name
            if browser.settings.focusAppGroups[app.bundleID] == nil {
                let group = AppGate.group(for: app)
                browser.settings.focusAppGroups[app.bundleID] = group == .free ? .soft : group
            }
        }
        browser.markDirty()
    }

    private func groupBinding(_ id: String, name: String) -> Binding<AppGroup> {
        Binding {
            AppGate.group(for: AppGate.installedApp(bundleID: id) ?? GateApp(bundleID: id, name: name, category: nil),
                          overrides: browser.settings.focusAppGroups)
        } set: { group in
            guard browser.focus == nil else { return }  // locked during a focus
            browser.settings.focusAppGroups[id] = group
            browser.markDirty()
        }
    }
}

/// Sizes on the Focus page.
private enum FocusSettingsLayout {
    /// A small icon button's frame in a tray row (smaller than Theme.Icons.button so rows keep their height).
    static let iconButton: CGFloat = 24
}
