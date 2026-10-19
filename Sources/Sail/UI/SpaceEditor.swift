import SwiftUI

/// Edit a Space: name, icon, color, and which Profile (cookies and logins) it uses.
/// Changes apply as you make them.
struct SpaceEditor: View {
    @Environment(Browser.self) private var browser
    @Bindable var space: Space

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Edit Space").font(.headline)

            HStack(spacing: 12) {
                TextField("", text: iconBinding)
                    .font(.system(size: 22))
                    .multilineTextAlignment(.center)
                    .frame(width: 48, height: 40)
                    .help("Space icon: type or paste an emoji (⌃⌘Space opens the emoji picker)")
                TextField("Space name", text: $space.name)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Color").font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    ForEach(Browser.spaceColors, id: \.self) { hex in
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: 22, height: 22)
                            .overlay {
                                Circle().stroke(.primary, lineWidth: 2).padding(-3)
                                    .opacity(space.colorHex == hex ? 0.7 : 0)
                            }
                            .onTapGesture { space.colorHex = hex }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Profile").font(.subheadline).foregroundStyle(.secondary)
                Picker("Profile", selection: profileBinding) {
                    ForEach(browser.profiles) { profile in
                        Text(profile.name).tag(profile.id)
                    }
                }
                .labelsHidden()
                HStack {
                    TextField("Profile name", text: Bindable(space.profile).name)
                        .textFieldStyle(.roundedBorder)
                    Button("New Profile") {
                        browser.setProfile(browser.newProfile(named: ""), for: space)
                    }
                }
                Text("A profile has its own cookies, logins and history. Spaces sharing a profile share logins.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Archive Today tabs after").font(.subheadline).foregroundStyle(.secondary)
                Picker("Archive after", selection: $space.archiveAfter) {
                    Text("12 hours").tag(ArchiveInterval.hours12)
                    Text("24 hours").tag(ArchiveInterval.hours24)
                    Text("7 days").tag(ArchiveInterval.days7)
                    Text("30 days").tag(ArchiveInterval.days30)
                    Text("Never").tag(ArchiveInterval.never)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                Text("Counted from when you last looked at the tab. Pinned tabs are never archived.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Delete Space", role: .destructive) {
                    browser.editingSpaceID = nil
                    browser.deleteSpace(space)
                }
                .disabled(browser.spaces.count == 1)
                Spacer()
                Button("Done") {
                    browser.editingSpaceID = nil
                    browser.markDirty()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 420)
    }

    /// Keeps the icon to a single character (one emoji).
    private var iconBinding: Binding<String> {
        Binding(get: { space.icon }, set: { value in
            if let last = value.last { space.icon = String(last) }
        })
    }

    private var profileBinding: Binding<UUID> {
        Binding(get: { space.profile.id }, set: { id in
            if let profile = browser.profiles.first(where: { $0.id == id }) {
                browser.setProfile(profile, for: space)
            }
        })
    }
}
