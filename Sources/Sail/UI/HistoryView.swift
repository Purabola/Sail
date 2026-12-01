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
            HStack(spacing: Theme.Spacing.m) {
                HStack(spacing: Theme.Spacing.m) {
                    Image(systemName: "magnifyingglass").font(Theme.Icons.font).foregroundStyle(Theme.textSecondary)
                    TextField("Search history", text: Bindable(browser).historyQuery)
                        .textFieldStyle(.plain)
                        .font(Theme.Fonts.body)
                }
                .padding(.horizontal, Theme.Spacing.m + Theme.Spacing.xxs)
                .frame(height: 28)
                .wellSurface()
                Spacer(minLength: Theme.Spacing.m)
                Text(profile.name).font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                Button("Clear History…") { confirmClear(profile) }
                    .buttonStyle(.key)
            }
            .padding(Theme.Spacing.l)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            if entries.isEmpty {
                Text(browser.historyQuery.isEmpty ? "No history yet" : "No matches")
                    .font(Theme.Fonts.heading)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(groups(entries), id: \.title) { group in
                        Section {
                            ForEach(group.entries, id: \.url) { entry in
                                HStack(spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
                                    Favicon(url: entry.url, isLoading: false)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(entry.title.isEmpty ? entry.url.absoluteString : entry.title)
                                            .font(Theme.Fonts.row).foregroundStyle(Theme.text).lineLimit(1)
                                        Text(entry.url.host() ?? "").font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary).lineLimit(1)
                                    }
                                    Spacer()
                                    Text(entry.lastVisit, style: .time).font(Theme.Fonts.caption).monospacedDigit().foregroundStyle(Theme.textSecondary)
                                }
                                .padding(.vertical, Theme.Spacing.xxs)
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
                                .listRowBackground(HoverBackground(cornerRadius: Theme.Radius.key).padding(.horizontal, Theme.Spacing.s))
                                .listRowSeparatorTint(Theme.hairline)
                            }
                        } header: {
                            Text(group.title).sectionLabel()
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
        .frame(minWidth: 520, minHeight: 380)
        .background(Theme.desk)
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
