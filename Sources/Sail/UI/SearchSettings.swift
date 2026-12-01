import SwiftUI

/// Settings › Search: the search engine, and the site-search keywords ("yt lofi").
struct SearchSettings: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let keywords = browser.settings.keywords
        let editing = browser.keywordEditing
        Form {
            Section {
                Picker("Search engine", selection: browser.setting(\.searchEngineID)) {
                    ForEach(SearchEngine.all, id: \.id) { engine in Text(engine.name).tag(engine.id) }
                }
                .settingsPickerRow("Search engine")
            }

            Section {
                ForEach(keywords.keys.sorted(), id: \.self) { key in
                    if let site = keywords[key] { row(key, site) }
                }
                HStack {
                    Button("Add Keyword…") { editing.open(original: nil, site: nil) }
                    Spacer()
                    Button("Restore Defaults") {
                        browser.settings.restoreDefaultKeywords()
                        browser.markDirty()
                    }
                    .disabled(browser.settings.customKeywords.isEmpty && browser.settings.removedKeywords.isEmpty)
                }
            } header: {
                Text("Site Search")
            } footer: {
                Text("In the command bar, type a keyword and a space to search that site: “yt lofi” searches YouTube.")
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .settingsPage()
        .sheet(isPresented: Bindable(editing).isOpen) {
            KeywordEditor(editing: editing)
        }
    }

    private func row(_ key: String, _ site: KeywordSite) -> some View {
        HStack(spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
            Favicon(url: site.home, isLoading: false)
            // The keyword is what you type: shown as a key.
            Keycap(text: key)
                .frame(width: SearchSettingsLayout.keywordWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(site.name).font(Theme.Fonts.row)
                Text(site.template)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: Theme.Spacing.m)
            Button { edit(key, site) } label: { rowIcon("pencil") }
                .buttonStyle(.hover)
                .help("Edit")
                .accessibilityLabel("Edit")
            Button { remove(key) } label: { rowIcon("minus.circle") }
                .buttonStyle(.hover)
                .help("Remove")
                .accessibilityLabel("Remove")
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Edit…") { edit(key, site) }
            Button("Remove") { remove(key) }
        }
    }

    private func rowIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(Theme.Icons.font)
            .foregroundStyle(Theme.textSecondary)
            .frame(width: SearchSettingsLayout.iconButton, height: SearchSettingsLayout.iconButton)
            .contentShape(Rectangle())
    }

    private func edit(_ key: String, _ site: KeywordSite) {
        browser.keywordEditing.open(original: key, site: site)
    }

    private func remove(_ key: String) {
        browser.settings.setKeyword(key, to: nil)
        browser.markDirty()
    }
}

/// Sizes on the Search page and its sheet.
private enum SearchSettingsLayout {
    static let keywordWidth: CGFloat = 70
    /// A small icon button's frame in a tray row.
    static let iconButton: CGFloat = 24
    static let sheetWidth: CGFloat = 460
}

/// The add/edit keyword sheet's fields. Owned by Browser: this toolchain has no `@State`.
@MainActor @Observable
final class KeywordEditing {
    var isOpen = false
    /// The keyword being edited, or nil when adding one.
    private(set) var original: String?
    var keyword = "" { didSet { showsProblem = true } }
    var name = "" { didSet { showsProblem = true } }
    var template = "" { didSet { showsProblem = true } }
    /// Errors show only after you've typed something (or tried to save).
    var showsProblem = false

    func open(original: String?, site: KeywordSite?) {
        self.original = original
        keyword = original ?? ""
        name = site?.name ?? ""
        template = site?.template ?? ""
        showsProblem = false
        isOpen = true
    }
}

/// Sheet for adding or editing one keyword.
private struct KeywordEditor: View {
    @Environment(Browser.self) private var browser
    @Bindable var editing: KeywordEditing
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let problem = problem
        VStack(alignment: .leading, spacing: Theme.Spacing.l + Theme.Spacing.xxs) {
            Text(editing.original == nil ? "Add Keyword" : "Edit Keyword")
                .font(Theme.Fonts.heading)
                .foregroundStyle(Theme.text)
            Form {
                LabeledContent("Keyword") {
                    TextField("Keyword", text: $editing.keyword, prompt: Text("yt"))
                        .labelsHidden()
                        .settingsField()
                }
                LabeledContent("Site name") {
                    TextField("Site name", text: $editing.name, prompt: Text("YouTube"))
                        .labelsHidden()
                        .settingsField()
                }
                LabeledContent("URL") {
                    TextField("URL", text: $editing.template, prompt: Text("https://www.youtube.com/results?search_query=%s"))
                        .labelsHidden()
                        .settingsField()
                }
            }
            .foregroundStyle(Theme.text)
            HStack(spacing: Theme.Spacing.xs) {
                // Not by colour alone: a problem gets a warning sign.
                if editing.showsProblem && problem != nil {
                    Image(systemName: "exclamationmark.triangle.fill").font(Theme.Icons.small)
                }
                Text(editing.showsProblem ? (problem ?? " ") : "Use %s in the URL where the search goes.")
            }
            .font(Theme.Fonts.caption)
            .foregroundStyle(editing.showsProblem && problem != nil ? Theme.danger : Theme.textSecondary)
            HStack(spacing: Theme.Spacing.m) {
                Spacer()
                Button("Cancel", role: .cancel) { editing.isOpen = false }
                    .keyboardShortcut(.cancelAction)
                // The default action: its title in the Space's mark colour.
                Button(action: save) {
                    Text(editing.original == nil ? "Add" : "Save")
                        .foregroundStyle(Theme.markText(browser.space.color, scheme))
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(editing.showsProblem && problem != nil)
            }
            .buttonStyle(.key)
        }
        .padding(SettingsLayout.margin)
        .frame(width: SearchSettingsLayout.sheetWidth)
        .background(Theme.desk)
        .tint(Theme.mark(browser.space.color, scheme))
    }

    private var problem: String? {
        var existing = Set(browser.settings.keywords.keys)
        if let original = editing.original { existing.remove(original) }
        return KeywordSite.problem(keyword: editing.keyword, name: editing.name, template: editing.template, existing: existing)
    }

    private func save() {
        editing.showsProblem = true
        guard problem == nil else { return }
        let key = editing.keyword.trimmingCharacters(in: .whitespaces)
        let site = KeywordSite(name: editing.name.trimmingCharacters(in: .whitespaces),
                               template: editing.template.trimmingCharacters(in: .whitespaces))
        if let original = editing.original, original != key { browser.settings.setKeyword(original, to: nil) }
        browser.settings.setKeyword(key, to: site)
        browser.markDirty()
        editing.isOpen = false
    }
}
