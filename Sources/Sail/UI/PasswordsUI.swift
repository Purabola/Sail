import SwiftUI
import UniformTypeIdentifiers

/// 🔑 in the URL bar when this page has a login form and you have a saved login for it.
struct LoginMenu: View {
    @Environment(Browser.self) private var browser
    @Environment(\.openWindow) private var openWindow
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
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Fill in a saved password")
        }
    }
}

/// "Save password for example.com?" bar above the page after you sign in somewhere. Hidden (kept
/// for later) under a focus overlay: its Save is a default button, and Return there is for the
/// challenge's own Next/Continue.
struct SavePasswordBar: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        if let pending = browser.pendingSave, !browser.focusOverlayOpen,
           browser.visibleTabs.contains(where: { $0.id == pending.tabID }) {
            HStack(spacing: 10) {
                Image(systemName: "key.fill").foregroundStyle(.secondary)
                Text(pending.isUpdate ? "Update password for \(pending.site)?" : "Save password for \(pending.site)?")
                    .font(.callout.weight(.medium))
                TextField("Username", text: Binding(
                    get: { browser.pendingSave?.username ?? "" },
                    set: { browser.pendingSave?.username = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .help("Check the username; some sites ask for it on a different page")
                Spacer(minLength: 0)
                Button("Never for This Site") { browser.neverSaveForPendingSite() }
                Button("Not Now") { browser.pendingSave = nil }
                Button(pending.isUpdate ? "Update" : "Save") { browser.savePending() }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
            .padding(10)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

/// The Passwords window: search, copy, delete, import. Revealing or copying a password asks for
/// Touch ID or your Mac password first.
struct PasswordsView: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let _ = browser.passwordsRevision
        let query = browser.passwordsQuery.trimmingCharacters(in: .whitespaces).lowercased()
        let logins = browser.passwords.allLogins().filter {
            query.isEmpty || $0.site.contains(query) || $0.username.lowercased().contains(query)
        }
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search passwords", text: Bindable(browser).passwordsQuery)
                    .textFieldStyle(.plain)
                Spacer()
                Button("Import…") { browser.importPasswordsFromFile() }
            }
            .padding(12)
            Divider()
            let legacy = browser.passwords.legacyCount()
            if legacy > 0 {
                HStack(spacing: 10) {
                    Image(systemName: "key.horizontal").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(legacy) password\(legacy == 1 ? "" : "s") still in the old format").font(.callout.weight(.medium))
                        Text("Move them into Sail's vault and macOS stops asking for each site. It may ask once per password while moving — choose Allow.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Move") {
                        let result = browser.passwords.moveLegacyIntoVault()
                        browser.passwordsChanged()
                        browser.showToast(result.left == 0 ? "Moved \(result.moved) passwords" : "Moved \(result.moved), \(result.left) left")
                    }
                }
                .padding(12)
                .background(.yellow.opacity(0.12))
                Divider()
            }
            if logins.isEmpty {
                VStack(spacing: 6) {
                    Text(query.isEmpty ? "No saved passwords" : "No matches").font(.headline)
                    Text("Import the passwords you exported from Arc, or sign in to a site and choose Save.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(logins) { login in
                    HStack(spacing: 10) {
                        Favicon(url: URL(string: "https://\(login.site)"), isLoading: false)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(login.site)
                            Text(login.username).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Copy Username") { copy(login.username) }
                        Button("Copy Password") {
                            Task {
                                if await browser.authenticateForPasswords(), let password = browser.passwords.password(for: login) {
                                    copy(password)
                                }
                            }
                        }
                        Button(role: .destructive) { delete(login) } label: { Image(systemName: "trash") }
                            .help("Delete this saved password")
                    }
                    .controlSize(.small)
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
            Divider()
            Text("Saved in your Mac's Keychain. Copying a password asks for Touch ID or your Mac password.")
                .font(.caption).foregroundStyle(.secondary)
                .padding(8)
        }
        .frame(minWidth: 560, minHeight: 380)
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
