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
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: SettingsPage.width, height: SettingsPage.height)
        .sheet(isPresented: Bindable(editing).isOpen) {
            KeywordEditor(editing: editing)
        }
    }

    private func row(_ key: String, _ site: KeywordSite) -> some View {
        HStack(spacing: 10) {
            Favicon(url: site.home, isLoading: false)
            Text(key)
                .font(.body.monospaced())
                .frame(width: 70, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(site.name)
                Text(site.template)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button { edit(key, site) } label: { Image(systemName: "pencil") }
                .buttonStyle(.borderless)
                .help("Edit")
            Button { remove(key) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Remove")
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Edit…") { edit(key, site) }
            Button("Remove") { remove(key) }
        }
    }

    private func edit(_ key: String, _ site: KeywordSite) {
        browser.keywordEditing.open(original: key, site: site)
    }

    private func remove(_ key: String) {
        browser.settings.setKeyword(key, to: nil)
        browser.markDirty()
    }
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

    var body: some View {
        let problem = problem
        VStack(alignment: .leading, spacing: 14) {
            Text(editing.original == nil ? "Add Keyword" : "Edit Keyword").font(.headline)
            Form {
                TextField("Keyword", text: $editing.keyword, prompt: Text("yt"))
                TextField("Site name", text: $editing.name, prompt: Text("YouTube"))
                TextField("URL", text: $editing.template, prompt: Text("https://www.youtube.com/results?search_query=%s"))
            }
            Text(editing.showsProblem ? (problem ?? " ") : "Use %s in the URL where the search goes.")
                .font(.caption)
                .foregroundStyle(editing.showsProblem && problem != nil ? .red : .secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { editing.isOpen = false }
                    .keyboardShortcut(.cancelAction)
                Button(editing.original == nil ? "Add" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(editing.showsProblem && problem != nil)
            }
        }
        .padding(20)
        .frame(width: 460)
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
