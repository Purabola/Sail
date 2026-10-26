import SwiftUI

/// Settings (⌘,). One page, kept short on purpose.
struct SettingsView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section {
                let _ = browser.defaultBrowserRevision
                if browser.isDefaultBrowser {
                    Label("Sail is your default browser", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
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
                        .foregroundStyle(.secondary)
                }
            }

            Section("Appearance") {
                Picker("Sail", selection: appearanceSetting(\.appearance)) {
                    ForEach(Appearance.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                Picker("Websites", selection: appearanceSetting(\.siteAppearance)) {
                    ForEach(SiteAppearance.allCases, id: \.self) { Text($0.name).tag($0) }
                }
            }

            Section("Browsing") {
                Picker("Search engine", selection: setting(\.searchEngineID)) {
                    ForEach(SearchEngine.all, id: \.id) { engine in Text(engine.name).tag(engine.id) }
                }
                Toggle("Float playing videos in picture-in-picture when you switch tabs, Spaces or apps", isOn: setting(\.autoPictureInPicture))
            }

            Section {
                Picker("Put background tabs to sleep after", selection: setting(\.sleepAfterMinutes)) {
                    Text("5 minutes").tag(5)
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("1 hour").tag(60)
                    Text("2 hours").tag(120)
                }
                Picker("Archive Today tabs in new Spaces after", selection: setting(\.defaultArchive)) {
                    Text("12 hours").tag(ArchiveInterval.hours12)
                    Text("24 hours").tag(ArchiveInterval.hours24)
                    Text("7 days").tag(ArchiveInterval.days7)
                    Text("30 days").tag(ArchiveInterval.days30)
                    Text("Never").tag(ArchiveInterval.never)
                }
            } header: {
                Text("Tabs")
            } footer: {
                Text("A sleeping tab keeps its place and history but uses almost no memory. Each Space can set its own archive time in its editor.")
                    .foregroundStyle(.secondary)
            }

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
                let _ = browser.blockerRevision
                if browser.blocker.allowedSites.isEmpty {
                    Text("No sites have blocking turned off.").foregroundStyle(.secondary)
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
                Text("Ad Blocking")
            } footer: {
                Text("Sites listed here have blocking turned off (from the shield in the address bar). Prevent cross-site tracking also stops embedded sites from using their cookies, which breaks embeds that need you signed in, like Google Assignments in Schoology.")
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Button("Show Passwords…") { openWindow(id: "passwords") }
                    Button("Import Passwords…") { browser.importPasswordsFromFile() }
                }
                Toggle("Fill in saved passwords automatically", isOn: setting(\.autofillPasswords))
                Toggle("Offer verification codes from Messages and Mail", isOn: setting(\.verificationCodes))
                    .help("Needs Full Disk Access for Sail. Only messages from the last 10 minutes are read; nothing is stored.")
                ForEach(browser.settings.neverSavePasswordSites.sorted(), id: \.self) { site in
                    HStack {
                        Text("Never save on \(site)")
                        Spacer()
                        Button("Ask Again") {
                            browser.settings.neverSavePasswordSites.remove(site)
                            browser.markDirty()
                        }
                        .controlSize(.small)
                    }
                }
            } header: {
                Text("Passwords")
            } footer: {
                Text("Saved in your Mac's Keychain. On a login page, use the key in the address bar to fill one in.")
                    .foregroundStyle(.secondary)
            }

            Section {
                ForEach(browser.profiles) { profile in
                    HStack {
                        TextField("Name", text: Bindable(profile).name)
                            .onSubmit { browser.markDirty() }
                        Text(spaceNames(for: profile)).font(.caption).foregroundStyle(.secondary)
                        Button("Clear History") { browser.history(for: profile).clear() }
                            .controlSize(.small)
                        Button("Delete…") { confirmDelete(profile) }
                            .controlSize(.small)
                            .disabled(!browser.canDelete(profile))
                    }
                }
                Button("New Profile") { browser.newProfile(named: "") }
            } header: {
                Text("Profiles")
            } footer: {
                Text("A profile keeps its own cookies, logins and history. Choose a Space's profile in its editor. A profile can be deleted once no Space uses it.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// A binding into `browser.settings` that also saves the change.
    private func appearanceSetting<Value>(_ keyPath: WritableKeyPath<Settings, Value>) -> Binding<Value> {
        Binding(get: { browser.settings[keyPath: keyPath] },
                set: { value in
                    browser.settings[keyPath: keyPath] = value
                    browser.applyAppearance()
                    browser.markDirty()
                })
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<Settings, Value>) -> Binding<Value> {
        Binding(get: { browser.settings[keyPath: keyPath] },
                set: { value in
                    browser.settings[keyPath: keyPath] = value
                    browser.markDirty()
                })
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
