import SwiftUI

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

/// Sizes on the Focus page.
private enum FocusSettingsLayout {
    /// A small icon button's frame in a tray row (smaller than Theme.Icons.button so rows keep their height).
    static let iconButton: CGFloat = 24
}
