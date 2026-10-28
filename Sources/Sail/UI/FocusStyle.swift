import SwiftUI

/// Focus mode's look, in one place: soft pastels (a colour per task), rounded type, chunky rounded
/// shapes, gentle springs. Calm on purpose: no harsh red anywhere.
enum FocusStyle {
    /// A pastel hue: `soft` for fills, `deep` for text, bars and buttons on a light background.
    struct Hue: Equatable {
        let soft: Color
        let deep: Color

        /// Card and chip backgrounds: a pastel wash in light mode; in dark mode the same hue,
        /// quieter, so it glows rather than shouts.
        func fill(_ scheme: ColorScheme) -> Color { scheme == .dark ? deep.opacity(0.3) : soft.opacity(0.62) }
        /// Bars, rings, the big button.
        func accent(_ scheme: ColorScheme) -> Color { scheme == .dark ? soft : deep }
        /// Text or icons on an `accent` background.
        func onAccent(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color.black.opacity(0.82) : .white }
        /// The not-yet part of a bar.
        func track(_ scheme: ColorScheme) -> Color { scheme == .dark ? soft.opacity(0.22) : deep.opacity(0.16) }
    }

    static let lavender = Hue(soft: Color(hex: "#D2C8FB"), deep: Color(hex: "#7158DB"))
    static let mint = Hue(soft: Color(hex: "#BCEBD5"), deep: Color(hex: "#2A9268"))
    static let peach = Hue(soft: Color(hex: "#FFD5BC"), deep: Color(hex: "#CF6A30"))
    static let sky = Hue(soft: Color(hex: "#C5DFFC"), deep: Color(hex: "#2F78C8"))
    static let butter = Hue(soft: Color(hex: "#FBE6A9"), deep: Color(hex: "#A87D0C"))
    static let rose = Hue(soft: Color(hex: "#F9CBD6"), deep: Color(hex: "#C25A79"))

    /// Breaks are always mint; unplanned breaks butter. Tasks get one of the others.
    static let breakHue = mint
    static let unplannedHue = butter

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
        if let hue = iconHues[icon] { return hue }
        let hues = [lavender, peach, sky, butter, rose]
        let sum = icon.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return hues[abs(sum) % hues.count]
    }

    static let durationChoices = [25, 45, 60, 90]
    static let breakChoices = [0, 25, 45, 60]
    static let breakLengths = [5, 10, 15]

    static let spring = Animation.spring(response: 0.4, dampingFraction: 0.8)

    /// Raised card surfaces (the setup sheet, the floating timer).
    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: "#26262B") : Color(hex: "#FFFFFF")
    }
    /// Small round buttons and badges sitting on a tinted card.
    static func onTint(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.1) : Color.white.opacity(0.78)
    }
    /// Quiet background for fields and unselected chips.
    static func well(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.045)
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

/// Focus buttons: pure SwiftUI (so they render anywhere), a soft press.
struct FocusPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// A rounded choice chip ("25 min", "Every 45").
struct FocusChip: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let selected: Bool
    var hue = FocusStyle.lavender
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: selected ? .semibold : .medium, design: .rounded))
                .foregroundStyle(selected ? hue.onAccent(scheme) : Color.primary.opacity(0.8))
                .padding(.horizontal, 13)
                .frame(height: 30)
                .background(selected ? hue.accent(scheme) : FocusStyle.well(scheme), in: Capsule())
        }
        .buttonStyle(FocusPressStyle())
    }
}

/// The session as a row of rounded segments: focus blocks in the task's colour, planned breaks in
/// mint, unplanned ones in butter. Done time is solid, what's left is a soft track, and a dot marks now.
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
            HStack(spacing: gap) {
                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                    let color = segmentHue(segment)
                    let done = progress(segment)
                    ZStack(alignment: .leading) {
                        Capsule().fill(planned ? color.accent(scheme).opacity(segment.kind == .focus ? 0.8 : 0.65) : color.track(scheme))
                        Capsule().fill(color.accent(scheme))
                            .frame(width: widths[index] * scale * done)
                            .opacity(done > 0 ? 1 : 0)
                    }
                    .frame(width: widths[index] * scale)
                }
            }
            .overlay(alignment: .leading) {
                if let x = nowOffset(widths: widths.map { $0 * scale }, gap: gap) {
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().stroke(Color.black.opacity(0.18), lineWidth: 0.5))
                        .frame(width: height + 4, height: height + 4)
                        .shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5)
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
    var spacing: CGFloat = 6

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
