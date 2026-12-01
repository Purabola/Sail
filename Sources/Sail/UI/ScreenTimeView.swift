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
            .background(Theme.desk)
        }
    }

    private func content(_ model: ScreenTimeModel) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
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
        .padding(Theme.Spacing.xl + Theme.Spacing.xs)
        .foregroundStyle(Theme.text)
        .background(Theme.desk)
    }

    private func header(_ model: ScreenTimeModel) -> some View {
        let noEarlier = model.earliestKey.map { model.selectedKey <= $0 } ?? true
        return HStack(spacing: Theme.Spacing.m) {
            Button { browser.screenTimeDay = model.key(offset: -1) } label: { dayArrow("chevron.left", disabled: noEarlier) }
                .buttonStyle(.hover)
                .disabled(noEarlier)
                .help("Previous day")
                .accessibilityLabel("Previous day")
            Text(model.title)
                .font(Theme.Fonts.heading)
                .foregroundStyle(Theme.text)
                .frame(minWidth: 150)
            Button { browser.screenTimeDay = model.key(offset: 1) } label: { dayArrow("chevron.right", disabled: model.isToday) }
                .buttonStyle(.hover)
                .disabled(model.isToday)
                .help("Next day")
                .accessibilityLabel("Next day")
            Spacer()
            if !model.isToday {
                Button("Today") { browser.screenTimeDay = nil }
                    .buttonStyle(.key)
            }
        }
    }

    private func dayArrow(_ symbol: String, disabled: Bool) -> some View {
        Image(systemName: symbol)
            .font(Theme.Icons.font)
            .foregroundStyle(disabled ? Theme.textTertiary : Theme.textSecondary)
            .frame(width: Theme.Icons.button, height: Theme.Icons.button)
            .contentShape(Rectangle())
    }

    private func hero(_ model: ScreenTimeModel) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(ScreenTimeModel.duration(model.selected.total))
                    .font(Theme.Fonts.display(48))
                    .foregroundStyle(Theme.text)
                Text(model.comparison)
                    .font(Theme.Fonts.detail.weight(.medium))
                    .foregroundStyle(Theme.textSecondary)
            }
            HStack(spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
                tile("Sail", model.selected.sail, color: ScreenTimeModel.sailColor(scheme))
                tile("Other apps", model.selected.otherApps, color: ScreenTimeModel.otherColor(scheme))
                tile("Focused", model.focused, color: nil)
            }
        }
    }

    private func tile(_ title: String, _ seconds: TimeInterval, color: Color?) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.s) {
                if let color { Circle().fill(color).frame(width: 8, height: 8) }
                Text(title).sectionLabel()
            }
            Text(ScreenTimeModel.duration(seconds))
                .font(Theme.Fonts.display(17))
                .foregroundStyle(Theme.text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Spacing.l)
        .traySurface()
    }

    private var footer: some View {
        Text("Counts the time you're using your Mac. After \(browser.settings.screenTimeIdleMinutes) minutes with no input (and no sound playing in Sail), the time since your last input is left out. Locking or sleeping stops it at once. Sites are kept for \(ScreenTimeLog.siteDays) days, totals for good. Settings › Privacy.")
            .font(Theme.Fonts.caption)
            .foregroundStyle(Theme.textSecondary)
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

    /// The two data series (blue, orange), stepped per mode so each holds ≥3:1 on the neutral tray.
    static func sailColor(_ scheme: ColorScheme) -> Color { Color(nsColor: NSColor(hex: scheme == .dark ? "#4A90E8" : "#2A6FC9")) }
    static func otherColor(_ scheme: ColorScheme) -> Color { Color(nsColor: NSColor(hex: scheme == .dark ? "#E0683A" : "#C9561F")) }
    /// Cards sit in trays on the desk.
    static func cardFill(_ scheme: ColorScheme) -> Color { Theme.tray }
}

/// A rounded section with a title.
struct ScreenTimeCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    var trailing: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            HStack {
                Text(title).sectionLabel()
                Spacer()
                if let trailing { Text(trailing).font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary) }
            }
            content
        }
        .padding(Theme.Spacing.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .traySurface()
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
            HStack(alignment: .bottom, spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
                ForEach(model.week) { day in
                    bar(day, peak: peak)
                }
            }
            .frame(height: 150)
            HStack(spacing: Theme.Spacing.xl) {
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
            VStack(spacing: Theme.Spacing.xs) {
                Text(day.total > 0 ? Self.short(day.total) : "")
                    .font(Theme.Fonts.caption.weight(selected ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(selected ? Theme.text : Theme.textSecondary)
                    .lineLimit(1)
                VStack(spacing: Theme.Spacing.xxs) {
                    if other > 0 {
                        UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.small, topTrailingRadius: Theme.Radius.small, style: .continuous)
                            .fill(ScreenTimeModel.otherColor(scheme))
                            .frame(height: max(other, 2))
                    }
                    if sail > 0 {
                        UnevenRoundedRectangle(topLeadingRadius: other > 0 ? 0 : Theme.Radius.small,
                                               topTrailingRadius: other > 0 ? 0 : Theme.Radius.small,
                                               style: .continuous)
                            .fill(ScreenTimeModel.sailColor(scheme))
                            .frame(height: max(sail, 2))
                    }
                }
                .frame(maxWidth: 28)
                .opacity(selected ? 1 : 0.55)
                Rectangle().fill(Theme.hairline).frame(height: 1)
                // The selected day's name stands up as a key.
                Text(Self.weekday(day.day, today: model.todayKey))
                    .font(selected ? Theme.Fonts.caption.weight(.semibold) : Theme.Fonts.caption)
                    .foregroundStyle(selected ? Theme.text : Theme.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, Theme.Spacing.s)
                    .padding(.vertical, Theme.Spacing.xxs)
                    .background { KeySurface(raised: selected, radius: Theme.Radius.control) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(Self.weekday(day.day, today: model.todayKey, long: true)): Sail \(ScreenTimeModel.duration(day.sail)), other apps \(ScreenTimeModel.duration(day.otherApps))")
    }

    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            RoundedRectangle(cornerRadius: Theme.Radius.small / 2, style: .continuous).fill(color).frame(width: 10, height: 10)
            Text(title).font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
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
        HStack(spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
            icon.frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack {
                    Text(name).font(Theme.Fonts.rowEmphasis).foregroundStyle(Theme.text).lineLimit(1)
                    Spacer()
                    Text(ScreenTimeModel.duration(seconds))
                        .font(Theme.Fonts.detail)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                }
                // Its share of the largest: a fill in a well-coloured track.
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: Theme.Radius.small / 2, style: .continuous).fill(Theme.well)
                        RoundedRectangle(cornerRadius: Theme.Radius.small / 2, style: .continuous)
                            .fill(color)
                            .frame(width: max(4, geometry.size.width * seconds / max(largest, 1)))
                    }
                }
                .frame(height: 4)
            }
        }
    }
}

private struct SpacesCard: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let model: ScreenTimeModel

    var body: some View {
        let rows = model.selected.spaces.sorted { $0.value > $1.value }.filter { $0.value >= 1 }
        ScreenTimeCard(title: "Spaces") {
            ForEach(rows, id: \.key) { id, seconds in
                let space = browser.spaces.first { $0.id.uuidString == id }
                let name = space?.name ?? browser.screenTime.log.spaceNames[id] ?? "Deleted Space"
                ShareRow(name: name, seconds: seconds, largest: rows.first?.value ?? 1,
                         color: space.map { Theme.mark($0.color, scheme) } ?? Theme.textTertiary) {
                    Image(systemName: space?.icon ?? "square.dashed")
                        .font(Theme.Icons.font)
                        .foregroundStyle(space.map { Theme.mark($0.color, scheme) } ?? Theme.textSecondary)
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
                    .font(Theme.Fonts.body).foregroundStyle(Theme.textSecondary)
            }
            ForEach(shown, id: \.key) { site, seconds in
                ShareRow(name: site, seconds: seconds, largest: all.first?.value ?? 1,
                         color: ScreenTimeModel.sailColor(scheme)) {
                    Favicon(url: URL(string: "https://\(site)"), isLoading: false)
                }
            }
            if sailOnly >= 60 {
                Text("Sail's own pages and windows: \(ScreenTimeModel.duration(sailOnly))")
                    .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
            }
            if all.count > 8 {
                Button(browser.screenTimeAllSites ? "Show fewer" : "Show all \(all.count)") {
                    browser.screenTimeAllSites.toggle()
                }
                .buttonStyle(.key)
            }
        }
    }
}

private struct FocusesCard: View {
    @Environment(\.colorScheme) private var scheme
    let model: ScreenTimeModel

    var body: some View {
        ScreenTimeCard(title: "Focus") {
            ForEach(model.focuses) { entry in
                HStack(alignment: .top, spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
                    Image(systemName: entry.icon)
                        .font(Theme.Icons.font)
                        .foregroundStyle(Theme.mark(FocusStyle.hue(for: entry.icon).deep, scheme))
                        .frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        HStack {
                            Text(entry.task.isEmpty ? "Focus" : entry.task).font(Theme.Fonts.rowEmphasis).foregroundStyle(Theme.text).lineLimit(1)
                            Spacer()
                            Text("\(FocusLog.duration(entry.focusedSeconds)) focused")
                                .font(Theme.Fonts.detail).monospacedDigit().foregroundStyle(Theme.textSecondary)
                        }
                        Text(Self.detail(entry))
                            .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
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
