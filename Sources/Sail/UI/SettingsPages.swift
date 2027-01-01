import SwiftUI

/// Settings › General: default browser, appearance, tabs.
struct GeneralSettings: View {
    @Environment(Browser.self) private var browser
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section {
                let _ = browser.defaultBrowserRevision
                if browser.isDefaultBrowser {
                    Label {
                        Text("Sail is your default browser").foregroundStyle(Theme.textSecondary)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                    }
                } else {
                    HStack {
                        Text("Sail isn't your default browser")
                        Spacer()
                        Button("Make Default…") { browser.makeDefaultBrowser() }
                    }
                }
            } footer: {
                if !browser.isDefaultBrowser {
                    Text("macOS will ask you to confirm. Links from other apps then open in Sail.")
                        .foregroundStyle(Theme.textSecondary)
                }
            }

            Section("Appearance") {
                Picker("Sail", selection: browser.appearanceSetting(\.appearance)) {
                    ForEach(Appearance.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .settingsPickerRow("Sail")
                Picker("Websites", selection: browser.appearanceSetting(\.siteAppearance)) {
                    ForEach(SiteAppearance.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .settingsPickerRow("Websites")
                Picker("Space tint", selection: browser.setting(\.spaceTint)) {
                    ForEach(SpaceTint.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .settingsPickerRow("Space tint")
                .help("How much of the current Space's colour the sidebar and window take")
            }

            PaletteSection()

            Section {
                Picker("Put background tabs to sleep after", selection: browser.setting(\.sleepAfterMinutes)) {
                    Text("5 minutes").tag(5)
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                    Text("2 hours").tag(120)
                }
                .settingsPickerRow("Put background tabs to sleep after")
                Picker("Archive Today tabs in new Spaces after", selection: browser.setting(\.defaultArchive)) {
                    Text("12 hours").tag(ArchiveInterval.hours12)
                    Text("24 hours").tag(ArchiveInterval.hours24)
                    Text("7 days").tag(ArchiveInterval.days7)
                    Text("30 days").tag(ArchiveInterval.days30)
                    Text("Never").tag(ArchiveInterval.never)
                }
                .settingsPickerRow("Archive Today tabs in new Spaces after")
                Toggle("Float playing videos in picture-in-picture when you switch tabs, Spaces or apps",
                       isOn: browser.setting(\.autoPictureInPicture))
            } header: {
                Text("Tabs")
            } footer: {
                Text("A sleeping tab keeps its place and history but uses almost no memory. Each Space can set its own archive time in its editor.")
                    .foregroundStyle(Theme.textSecondary)
            }

            TabNamingSection()

            Section {
                Toggle("Shift-click a link to Peek at it", isOn: browser.setting(\.peekEnabled))
                Toggle("Peek at other sites' links from pinned tabs", isOn: browser.setting(\.peekFromPinnedTabs))
                    .disabled(!browser.settings.peekEnabled)
                Toggle("Hold Shift over a link to preview it", isOn: browser.setting(\.linkPreviews))
                Toggle("Summarize previews with the model on this Mac", isOn: browser.setting(\.linkPreviewUsesModel))
                    .disabled(!browser.settings.linkPreviews)
            } header: {
                Text("Links")
            } footer: {
                Text("A Peek floats over the page with your sign-ins; Esc, ⌘W or a click outside closes it, ⌘↩ or Open as Tab keeps it. A preview reads the page in the background (with this Space's cookies, keeping none it sends back) and shows its price, discount and stock first, then a few bullets from the same local model as Tab Names. Nothing is sent anywhere but the site itself.")
                    .foregroundStyle(Theme.textSecondary)
            }

            Section {
                Toggle("Offer the clipboard and recent files when a site asks for a file",
                       isOn: browser.setting(\.uploadSuggestions))
            } header: {
                Text("Uploads")
            } footer: {
                Text("Pick what you copied (⌘V) or one of the last 3 files you downloaded or saved, or choose from Finder as usual.")
                    .foregroundStyle(Theme.textSecondary)
            }

            if Edition.hasUpdates { UpdatesSection() }

            Section {  // the first-run setup window (PLAN.md §68)
                HStack {
                    Text("Arc import, default browser, permissions, passwords, local model")
                    Spacer()
                    Button("Run Setup Again…") { openWindow(id: Onboarding.windowID) }
                }
            } header: {
                Text("Setup")
            }
        }
        .settingsPage()
    }
}

/// Settings › General, in a build that updates itself (App/Updates.swift).
struct UpdatesSection: View {
    var body: some View {
        let updates = Bindable(Updates.shared)
        Section("Updates") {
            Toggle("Check for updates automatically", isOn: updates.checksAutomatically)
            Toggle("Install updates automatically", isOn: updates.installsAutomatically)
                .disabled(!Updates.shared.checksAutomatically)
        }
    }
}

/// Settings › General › Tab Names: auto-naming tabs opened from links, and the local model it may
/// use (PLAN.md 59): which engine runs it, what's in use, and Ollama's Download button.
struct TabNamingSection: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let model = LocalModel.shared
        let settings = browser.settings
        let models = model.activeEngine == .ollama ? model.ollamaModels : model.installed
        let ollama = model.ollamaPresence
        Section {
            Toggle("Name tabs opened from links after what they show", isOn: browser.setting(\.tabAutoNaming))
            Toggle("When the page doesn't say, let a model on this Mac read it", isOn: browser.setting(\.tabNamingUsesModel))
                .disabled(!settings.tabAutoNaming)
            if settings.tabAutoNaming && settings.tabNamingUsesModel {
                Picker("Engine", selection: browser.setting(\.localModelEngine)) {
                    Text("Automatic").tag("auto")
                    ForEach(LocalModel.Engine.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
                }
                .settingsPickerRow("Engine")
                if models.count > 1 {
                    let chosen = browser.setting(\.tabNamingModel)
                    let automatic = model.activeEngine == .ollama ? LocalModel.ollamaModel : LocalModel.defaultModel
                    // A saved choice that's no longer offered shows as Automatic, which is what it does.
                    Picker("Model", selection: Binding(get: { models.contains { $0.name == chosen.wrappedValue } ? chosen.wrappedValue : "" },
                                                       set: { chosen.wrappedValue = $0 })) {
                        Text("Automatic (\(automatic))").tag("")
                        ForEach(models) { Text($0.label).tag($0.name) }
                    }
                    .settingsPickerRow("Model")
                }
                LabeledContent("In use") {
                    VStack(alignment: .trailing, spacing: Theme.Spacing.xxs) {
                        Text(headline(model))
                        Text(detail(model)).foregroundStyle(Theme.textSecondary).font(Theme.Fonts.caption).monospacedDigit()
                    }
                    .multilineTextAlignment(.trailing)
                }
                if offersDownload(model) { download(model) }
                if model.activeEngine == nil, ollama == .installedNotRunning, settings.localModelEngine != "gateway",
                   let app = LocalModel.ollamaAppURL {
                    LabeledContent("Ollama") {
                        Button("Open Ollama") {
                            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
                            Task { try? await Task.sleep(for: .seconds(4)); await recheck() }
                        }
                    }
                }
            }
        } header: {
            Text("Tab Names")
        } footer: {
            Text("A PDF or attachment opened from a page (a Schoology file, a Drive file) is named from the PDF's title, the file's name, the link you clicked or the Schoology assignment, instead of “Schoology” or “document.pdf”. Only if none of those says anything does the model read the start of the page, on this Mac: nothing is sent anywhere. Tabs you renamed are never changed; right-click → Use Page Title undoes a name. Link previews use the same model. The model runs in Ollama (ollama.com) or a Rapid-MLX gateway on this Mac; with neither, tab names use the rules only.")
                .foregroundStyle(Theme.textSecondary)
        }
        .task(id: settings.localModelEngine + "|" + settings.tabNamingModel) { await recheck() }
    }

    private func recheck() async {
        let model = LocalModel.shared
        await model.refresh(setting: browser.settings.localModelEngine, preferred: browser.settings.tabNamingModel)
        if model.activeEngine == nil && browser.settings.localModelEngine != "gateway" { _ = await model.detectOllama() }
    }

    private func headline(_ model: LocalModel) -> String {
        if model.testEndpoint != nil || model.activeEngine != nil { return model.summary(preferred: browser.settings.tabNamingModel) }
        if case .unknown = model.state { return "Checking…" }
        let setting = browser.settings.localModelEngine
        if setting != "gateway" {
            switch model.ollamaPresence {
            case .running: return "Ollama: \(LocalModel.ollamaModel) isn't downloaded"
            case .installedNotRunning: return "Ollama is installed but not running"
            default: break
            }
        }
        if setting == "gateway" {
            return model.gatewayRunning == true ? "The gateway doesn't have \(LocalModel.defaultModel)" : "The Rapid-MLX gateway isn't running"
        }
        if setting == "ollama" { return "Ollama isn't installed" }
        return "No local model found"
    }

    private func detail(_ model: LocalModel) -> String {
        let requests = "\(model.calls) request\(model.calls == 1 ? "" : "s") this session"
        switch model.activeEngine {
        case .gateway: return "Starts when needed; stops after 15 minutes unused · " + requests
        case .ollama: return "Ollama loads it when needed; drops it after 5 minutes unused · " + requests
        case nil: return "Tab names use the rules only; previews show page facts only"
        }
    }

    /// Ollama is running without the model (or a download is under way or just ended).
    private func offersDownload(_ model: LocalModel) -> Bool {
        if case .idle = model.pull { return model.activeEngine == nil && model.ollamaPresence == .running && browser.settings.localModelEngine != "gateway" }
        return model.activeEngine != .gateway
    }

    @ViewBuilder private func download(_ model: LocalModel) -> some View {
        LabeledContent("Download") {
            switch model.pull {
            case .pulling(let fraction, let status):
                HStack(spacing: Theme.Spacing.s) {
                    ProgressView(value: fraction).frame(width: 140)
                    Text("\(status) \(Int(fraction * 100))%").font(Theme.Fonts.caption).monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                    Button("Cancel") { model.cancelPull() }
                }
            case .done:
                Text("\(LocalModel.ollamaModel) downloaded").foregroundStyle(Theme.textSecondary)
            case .failed(let why):
                HStack(spacing: Theme.Spacing.s) {
                    Text(why).foregroundStyle(Theme.danger).lineLimit(2)
                    Button("Try Again") { start(model) }
                }
            case .cancelled:
                HStack(spacing: Theme.Spacing.s) {
                    Text("Cancelled").foregroundStyle(Theme.textSecondary)
                    Button("Download \(LocalModel.ollamaModel)") { start(model) }
                }
            case .idle:
                Button("Download \(LocalModel.ollamaModel)") { start(model) }
            }
        }
    }

    private func start(_ model: LocalModel) {
        Task {
            await model.pullOllamaModel()
            if model.pull == .done { await recheck() }
        }
    }
}

/// Settings › Privacy: ad blocking, cross-site tracking, sites with blocking off.
struct PrivacySettings: View {
    @Environment(Browser.self) private var browser
    @Environment(\.openWindow) private var openWindow

    private func confirmClearScreenTime() {
        let alert = NSAlert()
        alert.messageText = "Clear all Screen Time?"
        alert.informativeText = "Every day's totals and websites are removed. Finished focuses keep their own summaries."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn { browser.screenTime.clearAll() }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Block ads and trackers", isOn: Binding(
                    get: { browser.settings.blockerEnabled },
                    set: { value in
                        browser.settings.blockerEnabled = value
                        browser.blocker.isEnabled = value
                        browser.markDirty()
                    }))
                Toggle("Prevent cross-site tracking", isOn: Binding(
                    get: { browser.settings.preventCrossSiteTracking },
                    set: { value in
                        browser.settings.preventCrossSiteTracking = value
                        for profile in browser.profiles { profile.setPreventsCrossSiteTracking(value) }
                        browser.markDirty()
                    }))
            } header: {
                Text("Ad Blocking")
            } footer: {
                Text("Prevent cross-site tracking also stops embedded sites from using their cookies, which breaks embeds that need you signed in, like Google Assignments in Schoology.")
                    .foregroundStyle(Theme.textSecondary)
            }

            Section {
                let _ = browser.blockerRevision
                if browser.blocker.allowedSites.isEmpty {
                    Text("No sites have blocking turned off.").foregroundStyle(Theme.textSecondary)
                } else {
                    ForEach(browser.blocker.allowedSites, id: \.self) { site in
                        HStack {
                            Text(site)
                            Spacer()
                            Button("Block Again") { browser.blocker.removeAllowedSite(site) }
                                .controlSize(.small)
                        }
                    }
                }
            } header: {
                Text("Sites With Blocking Off")
            } footer: {
                Text("Turn blocking off for a site from the shield in the address bar.")
                    .foregroundStyle(Theme.textSecondary)
            }

            NotificationSitesSection()

            Section {
                Toggle("Count screen time", isOn: Binding(
                    get: { browser.settings.screenTimeEnabled },
                    set: { value in
                        browser.settings.screenTimeEnabled = value
                        browser.markDirty()
                        browser.screenTime.update()
                    }))
                Picker("Stop counting after", selection: browser.setting(\.screenTimeIdleMinutes)) {
                    ForEach([2, 5, 10, 15], id: \.self) { Text("\($0) minutes idle").tag($0) }
                }
                .settingsPickerRow("Stop counting after")
                .disabled(!browser.settings.screenTimeEnabled)
                HStack {
                    Button("Show Screen Time…") { openWindow(id: "screen-time") }
                    Spacer()
                    Button("Clear Screen Time…") { confirmClearScreenTime() }
                }
            } header: {
                Text("Screen Time")
            } footer: {
                Text("Sail counts the time you're using it, per website and Space, and a total for other apps. Idle that long with no sound playing in Sail, and the time since your last input is left out. It stays on this Mac.")
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .settingsPage()
    }
}

/// Settings › Passwords.
struct PasswordsSettings: View {
    @Environment(Browser.self) private var browser
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section {
                HStack {
                    Button("Show Passwords…") { openWindow(id: "passwords") }
                    Button("Import Passwords…") { browser.importPasswordsFromFile() }
                }
                Toggle("Fill in saved passwords automatically", isOn: browser.setting(\.autofillPasswords))
                Toggle("Offer to save and fill payment cards", isOn: browser.setting(\.saveAndFillCards))
                    .help("Click a card number field to pick a saved card. Touch ID is asked every time.")
                Toggle("Offer verification codes from Messages and Mail", isOn: browser.setting(\.verificationCodes))
                    .help("Needs Full Disk Access for Sail. Only messages from the last 3 minutes are read; nothing is stored.")
            } footer: {
                Text("Saved in your Mac's Keychain. On a login page, use the key in the address bar to fill one in.")
                    .foregroundStyle(Theme.textSecondary)
            }

            if Edition.hasGmailCodes { GmailCodesSection() }

            if !browser.settings.neverSavePasswordSites.isEmpty {
                Section("Never Save") {
                    ForEach(browser.settings.neverSavePasswordSites.sorted(), id: \.self) { site in
                        HStack {
                            Text(site)
                            Spacer()
                            Button("Ask Again") {
                                browser.settings.neverSavePasswordSites.remove(site)
                                browser.markDirty()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }

            if !browser.settings.neverSaveCardSites.isEmpty {
                Section("Never Save Cards") {
                    ForEach(browser.settings.neverSaveCardSites.sorted(), id: \.self) { site in
                        HStack {
                            Text(site)
                            Spacer()
                            Button("Ask Again") {
                                browser.settings.neverSaveCardSites.remove(site)
                                browser.markDirty()
                            }
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .settingsPage()
    }
}

/// Settings › Profiles.
struct ProfilesSettings: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        Form {
            Section {
                ForEach(browser.profiles) { profile in
                    HStack(spacing: Theme.Spacing.m) {
                        // The field's title as the row's label, as the grouped Form showed it.
                        Text("Name")
                        Spacer(minLength: Theme.Spacing.l)
                        TextField("Name", text: Bindable(profile).name)
                            .labelsHidden()
                            .settingsField()
                            .frame(width: ProfileRow.fieldWidth)
                            .onSubmit { browser.markDirty() }
                        Text(spaceNames(for: profile)).font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                        Button("Clear History") { browser.history(for: profile).clear() }
                            .controlSize(.small)
                        Button("Delete…") { confirmDelete(profile) }
                            .controlSize(.small)
                            .disabled(!browser.canDelete(profile))
                    }
                }
                Button("New Profile") { browser.newProfile(named: "") }
            } footer: {
                Text("A profile keeps its own cookies, logins and history. Choose a Space's profile in its editor. A profile can be deleted once no Space uses it.")
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .settingsPage()
    }

    private enum ProfileRow {
        static let fieldWidth: CGFloat = 140
    }

    private func spaceNames(for profile: Profile) -> String {
        let names = browser.spaces.filter { $0.profile === profile }.map(\.name)
        return names.isEmpty ? "Not used" : names.joined(separator: ", ")
    }

    private func confirmDelete(_ profile: Profile) {
        let alert = NSAlert()
        alert.messageText = "Delete the profile \"\(profile.name)\"?"
        alert.informativeText = "Its cookies, logins, site data and history will be deleted. This can't be undone."
        alert.addButton(withTitle: "Delete Profile")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn { browser.deleteProfile(profile) }
    }
}

/// Settings › Passwords › Email codes from Gmail: your own OAuth client, Connect / Disconnect.
struct GmailCodesSection: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        @Bindable var gmail = browser.gmail
        Section {
            if browser.gmailConnected {
                HStack {
                    Label {
                        Text("Connected as \(browser.settings.gmailAccount)")
                    } icon: {
                        Image(systemName: "envelope.badge.shield.half.filled").foregroundStyle(Theme.success)
                    }
                    Spacer()
                    Button("Disconnect") { browser.disconnectGmail() }
                }
            } else {
                LabeledContent("OAuth client ID") {
                    TextField("OAuth client ID", text: browser.setting(\.gmailClientID), prompt: Text("…apps.googleusercontent.com"))
                        .labelsHidden()
                        .settingsField()
                        .frame(maxWidth: GmailCodesSection.fieldWidth)
                }
                LabeledContent("Client secret") {
                    SecureField("Client secret", text: $gmail.secretDraft, prompt: Text("GOCSPX-…"))
                        .labelsHidden()
                        .settingsField()
                        .frame(maxWidth: GmailCodesSection.fieldWidth)
                }
                HStack(spacing: Theme.Spacing.m) {
                    Button("Connect Gmail…") { browser.connectGmail() }
                        .disabled(gmail.isConnecting)
                    if gmail.isConnecting { ProgressView().controlSize(.small) }
                }
                DisclosureGroup("How to make your OAuth client") {
                    Text(GmailCodesSection.steps).font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary).textSelection(.enabled)
                }
            }
            if let status = gmail.status {
                Text(status).font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary)
            }
        } header: {
            Text("Email codes from Gmail")
        } footer: {
            Text("Faster than Apple Mail, and Mail doesn't have to run. Read-only: while a code field is focused, Sail reads only messages from the last few minutes. The sign-in is kept in your Keychain.")
                .foregroundStyle(Theme.textSecondary)
        }
    }

    /// The two credential fields' width (the label keeps the rest of the row).
    static let fieldWidth: CGFloat = 280

    static let steps = """
        1. Open console.cloud.google.com and sign in. Create a project (e.g. "Sail codes").
        2. APIs & Services › Library: search "Gmail API" and click Enable.
        3. Google Auth Platform (OAuth consent screen): Get started. App name "Sail", your email as support \
        and contact address, Audience: External. Then Audience › Publish app ("In production"), so the \
        sign-in doesn't expire every 7 days.
        4. Data Access › Add or remove scopes: add …/auth/gmail.readonly. Save.
        5. Clients › Create client: Application type "Desktop app", name "Sail". Create.
        6. Copy the Client ID and Client secret into the two fields above, then Connect Gmail…
        7. In the Google tab that opens, choose your account. Google warns the app isn't verified \
        (it's your own): Advanced › Go to Sail (unsafe), allow reading email, and the tab says \
        Sail is connected.
        """
}

/// Settings › General › Colours: your own palette for the whole app, each colour for dark and light.
/// The in-between tones (pressed keys, panels, trays, hover) follow Background and Keys.
private struct PaletteSection: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let palette = browser.settings.palette
        Section {
            HStack {
                Spacer()
                Text("Dark").sectionLabel().frame(width: 52)
                Text("Light").sectionLabel().frame(width: 52)
            }
            ForEach(PaletteToken.editable, id: \.self) { token in
                LabeledContent {
                    HStack(spacing: Theme.Spacing.xs) {
                        swatch(token, dark: true).frame(width: 52)
                        swatch(token, dark: false).frame(width: 52)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(token.name)
                        if token == .accent, palette.hex(.accent, dark: true) == nil, palette.hex(.accent, dark: false) == nil {
                            Text("Using each Space's colour").font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
            }
            if let warning = contrastWarning(palette) {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(Theme.Fonts.detail)
                    .foregroundStyle(Theme.warning)
            }
            HStack {
                if palette.hex(.accent, dark: true) != nil || palette.hex(.accent, dark: false) != nil {
                    Button("Use Space Colours for Accent") {
                        update { $0.set(.accent, dark: true, nil); $0.set(.accent, dark: false, nil) }
                    }
                }
                Spacer()
                Button("Reset Colours") { update { $0 = CustomPalette() } }
                    .disabled(palette.isEmpty)
            }
        } header: {
            Text("Colours")
        } footer: {
            Text("Changes show right away in every window. Warnings, errors and success marks keep their own colours.")
                .font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary)
        }
    }

    private func swatch(_ token: PaletteToken, dark: Bool) -> some View {
        let store = ThemeStore.shared
        let current = token == .accent
            ? (browser.settings.palette.hex(.accent, dark: dark) ?? ThemeStore.hex(Theme.mark(browser.space.color, dark ? .dark : .light)))
            : store.resolve(token, dark: dark)
        return ColorPicker("", selection: Binding(
            get: { Color(nsColor: NSColor(hex: current)) },
            set: { color in
                let hex = ThemeStore.hex(color)
                update { $0.set(token, dark: dark, hex == token.defaults.map { dark ? $0.dark : $0.light } ? nil : hex) }
            }), supportsOpacity: false)
            .labelsHidden()
            .accessibilityLabel("\(token.name), \(dark ? "dark" : "light") mode")
    }

    /// Saves the palette and applies it to every window at once.
    private func update(_ change: (inout CustomPalette) -> Void) {
        var palette = browser.settings.palette
        change(&palette)
        browser.setting(\.palette).wrappedValue = palette
        ThemeStore.shared.palette = palette
    }

    /// Says when text would be hard to read on your background (under 4.5:1) in either mode.
    private func contrastWarning(_ palette: CustomPalette) -> String? {
        guard !palette.isEmpty else { return nil }
        let store = ThemeStore.shared
        var weak: [String] = []
        for dark in [true, false] {
            let desk = store.resolve(.desk, dark: dark), key = store.resolve(.key, dark: dark)
            for (token, minimum) in [(PaletteToken.text, 4.5), (.textSecondary, 4.5)] {
                let fg = store.resolve(token, dark: dark)
                if min(ThemeStore.contrast(fg, desk), ThemeStore.contrast(fg, key)) < minimum {
                    weak.append("\(token.name) in \(dark ? "dark" : "light") mode")
                }
            }
        }
        return weak.isEmpty ? nil : "Hard to read: " + weak.joined(separator: ", ") + "."
    }
}
