import SwiftUI
import UniformTypeIdentifiers

/// A key icon in the URL bar when this page has a login form and you have a saved login for it.
struct LoginMenu: View {
    @Environment(Browser.self) private var browser
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var scheme
    let tab: Tab

    var body: some View {
        let logins = browser.savedLogins(for: tab)
        if !logins.isEmpty {
            Menu {
                Section("Fill in") {
                    ForEach(logins) { login in
                        Button(logins.count > 1 && Set(logins.map(\.site)).count > 1
                               ? "\(login.username) (\(login.site))" : login.username) {
                            browser.fill(login, in: tab)
                        }
                    }
                }
                Divider()
                Button("Show Passwords…") { openWindow(id: "passwords") }
            } label: {
                Image(systemName: "key.fill")
                    .font(Theme.Icons.small)
                    .foregroundStyle(Theme.mark(browser.space.color, scheme))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Fill in a saved password")
            .accessibilityLabel("Fill in a saved password")
        }
    }
}

/// "Save password for example.com?" bar above the page after you sign in somewhere. Hidden (kept
/// for later) under a focus overlay: its Save is a default button, and Return there is for the
/// challenge's own Next/Continue.
struct SavePasswordBar: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let pending = browser.pendingSave, !browser.focusOverlayOpen,
           browser.visibleTabs.contains(where: { $0.id == pending.tabID }) {
            HStack(spacing: Theme.Spacing.l) {
                Image(systemName: "key.fill")
                    .font(Theme.Icons.font)
                    .foregroundStyle(Theme.mark(browser.space.color, scheme))
                    .accessibilityHidden(true)
                Text(pending.isUpdate ? "Update password for \(pending.site)?" : "Save password for \(pending.site)?")
                    .font(Theme.Fonts.rowEmphasis)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                // The username field, set into the panel.
                TextField("Username", text: Binding(
                    get: { browser.pendingSave?.username ?? "" },
                    set: { browser.pendingSave?.username = $0 }))
                    .textFieldStyle(.plain)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, Theme.Spacing.m)
                    .frame(width: 180, height: Theme.Icons.button - Theme.Spacing.xxs)
                    .wellSurface(radius: Theme.Radius.control)
                    .help("Check the username; some sites ask for it on a different page")
                Spacer(minLength: 0)
                Button("Never for This Site") { browser.neverSaveForPendingSite() }
                    .buttonStyle(.key)
                Button("Not Now") { browser.pendingSave = nil }
                    .buttonStyle(.key)
                // The deep (light-mode) mark keeps the white label readable in both appearances.
                Button(pending.isUpdate ? "Update" : "Save") { browser.savePending() }
                    .buttonStyle(.key(prominent: Theme.markFill(browser.space.color)))
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.m)
            .panelSurface(radius: Theme.Radius.sheet, elevation: 1)
            .padding(Theme.Spacing.l)
            .transition(Theme.Motion.slide(.top))
        }
    }
}

/// The Passwords window: search, copy, delete, import. Revealing or copying a password asks for
/// Touch ID or your Mac password first. The same window shows the saved payment cards.
struct PasswordsView: View {
    @Environment(Browser.self) private var browser

    private var model: CardsWindowModel { .shared }

    var body: some View {
        let _ = browser.passwordsRevision
        let query = browser.passwordsQuery.trimmingCharacters(in: .whitespaces).lowercased()
        VStack(spacing: 0) {
            HStack(spacing: Theme.Spacing.m) {
                Picker("Show", selection: segment) {
                    Text("Passwords").tag(false)
                    Text("Cards").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)
                .accessibilityLabel("Passwords or cards")
                Spacer()
                if model.showsCards {
                    Button("Add Card…") { model.openEditor(nil) }
                        .buttonStyle(.key)
                } else {
                    Button("Import…") { browser.importPasswordsFromFile() }
                        .buttonStyle(.key)
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.l)
            HStack(spacing: Theme.Spacing.m) {
                // The search field, set into the desk.
                HStack(spacing: Theme.Spacing.s) {
                    Image(systemName: "magnifyingglass")
                        .font(Theme.Icons.font)
                        .foregroundStyle(Theme.textSecondary)
                        .accessibilityHidden(true)
                    TextField(model.showsCards ? "Search cards" : "Search passwords",
                              text: Bindable(browser).passwordsQuery)
                        .textFieldStyle(.plain)
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.text)
                }
                .padding(.horizontal, Theme.Spacing.m)
                .frame(height: Theme.Icons.button)
                .wellSurface()
            }
            .padding(Theme.Spacing.l)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            if model.showsCards {
                CardsSection(query: query)
            } else {
                passwords(query)
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            Text(model.showsCards
                 ? "Saved encrypted on this Mac. Touch ID is asked before every fill."
                 : "Saved in your Mac's Keychain. Copying a password asks for Touch ID or your Mac password.")
                .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                .padding(Theme.Spacing.m)
        }
        .frame(minWidth: 560, minHeight: 380)
        .background(Theme.desk)
    }

    /// The Passwords half: the legacy banner, then the logins.
    @ViewBuilder private func passwords(_ query: String) -> some View {
        let logins = browser.passwords.allLogins().filter {
            query.isEmpty || $0.site.contains(query) || $0.username.lowercased().contains(query)
        }
        let legacy = browser.passwords.legacyCount()
        if legacy > 0 {
            HStack(spacing: Theme.Spacing.l) {
                Image(systemName: "key.horizontal")
                    .font(Theme.Icons.font)
                    .foregroundStyle(Theme.warning)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                    Text("\(legacy) password\(legacy == 1 ? "" : "s") still in the old format")
                        .font(Theme.Fonts.rowEmphasis)
                        .foregroundStyle(Theme.text)
                        .monospacedDigit()
                    Text("Move them into Sail's vault and macOS stops asking for each site. It may ask once per password while moving — choose Allow.")
                        .font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Button("Move") {
                    let result = browser.passwords.moveLegacyIntoVault()
                    browser.passwordsChanged()
                    browser.showToast(result.left == 0 ? "Moved \(result.moved) passwords" : "Moved \(result.moved), \(result.left) left")
                }
                .buttonStyle(.key)
            }
            .padding(Theme.Spacing.l)
            .background(Theme.warning.opacity(0.1))
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
        if logins.isEmpty {
            VStack(spacing: Theme.Spacing.s) {
                Text(query.isEmpty ? "No saved passwords" : "No matches")
                    .font(Theme.Fonts.heading)
                    .foregroundStyle(Theme.text)
                Text("Import the passwords you exported from Arc, or sign in to a site and choose Save.")
                    .font(Theme.Fonts.body).foregroundStyle(Theme.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // The logins as a List on the tray colour, a hairline between rows (as History does).
            List(logins) { login in
                row(login)
                    .listRowBackground(Theme.tray)
                    .listRowSeparatorTint(Theme.hairline)
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }

    /// Passwords or cards: one search field, cleared when the other list opens.
    private var segment: Binding<Bool> {
        Binding(get: { model.showsCards },
                set: { showsCards in
                    guard showsCards != model.showsCards else { return }
                    model.showsCards = showsCards
                    browser.passwordsQuery = ""
                })
    }

    private func row(_ login: PasswordStore.Login) -> some View {
        HStack(spacing: Theme.Spacing.l) {
            Favicon(url: URL(string: "https://\(login.site)"), isLoading: false)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(login.site).font(Theme.Fonts.row).foregroundStyle(Theme.text)
                Text(login.username).font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Button("Copy Username") { copy(login.username) }
                .buttonStyle(KeyButtonStyle(radius: Theme.Radius.control))
            Button("Copy Password") {
                Task {
                    if await browser.authenticateForPasswords(), let password = browser.passwords.password(for: login) {
                        copy(password)
                    }
                }
            }
            .buttonStyle(KeyButtonStyle(radius: Theme.Radius.control))
            Button(role: .destructive) { delete(login) } label: {
                Image(systemName: "trash").font(Theme.Icons.font).foregroundStyle(Theme.danger)
            }
            .buttonStyle(KeyButtonStyle(radius: Theme.Radius.control))
            .help("Delete this saved password")
            .accessibilityLabel("Delete this saved password")
        }
        .controlSize(.small)
        .padding(.vertical, Theme.Spacing.xs)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func delete(_ login: PasswordStore.Login) {
        let alert = NSAlert()
        alert.messageText = "Delete the saved password for \(login.username) on \(login.site)?"
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn {
            browser.passwords.delete(login)
            browser.passwordsChanged()
        }
    }
}

extension Browser {
    /// File → Import Passwords…: pick the CSV exported from Arc (or Chrome, Safari…), import it into
    /// the Keychain, then offer to move the unencrypted file to the Trash.
    func importPasswordsFromFile() {
        let panel = NSOpenPanel()
        panel.message = "Choose the passwords file you exported from Arc (a .csv file)."
        panel.prompt = "Import"
        panel.allowedContentTypes = [.commaSeparatedText, .plainText, .text]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let alert = NSAlert()
        do {
            let summary = try passwords.importCSV(at: url)
            passwordsChanged()
            alert.messageText = "Imported \(summary.added + summary.updated) password\(summary.added + summary.updated == 1 ? "" : "s")"
            var details = "\(summary.added) new, \(summary.updated) updated"
            if summary.unchanged > 0 { details += ", \(summary.unchanged) already saved" }
            if summary.skipped > 0 { details += ", \(summary.skipped) skipped (no site or password)" }
            alert.informativeText = details + ".\n\nThe exported file isn't encrypted: anyone who opens it can read your passwords. Move it to the Trash?"
            alert.addButton(withTitle: "Move File to Trash")
            alert.addButton(withTitle: "Keep File")
            if alert.runModal() == .alertFirstButtonReturn {
                NSWorkspace.shared.recycle([url])
            }
        } catch {
            alert.messageText = "Couldn't import passwords"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}
