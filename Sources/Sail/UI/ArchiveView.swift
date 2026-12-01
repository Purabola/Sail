import SwiftUI

/// The Archive window: tabs that were auto-archived or cleared, newest first, grouped by day.
/// Click one to open it again.
struct ArchiveView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let entries = browser.filteredArchive
        VStack(spacing: 0) {
            HStack(spacing: Theme.Spacing.m) {
                HStack(spacing: Theme.Spacing.m) {
                    Image(systemName: "magnifyingglass").font(Theme.Icons.font).foregroundStyle(Theme.textSecondary)
                    TextField("Search archived tabs", text: Bindable(browser).archiveQuery)
                        .textFieldStyle(.plain)
                        .font(Theme.Fonts.body)
                }
                .padding(.horizontal, Theme.Spacing.m + Theme.Spacing.xxs)
                .frame(height: 28)
                .wellSurface()
                Spacer(minLength: Theme.Spacing.m)
                Button("Clear Archive") { browser.clearArchive() }
                    .buttonStyle(.key)
                    .disabled(browser.archive.isEmpty)
            }
            .padding(Theme.Spacing.l)
            Rectangle().fill(Theme.hairline).frame(height: 1)

            if entries.isEmpty {
                VStack(spacing: Theme.Spacing.s) {
                    Text(browser.archive.isEmpty ? "Nothing archived yet" : "No matches")
                        .font(Theme.Fonts.heading)
                        .foregroundStyle(Theme.text)
                    Text("Today tabs you haven't opened in a while are archived here for 30 days.")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(groups(entries), id: \.title) { group in
                        Section {
                            ForEach(group.entries) { entry in
                                row(entry)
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
        .frame(minWidth: 460, minHeight: 360)
        .background(Theme.desk)
    }

    private func row(_ entry: ArchiveEntry) -> some View {
        HStack(spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
            Favicon(url: entry.url, isLoading: false)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title).font(Theme.Fonts.row).foregroundStyle(Theme.text).lineLimit(1)
                Text(entry.url?.host() ?? "").font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer()
            if let space = browser.spaces.first(where: { $0.id == entry.spaceID }) {
                Label {
                    Text(space.name).foregroundStyle(Theme.textSecondary)
                } icon: {
                    Image(systemName: space.icon).foregroundStyle(Theme.mark(space.color, scheme))
                }
                .font(Theme.Fonts.caption)
            }
            Text(entry.archivedAt, style: .time).font(Theme.Fonts.caption).monospacedDigit().foregroundStyle(Theme.textSecondary)
        }
        .padding(.vertical, Theme.Spacing.xxs)
        .contentShape(Rectangle())
        .onTapGesture {
            browser.restore(entry)
            dismissWindow(id: "archive")
        }
        .contextMenu {
            Button("Open") { browser.restore(entry) }
            Button("Remove from Archive") { browser.deleteFromArchive(entry) }
        }
    }

    private struct DayGroup {
        let title: String
        let entries: [ArchiveEntry]
    }

    /// "Today", "Yesterday", then dates. `entries` are already newest first.
    private func groups(_ entries: [ArchiveEntry]) -> [DayGroup] {
        let calendar = Calendar.current
        var result: [DayGroup] = []
        for entry in entries {
            let title: String
            if calendar.isDateInToday(entry.archivedAt) {
                title = "Today"
            } else if calendar.isDateInYesterday(entry.archivedAt) {
                title = "Yesterday"
            } else {
                title = entry.archivedAt.formatted(.dateTime.weekday(.wide).month().day())
            }
            if let last = result.last, last.title == title {
                result[result.count - 1] = DayGroup(title: title, entries: last.entries + [entry])
            } else {
                result.append(DayGroup(title: title, entries: [entry]))
            }
        }
        return result
    }
}
