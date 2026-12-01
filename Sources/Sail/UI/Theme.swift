import SwiftUI
import AppKit

/// Sail's look, in one place (PLAN.md §66, "Keys"): the page is a sheet lying on a desk and the
/// chrome is the desk. Controls behave like keys: the selected tab stands up with a lit top edge and
/// a shadow under it, a pressed button sinks, fields are set into the surface. Colours are neutral
/// (no Space tint on the desk); a Space's colour only marks things (its Space-bar icon, toggles,
/// the class dot, toast icons). Dark mode first. Flat fills and small fixed shadows only: never a
/// blur material, and shadows go on a background shape, never on content (redraw cost, PLAN.md).
///
/// Every UI file takes its colours, fonts, radii, spacing and motion from here. Don't hard-code a
/// colour, a font size or a radius in a view; add a token if one is missing.
enum Theme {
    // MARK: Colours (dynamic: they follow light/dark in SwiftUI and in AppKit layers)

    /// Builds a colour that switches with the appearance.
    static func dynamic(dark: String, light: String) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        }
    }

    enum Palette {
        /// The desk: window, sidebar, Settings and other windows' ground.
        static let desk = Theme.dynamic(dark: "#19191A", light: "#F2F2F1")
        /// A key's face: the selected tab, raised buttons, the selected segment, chips.
        static let key = Theme.dynamic(dark: "#2C2C2E", light: "#FFFFFF")
        /// A key while pressed (it sinks: darker, no shadow).
        static let keyPressed = Theme.dynamic(dark: "#232324", light: "#EBEBE9")
        /// Set into the desk: the URL bar, text fields, segmented tracks, progress tracks.
        static let well = Theme.dynamic(dark: "#141415", light: "#E6E6E4")
        /// Raised panels that float over the desk or page: command bar, popovers, toasts, cards.
        static let panel = Theme.dynamic(dark: "#222223", light: "#FFFFFF")
        /// Grouped rows in Settings and list windows (a recessed tray).
        static let tray = Theme.dynamic(dark: "#1E1E1F", light: "#EAEAE8")
        /// Behind a web page that hasn't painted yet, and Sail's own pages (error, resting page).
        static let page = Theme.dynamic(dark: "#1E1E1F", light: "#FFFFFF")
        /// Hairline rules and outlines.
        static let hairline = Theme.dynamic(dark: "#2E2E30", light: "#DCDCDA")
        /// Text. Primary 14.6:1 on the desk (dark), 15.5:1 (light).
        static let text = Theme.dynamic(dark: "#ECEAE6", light: "#1A1A1B")
        /// Secondary text: 6.4:1 on the desk, 5.2:1 on a key (dark); 6.1:1 / 5.3:1 (light).
        static let textSecondary = Theme.dynamic(dark: "#9E9C98", light: "#5C5A57")
        /// Placeholders, disabled icons, decoration. ≥3:1 on the desk; never body text.
        static let textTertiary = Theme.dynamic(dark: "#76746F", light: "#86847F")
        /// Mouse-over fill on the desk (a key face appearing faintly).
        static let hover = Theme.dynamic(dark: "#242425", light: "#E8E8E6")
        /// Semantic colours, separate from any Space colour.
        static let warning = Theme.dynamic(dark: "#E3A443", light: "#9A5B00")
        static let danger = Theme.dynamic(dark: "#EE7468", light: "#B4372B")
        static let success = Theme.dynamic(dark: "#62C083", light: "#2B7D47")
    }

    static let desk = Color(nsColor: Palette.desk)
    static let key = Color(nsColor: Palette.key)
    static let keyPressed = Color(nsColor: Palette.keyPressed)
    static let well = Color(nsColor: Palette.well)
    static let panel = Color(nsColor: Palette.panel)
    static let tray = Color(nsColor: Palette.tray)
    static let page = Color(nsColor: Palette.page)
    static let hairline = Color(nsColor: Palette.hairline)
    static let text = Color(nsColor: Palette.text)
    static let textSecondary = Color(nsColor: Palette.textSecondary)
    static let textTertiary = Color(nsColor: Palette.textTertiary)
    static let hover = Color(nsColor: Palette.hover)
    static let warning = Color(nsColor: Palette.warning)
    static let danger = Color(nsColor: Palette.danger)
    static let success = Color(nsColor: Palette.success)

    /// A Space colour made safe to use as a mark (icon, dot, toggle) on the desk: lifted in dark
    /// mode, deepened in light mode, so a very dark or very pale Space colour still reads (≥3:1).
    static func mark(_ color: Color, _ scheme: ColorScheme) -> Color {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .gray
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        if scheme == .dark {
            return Color(hue: h, saturation: min(s, 0.62), brightness: max(b, 0.78))
        } else {
            return Color(hue: h, saturation: max(min(s, 0.85), 0.35), brightness: min(b, 0.62))
        }
    }

    // MARK: Type (system faces only: SF Pro, SF Pro Expanded for display, SF Mono for keycaps)

    enum Fonts {
        /// Big numbers and page titles: Memory's total, Screen Time's day, Settings and window titles,
        /// the Focus timer. SF Pro, expanded width, semibold, digits that don't jump.
        static func display(_ size: CGFloat = 22) -> Font {
            .system(size: size, weight: .semibold).width(.expanded).monospacedDigit()
        }
        /// Card and sheet headings (smaller than a page title).
        static let heading = Font.system(size: 15, weight: .semibold).width(.expanded)
        /// Sidebar rows, list rows, command bar results.
        static let row = Font.system(size: 13)
        static let rowEmphasis = Font.system(size: 13, weight: .medium)
        /// Body text in Settings, sheets and windows.
        static let body = Font.system(size: 13)
        /// The command bar's typing field.
        static let input = Font.system(size: 16)
        /// Second lines, counts, details.
        static let detail = Font.system(size: 11.5)
        /// Tiny labels: badges, timestamps.
        static let caption = Font.system(size: 11)
        /// Section labels ("PINNED", "TABS"): use `.sectionLabel()` rather than this alone.
        static let label = Font.system(size: 10, weight: .semibold).width(.expanded)
        /// Shortcut keycaps (⇧⌘T).
        static let keycap = Font.system(size: 10.5, weight: .medium, design: .monospaced)
    }

    // MARK: Icons (SF Symbols, regular weight, one colour)

    enum Icons {
        static let size: CGFloat = 13
        static let weight: Font.Weight = .regular
        static let font = Font.system(size: size, weight: weight)
        /// Small inline icons (lock in the URL bar, chevrons, badges).
        static let small = Font.system(size: 10, weight: .semibold)
        /// The frame an icon button's symbol sits in.
        static let button: CGFloat = 28
    }

    // MARK: Shape and spacing (4 pt grid)

    enum Radius {
        /// Keycaps, badges, favicons' tiles.
        static let small: CGFloat = 4
        /// Chips, segmented controls, small buttons.
        static let control: CGFloat = 6
        /// Rows (tabs), buttons, fields: a key.
        static let key: CGFloat = 7
        /// The page sheet, cards, popovers, toasts, Settings groups.
        static let panel: CGFloat = 10
        /// The command bar and other large floating sheets.
        static let sheet: CGFloat = 12
    }

    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 6
        static let m: CGFloat = 8
        static let l: CGFloat = 12
        static let xl: CGFloat = 16
        static let xxl: CGFloat = 24
        /// A sidebar or list row.
        static let rowHeight: CGFloat = 30
    }

    // MARK: Motion (no springs or bounces; nothing moves under Reduce Motion)

    enum Motion {
        static var reduce: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        /// Hover fills: 120 ms.
        static var hover: Animation? { reduce ? nil : .easeOut(duration: 0.12) }
        /// A key going down or coming up: 90 ms.
        static var press: Animation? { reduce ? nil : .easeOut(duration: 0.09) }
        /// Things appearing and leaving (toasts, the command bar, rows): 200 ms.
        static var enter: Animation? { reduce ? nil : .easeOut(duration: 0.2) }
        /// Switching Spaces: 220 ms.
        static var space: Animation? { reduce ? nil : .easeOut(duration: 0.22) }
        /// Fades only under Reduce Motion (sliding transitions become opacity).
        static func slide(_ edge: Edge) -> AnyTransition {
            reduce ? .opacity : .move(edge: edge).combined(with: .opacity)
        }
    }
}

// MARK: - Surfaces

/// A key face: `raised` stands up from the desk (lit top edge, shadow under it); not raised is flat
/// (a key at rest that isn't selected shows nothing). `pressed` sinks it.
struct KeySurface: View {
    var raised = true
    var pressed = false
    var radius: CGFloat = Theme.Radius.key
    var fill: Color? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if pressed {
            shape.fill(Theme.keyPressed)
        } else if raised {
            let dark = scheme == .dark
            shape
                .fill(fill ?? Theme.key)
                .overlay {
                    // The lit top edge (dark) or a hairline rim (light).
                    shape.strokeBorder(
                        LinearGradient(colors: dark ? [Color.white.opacity(0.10), Color.white.opacity(0.0)]
                                                    : [Color.black.opacity(0.05), Color.black.opacity(0.09)],
                                       startPoint: .top, endPoint: .bottom),
                        lineWidth: dark ? 1 : 0.5)
                }
                .shadow(color: .black.opacity(dark ? 0.55 : 0.13), radius: 0, y: 1)
                .shadow(color: .black.opacity(dark ? 0.22 : 0.06), radius: 2, y: 1)
        }
    }
}

/// Set into the desk: a well with a soft inner shadow along its top edge.
struct WellSurface: View {
    var radius: CGFloat = Theme.Radius.key
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Theme.well.shadow(.inner(color: .black.opacity(scheme == .dark ? 0.55 : 0.12), radius: 1.5, y: 1)))
    }
}

/// A raised panel floating over the desk or page (command bar, popovers, toasts, cards).
struct PanelSurface: View {
    var radius: CGFloat = Theme.Radius.panel
    /// How far it floats: 0 sits on the desk (a card), 1 hovers (a toast), 2 floats high (command bar).
    var elevation = 1
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(Theme.panel)
            .overlay {
                shape.strokeBorder(dark ? Color.white.opacity(0.07) : Color.black.opacity(0.08), lineWidth: dark ? 1 : 0.5)
            }
            .shadow(color: .black.opacity(dark ? 0.5 : 0.12), radius: elevation == 0 ? 0 : 1, y: elevation == 0 ? 1 : 1)
            .shadow(color: .black.opacity(elevation == 0 ? 0 : (dark ? 0.4 : 0.14)),
                    radius: elevation >= 2 ? 24 : 8, y: elevation >= 2 ? 12 : 3)
    }
}

/// A recessed tray holding grouped rows (Settings sections, list windows).
struct TraySurface: View {
    var radius: CGFloat = Theme.Radius.panel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Theme.tray.shadow(.inner(color: .black.opacity(scheme == .dark ? 0.45 : 0.08), radius: 1.5, y: 1)))
    }
}

extension View {
    /// "PINNED", "TABS": small, wide capitals, tracked, secondary colour.
    func sectionLabel() -> some View {
        self.font(Theme.Fonts.label)
            .textCase(.uppercase)
            .tracking(0.7)
            .foregroundStyle(Theme.textSecondary)
    }

    /// A raised key behind this view (selected tab, raised button, selected chip).
    func keySurface(raised: Bool = true, pressed: Bool = false, radius: CGFloat = Theme.Radius.key) -> some View {
        background { KeySurface(raised: raised, pressed: pressed, radius: radius) }
    }

    /// A well behind this view (URL bar, fields, tracks).
    func wellSurface(radius: CGFloat = Theme.Radius.key) -> some View {
        background { WellSurface(radius: radius) }
    }

    /// A floating panel behind this view.
    func panelSurface(radius: CGFloat = Theme.Radius.panel, elevation: Int = 1) -> some View {
        background { PanelSurface(radius: radius, elevation: elevation) }
    }

    /// A recessed tray behind this view.
    func traySurface(radius: CGFloat = Theme.Radius.panel) -> some View {
        background { TraySurface(radius: radius) }
    }
}

/// A shortcut shown as a keycap ("⇧⌘T").
struct Keycap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.Fonts.keycap)
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .keySurface(radius: Theme.Radius.small)
    }
}

// MARK: - Button styles

/// A button that is a key: raised at rest, sinks while pressed. For real actions ("Make Default…",
/// "Sleep All Background"). `prominent` fills it with the given colour (one per view at most).
struct KeyButtonStyle: ButtonStyle {
    var prominent: Color? = nil
    var radius: CGFloat = Theme.Radius.key
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Fonts.rowEmphasis)
            .foregroundStyle(prominent == nil ? Theme.text : Color.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 26)
            .background {
                KeySurface(raised: true, pressed: configuration.isPressed, radius: radius, fill: prominent)
            }
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .animation(Theme.Motion.press, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == KeyButtonStyle {
    static var key: KeyButtonStyle { KeyButtonStyle() }
    static func key(prominent: Color) -> KeyButtonStyle { KeyButtonStyle(prominent: prominent) }
}

extension NSColor {
    /// "#RRGGBB" → sRGB NSColor (gray if invalid).
    convenience init(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let value = UInt32(digits, radix: 16) ?? 0x808080
        self.init(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}
