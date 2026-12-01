import AppKit
import SwiftUI

/// Text-grade versions of `Theme.mark`. `Theme.mark` is tuned for marks (icons, dots, rings) at
/// 3:1; text drawn in a Space colour, and white text on a Space-coloured key, need 4.5:1.
extension Theme {
    /// A Space colour as TEXT on the chrome's grounds (keys, panels, wells, trays, the desk):
    /// darkened in light mode, lifted in dark mode until it reaches 4.5:1 against the least
    /// favourable of those grounds.
    static func markText(_ color: Color, _ scheme: ColorScheme) -> Color {
        var (h, s, b) = MarkContrast.hsb(Theme.mark(color, scheme))
        if scheme == .dark {
            // Lightest ground in dark mode is the key face.
            let ground = MarkContrast.luminance(Theme.Palette.key, dark: true)
            for _ in 0..<40 where MarkContrast.ratio(MarkContrast.luminance(h, s, b), ground) < 4.5 {
                if b < 1 { b = min(1, b + 0.03) } else { s = max(0, s - 0.04) }
            }
        } else {
            // Darkest ground in light mode is the well.
            let ground = MarkContrast.luminance(Theme.Palette.well, dark: false)
            for _ in 0..<40 where MarkContrast.ratio(MarkContrast.luminance(h, s, b), ground) < 4.5 {
                b = max(0, b - 0.02)
            }
        }
        return Color(hue: h, saturation: s, brightness: b)
    }

    /// A Space colour as the FILL of a prominent key under white text: the light-mode mark,
    /// darkened until white on it reaches 4.5:1.
    static func markFill(_ color: Color) -> Color {
        var (h, s, b) = MarkContrast.hsb(Theme.mark(color, .light))
        for _ in 0..<40 where MarkContrast.ratio(1, MarkContrast.luminance(h, s, b)) < 4.5 {
            b = max(0, b - 0.02)
        }
        return Color(hue: h, saturation: s, brightness: b)
    }
}

private enum MarkContrast {
    static func hsb(_ color: Color) -> (CGFloat, CGFloat, CGFloat) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .gray
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return (h, s, b)
    }

    static func luminance(_ h: CGFloat, _ s: CGFloat, _ b: CGFloat) -> CGFloat {
        let ns = NSColor(hue: h, saturation: s, brightness: b, alpha: 1).usingColorSpace(.sRGB) ?? .gray
        return luminance(ns)
    }

    /// The relative luminance of a dynamic palette colour in the given appearance.
    static func luminance(_ dynamic: NSColor, dark: Bool) -> CGFloat {
        var result: CGFloat = 0
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
        appearance.performAsCurrentDrawingAppearance {
            result = luminance(dynamic.usingColorSpace(.sRGB) ?? .gray)
        }
        return result
    }

    static func luminance(_ ns: NSColor) -> CGFloat {
        func channel(_ c: CGFloat) -> CGFloat {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(ns.redComponent) + 0.7152 * channel(ns.greenComponent) + 0.0722 * channel(ns.blueComponent)
    }

    static func ratio(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}
