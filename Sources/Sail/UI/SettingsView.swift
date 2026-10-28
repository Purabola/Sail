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
