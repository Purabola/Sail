import SwiftUI
import AppKit

/// Sail's look, in one place (PLAN.md §66, "Keys"): the page is a sheet lying on a desk and the
/// chrome is the desk. Controls behave like keys: the selected tab stands up with a lit top edge and
/// a shadow under it, a pressed button sinks, fields are set into the surface. Colours are near-neutral:
/// the browser window takes a faint wash of the current Space's hue (SpaceDye); beyond that a
/// Space's colour only marks things (its Space-bar icon, toggles,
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

    /// Every colour, resolved from the palette (defaults below, or the owner's own colours from
    /// Settings › General › Colours, kept in ThemeStore). Reading one inside a view's body makes the
    /// view redraw when the palette changes.
    enum Palette {
        static var desk: NSColor { ThemeStore.shared.color(.desk) }
        static var key: NSColor { ThemeStore.shared.color(.key) }
        static var keyPressed: NSColor { ThemeStore.shared.color(.keyPressed) }
        static var well: NSColor { ThemeStore.shared.color(.well) }
        static var panel: NSColor { ThemeStore.shared.color(.panel) }
        static var tray: NSColor { ThemeStore.shared.color(.tray) }
        static var page: NSColor { ThemeStore.shared.color(.page) }
        static var hairline: NSColor { ThemeStore.shared.color(.hairline) }
        static var text: NSColor { ThemeStore.shared.color(.text) }
        static var textSecondary: NSColor { ThemeStore.shared.color(.textSecondary) }
        static var textTertiary: NSColor { ThemeStore.shared.color(.textTertiary) }
        static var hover: NSColor { ThemeStore.shared.color(.hover) }
        /// Semantic colours, separate from any Space colour (not customizable: they carry meaning).
        static let warning = Theme.dynamic(dark: "#E3A443", light: "#9A5B00")
        static let danger = Theme.dynamic(dark: "#EE7468", light: "#B4372B")
        static let success = Theme.dynamic(dark: "#62C083", light: "#2B7D47")
    }

    static var desk: Color { Color(nsColor: Palette.desk) }
    static var key: Color { Color(nsColor: Palette.key) }
    static var keyPressed: Color { Color(nsColor: Palette.keyPressed) }
    static var well: Color { Color(nsColor: Palette.well) }
    static var panel: Color { Color(nsColor: Palette.panel) }
    static var tray: Color { Color(nsColor: Palette.tray) }
    static var page: Color { Color(nsColor: Palette.page) }
    static var hairline: Color { Color(nsColor: Palette.hairline) }
    static var text: Color { Color(nsColor: Palette.text) }
    static var textSecondary: Color { Color(nsColor: Palette.textSecondary) }
    static var textTertiary: Color { Color(nsColor: Palette.textTertiary) }
    static var hover: Color { Color(nsColor: Palette.hover) }
    static let warning = Color(nsColor: Palette.warning)
    static let danger = Color(nsColor: Palette.danger)
    static let success = Color(nsColor: Palette.success)

    /// A Space colour made safe to use as a mark (icon, dot, toggle) on the desk: lifted in dark
    /// mode, deepened in light mode, so a very dark or very pale Space colour still reads (≥3:1).
    static func mark(_ color: Color, _ scheme: ColorScheme) -> Color {
        // The owner's own accent (Settings › Colours) replaces Space colours as marks.
        if let accent = ThemeStore.shared.accent(dark: scheme == .dark) { return Color(nsColor: accent) }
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

// MARK: - Space dye (PLAN.md §66: a little of the "Dyed" direction)

/// The current Space's colour, worked gently into the main window's chrome: the desk, keys, wells,
/// panels and trays take a faint wash of the Space's hue at the same depth as the neutral tokens, so
/// contrast stays where Theme.swift measured it. Only the browser window sets it (BrowserView);
/// Settings and the other windows stay neutral. Without it every surface uses the neutral tokens.
struct SpaceDye: Equatable {
    let hue: Double
    /// The Space colour's own saturation (0–1), so a grey Space stays grey.
    let strength: Double

    /// `amount` is the Space tint setting (Off 0, Soft 0.5, Medium 1, Strong 1.7).
    init(_ color: Color, amount: Double = 1) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .gray
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        hue = Double(h)
        strength = Double(min(1, s * 1.15)) * amount
    }

    /// Saturation and brightness per surface (dark, light). Brightness matches the neutral token's
    /// own (desk #19191A ≈ 0.10, key #2C2C2E ≈ 0.18 …), so only the hue changes.
    private func tone(_ dark: (s: Double, b: Double), _ light: (s: Double, b: Double), _ scheme: ColorScheme) -> Color {
        let t = scheme == .dark ? dark : light
        return Color(hue: hue, saturation: min(1, t.s * strength), brightness: t.b)
    }

    func desk(_ scheme: ColorScheme) -> Color { tone((0.26, 0.108), (0.075, 0.948), scheme) }
    func key(_ scheme: ColorScheme) -> Color { tone((0.15, 0.188), (0.012, 1.0), scheme) }
    func keyPressed(_ scheme: ColorScheme) -> Color { tone((0.18, 0.142), (0.06, 0.915), scheme) }
    func well(_ scheme: ColorScheme) -> Color { tone((0.24, 0.085), (0.085, 0.900), scheme) }
    func panel(_ scheme: ColorScheme) -> Color { tone((0.15, 0.140), (0.012, 1.0), scheme) }
    func tray(_ scheme: ColorScheme) -> Color { tone((0.22, 0.125), (0.08, 0.918), scheme) }
    func hairline(_ scheme: ColorScheme) -> Color { tone((0.18, 0.195), (0.07, 0.855), scheme) }
}

private struct SpaceDyeKey: EnvironmentKey {
    static let defaultValue: SpaceDye? = nil
}

extension EnvironmentValues {
    /// Set by the browser window to the current Space's dye; nil elsewhere (neutral).
    var spaceDye: SpaceDye? {
        get { self[SpaceDyeKey.self] }
        set { self[SpaceDyeKey.self] = newValue }
    }
}

extension Theme {
    /// The desk under the current dye (neutral without one).
    static func desk(_ dye: SpaceDye?, _ scheme: ColorScheme) -> Color { dye?.desk(scheme) ?? Theme.desk }
    static func key(_ dye: SpaceDye?, _ scheme: ColorScheme) -> Color { dye?.key(scheme) ?? Theme.key }
    static func keyPressed(_ dye: SpaceDye?, _ scheme: ColorScheme) -> Color { dye?.keyPressed(scheme) ?? Theme.keyPressed }
    static func well(_ dye: SpaceDye?, _ scheme: ColorScheme) -> Color { dye?.well(scheme) ?? Theme.well }
    static func panel(_ dye: SpaceDye?, _ scheme: ColorScheme) -> Color { dye?.panel(scheme) ?? Theme.panel }
    static func tray(_ dye: SpaceDye?, _ scheme: ColorScheme) -> Color { dye?.tray(scheme) ?? Theme.tray }
    static func hairline(_ dye: SpaceDye?, _ scheme: ColorScheme) -> Color { dye?.hairline(scheme) ?? Theme.hairline }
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
    @Environment(\.spaceDye) private var dye

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if pressed {
            shape.fill(Theme.keyPressed(dye, scheme))
        } else if raised {
            let dark = scheme == .dark
            shape
                .fill(fill ?? Theme.key(dye, scheme))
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
    @Environment(\.spaceDye) private var dye

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Theme.well(dye, scheme).shadow(.inner(color: .black.opacity(scheme == .dark ? 0.55 : 0.12), radius: 1.5, y: 1)))
    }
}

/// A raised panel floating over the desk or page (command bar, popovers, toasts, cards).
struct PanelSurface: View {
    var radius: CGFloat = Theme.Radius.panel
    /// How far it floats: 0 sits on the desk (a card), 1 hovers (a toast), 2 floats high (command bar).
    var elevation = 1
    @Environment(\.colorScheme) private var scheme
    @Environment(\.spaceDye) private var dye

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(Theme.panel(dye, scheme))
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
    @Environment(\.spaceDye) private var dye

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Theme.tray(dye, scheme).shadow(.inner(color: .black.opacity(scheme == .dark ? 0.45 : 0.08), radius: 1.5, y: 1)))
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

// MARK: - Custom palette

/// The colours the owner can change (Settings › General › Colours), each separately for dark and light.
enum PaletteToken: String, CaseIterable, Codable {
    case desk, key, well, hairline, text, textSecondary, accent
    // Derived from the ones above (not shown in Settings).
    case keyPressed, panel, tray, page, textTertiary, hover

    static let editable: [PaletteToken] = [.desk, .key, .well, .hairline, .text, .textSecondary, .accent]

    var name: String {
        switch self {
        case .desk: "Background"
        case .key: "Keys and selection"
        case .well: "Fields"
        case .hairline: "Lines"
        case .text: "Text"
        case .textSecondary: "Secondary text"
        case .accent: "Accent"
        default: rawValue
        }
    }

    /// Sail's own colours (Keys in Still's palette). Accent has none: Space colours are used.
    var defaults: (dark: String, light: String)? {
        switch self {
        case .desk: ("#19191A", "#F2F2F1")
        case .key: ("#2C2C2E", "#FFFFFF")
        case .keyPressed: ("#232324", "#EBEBE9")
        case .well: ("#141415", "#E6E6E4")
        case .panel: ("#222223", "#FFFFFF")
        case .tray: ("#1E1E1F", "#EAEAE8")
        case .page: ("#1E1E1F", "#FFFFFF")
        case .hairline: ("#2E2E30", "#DCDCDA")
        case .text: ("#ECEAE6", "#1A1A1B")
        case .textSecondary: ("#9E9C98", "#5C5A57")
        case .textTertiary: ("#76746F", "#86847F")
        case .hover: ("#242425", "#E8E8E6")
        case .accent: nil
        }
    }
}

/// The owner's colours, by token name, as "#RRGGBB". Empty means Sail's own palette. Saved in Settings.
struct CustomPalette: Codable, Equatable {
    var dark: [String: String] = [:]
    var light: [String: String] = [:]

    func hex(_ token: PaletteToken, dark isDark: Bool) -> String? { (isDark ? dark : light)[token.rawValue] }
    mutating func set(_ token: PaletteToken, dark isDark: Bool, _ hex: String?) {
        if isDark { dark[token.rawValue] = hex } else { light[token.rawValue] = hex }
    }
    var isEmpty: Bool { dark.isEmpty && light.isEmpty }
}

/// Holds the current palette for Theme. Browser sets it from Settings at launch and Settings › Colours
/// updates it; views that read a colour redraw when it changes (Observation).
@Observable
final class ThemeStore {
    nonisolated(unsafe) static let shared = ThemeStore()

    var palette = CustomPalette() {
        didSet { if palette != oldValue { cache.removeAll() } }
    }
    @ObservationIgnored private var cache: [PaletteToken: NSColor] = [:]

    /// A dynamic colour for `token` (follows light/dark), built from the palette.
    func color(_ token: PaletteToken) -> NSColor {
        _ = palette  // tracked: a view reading this redraws when the palette changes
        if let cached = cache[token] { return cached }
        let darkHex = resolve(token, dark: true), lightHex = resolve(token, dark: false)
        let color = Theme.dynamic(dark: darkHex, light: lightHex)
        cache[token] = color
        return color
    }

    /// The owner's accent for this appearance, or nil to use Space colours.
    func accent(dark isDark: Bool) -> NSColor? {
        palette.hex(.accent, dark: isDark).map { NSColor(hex: $0) }
    }

    /// The hex for a token: the owner's, else derived from the owner's base colours, else Sail's.
    func resolve(_ token: PaletteToken, dark isDark: Bool) -> String {
        if let own = palette.hex(token, dark: isDark) { return own }
        let fallback = token.defaults.map { isDark ? $0.dark : $0.light } ?? "#808080"
        // Derived tones follow the desk and key when either was changed, at the same spacing as
        // Sail's own palette (so the defaults come out unchanged).
        let custom = (isDark ? palette.dark : palette.light)
        let baseChanged = custom[PaletteToken.desk.rawValue] != nil || custom[PaletteToken.key.rawValue] != nil
        func base(_ t: PaletteToken) -> String { resolve(t, dark: isDark) }
        switch token {
        case .keyPressed, .panel, .tray, .hover, .page:
            guard baseChanged else { return fallback }
            let f: Double = isDark
                ? [.keyPressed: 0.53, .panel: 0.47, .tray: 0.26, .hover: 0.58, .page: 0.26][token]!
                : [.keyPressed: -0.54, .panel: 1.0, .tray: -0.62, .hover: -0.77, .page: 1.0][token]!
            return Self.mix(base(.desk), base(.key), f)
        case .textTertiary:
            guard custom[PaletteToken.textSecondary.rawValue] != nil || custom[PaletteToken.desk.rawValue] != nil else { return fallback }
            return Self.mix(base(.textSecondary), base(.desk), 0.35)
        default:
            return fallback
        }
    }

    /// a + f·(b − a) per sRGB channel, clamped.
    static func mix(_ a: String, _ b: String, _ f: Double) -> String {
        let ca = NSColor(hex: a), cb = NSColor(hex: b)
        func ch(_ x: CGFloat, _ y: CGFloat) -> Int { Int((max(0, min(1, Double(x) + f * Double(y - x))) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", ch(ca.redComponent, cb.redComponent),
                      ch(ca.greenComponent, cb.greenComponent), ch(ca.blueComponent, cb.blueComponent))
    }

    /// "#RRGGBB" for any colour (sRGB).
    static func hex(_ color: Color) -> String {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .gray
        return String(format: "#%02X%02X%02X", Int((ns.redComponent * 255).rounded()),
                      Int((ns.greenComponent * 255).rounded()), Int((ns.blueComponent * 255).rounded()))
    }

    /// WCAG contrast between two "#RRGGBB" colours.
    static func contrast(_ a: String, _ b: String) -> Double {
        func lum(_ hex: String) -> Double {
            let c = NSColor(hex: hex)
            func f(_ v: CGFloat) -> Double { let x = Double(v); return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(c.redComponent) + 0.7152 * f(c.greenComponent) + 0.0722 * f(c.blueComponent)
        }
        let (x, y) = (lum(a), lum(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
