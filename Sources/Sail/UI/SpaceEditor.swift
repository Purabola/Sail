import SwiftUI

/// Edit a Space: name, icon, color, and which Profile (cookies and logins) it uses.
/// Changes apply as you make them.
struct SpaceEditor: View {
    @Environment(Browser.self) private var browser
    @Bindable var space: Space
    @Environment(\.colorScheme) private var colorScheme

    /// The big icon preview and the colour swatches.
    private static let previewSide: CGFloat = Theme.Spacing.xxl + Theme.Spacing.xl
    private static let swatchSide: CGFloat = Theme.Spacing.xl + Theme.Spacing.s

    var body: some View {
        let mark = Theme.mark(space.color, colorScheme)
        VStack(alignment: .leading, spacing: Theme.Spacing.xl + Theme.Spacing.xxs) {
            Text("Edit Space").font(Theme.Fonts.heading).foregroundStyle(Theme.text)

            HStack(spacing: Theme.Spacing.l) {
                Image(systemName: space.icon)
                    .font(Theme.Icons.font)
                    .imageScale(.large)
                    .foregroundStyle(mark)
                    .frame(width: Self.previewSide, height: Self.previewSide)
                    .keySurface(radius: Theme.Radius.panel)
                    .accessibilityHidden(true)
                TextField("Space name", text: $space.name)
                    .textFieldStyle(.plain)
                    .font(Theme.Fonts.input)
                    .modifier(SpaceFieldWell(height: Theme.Spacing.xxl + Theme.Spacing.m))
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                Text("Icon").sectionLabel()
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(Theme.Icons.button), spacing: Theme.Spacing.s), count: 10),
                          spacing: Theme.Spacing.s) {
                    ForEach(SpaceSymbol.choices, id: \.self) { symbol in
                        let selected = space.icon == symbol
                        Image(systemName: symbol)
                            .font(Theme.Icons.font)
                            .foregroundStyle(selected ? mark : Theme.textSecondary)
                            .frame(width: Theme.Icons.button, height: Theme.Icons.button)
                            // The chosen icon stands up as a key.
                            .background { KeySurface(raised: selected) }
                            .contentShape(Rectangle())
                            .onTapGesture { space.icon = symbol }
                            .help(symbol)
                            .accessibilityLabel(symbol)
                            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                    }
                }
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                Text("Color").sectionLabel()
                HStack(spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
                    ForEach(Browser.spaceColors, id: \.self) { hex in
                        let selected = space.colorHex == hex
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: Self.swatchSide, height: Self.swatchSide)
                            .overlay {
                                // The chosen colour gets a ring, not only a colour change.
                                Circle().stroke(Theme.text, lineWidth: 2).padding(-3)
                                    .opacity(selected ? 1 : 0)
                            }
                            .onTapGesture { space.colorHex = hex }
                            .accessibilityLabel("Color \(hex)")
                            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                    }
                }
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                Text("Profile").sectionLabel()
                Picker("Profile", selection: profileBinding) {
                    ForEach(browser.profiles) { profile in
                        Text(profile.name).tag(profile.id)
                    }
                }
                .labelsHidden()
                HStack {
                    TextField("Profile name", text: Bindable(space.profile).name)
                        .textFieldStyle(.plain)
                        .font(Theme.Fonts.body)
                        .modifier(SpaceFieldWell(height: Theme.Spacing.xxl + Theme.Spacing.xxs))
                    Button("New Profile") {
                        browser.setProfile(browser.newProfile(named: ""), for: space)
                    }
                    .buttonStyle(.key)
                }
                Text("A profile has its own cookies, logins and history. Spaces sharing a profile share logins.")
                    .font(Theme.Fonts.detail)
                    .foregroundStyle(Theme.textSecondary)
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                Text("Archive Today tabs after").sectionLabel()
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
                    .font(Theme.Fonts.detail)
                    .foregroundStyle(Theme.textSecondary)
            }

            HStack {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Classes").sectionLabel()
                    Text(space.classes.isEmpty ? "Sites that show below Pinned during each class."
                         : "\(space.classes.count) \(space.classes.count == 1 ? "class" : "classes"), shown below Pinned on schedule.")
                        .font(Theme.Fonts.detail).monospacedDigit().foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Button(space.classes.isEmpty ? "Set Up Classes…" : "Edit Classes…") {
                    browser.editingSpaceID = nil
                    browser.markDirty()
                    // After this sheet has gone: one sheet can't open while another closes.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { browser.openClassEditor(in: space) }
                }
                .buttonStyle(.key)
            }

            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Toggle("Show Start Focus in the sidebar", isOn: $space.showsFocusStart)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.text)
                    .tint(mark)
                Text("A running focus always shows, in every Space.")
                    .font(Theme.Fonts.detail)
                    .foregroundStyle(Theme.textSecondary)
            }

            HStack {
                Button(role: .destructive) {
                    browser.confirmDeleteSpace(space)
                } label: {
                    Text("Delete Space…").foregroundStyle(Theme.danger)
                }
                .buttonStyle(.key)
                .disabled(browser.spaces.count == 1)
                Spacer()
                Button("Done") {
                    browser.editingSpaceID = nil
                    browser.markDirty()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.key)
            }
        }
        .padding(Theme.Spacing.xxl)
        .frame(width: 420)
        .background(Theme.desk)
        .tint(mark)
    }

    private var profileBinding: Binding<UUID> {
        Binding(get: { space.profile.id }, set: { id in
            if let profile = browser.profiles.first(where: { $0.id == id }) {
                browser.setProfile(profile, for: space)
            }
        })
    }
}

/// A text field in the Space editor, set into the sheet as a well.
private struct SpaceFieldWell: ViewModifier {
    let height: CGFloat

    func body(content: Content) -> some View {
        content
            .foregroundStyle(Theme.text)
            .padding(.horizontal, Theme.Spacing.m)
            .frame(height: height)
            .wellSurface(radius: Theme.Radius.key)
    }
}
