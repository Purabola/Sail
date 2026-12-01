import SwiftUI

/// The class section, between Pinned and Today: the sites of the class you're in (or about to be
/// in), as rows like pinned tabs. Between classes it's one slim row ("Next: Chemistry · 10:05").
/// Only in a Space that has classes.
struct ClassSection: View {
    @Environment(Browser.self) private var browser
    @Environment(\.focusSnapshot) private var snapshot

    var body: some View {
        let space = browser.space
        let paused = space.classSchedule.paused
        // Paused (summer), only a class site you have open keeps a row.
        if !space.classes.isEmpty, !paused || !space.strayClassTabs.isEmpty {
            VStack(spacing: Theme.Spacing.xxs) {
                if paused {
                    EmptyView()
                } else if let item = space.shownClass {
                    ClassHeader(item: item)
                    ForEach(Array(item.tabs.enumerated()), id: \.element.id) { index, tab in
                        if snapshot { ClassRowPreview(tab: tab) } else { SidebarTab(tab: tab) { .classSite(item, index: index) } }
                    }
                    if !snapshot { ClassDropZone(item: item) }
                } else {
                    ClassStatusRow()
                }
                // Sites of another class still on screen (the bell went, or you picked one in ⌘T).
                ForEach(space.strayClassTabs) { tab in
                    if snapshot { ClassRowPreview(tab: tab) } else { SidebarTab(tab: tab) { browser.dropTarget(before: tab) } }
                }
                // Every other class, any time: packed up small until you open it.
                if !space.drawerClasses.isEmpty { ClassDrawer() }
            }
            .padding(.top, Theme.Spacing.xxs)
            .padding(.bottom, Theme.Spacing.s)
            .transition(.opacity)
        }
    }
}

/// "Chemistry · until 9:55", with Back to Schedule while you've picked a class yourself and the
/// class menu (also on right-click).
private struct ClassHeader: View {
    @Environment(Browser.self) private var browser
    @Environment(\.focusSnapshot) private var snapshot
    let item: SchoolClass

    var body: some View {
        let space = browser.space
        HStack(spacing: Theme.Spacing.s) {
            ClassMark(symbol: item.icon, color: item.color)
            Text(item.name)
                .font(Theme.Fonts.rowEmphasis)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            Spacer(minLength: Theme.Spacing.xs)
            Text(timeText(space))
                .font(Theme.Fonts.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .layoutPriority(-1)
            if space.classOverride != nil, !browser.isOffSchedule(in: space) {
                SnapshotRowButton(symbol: "arrow.uturn.backward", help: "Back to the class schedule") { browser.showClass(nil) }
            }
            if browser.isOffSchedule(in: space), !browser.classOrderToday(in: space).isEmpty {
                SnapshotRowButton(symbol: "forward", help: "Next class") { browser.showNextClassInOrder() }
            }
            ClassMenuButton()
        }
        .padding(.leading, Theme.Spacing.m)
        .padding(.trailing, Theme.Spacing.xxs)
        .frame(height: Theme.Spacing.xxl + Theme.Spacing.xxs)
        .contentShape(Rectangle())
        .contextMenu { ClassMenuItems() }
        .modifier(HeaderDrop(item: item, snapshot: snapshot))
        .help(helpText(space))
    }
}

/// A tab dropped on the header goes first in the class (not in design renders, which can't draw it).
private struct HeaderDrop: ViewModifier {
    @Environment(Browser.self) private var browser
    let item: SchoolClass
    let snapshot: Bool

    func body(content: Content) -> some View {
        if snapshot {
            content
        } else {
            content
                .tabDropTarget(id: item.id, browser: browser) { .classSite(item, index: 0) }
                .overlay(alignment: .bottom) { DropIndicator(visible: browser.dropTargetID == item.id).offset(y: Theme.Spacing.xxs) }
        }
    }
}

/// RowButton, drawn plainly in design renders (its hover highlight is an AppKit view).
private struct SnapshotRowButton: View {
    @Environment(\.focusSnapshot) private var snapshot
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        if snapshot {
            Image(systemName: symbol)
                .font(Theme.Icons.small)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: SidebarMetrics.rowButton, height: SidebarMetrics.rowButton)
        } else {
            RowButton(symbol: symbol, help: help, action: action)
        }
    }
}

/// What a class site's row looks like, for design renders (TabRow's drag and drop can't be drawn there).
private struct ClassRowPreview: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    let tab: Tab

    var body: some View {
        let selected = browser.space.selectedTabID == tab.id
        HStack(spacing: Theme.Spacing.m) {
            Favicon(url: tab.url, isLoading: false).opacity(tab.isAwake ? 1 : 0.5)
            Text(tab.displayTitle)
                .font(Theme.Fonts.row)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.tail)
            ClassBadge(tab: tab)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SidebarMetrics.inset)
        .frame(height: SidebarMetrics.tabHeight)
        // Same as TabRow: the selected site stands up as a key.
        .background { KeySurface(raised: selected) }
    }
}

private extension ClassHeader {
    private func timeText(_ space: Space) -> String {
        if browser.isOffSchedule(in: space) { return "off schedule" }
        guard let now = browser.classNow(in: space), let current = now.current, current.classID == item.id,
              space.classOverride == nil else { return space.classOverride != nil ? "picked" : "" }
        let clock = browser.classCenter.clock()
        if clock < current.start { return "starts \(browser.classTimeText(current.start))" }
        if clock < current.end { return "until \(browser.classTimeText(current.end))" }
        return "ended \(browser.classTimeText(current.end))"
    }

    private func helpText(_ space: Space) -> String {
        if space.classOverride != nil { return "You picked \(item.name). The schedule takes over again when the next class starts." }
        return "\(item.name)'s sites. Drag a tab here to add it."
    }
}

/// The end of a class's rows: where a dragged tab lands, and a hint while the class has no sites.
private struct ClassDropZone: View {
    @Environment(Browser.self) private var browser
    let item: SchoolClass

    var body: some View {
        let id = dropID
        Color.clear
            .frame(height: item.tabs.isEmpty ? Theme.Spacing.rowHeight : Theme.Spacing.m)
            .overlay {
                if item.tabs.isEmpty {
                    Text(browser.dropTargetID == id ? "Drop to add to \(item.name)" : "Drag tabs here for \(item.name)")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .overlay(alignment: .top) { DropIndicator(visible: browser.dropTargetID == id && !item.tabs.isEmpty) }
            .contentShape(Rectangle())
            .tabDropTarget(id: id, browser: browser) { .classSite(item, index: item.tabs.count) }
            .contextMenu { ClassMenuItems() }
    }

    /// Its own drop id (the class id is the header's).
    private var dropID: UUID {
        var bytes = item.id.uuid
        bytes.15 ^= 0xFF
        return UUID(uuid: bytes)
    }
}

/// No class right now: when the next one is, a day that needs a pick, or just "Classes".
/// Clicking it shows the next class early.
private struct ClassStatusRow: View {
    @Environment(Browser.self) private var browser
    @Environment(\.focusSnapshot) private var snapshot

    var body: some View {
        let space = browser.space
        let schedule = space.classSchedule
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: symbol(space))
                    .font(Theme.Icons.small)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: ClassMark.side, height: ClassMark.side)
                    .keySurface(radius: Theme.Radius.small)
                VStack(alignment: .leading, spacing: 1) {
                    // Brunch, Lunch, Tutorial: what's on now, then what's next.
                    if let text = breakText(space) {
                        Text(text)
                            .font(Theme.Fonts.rowEmphasis)
                            .monospacedDigit()
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                    }
                    Text(title(space))
                        .font(Theme.Fonts.detail.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
                Spacer(minLength: Theme.Spacing.xs)
                ClassMenuButton()
            }
            if browser.isOffSchedule(in: space) {
                // A minimum day or finals: today's classes in their usual order, one click each.
                ClassChips(classes: browser.classOrderToday(in: space))
            } else if schedule.kind == .rotating, schedule.anchorDay == nil {
                rotationChips(space)
            }
        }
        .padding(.leading, Theme.Spacing.m)
        .padding(.trailing, Theme.Spacing.xxs)
        .padding(.vertical, Theme.Spacing.xs)
        .frame(minHeight: Theme.Spacing.rowHeight)
        // The "Next:" row is set into the desk, a tray holding what's coming.
        .traySurface(radius: Theme.Radius.key)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !HoverBackground.HoverView.isAnyHovered else { return }
            // Off schedule, "next" by the clock means nothing: the first class in today's order.
            if browser.isOffSchedule(in: space) { browser.showNextClassInOrder(); return }
            if let next = nextClass(space) { browser.showClass(next) }
        }
        .contextMenu { ClassMenuItems() }
        .help(browser.isOffSchedule(in: space) ? "Click a class to show its sites"
              : nextClass(space).map { "Click to show \($0.name)'s sites now" } ?? "Your classes")
    }

    private func nextClass(_ space: Space) -> SchoolClass? {
        guard let next = browser.classNow(in: space)?.next else { return nil }
        return space.classes.first { $0.id == next.classID }
    }

    /// "Lunch · until 2:10 PM", during a break in the bell schedule.
    private func breakText(_ space: Space) -> String? {
        guard let now = browser.classNow(in: space), let name = now.breakName, let end = now.breakEnd else { return nil }
        return "\(name) · until \(browser.classClockText(end))"
    }

    private func symbol(_ space: Space) -> String {
        if browser.isOffSchedule(in: space) { return "clock.badge.questionmark" }
        if browser.isDayOff(browser.classToday, in: space) { return "sun.max" }
        if let name = browser.classNow(in: space)?.breakName?.lowercased() {
            return name.contains("lunch") || name.contains("brunch") ? "fork.knife" : "bell"
        }
        return nextClass(space)?.icon ?? "calendar"
    }

    private func title(_ space: Space) -> String {
        let schedule = space.classSchedule
        if browser.isOffSchedule(in: space) { return "Off schedule · pick a class" }
        if schedule.kind == .rotating, schedule.anchorDay == nil { return "Which day is it?" }
        let prefix = browser.isDayOff(browser.classToday, in: space) ? "No school · " : ""
        guard let next = browser.classNow(in: space)?.next, let item = nextClass(space) else { return prefix + "Classes" }
        // Short, for a narrow sidebar: "Next:" today, else the day ("Tue:", "Mon, Nov 30:").
        var day = browser.classDayName(next.start, short: true)
        if day == "Tomorrow" {
            var style = Date.FormatStyle.dateTime.weekday(.abbreviated)
            style.timeZone = browser.classCenter.calendar.timeZone
            day = next.start.formatted(style)
        }
        let time = browser.classClockText(next.start)
        return "\(prefix)\(day == "Today" ? "Next" : day): \(item.name) · \(time)"
    }

    private func rotationChips(_ space: Space) -> some View {
        let day = browser.classTargetDay(in: space)
        return HStack(spacing: Theme.Spacing.xs) {
            Text(browser.classDayName(day) == "Today" ? "Today is" : "\(browser.classDayName(day)) is")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.textSecondary)
            ForEach(0..<space.classSchedule.rotationLength, id: \.self) { index in
                Button(ClassSchedule.rotationName(index)) { browser.setRotation(index, on: day, in: space) }
                    .buttonStyle(ClassChipStyle(color: space.color))
            }
        }
    }
}

/// Small round class icons to click (an off-schedule day's picker).
private struct ClassChips: View {
    @Environment(Browser.self) private var browser
    let classes: [SchoolClass]

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            ForEach(classes) { item in
                Button { browser.showClass(item) } label: {
                    Image(systemName: item.icon)
                        .font(Theme.Icons.small)
                        .frame(width: Theme.Spacing.xxl, height: Theme.Spacing.xl + Theme.Spacing.s)
                }
                .buttonStyle(ClassChipStyle(color: item.color))
                .help("Show \(item.name)")
                .accessibilityLabel("Show \(item.name)")
            }
        }
    }
}

/// A small chip that is a key: raised at rest, sinks while pressed; its label in the given
/// colour as a mark.
struct ClassChipStyle: ButtonStyle {
    let color: Color
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Fonts.caption.weight(.semibold))
            .foregroundStyle(Theme.mark(color, colorScheme))
            .frame(minWidth: Theme.Spacing.xxl, minHeight: Theme.Spacing.xl + Theme.Spacing.xs)
            .background { KeySurface(raised: true, pressed: configuration.isPressed, radius: Theme.Radius.control) }
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            .animation(Theme.Motion.press, value: configuration.isPressed)
    }
}

/// The ••• button with the class menu.
private struct ClassMenuButton: View {
    @Environment(\.focusSnapshot) private var snapshot

    var body: some View {
        if snapshot {
            Image(systemName: "ellipsis")
                .font(Theme.Icons.small)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: SidebarMetrics.rowButton, height: SidebarMetrics.rowButton)
        } else {
            Menu { ClassMenuItems() } label: {
                Image(systemName: "ellipsis")
                    .font(Theme.Icons.small)
                    .foregroundStyle(Theme.textSecondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: SidebarMetrics.rowButton, height: SidebarMetrics.rowButton)
            .help("Classes")
            .accessibilityLabel("Classes")
        }
    }
}

/// Everything about today's classes: show another, back to the schedule, no school, edit.
struct ClassMenuItems: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let space = browser.space
        let offSchedule = browser.isOffSchedule(in: space)
        if space.classSchedule.paused {
            Button("Show Classes in Sidebar") {
                space.classSchedule.paused = false
                browser.classesChanged()
            }
            Divider()
        } else if !space.classes.isEmpty {
            Menu("Show Class") {
                ForEach(space.classes) { item in
                    Button { browser.showClass(item) } label: {
                        Label(item.name, systemImage: item.id == space.shownClassID ? "checkmark" : item.icon)
                    }
                }
            }
            if space.classOverride != nil, !offSchedule {
                Button("Back to Schedule") { browser.showClass(nil) }
            }
            if offSchedule, !browser.classOrderToday(in: space).isEmpty {
                Button("Next Class") { browser.showNextClassInOrder() }
            }
            if let item = space.shownClass, let tab = browser.tabForAddingToClass {
                Button("Add Current Tab to \(item.name)") { browser.addTab(tab, to: item) }
            }
            Divider()
            let day = browser.classTargetDay(in: space)
            let dayName = browser.classDayName(day)
            if space.classSchedule.kind == .rotating {
                let current = browser.rotationIndex(on: day, in: space)
                Menu("\(dayName) Is") {
                    ForEach(0..<space.classSchedule.rotationLength, id: \.self) { index in
                        Button { browser.setRotation(index, on: day, in: space) } label: {
                            if current == index { Label("\(ClassSchedule.rotationName(index)) Day", systemImage: "checkmark") }
                            else { Text("\(ClassSchedule.rotationName(index)) Day") }
                        }
                    }
                }
                .disabled(browser.isDayOff(day, in: space))
            }
            let off = browser.isDayOff(day, in: space)
            Button(off ? "School \(dayName) After All" : "No School \(dayName)") { browser.setDayOff(!off, on: day, in: space) }
            Button(offSchedule ? "Back to Usual Times Today" : "Off Schedule Today…") { browser.setOffSchedule(!offSchedule, in: space) }
                .help("A minimum day or finals: nothing switches by itself, you pick each class")
            Divider()
        }
        Button(space.classes.isEmpty ? "Set Up Classes…" : "Edit Classes…") { browser.openClassEditor(in: space) }
    }
}

/// On a class's site shown outside its class (a split, or after the bell): that class's icon.
struct ClassBadge: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var colorScheme
    let tab: Tab

    var body: some View {
        if let item = browser.space.schoolClass(of: tab), item.id != browser.space.shownClassID {
            SidebarBadge(symbol: item.icon, color: Theme.mark(item.color, colorScheme))
                .help("A \(item.name) site")
                .accessibilityLabel("A \(item.name) site")
        }
    }
}

/// A class's icon on a small tile tinted with its colour (the class dot): the header, the drawer.
private struct ClassMark: View {
    static let side: CGFloat = Theme.Spacing.xl + Theme.Spacing.xxs
    @Environment(\.colorScheme) private var colorScheme
    let symbol: String
    let color: Color
    var strong = false

    var body: some View {
        let mark = Theme.mark(color, colorScheme)
        Image(systemName: symbol)
            .font(Theme.Icons.small)
            .foregroundStyle(mark)
            .frame(width: Self.side, height: Self.side)
            .background(mark.opacity(strong ? 0.24 : 0.16),
                        in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
    }
}

/// "Classes ›": every class's sites, whatever the time, as quick links. Closed it's one small
/// row; open, a folder per class (click to list its sites). Clicking a site opens it as a new tab
/// in Today (`openFromClassDrawer`); the drawer packs up when you switch to another tab.
private struct ClassDrawer: View {
    @Environment(Browser.self) private var browser
    @Environment(\.focusSnapshot) private var snapshot

    var body: some View {
        let space = browser.space
        VStack(spacing: Theme.Spacing.xxs) {
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: "chevron.right")
                    .font(Theme.Icons.small)
                    .imageScale(.small)
                    .rotationEffect(.degrees(space.classDrawerOpen ? 90 : 0))
                Text("Classes")
                    .sectionLabel()
                if !space.classDrawerOpen {
                    Text("\(space.drawerClasses.count)")
                        .font(Theme.Fonts.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, SidebarMetrics.inset)
            .frame(height: Theme.Spacing.xl + Theme.Spacing.s)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(Theme.Motion.enter) {
                    space.classDrawerOpen.toggle()
                    if !space.classDrawerOpen { space.openClassFolders = [] }
                }
            }
            .help(space.classDrawerOpen ? "Pack up the classes" : "Every class's sites, any time")
            if space.classDrawerOpen {
                ForEach(space.drawerClasses) { item in
                    ClassFolderRow(item: item)
                    if space.openClassFolders.contains(item.id) {
                        ForEach(item.tabs) { tab in
                            ClassLinkRow(tab: tab)
                                .padding(.leading, Theme.Spacing.l + Theme.Spacing.xxs)
                        }
                        if item.tabs.isEmpty {
                            Text("No sites yet: drag a tab onto \(item.name)")
                                .font(Theme.Fonts.caption)
                                .foregroundStyle(Theme.textTertiary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, Theme.Spacing.xxl + Theme.Spacing.l + Theme.Spacing.xxs)
                                .frame(height: Theme.Spacing.xl + Theme.Spacing.s)
                        }
                    }
                }
            }
        }
        .padding(.top, Theme.Spacing.xxs)
    }
}

/// One class in the drawer, like a pinned folder: its icon, name and site count. A tab dropped
/// on it joins the class.
private struct ClassFolderRow: View {
    @Environment(Browser.self) private var browser
    @Environment(\.focusSnapshot) private var snapshot
    let item: SchoolClass

    var body: some View {
        let space = browser.space
        let open = space.openClassFolders.contains(item.id)
        let row = HStack(spacing: Theme.Spacing.m) {
            ClassMark(symbol: item.icon, color: item.color, strong: open)
            Text(item.name).font(Theme.Fonts.row).foregroundStyle(Theme.text).lineLimit(1)
            Spacer(minLength: 0)
            if !open, !item.tabs.isEmpty {
                Text("\(item.tabs.count)")
                    .font(Theme.Fonts.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
            }
            Image(systemName: "chevron.right")
                .font(Theme.Icons.small)
                .foregroundStyle(Theme.textTertiary)
                .rotationEffect(.degrees(open ? 90 : 0))
        }
        .padding(.horizontal, SidebarMetrics.inset)
        .frame(height: Theme.Spacing.rowHeight)
        .background { if browser.dropTargetID == dropID { DropTargetFill(radius: Theme.Radius.key) } }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(Theme.Motion.enter) {
                if open { space.openClassFolders.remove(item.id) } else { space.openClassFolders.insert(item.id) }
            }
        }
        .contextMenu {
            Button("Show \(item.name) Now") { browser.showClass(item) }
            Button("Edit \(item.name)…") { browser.openClassEditor(selecting: item) }
        }
        .help(nextText(space))
        if snapshot {
            row
        } else {
            row.tabDropTarget(id: dropID, browser: browser) { .classSite(item, index: item.tabs.count) }
        }
    }

    /// "Chemistry · next Tue 10:05 AM".
    private func nextText(_ space: Space) -> String {
        browser.nextMeeting(of: item, in: space).map { "\(item.name) · next \(browser.classTimeText($0))" } ?? item.name
    }

    /// Its own drop id (the class id is the header's, and the end zone's is another).
    private var dropID: UUID {
        var bytes = item.id.uuid
        bytes.14 ^= 0xFF
        return UUID(uuid: bytes)
    }
}

/// A site in the Classes drawer: a link, not a tab. Click to open it in a new tab in Today.
private struct ClassLinkRow: View {
    @Environment(Browser.self) private var browser
    let tab: Tab

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Favicon(url: tab.url ?? tab.pinnedURL, isLoading: false)
            Text(tab.displayTitle).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.forward")
                .font(Theme.Icons.small)
                .imageScale(.small)
                .foregroundStyle(Theme.textTertiary)
        }
        .font(Theme.Fonts.row)
        .padding(.horizontal, SidebarMetrics.inset)
        .frame(height: Theme.Icons.button)
        .contentShape(Rectangle())
        .onTapGesture { browser.openFromClassDrawer(tab) }
        .contextMenu {
            Button("Open in New Tab") { browser.openFromClassDrawer(tab) }
            Button("Remove from Class") { browser.deleteClassSite(tab) }
        }
        .help("Open \(tab.displayTitle) in a new tab")
    }
}
