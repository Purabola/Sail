import SwiftUI

/// Window › Screen Time: a day's active time (Sail and other apps), the last 7 days, and where the
/// Sail time went (Spaces, sites, focuses). Days run 4 a.m. to 4 a.m.
struct ScreenTimeView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @Environment(\.focusSnapshot) private var snapshot

    var body: some View {
        let _ = browser.screenTimeRevision  // redraw at once when cleared
        if snapshot {
            content(ScreenTimeModel(browser: browser, now: .now))  // design renders can't draw a scroll view
        } else {
            // Today's numbers move while you use Sail; a half-minute refresh is plenty.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                ScrollView { content(ScreenTimeModel(browser: browser, now: context.date)) }
            }
            .frame(minWidth: 460, minHeight: 420)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    private func content(_ model: ScreenTimeModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            header(model)
            hero(model)
            WeekChart(model: model)
            if model.selected.sail > 0 {
                SpacesCard(model: model)
                SitesCard(model: model)
            }
            if !model.focuses.isEmpty { FocusesCard(model: model) }
            footer
        }
        .padding(20)
    }

    private func header(_ model: ScreenTimeModel) -> some View {
        HStack(spacing: 8) {
            Button { browser.screenTimeDay = model.key(offset: -1) } label: { Image(systemName: "chevron.left") }
                .disabled(model.earliestKey.map { model.selectedKey <= $0 } ?? true)
                .help("Previous day")
            Text(model.title)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .frame(minWidth: 150)
            Button { browser.screenTimeDay = model.key(offset: 1) } label: { Image(systemName: "chevron.right") }
                .disabled(model.isToday)
                .help("Next day")
            Spacer()
            if !model.isToday {
                Button("Today") { browser.screenTimeDay = nil }
            }
        }
        .buttonStyle(.borderless)
    }

    private func hero(_ model: ScreenTimeModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ScreenTimeModel.duration(model.selected.total))
                    .font(.system(size: 48, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(model.comparison)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                tile("Sail", model.selected.sail, color: ScreenTimeModel.sailColor(scheme))
                tile("Other apps", model.selected.otherApps, color: ScreenTimeModel.otherColor(scheme))
                tile("Focused", model.focused, color: nil)
            }
        }
    }

    private func tile(_ title: String, _ seconds: TimeInterval, color: Color?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                if let color { Circle().fill(color).frame(width: 8, height: 8) }
                Text(title).font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
            }
            Text(ScreenTimeModel.duration(seconds))
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(ScreenTimeModel.cardFill(scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var footer: some View {
        Text("Counts the time you're using your Mac. After \(browser.settings.screenTimeIdleMinutes) minutes with no input (and no sound playing in Sail), the time since your last input is left out. Locking or sleeping stops it at once. Sites are kept for \(ScreenTimeLog.siteDays) days, totals for good. Settings › Privacy.")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Everything the window shows, worked out once per refresh.
@MainActor
struct ScreenTimeModel {
    let browser: Browser
    let now: Date
    let todayKey: String
    let selectedKey: String
    let selected: ScreenTimeDay
    let week: [ScreenTimeDay]
    let earliestKey: String?

    init(browser: Browser, now: Date) {
        self.browser = browser
        self.now = now
        todayKey = ScreenTimeLog.dayKey(now)
        let key = min(browser.screenTimeDay ?? todayKey, todayKey)
        selectedKey = key
        let tracker = browser.screenTime
        selected = tracker?.day(key) ?? ScreenTimeDay(day: key)
        // The 7 days ending on the selected one.
        week = (0..<7).reversed().map { back in
            let dayKey = ScreenTimeModel.key(key, offset: -back)
            return tracker?.day(dayKey) ?? ScreenTimeDay(day: dayKey)
        }
        earliestKey = tracker?.log.days.first?.day
    }

    var isToday: Bool { selectedKey == todayKey }

    var title: String {
        if isToday { return "Today" }
        if selectedKey == Self.key(todayKey, offset: -1) { return "Yesterday" }
        guard let date = ScreenTimeLog.date(forKey: selectedKey) else { return selectedKey }
        return date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    func key(offset: Int) -> String? {
        let key = Self.key(selectedKey, offset: offset)
        return key >= todayKey ? nil : key
    }

    static func key(_ key: String, offset: Int) -> String {
        guard let date = ScreenTimeLog.date(forKey: key),
              let moved = Calendar.current.date(byAdding: .day, value: offset, to: date) else { return key }
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: moved)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// "18 m more than your 7-day average" (the 7 days before the selected one that have any time).
    var comparison: String {
        // A day still going can't be held against whole days.
        if isToday { return "So far today" }
        let before = (1...7).compactMap { browser.screenTime?.log.day(Self.key(selectedKey, offset: -$0)) }.filter { $0.total > 0 }
        guard !before.isEmpty else { return "Screen time" }
        let average = before.map(\.total).reduce(0, +) / Double(before.count)
        let difference = selected.total - average
        if abs(difference) < 60 { return "About your 7-day average" }
        return "\(Self.duration(abs(difference))) \(difference > 0 ? "more" : "less") than your 7-day average"
    }

    /// Focuses that started on the selected day.
    var focuses: [FocusLog.Entry] {
        browser.focusLog.filter { ScreenTimeLog.dayKey($0.start) == selectedKey }.reversed()
    }

    var focused: TimeInterval {
        var total = focuses.map(\.focusedSeconds).reduce(0, +)
        if isToday, let running = browser.focus, ScreenTimeLog.dayKey(running.start) == selectedKey {
            total += running.focusDone(at: browser.focusClock())
        }
        return total
    }

    /// "4 h 12 m", "25 m", "< 1 m", "0 m".
    static func duration(_ seconds: TimeInterval) -> String {
        if seconds > 0 && seconds < 60 { return "< 1 m" }
        return FocusLog.duration(seconds)
    }

    /// The two series, from the validated categorical palette (blue, orange), stepped per mode.
    static func sailColor(_ scheme: ColorScheme) -> Color { Color(hex: scheme == .dark ? "#3987E5" : "#2A78D6") }
    static func otherColor(_ scheme: ColorScheme) -> Color { Color(hex: scheme == .dark ? "#D95926" : "#EB6834") }
    static func cardFill(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.04) }
}

/// A rounded section with a title.
struct ScreenTimeCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    var trailing: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.system(size: 13, weight: .semibold, design: .rounded))
                Spacer()
                if let trailing { Text(trailing).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            content
        }
        .padding(14)
        .background(ScreenTimeModel.cardFill(scheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Seven stacked bars: Sail (bottom) and other apps, with each day's total above it. Hover for
/// the split; click a day to see it.
private struct WeekChart: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let model: ScreenTimeModel

    var body: some View {
        let peak = max(model.week.map(\.total).max() ?? 0, 3600)
        ScreenTimeCard(title: model.isToday ? "Last 7 days" : "7 days to \(model.title)") {
            HStack(alignment: .bottom, spacing: 10) {
                ForEach(model.week) { day in
                    bar(day, peak: peak)
                }
            }
            .frame(height: 150)
            HStack(spacing: 14) {
                legend("Sail", ScreenTimeModel.sailColor(scheme))
                legend("Other apps", ScreenTimeModel.otherColor(scheme))
            }
        }
    }

    private func bar(_ day: ScreenTimeDay, peak: TimeInterval) -> some View {
        let selected = day.day == model.selectedKey
        let plot: CGFloat = 108
        let sail = plot * day.sail / peak
        let other = plot * day.otherApps / peak
        return Button {
            browser.screenTimeDay = day.day == model.todayKey ? nil : day.day
        } label: {
            VStack(spacing: 4) {
                Text(day.total > 0 ? Self.short(day.total) : "")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                VStack(spacing: 2) {
                    if other > 0 {
                        UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4, style: .continuous)
                            .fill(ScreenTimeModel.otherColor(scheme))
                            .frame(height: max(other, 2))
                    }
                    if sail > 0 {
                        UnevenRoundedRectangle(topLeadingRadius: other > 0 ? 0 : 4, topTrailingRadius: other > 0 ? 0 : 4,
                                               style: .continuous)
                            .fill(ScreenTimeModel.sailColor(scheme))
                            .frame(height: max(sail, 2))
                    }
                }
                .frame(maxWidth: 28)
                .opacity(selected ? 1 : 0.55)
                Rectangle().fill(.secondary.opacity(0.3)).frame(height: 1)
                Text(Self.weekday(day.day, today: model.todayKey))
                    .font(.system(size: 11, weight: selected ? .semibold : .regular, design: .rounded))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(Self.weekday(day.day, today: model.todayKey, long: true)): Sail \(ScreenTimeModel.duration(day.sail)), other apps \(ScreenTimeModel.duration(day.otherApps))")
    }

    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    /// "3h", "3.5h", "45m": short enough to sit above a bar.
    static func short(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(max(minutes, seconds > 0 ? 1 : 0))m" }
        let hours = Double(minutes) / 60
        return hours >= 10 || minutes % 60 < 6 ? "\(Int(hours.rounded()))h" : String(format: "%.1fh", hours)
    }

    static func weekday(_ key: String, today: String, long: Bool = false) -> String {
        if key == today { return "Today" }
        guard let date = ScreenTimeLog.date(forKey: key) else { return key }
        return long ? date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
                    : date.formatted(.dateTime.weekday(.abbreviated))
    }
}

/// A row: icon, name, a bar for its share of the largest, and the time.
private struct ShareRow<Icon: View>: View {
    let name: String
    let seconds: TimeInterval
    let largest: TimeInterval
    let color: Color
    @ViewBuilder let icon: Icon

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer()
                    Text(ScreenTimeModel.duration(seconds))
                        .font(.system(size: 12, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                GeometryReader { geometry in
                    Capsule()
                        .fill(color)
                        .frame(width: max(4, geometry.size.width * seconds / max(largest, 1)), height: 4)
                }
                .frame(height: 4)
            }
        }
    }
}

private struct SpacesCard: View {
    @Environment(Browser.self) private var browser
    let model: ScreenTimeModel

    var body: some View {
        let rows = model.selected.spaces.sorted { $0.value > $1.value }.filter { $0.value >= 1 }
        ScreenTimeCard(title: "Spaces") {
            ForEach(rows, id: \.key) { id, seconds in
                let space = browser.spaces.first { $0.id.uuidString == id }
                let name = space?.name ?? browser.screenTime.log.spaceNames[id] ?? "Deleted Space"
                ShareRow(name: name, seconds: seconds, largest: rows.first?.value ?? 1,
                         color: space?.color ?? .gray) {
                    Image(systemName: space?.icon ?? "square.dashed")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(space?.color ?? .secondary)
                }
            }
        }
    }
}

private struct SitesCard: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let model: ScreenTimeModel

    var body: some View {
        let all = (model.selected.sites ?? [:]).sorted { $0.value > $1.value }.filter { $0.value >= 1 }
        let shown = browser.screenTimeAllSites ? all : Array(all.prefix(8))
        // Days past 90 have no site detail, so there's nothing to take away from.
        let sailOnly = model.selected.sites == nil ? 0 : model.selected.sail - all.map(\.value).reduce(0, +)
        ScreenTimeCard(title: "Websites", trailing: model.selected.sites == nil ? "Kept for \(ScreenTimeLog.siteDays) days" : nil) {
            if all.isEmpty {
                Text(model.selected.sites == nil ? "Sites from this day are no longer kept." : "No websites yet.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(shown, id: \.key) { site, seconds in
                ShareRow(name: site, seconds: seconds, largest: all.first?.value ?? 1,
                         color: ScreenTimeModel.sailColor(scheme)) {
                    Favicon(url: URL(string: "https://\(site)"), isLoading: false)
                }
            }
            if sailOnly >= 60 {
                Text("Sail's own pages and windows: \(ScreenTimeModel.duration(sailOnly))")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if all.count > 8 {
                Button(browser.screenTimeAllSites ? "Show fewer" : "Show all \(all.count)") {
                    browser.screenTimeAllSites.toggle()
                }
                .buttonStyle(.link)
                .font(.system(size: 12))
            }
        }
    }
}

private struct FocusesCard: View {
    let model: ScreenTimeModel

    var body: some View {
        ScreenTimeCard(title: "Focus") {
            ForEach(model.focuses) { entry in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: entry.icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FocusStyle.hue(for: entry.icon).deep)
                        .frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(entry.task.isEmpty ? "Focus" : entry.task).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Spacer()
                            Text("\(FocusLog.duration(entry.focusedSeconds)) focused")
                                .font(.system(size: 12, design: .rounded)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Text(Self.detail(entry))
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
    }

    static func detail(_ entry: FocusLog.Entry) -> String {
        var parts = [entry.start.formatted(date: .omitted, time: .shortened)]
        if let time = entry.screenTime {
            if let top = time.topSites.first { parts.append("mostly \(top.site)") }
            if time.otherApps >= 60 { parts.append("other apps \(ScreenTimeModel.duration(time.otherApps))") }
            if time.away >= 60 { parts.append("away \(ScreenTimeModel.duration(time.away))") }
        }
        if entry.unplannedBreaks > 0 { parts.append("\(entry.unplannedBreaks) unplanned break\(entry.unplannedBreaks == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }
}
