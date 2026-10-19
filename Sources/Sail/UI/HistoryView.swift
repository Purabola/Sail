import SwiftUI

/// ⌘Y: pages you've visited in this Space's profile, newest first, grouped by day.
struct HistoryView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        let _ = browser.historyRevision
        let profile = browser.space.profile
        let entries = browser.history(for: profile).recent(matching: browser.historyQuery)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search history", text: Bindable(browser).historyQuery)
                    .textFieldStyle(.plain)
                Spacer()
                Text(profile.name).font(.caption).foregroundStyle(.secondary)
                Button("Clear History…") { confirmClear(profile) }
            }
            .padding(12)
            Divider()
            if entries.isEmpty {
                Text(browser.historyQuery.isEmpty ? "No history yet" : "No matches")
                    .font(.headline)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(groups(entries), id: \.title) { group in
                        Section(group.title) {
                            ForEach(group.entries, id: \.url) { entry in
                                HStack(spacing: 10) {
                                    Favicon(url: entry.url, isLoading: false)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(entry.title.isEmpty ? entry.url.absoluteString : entry.title).lineLimit(1)
                                        Text(entry.url.host() ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    Text(entry.lastVisit, style: .time).font(.caption).foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    browser.open(entry.url)
                                    dismissWindow(id: "history")
                                }
                                .contextMenu {
                                    Button("Open") { browser.open(entry.url) }
                                    Button("Open in Background") { browser.openLink(entry.url, from: nil, inBackground: true) }
                                    Button("Remove from History") {
                                        browser.history(for: profile).remove(entry.url)
                                        browser.historyRevision += 1
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(minWidth: 520, minHeight: 380)
    }

    private struct DayGroup {
        let title: String
        let entries: [History.Entry]
    }

    private func groups(_ entries: [History.Entry]) -> [DayGroup] {
        let calendar = Calendar.current
        var result: [DayGroup] = []
        for entry in entries {
            let title = calendar.isDateInToday(entry.lastVisit) ? "Today"
                : calendar.isDateInYesterday(entry.lastVisit) ? "Yesterday"
                : entry.lastVisit.formatted(.dateTime.weekday(.wide).month().day())
            if let last = result.last, last.title == title {
                result[result.count - 1] = DayGroup(title: title, entries: last.entries + [entry])
            } else {
                result.append(DayGroup(title: title, entries: [entry]))
            }
        }
        return result
    }

    private func confirmClear(_ profile: Profile) {
        let alert = NSAlert()
        alert.messageText = "Clear all history for \(profile.name)?"
        alert.informativeText = "Your open tabs, pinned tabs and the Archive aren't affected."
        alert.addButton(withTitle: "Clear History")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn {
            browser.history(for: profile).clear()
            browser.historyRevision += 1
        }
    }
}
