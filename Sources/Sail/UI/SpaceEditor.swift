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
                Image(systemName: space.icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(space.color)
                    .frame(width: 40, height: 40)
                    .background(space.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
                TextField("Space name", text: $space.name)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Icon").font(.subheadline).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 6), count: 10), spacing: 6) {
                    ForEach(SpaceSymbol.choices, id: \.self) { symbol in
                        Image(systemName: symbol)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(space.icon == symbol ? space.color : .secondary)
                            .frame(width: 28, height: 28)
                            .background(space.icon == symbol ? space.color.opacity(0.2) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                            .onTapGesture { space.icon = symbol }
                            .help(symbol)
                    }
                }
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
                VStack(alignment: .leading, spacing: 2) {
                    Text("Classes").font(.subheadline).foregroundStyle(.secondary)
                    Text(space.classes.isEmpty ? "Sites that show below Pinned during each class."
                         : "\(space.classes.count) \(space.classes.count == 1 ? "class" : "classes"), shown below Pinned on schedule.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(space.classes.isEmpty ? "Set Up Classes…" : "Edit Classes…") {
                    browser.editingSpaceID = nil
                    browser.markDirty()
                    // After this sheet has gone: one sheet can't open while another closes.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { browser.openClassEditor(in: space) }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Show Start Focus in the sidebar", isOn: $space.showsFocusStart)
                Text("A running focus always shows, in every Space.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Delete Space…", role: .destructive) {
                    browser.confirmDeleteSpace(space)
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

    private var profileBinding: Binding<UUID> {
        Binding(get: { space.profile.id }, set: { id in
            if let profile = browser.profiles.first(where: { $0.id == id }) {
                browser.setProfile(profile, for: space)
            }
        })
    }
}
