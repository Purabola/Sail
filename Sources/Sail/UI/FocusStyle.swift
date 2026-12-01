import SwiftUI
import AppKit

/// Focus mode's look, in Sail's "Keys" language (Theme.swift): neutral desk and panels, a colour per
/// task used only as a mark (icon, ring, bar, the selected chip's text) or a very quiet fill, keys that
/// stand up when selected and sink when pressed, no springs. Calm on purpose: no harsh red anywhere.
enum FocusStyle {
    /// A task colour. `soft` is its mark in dark mode, `deep` its mark in light mode; both are tuned
    /// against the neutral tokens: ≥5.5:1 on a key face and ≥4.5:1 on the quiet fill (dark), ≥4.9:1
    /// on a well and ≥6:1 on a panel (light), so they can carry text as well as marks.
    struct Hue: Equatable {
        let soft: Color
        let deep: Color

        /// Icons, rings, bars, the selected chip's text: the mark on the desk.
        func accent(_ scheme: ColorScheme) -> Color { scheme == .dark ? soft : deep }
        /// A very quiet wash of the hue over a panel or the desk (a picked row, a note, a tile).
        func fill(_ scheme: ColorScheme) -> Color { scheme == .dark ? soft.opacity(0.16) : deep.opacity(0.09) }
        /// Text or icons on an `accent` background (the desk's ink in dark mode, a key's white in light).
        func onAccent(_ scheme: ColorScheme) -> Color { scheme == .dark ? Theme.desk : Theme.key }
        /// The not-yet part of a bar or ring.
        func track(_ scheme: ColorScheme) -> Color { scheme == .dark ? soft.opacity(0.28) : deep.opacity(0.18) }
        /// An `accent` key while pressed: it sinks (a little darker).
        func pressed(_ scheme: ColorScheme) -> Color { FocusStyle.darker(accent(scheme), by: scheme == .dark ? 0.86 : 0.8) }
    }

    // The task palette is data (like a Space's colour), defined once here.
    static let lavender = Hue(soft: Color(hex: "#A894FF"), deep: Color(hex: "#644EC2"))
    static let mint = Hue(soft: Color(hex: "#7FDBB6"), deep: Color(hex: "#206E4E"))
    static let peach = Hue(soft: Color(hex: "#DBA17F"), deep: Color(hex: "#914F29"))
    static let sky = Hue(soft: Color(hex: "#7FABDB"), deep: Color(hex: "#2C639E"))
    static let butter = Hue(soft: Color(hex: "#DBC27F"), deep: Color(hex: "#755E21"))
    static let rose = Hue(soft: Color(hex: "#EB88A5"), deep: Color(hex: "#99475F"))

    // MARK: The School Space's colours (owner, PLAN.md §66)

    /// Focus takes the School Space's colours at all times, whatever Space you're in. Browser sets
    /// these to read its School Space (named "School", else the first Space with classes); with
    /// none, Focus keeps the task palette above. Read inside a view body, so views redraw when the
    /// School Space's colour or the Space tint setting changes.
    nonisolated(unsafe) static var schoolColor: () -> Color? = { nil }
    nonisolated(unsafe) static var tintAmount: () -> Double = { 1 }

    /// A task colour made from a Space colour, at text-grade contrast (Theme.markText).
    static func hue(from color: Color) -> Hue {
        Hue(soft: Theme.markText(color, .dark), deep: Theme.markText(color, .light))
    }

    /// The School Space's colour as a Focus hue (tasks), and a calmer version of it (breaks).
    static var school: Hue? { schoolColor().map { hue(from: $0) } }
    static var schoolCalm: Hue? {
        schoolColor().map { color in
            let ns = NSColor(color).usingColorSpace(.sRGB) ?? .gray
            var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            ns.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
            return hue(from: Color(hue: h, saturation: sat * 0.45, brightness: b))
        }
    }

    /// The School Space's dye for Focus surfaces (nil with no School Space or the tint set to Off).
    static var schoolDye: SpaceDye? {
        let amount = tintAmount()
        guard amount > 0, let color = schoolColor() else { return nil }
        return SpaceDye(color, amount: amount)
    }

    /// Breaks: the School colour, calmer (mint without a School Space); unplanned breaks the same
    /// (butter without one). Tasks: the School colour (one of the others without one).
    static var breakHue: Hue { schoolCalm ?? mint }
    static var unplannedHue: Hue { schoolCalm ?? butter }

    /// Task icons: SF Symbols, drawn like the Space icons.
    static let icons = ["books.vertical", "pencil", "flask", "laptopcomputer", "paintbrush",
                        "function", "headphones", "leaf", "hammer", "star"]
    private static let iconHues: [String: Hue] = [
        "books.vertical": sky, "pencil": lavender, "flask": rose, "laptopcomputer": sky, "paintbrush": peach,
        "function": lavender, "headphones": rose, "leaf": peach, "hammer": butter, "star": butter,
    ]

    /// A saved icon as a symbol: missing → books, an emoji (from an early build) → the closest symbol.
    static func symbol(_ saved: String?) -> String {
        guard let saved, !saved.isEmpty else { return icons[0] }
        let symbol = SpaceSymbol.from(saved)
        return symbol == "circle" ? icons[0] : symbol
    }

    /// The task's colour, from its icon (a stable hash for symbols outside the picker).
    static func hue(for icon: String) -> Hue {
        if let school { return school }
        if let hue = iconHues[icon] { return hue }
        let hues = [lavender, peach, sky, butter, rose]
        let sum = icon.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return hues[abs(sum) % hues.count]
    }

    static let durationChoices = [25, 45, 60, 90]
    static let breakChoices = [0, 25, 45, 60]
    static let breakLengths = [5, 10, 15]

    /// Sections opening and closing, phases changing: Sail's ease-out, nothing under Reduce Motion.
    static var spring: Animation? { Theme.Motion.enter }

    /// Raised card surfaces (the setup sheet, the floating timer).
    static func surface(_ scheme: ColorScheme) -> Color { Theme.panel(schoolDye, scheme) }
    /// Small buttons and badges sitting on a card: a key face.
    static func onTint(_ scheme: ColorScheme) -> Color { Theme.key(schoolDye, scheme) }
    /// Fields, tracks and unselected chips: set into the surface.
    static func well(_ scheme: ColorScheme) -> Color { Theme.well(schoolDye, scheme) }

    /// Type sizes for the AppKit answer fields (NSFont needs a number): the command bar's input
    /// size (Theme.Fonts.input) for answers, a step up for codes to copy.
    enum FieldSize {
        static let answer: CGFloat = 16
        static let code: CGFloat = 18
    }

    /// Reading passages (the challenge's Reading & Writing, the letter count): a serif text style,
    /// so they read like a page rather than chrome.
    static let passage = Font.system(.title3, design: .serif)
    /// A code to copy, letter for letter (the "retype the code" chore).
    static let code = Font.system(.title, design: .monospaced).weight(.semibold)

    /// The same hue, darker (a key sinking).
    static func darker(_ color: Color, by factor: CGFloat) -> Color {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .gray
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(hue: h, saturation: s, brightness: b * factor, opacity: a)
    }

    /// "24:59", or "1:04:59" from an hour up. Never negative.
    static func countdown(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "1 h 10 m" / "45 min" for plans.
    static func length(minutes: Int) -> String {
        minutes >= 60 ? (minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) m") : "\(minutes) min"
    }
}

/// Plain focus buttons (rows, links, labels): pure SwiftUI so they render anywhere; they dim a
/// little while pressed. No scaling.
struct FocusPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(Theme.Motion.press, value: configuration.isPressed)
    }
}

/// Focus buttons that are keys (Theme.swift's KeySurface), pure SwiftUI so they render anywhere.
/// `.key` stands up from the surface, `.prominent` is a key filled with the task colour, `.well`
/// is set into the surface (an unselected chip), `.flat` shows nothing at rest. Every face sinks
/// while pressed; well and flat faces show the hover fill.
struct FocusKeyStyle: ButtonStyle {
    enum Face { case key, prominent(FocusStyle.Hue), well, flat }

    var face: Face = .key
    var radius: CGFloat = Theme.Radius.key
    @Environment(\.colorScheme) private var scheme
    @Environment(\.focusSnapshot) private var snapshot
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return configuration.label
            .background { background(pressed: configuration.isPressed, shape: shape) }
            .contentShape(shape)
            .animation(Theme.Motion.press, value: configuration.isPressed)
    }

    @ViewBuilder
    private func background(pressed: Bool, shape: RoundedRectangle) -> some View {
        switch face {
        case .key:
            KeySurface(raised: true, pressed: pressed, radius: radius)
        case .prominent(let hue):
            if pressed {
                shape.fill(hue.pressed(scheme))
            } else {
                KeySurface(raised: true, radius: radius, fill: hue.accent(scheme))
            }
        case .well:
            ZStack {
                WellSurface(radius: radius)
                if !snapshot && isEnabled { HoverBackground(cornerRadius: radius) }
                if pressed { shape.fill(Theme.keyPressed) }
            }
        case .flat:
            ZStack {
                if !snapshot && isEnabled { HoverBackground(cornerRadius: radius) }
                shape.fill(pressed ? Theme.keyPressed : Color.clear)
            }
        }
    }
}

/// A choice chip ("25 min", "Every 45"): set into the surface, and the chosen one stands up as a
/// key with its text in the task colour.
struct FocusChip: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let selected: Bool
    var hue = FocusStyle.lavender
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(selected ? Theme.Fonts.rowEmphasis.weight(.semibold) : Theme.Fonts.rowEmphasis)
                .monospacedDigit()
                .foregroundStyle(selected ? hue.accent(scheme) : Theme.textSecondary)
                .padding(.horizontal, Theme.Spacing.l)
                .frame(height: Theme.Spacing.rowHeight)
        }
        .buttonStyle(FocusKeyStyle(face: selected ? .key : .well))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The session as a row of segments: focus blocks in the task's colour, planned breaks in mint,
/// unplanned ones in butter. Done time is solid, what's left a quiet track, and a knob marks now.
struct FocusTimelineBar: View {
    @Environment(\.colorScheme) private var scheme
    let segments: [FocusSegment]
    let hue: FocusStyle.Hue
    var now: Date?
    var height: CGFloat = 10
    /// A plan (the setup preview): every segment drawn solid, no "now".
    var planned = false

    var body: some View {
        GeometryReader { geometry in
            let gap: CGFloat = segments.count > 1 ? 3 : 0
            let total = segments.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
            let usable = max(0, geometry.size.width - gap * CGFloat(max(segments.count - 1, 0)))
            let widths = segments.map { total > 0 ? max(height * 0.6, usable * $0.end.timeIntervalSince($0.start) / total) : 0 }
            // Squeezing tiny segments to a visible size can overflow a little: scale back to fit.
            let scale = min(1, usable / max(widths.reduce(0, +), 1))
            let shape = RoundedRectangle(cornerRadius: min(Theme.Radius.small, height / 2), style: .continuous)
            HStack(spacing: gap) {
                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                    let color = segmentHue(segment)
                    let done = progress(segment)
                    ZStack(alignment: .leading) {
                        shape.fill(planned ? color.accent(scheme).opacity(segment.kind == .focus ? 0.85 : 0.7) : color.track(scheme))
                        shape.fill(color.accent(scheme))
                            .frame(width: widths[index] * scale * done)
                            .opacity(done > 0 ? 1 : 0)
                    }
                    .frame(width: widths[index] * scale)
                }
            }
            .overlay(alignment: .leading) {
                if let x = nowOffset(widths: widths.map { $0 * scale }, gap: gap) {
                    // A knob in the text colour, ringed in the panel's colour so it reads on any segment.
                    Circle()
                        .fill(Theme.text)
                        .overlay(Circle().strokeBorder(Theme.panel, lineWidth: 2))
                        .frame(width: height + 4, height: height + 4)
                        .offset(x: x - (height + 4) / 2)
                }
            }
        }
        .frame(height: height)
    }

    private func segmentHue(_ segment: FocusSegment) -> FocusStyle.Hue {
        switch segment.kind {
        case .focus: hue
        case .plannedBreak: FocusStyle.breakHue
        case .unplannedBreak: FocusStyle.unplannedHue
        }
    }

    private func progress(_ segment: FocusSegment) -> CGFloat {
        guard let now else { return 0 }
        let length = segment.end.timeIntervalSince(segment.start)
        guard length > 0 else { return 1 }
        return CGFloat(min(1, max(0, now.timeIntervalSince(segment.start) / length)))
    }

    private func nowOffset(widths: [CGFloat], gap: CGFloat) -> CGFloat? {
        guard let now, let first = segments.first, let last = segments.last, now >= first.start, now <= last.end else { return nil }
        var x: CGFloat = 0
        for (index, segment) in segments.enumerated() {
            if now < segment.end || index == segments.count - 1 {
                return x + widths[index] * progress(segment)
            }
            x += widths[index] + gap
        }
        return nil
    }
}

/// Lays chips out in rows, wrapping to the next row when one is full.
struct FlowLayout: SwiftUI.Layout {  // qualified: Sail has its own `Layout`
    var spacing: CGFloat = Theme.Spacing.s

    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y + (row.height - size.height) / 2),
                                      proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row { var indices: [Int] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: LayoutSubviews) -> [Row] {
        var rows: [Row] = [Row()]
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if !rows[rows.count - 1].indices.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                let last = rows[rows.count - 1]
                rows.append(Row(y: last.y + last.height + spacing))
            }
            var row = rows[rows.count - 1]
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}

extension Browser {
    /// A binding into the open Start Focus sheet's draft.
    func focusDraft<Value>(_ keyPath: WritableKeyPath<FocusDraft, Value>) -> Binding<Value> {
        Binding(get: { (self.focusSetup ?? FocusDraft())[keyPath: keyPath] },
                set: { self.focusSetup?[keyPath: keyPath] = $0 })
    }
}

/// Set while drawing focus views into images for design review (SAIL_RENDER_FOCUS): AppKit-backed
/// controls (text fields) can't be drawn that way, so they show as plain text instead.
private struct FocusSnapshotKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var focusSnapshot: Bool {
        get { self[FocusSnapshotKey.self] }
        set { self[FocusSnapshotKey.self] = newValue }
    }
}

// MARK: - School palette for Focus views

extension Browser {
    /// The Space whose colours Focus uses: the one named "School", else the first with classes.
    var focusPaletteSpace: Space? {
        spaces.first { $0.name.trimmingCharacters(in: .whitespaces).lowercased() == "school" }
            ?? spaces.first { !$0.classes.isEmpty }
    }
}

/// Gives a Focus view the School Space's dye, so its keys, wells and panels match the School Space
/// wherever it appears (sidebar card, setup sheet, challenge, resting page, floating pill).
private struct FocusPaletteDye: ViewModifier {
    @Environment(Browser.self) private var browser

    func body(content: Content) -> some View {
        let _ = browser.settings.spaceTint      // redraw on a tint change
        let _ = browser.focusPaletteSpace?.colorHex  // ...and on the School colour changing
        let dye = FocusStyle.schoolDye
        let hasSchool = browser.focusPaletteSpace != nil
        content.transformEnvironment(\.spaceDye) { current in
            if hasSchool { current = dye }
        }
    }
}

extension View {
    /// The School Space's colours for a Focus view (PLAN.md §66).
    func focusPalette() -> some View { modifier(FocusPaletteDye()) }
}
