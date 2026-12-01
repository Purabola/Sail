import SwiftUI

/// Settings (⌘,): one tab per topic. Each page is a grouped Form with a fixed size, so a long
/// page scrolls instead of growing the window past the bottom of the screen.
struct SettingsView: View {
    var body: some View {
        // `.tabItem`, not `Tab(…)`: Sail has its own Tab class.
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            SearchSettings()
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
            ShortcutsSettings()
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
            FocusSettings()
                .tabItem { Label("Focus", systemImage: "timer") }
            PrivacySettings()
                .tabItem { Label("Privacy", systemImage: "hand.raised") }
            PasswordsSettings()
                .tabItem { Label("Passwords", systemImage: "key") }
            ProfilesSettings()
                .tabItem { Label("Profiles", systemImage: "person.2") }
        }
    }
}

/// Size of a Settings page. Small enough for a 13" screen with the window's toolbar.
enum SettingsPage {
    static let width: CGFloat = 600
    static let height: CGFloat = 520
}

// MARK: - The look of a Settings page (PLAN.md §66, "Keys")

extension View {
    /// A Settings page: its fixed size, the desk under it, sections as trays, controls tinted with
    /// the current Space's mark colour. `height` is the page's own height when it isn't the usual.
    func settingsPage(height: CGFloat = SettingsPage.height) -> some View {
        modifier(SettingsPageLook(height: height))
    }

    /// A text field set into the desk (a well), for Settings pages and their sheets.
    func settingsField() -> some View {
        self.textFieldStyle(.plain)
            .font(Theme.Fonts.body)
            .padding(.horizontal, Theme.Spacing.m)
            .frame(minHeight: SettingsLayout.fieldHeight)
            .wellSurface(radius: Theme.Radius.control)
    }
}

/// Sizes the Settings pages share (all from the 4 pt grid).
enum SettingsLayout {
    /// Page margin around the trays.
    static let margin = Theme.Spacing.xl + Theme.Spacing.xs  // 20
    /// A tray row's least height (a popup or a switch fits with room above and below).
    static let rowHeight: CGFloat = 36
    /// Text fields in a row.
    static let fieldHeight: CGFloat = 24
}

private struct SettingsPageLook: ViewModifier {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let height: CGFloat

    func body(content: Content) -> some View {
        content
            .formStyle(SettingsFormStyle())
            .frame(width: SettingsPage.width, height: height)
            .background(Theme.desk)
            .tint(Theme.mark(browser.space.color, scheme))
    }
}

/// A grouped Form drawn as Sail's: section labels in small wide capitals, each section's rows in a
/// recessed tray with hairlines between them, the footer under it in secondary text. Every row
/// keeps its own control; only the ground around it changes.
struct SettingsFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxl) {
                ForEach(sections: configuration.content) { section in
                    SettingsTraySection(section: section)
                }
            }
            .padding(SettingsLayout.margin)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(Theme.Fonts.body)
        .foregroundStyle(Theme.text)
        .labeledContentStyle(SettingsRowStyle())
        .toggleStyle(SettingsToggleStyle())
        .buttonStyle(.key)
    }
}

/// One Form section: label, tray of rows, footer.
private struct SettingsTraySection: View {
    let section: SectionConfiguration

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            if !section.header.isEmpty {
                section.header
                    .sectionLabel()
                    .padding(.horizontal, Theme.Spacing.l)
            }
            if !section.content.isEmpty {
                Group(subviews: section.content) { rows in
                    VStack(spacing: 0) {
                        ForEach(rows) { row in
                            if row.id != rows.first?.id {
                                Rectangle()
                                    .fill(Theme.hairline)
                                    .frame(height: 1)
                                    .padding(.leading, Theme.Spacing.l)
                            }
                            row
                                .padding(.horizontal, Theme.Spacing.l)
                                .padding(.vertical, Theme.Spacing.s)
                                .frame(maxWidth: .infinity, minHeight: SettingsLayout.rowHeight, alignment: .leading)
                        }
                    }
                    .traySurface()
                }
            }
            if !section.footer.isEmpty {
                section.footer
                    .font(Theme.Fonts.detail)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Theme.Spacing.l)
            }
        }
    }
}

extension View {
    /// A Settings picker laid out as a row: its label on the left, the menu hugging its value on the
    /// right (a bare Picker would stretch across the row). The Picker keeps its own label for
    /// VoiceOver; it is only hidden visually.
    func settingsPickerRow(_ title: String) -> some View {
        LabeledContent(title) {
            self.pickerStyle(.menu).labelsHidden().fixedSize()
        }
    }
}

/// Label on the left, its control or value on the right (pickers and LabeledContent rows).
struct SettingsRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            configuration.label
                .foregroundStyle(Theme.text)
            Spacer(minLength: Theme.Spacing.l)
            configuration.content
        }
    }
}

/// A switch on the right of its label, tinted with the Space's mark. The label dims when the
/// switch is off limits; the switch itself also shows it.
struct SettingsToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            configuration.label
                .foregroundStyle(isEnabled ? Theme.text : Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Theme.Spacing.l)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
    }
}

extension Browser {
    /// A binding into `settings` that also saves the change, for Settings pages.
    func setting<Value>(_ keyPath: WritableKeyPath<Settings, Value>) -> Binding<Value> {
        Binding(get: { self.settings[keyPath: keyPath] },
                set: { value in
                    self.settings[keyPath: keyPath] = value
                    self.markDirty()
                })
    }

    /// Like `setting`, and applies the new look right away.
    func appearanceSetting<Value>(_ keyPath: WritableKeyPath<Settings, Value>) -> Binding<Value> {
        Binding(get: { self.settings[keyPath: keyPath] },
                set: { value in
                    self.settings[keyPath: keyPath] = value
                    self.applyAppearance()
                    self.markDirty()
                })
    }
}
