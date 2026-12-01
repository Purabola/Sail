import SwiftUI

/// Classes (⌘T "classes", the class menu in the sidebar, or Edit Space): a sheet with the week on
/// one page and each class on its own. Changes apply as you make them, like Edit Space.
struct ClassesEditor: View {
    @Environment(Browser.self) private var browser
    @Environment(\.focusSnapshot) private var snapshot
    @Environment(\.colorScheme) private var scheme
    let editing: ClassEditing
    let space: Space

    static let width: CGFloat = 720
    static let height: CGFloat = 580

    var body: some View {
        VStack(spacing: 0) {
            header
            ClassHairline()
            HStack(spacing: 0) {
                ClassList(editing: editing, space: space)
                    .frame(width: 196)
                ClassHairline(vertical: true)
                Group {
                    if snapshot {
                        detail.padding(20).frame(minHeight: Self.height - 47, alignment: .top)
                    } else {
                        ScrollView { detail.padding(20) }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        // Design renders show the whole page (there's no scrolling in a picture).
        .frame(width: Self.width, height: snapshot ? nil : Self.height)
        .font(Theme.Fonts.body)
        .foregroundStyle(Theme.text)
        .background(Theme.desk)
        .tint(Theme.mark(space.color, scheme))
        .onExitCommand { browser.closeClassEditor() }
    }

    private var header: some View {
        HStack(spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
            Text("Classes").font(Theme.Fonts.display(ClassLayout.titleSize))
            // A pill-shaped tag: the Space the classes belong to, in its mark colour.
            Label(space.name, systemImage: space.icon)
                .font(Theme.Fonts.caption.weight(.medium))
                .foregroundStyle(Theme.mark(space.color, scheme))
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, 3)
                .background(Theme.mark(space.color, scheme).opacity(0.14), in: Capsule())
                .help("Classes belong to a Space: their sites open with \(space.name)'s profile (\(space.profile.name)).")
            Spacer()
            // Not the default button: Return belongs to the text fields.
            EditorButton("Done") { browser.closeClassEditor() }
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .frame(height: 46)
    }

    @ViewBuilder private var detail: some View {
        if let id = editing.selection, let item = space.classes.first(where: { $0.id == id }) {
            ClassPage(editing: editing, space: space, item: item)
                .id(item.id)
        } else if editing.selection == ClassEditing.bellPage {
            BellPage(editing: editing, space: space)
        } else {
            WeekPage(editing: editing, space: space)
        }
    }
}

// MARK: - The list on the left

private struct ClassList: View {
    @Environment(Browser.self) private var browser
    @Environment(\.focusSnapshot) private var snapshot
    @Environment(\.colorScheme) private var scheme
    let editing: ClassEditing
    let space: Space

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            row(icon: "calendar", name: "Week", detail: weekDetail, color: space.color, selected: editing.selection == nil) {
                editing.selection = nil
            }
            row(icon: "bell", name: "Bell Schedule", detail: bellDetail, color: space.color,
                selected: editing.selection == ClassEditing.bellPage) {
                editing.selection = ClassEditing.bellPage
            }
            Text("CLASSES")
                .sectionLabel()
                .padding(.horizontal, 10)
                .padding(.top, 12)
                .padding(.bottom, 2)
            ForEach(space.classes) { item in
                row(icon: item.icon, name: item.name, detail: summary(item), color: item.color, selected: editing.selection == item.id) {
                    editing.selection = item.id
                    editing.siteProblem = nil
                }
            }
            if space.classes.isEmpty {
                Text("Add one for each class you take.")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 10)
                let periods = space.classSchedule.periods.filter { !$0.isBreak && !$0.meetings.isEmpty }
                if space.classSchedule.kind == .weekly, periods.count > 1 {
                    EditorButton("Add \(periods.first!.title)–\(periods.last!.name)", symbol: "plus") {
                        for _ in periods { browser.addClass(in: space, nextPeriod: true) }
                        editing.selection = space.classes.first?.id
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 4)
                    .help("A class for each period of the bell schedule; then name each one")
                }
            }
            Spacer(minLength: 8)
            // A key standing on the desk; the plus carries the Space's mark.
            Label {
                Text("Add Class").foregroundStyle(Theme.text)
            } icon: {
                Image(systemName: "plus").foregroundStyle(Theme.mark(space.color, scheme))
            }
                .font(Theme.Fonts.rowEmphasis)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: Theme.Spacing.rowHeight, alignment: .leading)
                .keySurface()
                .contentShape(Rectangle())
                .accessibilityAddTraits(.isButton)
                .onTapGesture {
                    // Same every week: the next free period, so it has times already.
                    let item = browser.addClass(in: space, nextPeriod: space.classSchedule.kind == .weekly)
                    editing.selection = item.id
                }
        }
        .padding(Theme.Spacing.m)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var weekDetail: String {
        let schedule = space.classSchedule
        if schedule.kind == .rotating { return "\(ClassSchedule.rotationName(0))–\(ClassSchedule.rotationName(schedule.rotationLength - 1)) days" }
        return "Same every week"
    }

    private var bellDetail: String {
        let count = space.classSchedule.periods.filter { !$0.isBreak }.count
        return count == 0 ? "No periods" : count == 1 ? "1 period" : "\(count) periods"
    }

    private func summary(_ item: SchoolClass) -> String {
        let kind = space.classSchedule.kind
        if let period = space.classSchedule.period(item.periodID) {
            let sites = item.tabs.count == 1 ? "1 site" : "\(item.tabs.count) sites"
            return "\(period.title) · \(sites)"
        }
        let days = item.meetings.flatMap { $0.days(for: kind) }.filter { kind == .weekly || $0 < space.classSchedule.rotationLength }
        let dayText = ClassDays.short(Set(days), kind: kind)
        let sites = item.tabs.count == 1 ? "1 site" : "\(item.tabs.count) sites"
        return dayText.isEmpty ? sites : "\(dayText) · \(sites)"
    }

    private func row(icon: String, name: String, detail: String, color: Color, selected: Bool,
                     action: @escaping () -> Void) -> some View {
        let mark = Theme.mark(color, scheme)
        return HStack(spacing: Theme.Spacing.m) {
            Image(systemName: icon)
                .font(Theme.Icons.small)
                .foregroundStyle(mark)
                .frame(width: 24, height: 24)
                .background(mark.opacity(0.16), in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(Theme.Fonts.rowEmphasis).foregroundStyle(Theme.text).lineLimit(1)
                Text(detail).font(Theme.Fonts.caption).monospacedDigit().foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Spacing.m)
        .frame(height: 40)
        // The selected row stands up as a key; the others show a faint key under the mouse.
        .background {
            if selected {
                KeySurface()
            } else if !snapshot {
                HoverBackground(cornerRadius: Theme.Radius.key)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Day names for chips and summaries.
enum ClassDays {
    /// Monday first.
    static let weekOrder = [2, 3, 4, 5, 6, 7, 1]

    static func letter(_ weekday: Int) -> String {
        ["S", "M", "T", "W", "T", "F", "S"][(weekday - 1) % 7]
    }

    static func name(_ weekday: Int, short: Bool = true) -> String {
        let symbols = short ? Calendar.current.shortWeekdaySymbols : Calendar.current.weekdaySymbols
        return symbols[(weekday - 1) % 7]
    }

    /// "Mon, Wed, Fri", "Mon–Fri", "A, B".
    static func short(_ days: Set<Int>, kind: ClassSchedule.Kind) -> String {
        if kind == .rotating { return days.sorted().map(ClassSchedule.rotationName).joined(separator: ", ") }
        if days == [2, 3, 4, 5, 6] { return "Mon–Fri" }
        let ordered = weekOrder.filter(days.contains)
        if ordered.count >= 4 { return ordered.map(letter).joined() }
        return ordered.map { name($0) }.joined(separator: ", ")
    }
}

// MARK: - Week page

private struct WeekPage: View {
    @Environment(Browser.self) private var browser
    @Environment(\.focusSnapshot) private var snapshot
    let editing: ClassEditing
    let space: Space

    var body: some View {
        let schedule = space.classSchedule
        VStack(alignment: .leading, spacing: 20) {
            EditorSection("Your days") {
                ChoiceChips(options: [(ClassSchedule.Kind.weekly, "Same every week"), (.rotating, "Rotating days (A/B…)")],
                            selection: schedule.kind, color: space.color) { kind in
                    space.classSchedule.kind = kind
                    browser.anchorRotationIfNeeded(in: space)
                    browser.classesChanged()
                }
                if schedule.kind == .rotating {
                    HStack(spacing: 8) {
                        Text("Days in the rotation").foregroundStyle(Theme.textSecondary)
                        ChoiceChips(options: (2...ClassSchedule.maxRotation).map { ($0, "A–\(ClassSchedule.rotationName($0 - 1))") },
                                    selection: schedule.rotationLength, color: space.color) { length in
                            space.classSchedule.rotationLength = length
                            space.classSchedule.anchorIndex = min(space.classSchedule.anchorIndex, length - 1)
                            browser.classesChanged()
                        }
                    }
                    let day = browser.classTargetDay(in: space)
                    if browser.isDayOff(day, in: space) {
                        Text("\(browser.classDayName(day)) is a day off; set the letter on the next school day.")
                            .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                    } else {
                    HStack(spacing: 8) {
                        Text("\(browser.classDayName(day)) is").foregroundStyle(Theme.textSecondary)
                        ChoiceChips(options: (0..<schedule.rotationLength).map { ($0, "\(ClassSchedule.rotationName($0)) day") },
                                    selection: browser.rotationIndex(on: day, in: space) ?? -1, color: space.color) { index in
                            browser.setRotation(index, on: day, in: space)
                        }
                    }
                    }
                    Text("Counted by school days, Monday to Friday. Days off (below) don't count, so the letters stay right after a holiday.")
                        .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                }
            }

            EditorSection("Sites show up") {
                ChoiceChips(options: ClassSchedule.leadChoices.map { ($0, $0 == 0 ? "When class starts" : "\($0) min before") },
                            selection: schedule.leadMinutes, color: space.color) { minutes in
                    space.classSchedule.leadMinutes = minutes
                    browser.classesChanged()
                }
                Text("A class you're in keeps its sites until it ends, and through a short passing period until the next class shows.")
                    .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
            }

            EditorSection("Week") {
                Timetable(editing: editing, space: space)
                ForEach(overlaps, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.warning)
                }
            }

            EditorSection("Days off") {
                let ranges = upcomingDaysOff
                if ranges.isEmpty {
                    Text("None coming up. Add breaks and holidays so classes don't show those days.")
                        .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                }
                if !ranges.isEmpty {
                    ClassTray {
                        ForEach(Array(ranges.enumerated()), id: \.offset) { index, range in
                            if index > 0 { ClassHairline().padding(.leading, ClassLayout.trayInset) }
                            HStack {
                                Image(systemName: "sun.max").font(Theme.Icons.font).foregroundStyle(Theme.warning).frame(width: 18)
                                Text(rangeText(range))
                                Spacer()
                                ClassIconAction(symbol: "minus.circle.fill", help: "School on these days after all") {
                                    space.classSchedule.daysOff.subtract(range)
                                    browser.classesChanged()
                                }
                            }
                            .padding(.horizontal, Theme.Spacing.m)
                            .padding(.vertical, Theme.Spacing.xs)
                        }
                    }
                }
                if editing.addingDaysOff && !snapshot {
                    HStack(spacing: 8) {
                        DatePicker("From", selection: Bindable(editing).offFrom, displayedComponents: .date)
                            .labelsHidden()
                        Text("to").foregroundStyle(Theme.textSecondary)
                        DatePicker("To", selection: Bindable(editing).offTo, in: editing.offFrom..., displayedComponents: .date)
                            .labelsHidden()
                        Button("Add") {
                            browser.addDaysOff(from: editing.offFrom, to: max(editing.offTo, editing.offFrom), in: space)
                            editing.addingDaysOff = false
                        }
                        Button("Cancel") { editing.addingDaysOff = false }
                    }
                    .buttonStyle(.key)
                } else {
                    EditorButton("Add Days Off…") {
                        editing.offFrom = browser.classToday
                        editing.offTo = browser.classToday
                        editing.addingDaysOff = true
                    }
                }
            }

            EditorSection("Sidebar") {
                ChoiceChips(options: [(false, "Show classes"), (true, "Pause (summer)")],
                            selection: schedule.paused, color: space.color) { paused in
                    space.classSchedule.paused = paused
                    browser.classesChanged()
                }
                Text("Your class's sites show below Pinned. Between classes, one line says what's next; click it to open that class early. Right-click it for No School, Off Schedule (a minimum day or finals) and Show Class.")
                    .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Chemistry and Biology overlap on Tuesday."
    private var overlaps: [String] {
        let kind = space.classSchedule.kind
        var warnings: [String] = []
        let columns = kind == .weekly ? ClassDays.weekOrder : Array(0..<space.classSchedule.rotationLength)
        for day in columns {
            let slots = space.classes.flatMap { item in
                space.meetings(of: item).filter { $0.days(for: kind).contains(day) && $0.end > $0.start }.map { (item, $0) }
            }
            for (i, a) in slots.enumerated() {
                for b in slots.dropFirst(i + 1) where a.1.start < b.1.end && b.1.start < a.1.end && a.0 !== b.0 {
                    let dayName = kind == .weekly ? ClassDays.name(day, short: false) : "\(ClassSchedule.rotationName(day)) days"
                    let text = "\(a.0.name) and \(b.0.name) overlap on \(dayName)."
                    if !warnings.contains(text) { warnings.append(text) }
                }
            }
        }
        return warnings
    }

    /// Days off from today on, as runs of consecutive days.
    private var upcomingDaysOff: [Set<String>] {
        let calendar = browser.classCenter.calendar
        let today = ClassSchedule.dayKey(browser.classToday, calendar: calendar)
        let keys = space.classSchedule.daysOff.filter { $0 >= today }.sorted()
        var ranges: [[String]] = []
        for key in keys {
            if let last = ranges.last?.last, let lastDay = ClassSchedule.day(last, calendar: calendar),
               let next = calendar.date(byAdding: .day, value: 1, to: lastDay),
               ClassSchedule.dayKey(next, calendar: calendar) == key {
                ranges[ranges.count - 1].append(key)
            } else {
                ranges.append([key])
            }
        }
        return ranges.map(Set.init)
    }

    private func rangeText(_ range: Set<String>) -> String {
        let calendar = browser.classCenter.calendar
        let days = range.sorted().compactMap { ClassSchedule.day($0, calendar: calendar) }
        guard let first = days.first, let last = days.last else { return "" }
        let style = Date.FormatStyle().weekday(.abbreviated).month(.abbreviated).day()
        return first == last ? first.formatted(style) : "\(first.formatted(style)) – \(last.formatted(style))"
    }
}

/// One block in the timetable: a class (or a bell period) at one time.
struct TimetableBlock {
    var name: String
    var color: Color
    /// A break: drawn faint, and not clickable.
    var faint = false
    var meeting: ClassMeeting
    var open: (() -> Void)?
}

/// The week as blocks: a column per weekday (or rotation day), classes where they meet. Click a
/// block to edit that class.
private struct Timetable: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    let editing: ClassEditing
    let space: Space
    /// The bell schedule's periods instead of the classes.
    var bells = false

    /// Classes where they meet, and breaks no class takes (once classes use the bell schedule).
    /// On the bell page: every period, in the colour of a class in it.
    private var entries: [TimetableBlock] {
        if bells {
            return space.classSchedule.periods.flatMap { period in
                let item = space.classes.first { $0.periodID == period.id }
                return period.meetings.filter { $0.end > $0.start }.map { meeting in
                    TimetableBlock(name: item.map { "\(period.name) · \($0.name)" } ?? period.title,
                                   color: item?.color ?? (period.isBreak ? .gray : space.color),
                                   faint: period.isBreak && item == nil, meeting: meeting, open: nil)
                }
            }
        }
        let classes = space.classes.flatMap { item in
            space.meetings(of: item).filter { $0.end > $0.start }.map { meeting in
                TimetableBlock(name: item.name, color: item.color, meeting: meeting) { editing.selection = item.id }
            }
        }
        let breaks = space.breakTimes.flatMap { entry in
            entry.meetings.filter { $0.end > $0.start }.map { TimetableBlock(name: entry.name, color: .gray, faint: true, meeting: $0) }
        }
        return breaks + classes
    }

    var body: some View {
        let kind = space.classSchedule.kind
        let columns = columnDays
        let meetings = entries
        let first = (meetings.map(\.meeting.start).min() ?? 8 * 60) / 60 * 60
        let last = max(((meetings.map(\.meeting.end).max() ?? 15 * 60) + 59) / 60 * 60, first + 120)
        let height: CGFloat = 300
        let scale = height / CGFloat(last - first)
        HStack(alignment: .top, spacing: 4) {
            // Hours down the side.
            ZStack(alignment: .topTrailing) {
                ForEach(Array(stride(from: first, through: last, by: 60)), id: \.self) { minute in
                    Text(hourText(minute))
                        .font(ClassLayout.hourFont)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                        .offset(y: CGFloat(minute - first) * scale - 6)
                }
            }
            .frame(width: 34, height: height, alignment: .topTrailing)
            .padding(.top, 20)  // the day names above the grid
            ForEach(columns, id: \.self) { day in
                VStack(spacing: 4) {
                    Text(kind == .weekly ? ClassDays.name(day) : "\(ClassSchedule.rotationName(day)) day")
                        .sectionLabel()
                    ZStack(alignment: .top) {
                        VStack(spacing: 0) {
                            ForEach(0..<max((last - first) / 60, 1), id: \.self) { _ in
                                Rectangle().fill(Theme.hairline).frame(height: 1)
                                Spacer(minLength: 0)
                            }
                        }
                        .frame(height: height)
                        ForEach(Array(meetings.filter { $0.meeting.days(for: kind).contains(day) }.enumerated()), id: \.offset) { _, entry in
                            block(entry, top: CGFloat(entry.meeting.start - first) * scale,
                                  height: max(CGFloat(entry.meeting.end - entry.meeting.start) * scale, 12))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: height, alignment: .top)
                    // Each day is a track set into the desk; the classes lie in it.
                    .wellSurface(radius: Theme.Radius.control)
                }
            }
        }
        .padding(.top, 2)
    }

    private var columnDays: [Int] {
        let schedule = space.classSchedule
        if schedule.kind == .rotating { return Array(0..<schedule.rotationLength) }
        let weekend = entries.contains { !$0.meeting.weekdays.isDisjoint(with: [1, 7]) }
        return weekend ? ClassDays.weekOrder : [2, 3, 4, 5, 6]
    }

    private func hourText(_ minute: Int) -> String {
        let hour = minute / 60 % 24
        return hour == 12 ? "12 PM" : hour == 0 ? "12 AM" : hour > 12 ? "\(hour - 12) PM" : "\(hour) AM"
    }

    private func block(_ entry: TimetableBlock, top: CGFloat, height: CGFloat) -> some View {
        let meeting = entry.meeting
        // The class colour is data: drawn as a mark (the bar) and a light fill of it.
        let color = Theme.mark(entry.color, scheme)
        return VStack(alignment: .leading, spacing: 0) {
            Text(entry.name)
                .font(height < 16 ? ClassLayout.blockTinyFont : ClassLayout.blockFont.weight(entry.faint ? .medium : .semibold))
                .foregroundStyle(entry.faint ? Theme.textSecondary : Theme.text)
                .lineLimit(1)
            if height > 30 {
                Text(ClassTime.display(meeting.start))
                    .font(ClassLayout.blockFont)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, Theme.Spacing.xs)
        .padding(.vertical, Theme.Spacing.xxs)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: height, alignment: .topLeading)
        .background(color.opacity(entry.faint ? 0.1 : 0.22), in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
        .overlay(alignment: .leading) {
            Rectangle().fill(color.opacity(entry.faint ? 0.4 : 1)).frame(width: 2.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { entry.open?() }
        .help("\(entry.name), \(ClassTime.display(meeting.start))–\(ClassTime.display(meeting.end))")
        .padding(.horizontal, 2)
        .padding(.top, top)  // padding, not offset: the click lands where the block is drawn
    }
}

// MARK: - A class

private struct ClassPage: View {
    @Environment(Browser.self) private var browser
    @Environment(\.focusSnapshot) private var snapshot
    @Environment(\.colorScheme) private var scheme
    let editing: ClassEditing
    let space: Space
    @Bindable var item: SchoolClass

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: Theme.Spacing.l) {
                let mark = Theme.mark(item.color, scheme)
                Image(systemName: item.icon)
                    .font(Theme.Icons.font)
                    .imageScale(.large)
                    .foregroundStyle(mark)
                    .frame(width: 40, height: 40)
                    .background(mark.opacity(0.16), in: RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
                // The class's name is the page's title: display type in a well.
                if snapshot {
                    Text(item.name).font(Theme.Fonts.display(ClassLayout.nameSize)).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Theme.Spacing.m).frame(height: ClassLayout.nameHeight)
                        .wellSurface()
                } else {
                    TextField("Class name", text: $item.name)
                        .textFieldStyle(.plain)
                        .font(Theme.Fonts.display(ClassLayout.nameSize))
                        .padding(.horizontal, Theme.Spacing.m).frame(height: ClassLayout.nameHeight)
                        .wellSurface()
                        .onChange(of: item.name) { _, _ in browser.markDirty() }
                }
            }

            let periods = space.classSchedule.periods
            if !periods.isEmpty {
                EditorSection("Period") {
                    ChoiceChips(options: [(UUID?.none, "None")] + periods.filter { !$0.isBreak }.map { (Optional($0.id), $0.name) },
                                selection: item.periodID, color: item.color) { id in
                        editing.timeDrafts = [:]
                        browser.setPeriod(space.classSchedule.period(id), of: item, in: space)
                    }
                    let breaks = periods.filter(\.isBreak)
                    if !breaks.isEmpty {
                        HStack(spacing: 8) {
                            Text("or").font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                            ChoiceChips(options: breaks.map { (Optional($0.id), $0.name) }, selection: item.periodID, color: item.color) { id in
                                editing.timeDrafts = [:]
                                browser.setPeriod(space.classSchedule.period(id), of: item, in: space)
                            }
                        }
                    }
                    if let period = space.classSchedule.period(item.periodID) {
                        Text(periodTimes(period))
                            .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                        if let other = space.classes.first(where: { $0 !== item && $0.periodID == period.id }) {
                            Label("\(other.name) is also \(period.title).", systemImage: "exclamationmark.triangle.fill")
                                .font(Theme.Fonts.caption).foregroundStyle(Theme.warning)
                        }
                    } else {
                        Text("Pick its period and it meets whenever the bell schedule says, every day of the week.")
                            .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
            }

            EditorSection(item.periodID == nil ? "Meets" : "Also meets") {
                ForEach(Array(item.meetings.indices), id: \.self) { index in
                    MeetingRow(editing: editing, space: space, list: .of(item, browser: browser), index: index)
                }
                HStack(spacing: Theme.Spacing.l) {
                    EditorButton(item.periodID == nil ? "Add Time" : "Add Extra Time", symbol: "plus") { addMeeting() }
                    Text(item.periodID == nil ? "Type 8:25, 825 or 2:30p. Without am/pm, 1–6 o'clock is the afternoon."
                         : "A lab or study hall outside its period.")
                        .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                }
            }

            EditorSection("Sites") {
                if item.tabs.isEmpty {
                    Text("The pages you open in this class: the Schoology course, the textbook, a Google Doc.")
                        .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                }
                if !item.tabs.isEmpty {
                    ClassTray {
                        ForEach(item.tabs) { tab in
                            if tab.id != item.tabs.first?.id { ClassHairline().padding(.leading, ClassLayout.trayInset) }
                            HStack(spacing: Theme.Spacing.m) {
                                Favicon(url: tab.pinnedURL ?? tab.url, isLoading: false)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(tab.displayTitle).font(Theme.Fonts.row).lineLimit(1)
                                    Text(host(tab.pinnedURL ?? tab.url)).font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                                }
                                Spacer()
                                ClassIconAction(symbol: "minus.circle.fill", help: "Remove from \(item.name)") {
                                    browser.deleteClassSite(tab)
                                }
                            }
                            .padding(.horizontal, Theme.Spacing.m)
                            .padding(.vertical, Theme.Spacing.xs)
                        }
                    }
                }
                addSiteRow
                if let problem = editing.siteProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").font(Theme.Fonts.caption).foregroundStyle(Theme.warning)
                }
                Text("Or drag a tab onto the class in the sidebar, or right-click a tab › Add to Class.")
                    .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
            }

            EditorSection("Look") {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 5), count: 15), alignment: .leading, spacing: 5) {
                    ForEach(Browser.classIcons, id: \.self) { symbol in
                        let picked = item.icon == symbol
                        // The picked icon stands up as a key in the class's mark colour.
                        Image(systemName: symbol)
                            .font(Theme.Icons.font)
                            .foregroundStyle(picked ? Theme.mark(item.color, scheme) : Theme.textSecondary)
                            .frame(width: 26, height: 26)
                            .background {
                                if picked {
                                    KeySurface(radius: Theme.Radius.control)
                                } else if !snapshot {
                                    HoverBackground(cornerRadius: Theme.Radius.control)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { item.icon = symbol; browser.markDirty() }
                            .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
                    }
                }
                HStack(spacing: 10) {
                    ForEach(Browser.classColors, id: \.self) { hex in
                        // Swatches are the colours themselves (data); the picked one gets a ring.
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: 20, height: 20)
                            .overlay {
                                Circle().stroke(Theme.text, lineWidth: 2).padding(-3).opacity(item.colorHex == hex ? 1 : 0)
                            }
                            .onTapGesture { item.colorHex = hex; browser.markDirty() }
                            .accessibilityAddTraits(item.colorHex == hex ? [.isButton, .isSelected] : .isButton)
                    }
                }
            }

            HStack {
                Spacer()
                EditorButton("Delete Class…", destructive: true) { confirmDelete() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var addSiteRow: some View {
        HStack(spacing: 8) {
            if snapshot {
                Text("Add a site: district.schoology.com/course/…")
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.Spacing.m).frame(height: ClassLayout.fieldHeight)
                    .wellSurface(radius: Theme.Radius.control)
            } else {
                TextField("Add a site", text: Bindable(editing).siteText, prompt: Text("district.schoology.com/course/…"))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, Theme.Spacing.m).frame(height: ClassLayout.fieldHeight)
                    .wellSurface(radius: Theme.Radius.control)
                    .onSubmit { addTyped() }
                Button("Add") { addTyped() }
                    .buttonStyle(.key)
                    .disabled(editing.siteText.trimmingCharacters(in: .whitespaces).isEmpty)
                let open = openTabs
                Menu("Add Open Tab") {
                    ForEach(open) { tab in
                        Button(tab.displayTitle) {
                            editing.siteProblem = tab.url.flatMap { url in
                                browser.addClassSite(url.absoluteString, title: tab.displayTitle, to: item, in: space)
                            }
                        }
                    }
                }
                .fixedSize()
                .disabled(open.isEmpty)
                .help("Copy the page of one of this Space's tabs into \(item.name)")
            }
        }
    }

    /// This Space's pinned and Today tabs on web pages the class doesn't have yet.
    private var openTabs: [Tab] {
        (space.pinnedTabs + space.today).filter { tab in
            guard let url = tab.url, url.scheme == "https" || url.scheme == "http" else { return false }
            return browser.classSite(matching: url, in: item) == nil
        }
    }

    private func host(_ url: URL?) -> String {
        guard let host = url?.host() else { return url?.absoluteString ?? "" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private func addTyped() {
        editing.siteProblem = browser.addClassSite(editing.siteText, to: item, in: space)
        if editing.siteProblem == nil { editing.siteText = "" }
    }

    /// "Mon 10:40–11:25 AM · Tue, Thu 12:00–1:30 PM".
    private func periodTimes(_ period: BellPeriod) -> String {
        periodSummary(period, kind: space.classSchedule.kind)
    }

    /// A new row, on the weekdays (or rotation days) this class doesn't meet yet, at the last row's
    /// times. With a period: no days yet (an extra time is on whichever day you pick).
    private func addMeeting() {
        let kind = space.classSchedule.kind
        let covered = Set(item.meetings.flatMap { $0.days(for: kind) })
        let all: Set<Int> = kind == .weekly ? [2, 3, 4, 5, 6] : Set(0..<space.classSchedule.rotationLength)
        var meeting = ClassMeeting(start: item.meetings.last?.start ?? (item.periodID == nil ? 8 * 60 + 30 : 15 * 60 + 55),
                                   end: item.meetings.last?.end ?? (item.periodID == nil ? 9 * 60 + 20 : 16 * 60 + 45))
        meeting.setDays(item.periodID == nil ? all.subtracting(covered) : [], for: kind)
        item.meetings.append(meeting)
        browser.classesChanged()
    }

    private func confirmDelete() {
        let alert = NSAlert()
        alert.messageText = "Delete \(item.name)?"
        alert.informativeText = item.tabs.isEmpty ? "Its times are removed." : "Its times and its \(item.tabs.count == 1 ? "site" : "\(item.tabs.count) sites") are removed."
        alert.addButton(withTitle: "Delete Class")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        editing.selection = nil
        editing.timeDrafts = [:]
        browser.deleteClass(item, in: space)
    }
}

/// The times a meetings row edits: a class's own, or a bell period's. Saving is part of `set`.
@MainActor
struct MeetingList {
    /// Prefix for the row's typed-time drafts.
    let id: String
    let color: Color
    let get: () -> [ClassMeeting]
    let set: ([ClassMeeting]) -> Void

    static func of(_ item: SchoolClass, browser: Browser) -> MeetingList {
        MeetingList(id: item.id.uuidString, color: item.color, get: { item.meetings }) { meetings in
            item.meetings = meetings
            browser.classesChanged()
        }
    }

    static func of(_ period: BellPeriod, in space: Space, browser: Browser) -> MeetingList {
        let id = period.id
        return MeetingList(id: id.uuidString, color: space.color, get: { space.classSchedule.period(id)?.meetings ?? [] }) { meetings in
            guard let index = space.classSchedule.periods.firstIndex(where: { $0.id == id }) else { return }
            space.classSchedule.periods[index].meetings = meetings
            browser.classesChanged()
        }
    }
}

/// "Mon 10:40–11:25 AM · Tue, Thu 12:00–1:30 PM".
func periodSummary(_ period: BellPeriod, kind: ClassSchedule.Kind) -> String {
    let parts = period.meetings.filter { $0.end > $0.start && !$0.days(for: kind).isEmpty }.map { meeting in
        "\(ClassDays.short(meeting.days(for: kind), kind: kind)) \(ClassTime.display(meeting.start))–\(ClassTime.display(meeting.end))"
    }
    return parts.isEmpty ? "No times yet: set them on the Bell Schedule page." : parts.joined(separator: " · ")
}

// MARK: - Bell schedule

/// The school's periods and breaks. Classes set to a period meet whenever it does.
private struct BellPage: View {
    @Environment(Browser.self) private var browser
    @Environment(\.focusSnapshot) private var snapshot
    let editing: ClassEditing
    let space: Space

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            EditorSection("Bell schedule") {
                Text("Set each class to its period (on its page) and it meets whenever that period does: Monday, Tuesday/Thursday and Wednesday/Friday all at once. If the bell schedule changes, change it here once.")
                    .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Timetable(editing: editing, space: space, bells: true)
            }
            EditorSection("Periods") {
                if !space.classSchedule.periods.isEmpty {
                    ClassTray {
                        ForEach(space.classSchedule.periods) { period in
                            if period.id != space.classSchedule.periods.first?.id { ClassHairline() }
                            PeriodRow(editing: editing, space: space, period: period)
                                .padding(.horizontal, Theme.Spacing.m)
                                .padding(.vertical, Theme.Spacing.s)
                        }
                    }
                }
                if space.classSchedule.periods.isEmpty {
                    Text("No bell schedule: classes use only their own times.")
                        .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                }
                HStack(spacing: Theme.Spacing.m) {
                    EditorButton("Add Period", symbol: "plus") { addPeriod(isBreak: false) }
                    EditorButton("Add Break", symbol: "plus") { addPeriod(isBreak: true) }
                    Spacer()
                    if space.classSchedule.periods != BellPeriod.school {
                        EditorButton("Use School Bell Schedule") { browser.resetBellSchedule(in: space) }
                            .help("Mon; Tue/Thu; Wed/Fri: periods 1–7, Tutorial, Brunch and Lunch")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func addPeriod(isBreak: Bool) {
        let names = Set(space.classSchedule.periods.map(\.name))
        let name = isBreak ? ((1...).lazy.map { $0 == 1 ? "Break" : "Break \($0)" }.first { !names.contains($0) } ?? "Break")
            : String((1...).first { !names.contains(String($0)) } ?? 1)
        space.classSchedule.periods.append(BellPeriod(name: name, isBreak: isBreak,
                                                      meetings: [ClassMeeting(start: 8 * 60 + 30, end: 9 * 60 + 15)]))
        browser.classesChanged()
    }
}

/// One period on the bell page: its name, whether it's a break, the class in it, and its times.
private struct PeriodRow: View {
    @Environment(Browser.self) private var browser
    @Environment(\.focusSnapshot) private var snapshot
    @Environment(\.colorScheme) private var scheme
    let editing: ClassEditing
    let space: Space
    let period: BellPeriod

    var body: some View {
        let classes = space.classes.filter { $0.periodID == period.id }
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.m) {
                nameField
                ChoiceChips(options: [(false, "Class period"), (true, "Break")], selection: period.isBreak, color: space.color) { isBreak in
                    change { $0.isBreak = isBreak }
                }
                if !classes.isEmpty {
                    Label(classes.map(\.name).joined(separator: ", "), systemImage: classes[0].icon)
                        .font(Theme.Fonts.caption.weight(.medium))
                        .foregroundStyle(Theme.mark(classes[0].color, scheme))
                        .lineLimit(1)
                }
                Spacer(minLength: Theme.Spacing.xs)
                ClassIconAction(symbol: "plus.circle", help: "Another time (a different kind of day)") {
                    change { $0.meetings.append(ClassMeeting(start: $0.meetings.last?.start ?? 8 * 60 + 30,
                                                             end: $0.meetings.last?.end ?? 9 * 60 + 15)) }
                }
                ClassIconAction(symbol: "trash",
                                help: classes.isEmpty ? "Remove \(period.title)" : "Remove \(period.title); \(classes[0].name) keeps these times as its own") {
                    editing.timeDrafts = [:]
                    browser.deletePeriod(period, in: space)
                }
            }
            ForEach(Array(period.meetings.indices), id: \.self) { index in
                MeetingRow(editing: editing, space: space, list: .of(period, in: space, browser: browser), index: index)
                    .padding(.leading, 12)
            }
        }
    }

    @ViewBuilder private var nameField: some View {
        if snapshot {
            Text(period.name)
                .font(Theme.Fonts.rowEmphasis)
                .frame(width: 88, height: ClassLayout.fieldHeight, alignment: .leading)
                .padding(.horizontal, Theme.Spacing.s)
                .wellSurface(radius: Theme.Radius.control)
        } else {
            TextField("Name", text: Binding(get: { space.classSchedule.period(period.id)?.name ?? "" }, set: { name in
                change { $0.name = name }
            }))
            .textFieldStyle(.plain)
            .font(Theme.Fonts.rowEmphasis)
            .padding(.horizontal, Theme.Spacing.s)
            .frame(width: 100, height: ClassLayout.fieldHeight)
            .wellSurface(radius: Theme.Radius.control)
            .help("A number (“3”, shown as Period 3) or a name (Tutorial)")
        }
    }

    private func change(_ edit: (inout BellPeriod) -> Void) {
        guard let index = space.classSchedule.periods.firstIndex(where: { $0.id == period.id }) else { return }
        edit(&space.classSchedule.periods[index])
        browser.classesChanged()
    }
}

/// One "Meets" row: day chips, start and end, and a menu of times other classes already use (the
/// bell schedule, in practice).
private struct MeetingRow: View {
    @Environment(Browser.self) private var browser
    @Environment(\.focusSnapshot) private var snapshot
    @Environment(\.colorScheme) private var scheme
    let editing: ClassEditing
    let space: Space
    let list: MeetingList
    let index: Int

    var body: some View {
        let meetings = list.get()
        if meetings.indices.contains(index) {
            let meeting = meetings[index]
            let kind = space.classSchedule.kind
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: Theme.Spacing.s) {
                    dayChips(meeting, kind: kind)
                    Spacer(minLength: Theme.Spacing.xs)
                    timeField(start: true, meeting)
                    Text("–").foregroundStyle(Theme.textSecondary)
                    timeField(start: false, meeting)
                    if !snapshot { knownTimes }
                    ClassIconAction(symbol: "minus.circle.fill", help: "Remove this time") {
                        var meetings = list.get()
                        guard meetings.indices.contains(index) else { return }
                        meetings.remove(at: index)
                        editing.timeDrafts = [:]
                        list.set(meetings)
                    }
                }
                if let note = note(meeting, kind: kind) {
                    Group {
                        // A problem also gets a warning sign, not just the colour.
                        if note.warning {
                            Label(note.text, systemImage: "exclamationmark.triangle.fill")
                        } else {
                            Text(note.text).monospacedDigit()
                        }
                    }
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(note.warning ? Theme.warning : Theme.textSecondary)
                }
            }
        }
    }

    private func key(_ start: Bool) -> String { "\(list.id)-\(index)-\(start ? "start" : "end")" }

    /// Changes this row's meeting and saves.
    private func update(_ change: (inout ClassMeeting) -> Void) {
        var meetings = list.get()
        guard meetings.indices.contains(index) else { return }
        change(&meetings[index])
        list.set(meetings)
    }

    private func note(_ meeting: ClassMeeting, kind: ClassSchedule.Kind) -> (text: String, warning: Bool)? {
        let drafts = [key(true), key(false)].compactMap { editing.timeDrafts[$0] }
        if let bad = drafts.first(where: { ClassTime.parse($0) == nil && !$0.isEmpty }) { return ("Can't read “\(bad)” as a time.", true) }
        if meeting.days(for: kind).filter({ kind == .weekly || $0 < space.classSchedule.rotationLength }).isEmpty {
            return ("Pick the days it meets.", true)
        }
        if meeting.end <= meeting.start { return ("It ends before it starts.", true) }
        if !drafts.isEmpty { return ("\(ClassTime.display(meeting.start)) to \(ClassTime.display(meeting.end))", false) }
        return nil
    }

    private func dayChips(_ meeting: ClassMeeting, kind: ClassSchedule.Kind) -> some View {
        let days = meeting.days(for: kind)
        let options: [(Int, String)] = kind == .weekly
            ? ClassDays.weekOrder.map { ($0, ClassDays.letter($0)) }
            : (0..<space.classSchedule.rotationLength).map { ($0, ClassSchedule.rotationName($0)) }
        let mark = Theme.mark(list.color, scheme)
        // Days are keys: a day it meets stands up with its letter in the mark colour and bold;
        // the others sit flat in the track.
        return HStack(spacing: 3) {
            ForEach(options, id: \.0) { day, label in
                let on = days.contains(day)
                let weekend = kind == .weekly && (day == 1 || day == 7)
                Text(label)
                    .font(on ? Theme.Fonts.caption.weight(.bold) : Theme.Fonts.caption.weight(.medium))
                    .foregroundStyle(on ? mark : Theme.textSecondary)
                    .opacity(on || !weekend ? 1 : 0.75)
                    .frame(width: 22, height: 22)
                    .background {
                        if on {
                            KeySurface(radius: Theme.Radius.control)
                        } else {
                            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).fill(Theme.well)
                        }
                    }
                    .contentShape(Rectangle())
                    .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
                    .onTapGesture {
                        update { meeting in
                            var set = meeting.days(for: kind)
                            if on { set.remove(day) } else { set.insert(day) }
                            meeting.setDays(set, for: kind)
                        }
                    }
                    .help(kind == .weekly ? ClassDays.name(day, short: false) : "\(ClassSchedule.rotationName(day)) days")
            }
        }
    }

    @ViewBuilder private func timeField(start: Bool, _ meeting: ClassMeeting) -> some View {
        let shown = editing.timeDrafts[key(start)] ?? ClassTime.display(start ? meeting.start : meeting.end)
        if snapshot {
            Text(shown)
                .monospacedDigit()
                .frame(width: 76, height: ClassLayout.fieldHeight)
                .wellSurface(radius: Theme.Radius.control)
        } else {
            TextField(start ? "Start" : "End", text: Binding(get: { shown }, set: { setTime($0, start: start) }))
                .textFieldStyle(.plain)
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .frame(width: 76, height: ClassLayout.fieldHeight)
                .wellSurface(radius: Theme.Radius.control)
        }
    }

    /// Reads what's typed as it's typed: a time that reads is used at once (nothing is lost if you
    /// click away); the field keeps your text until the editor closes.
    private func setTime(_ text: String, start: Bool) {
        editing.timeDrafts[key(start)] = text
        var meetings = list.get()
        guard meetings.indices.contains(index) else { return }
        var meeting = meetings[index]
        if start {
            guard let minutes = ClassTime.parse(text) else { return }
            meeting.start = min(minutes, 24 * 60 - 1)
            // A typed end is read again against the new start (its afternoon guess depends on it).
            if let typed = editing.timeDrafts[key(false)], let end = ClassTime.end(typed, after: meeting.start) { meeting.end = end }
        } else {
            guard let end = ClassTime.end(text, after: meeting.start) else { return }
            meeting.end = end
        }
        meetings[index] = meeting
        list.set(meetings)
    }


    /// Start–end pairs other meetings and the bell schedule already use, to pick instead of typing.
    private var knownTimes: some View {
        let all = space.classes.flatMap { space.meetings(of: $0) } + space.classSchedule.periods.flatMap(\.meetings)
        let pairs = Set(all.filter { $0.end > $0.start }.map { [$0.start, $0.end] })
            .sorted { ($0[0], $0[1]) < ($1[0], $1[1]) }
        return Menu {
            ForEach(pairs, id: \.self) { pair in
                Button("\(ClassTime.display(pair[0])) – \(ClassTime.display(pair[1]))") {
                    editing.timeDrafts[key(true)] = nil
                    editing.timeDrafts[key(false)] = nil
                    update { meeting in
                        meeting.start = pair[0]
                        meeting.end = pair[1]
                    }
                }
            }
        } label: {
            Image(systemName: "clock").font(Theme.Icons.font)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(pairs.isEmpty)
        .help("Times the bell schedule and your other classes use")
        .accessibilityLabel("Times the bell schedule and your other classes use")
    }
}

// MARK: - Pieces

private struct EditorSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text(title).sectionLabel()
            content
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A push button; drawn by Sail in design renders (AppKit's can't be drawn there).
private struct EditorButton: View {
    @Environment(\.focusSnapshot) private var snapshot
    let title: String
    var symbol: String?
    var destructive = false
    let action: () -> Void

    init(_ title: String, symbol: String? = nil, destructive: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.destructive = destructive
        self.action = action
    }

    var body: some View {
        if snapshot {
            // The same key KeyButtonStyle draws, at rest.
            label
                .font(Theme.Fonts.rowEmphasis)
                .padding(.horizontal, Theme.Spacing.l)
                .frame(minHeight: 26)
                .keySurface()
        } else {
            Button(role: destructive ? .destructive : nil, action: action) { label }
                .buttonStyle(.key)
        }
    }

    /// Title (and symbol); a destructive one is in the danger colour.
    private var label: some View {
        HStack(spacing: Theme.Spacing.xs) {
            if let symbol { Image(systemName: symbol).font(Theme.Icons.small) }
            Text(title)
        }
        .foregroundStyle(destructive ? Theme.danger : Theme.text)
    }
}

/// A row of choices as chips (drawn by Sail, so the design renders also show them).
/// A track set into the desk with the choices in it; the picked one stands up as a key, its title
/// in the colour's mark and semibold (so it isn't shown by colour alone).
struct ChoiceChips<Value: Hashable>: View {
    let options: [(Value, String)]
    let selection: Value
    let color: Color
    let pick: (Value) -> Void
    @Environment(\.focusSnapshot) private var snapshot
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: Theme.Spacing.xxs) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let selected = option.0 == selection
                Text(option.1)
                    .font(selected ? Theme.Fonts.detail.weight(.semibold) : Theme.Fonts.detail)
                    .foregroundStyle(selected ? Theme.markText(color, scheme) : Theme.text)
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .background {
                        if selected {
                            KeySurface(radius: Theme.Radius.control)
                        } else if !snapshot {
                            HoverBackground(cornerRadius: Theme.Radius.control)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                    .onTapGesture { pick(option.0) }
                    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(Theme.Spacing.xxs)
        .wellSurface(radius: Theme.Radius.key)
    }
}

// MARK: - Shared bits (Keys look)

/// Sizes in the Classes editor that the tokens don't name (all from them or the 4 pt grid).
private enum ClassLayout {
    /// The sheet's title ("Classes").
    static let titleSize: CGFloat = 17
    /// A class's name at the top of its page.
    static let nameSize: CGFloat = 17
    static let nameHeight: CGFloat = 32
    /// Small fields (times, period names, Add a site).
    static let fieldHeight: CGFloat = 24
    /// Hairlines in a tray start past a row's icon.
    static let trayInset = Theme.Spacing.m + 18 + Theme.Spacing.m
    /// The timetable's hour labels and block text: the smallest text tokens.
    static let hourFont = Theme.Fonts.label.width(.standard)
    static let blockFont = Theme.Fonts.label.width(.standard).weight(.regular)
    static let blockTinyFont = Theme.Fonts.label.width(.standard).weight(.medium)
}

/// A hairline rule (horizontal, or vertical between the list and the page).
private struct ClassHairline: View {
    var vertical = false

    var body: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

/// Grouped rows in a recessed tray.
private struct ClassTray<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.vertical, Theme.Spacing.xxs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .traySurface()
    }
}

/// A small icon that acts on a tap (remove, add a time): a faint key under the mouse, its help as
/// its accessibility label. Still a tap gesture, as before.
private struct ClassIconAction: View {
    @Environment(\.focusSnapshot) private var snapshot
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Image(systemName: symbol)
            .font(Theme.Icons.font)
            .foregroundStyle(Theme.textSecondary)
            .frame(width: 22, height: 22)
            .background { if !snapshot { HoverBackground(cornerRadius: Theme.Radius.control) } }
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .help(help)
            .accessibilityLabel(help)
            .accessibilityAddTraits(.isButton)
    }
}
