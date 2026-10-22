import SwiftUI

/// The Archive window: tabs that were auto-archived or cleared, newest first, grouped by day.
/// Click one to open it again.
struct ArchiveView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        let entries = browser.filteredArchive
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search archived tabs", text: Bindable(browser).archiveQuery)
                    .textFieldStyle(.plain)
                Spacer()
                Button("Clear Archive") { browser.clearArchive() }
                    .disabled(browser.archive.isEmpty)
            }
            .padding(12)
            Divider()

            if entries.isEmpty {
                VStack(spacing: 6) {
                    Text(browser.archive.isEmpty ? "Nothing archived yet" : "No matches").font(.headline)
                    Text("Today tabs you haven't opened in a while are archived here for 30 days.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(groups(entries), id: \.title) { group in
                        Section(group.title) {
                            ForEach(group.entries) { entry in
                                row(entry)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(minWidth: 460, minHeight: 360)
    }

    private func row(_ entry: ArchiveEntry) -> some View {
        HStack(spacing: 10) {
            Favicon(url: entry.url, isLoading: false)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title).lineLimit(1)
                Text(entry.url?.host() ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let space = browser.spaces.first(where: { $0.id == entry.spaceID }) {
                Label(space.name, systemImage: space.icon).font(.caption).foregroundStyle(.secondary)
            }
            Text(entry.archivedAt, style: .time).font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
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
