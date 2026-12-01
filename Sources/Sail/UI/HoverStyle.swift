import SwiftUI
import AppKit

/// Small buttons on the desk (Theme.swift): a key face shows faintly while the mouse is over them,
/// and the key sinks (darker) while pressed. Used by every small button so they feel like real targets.
struct HoverButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = Theme.Radius.key

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                ZStack {
                    HoverBackground(cornerRadius: cornerRadius)
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(configuration.isPressed ? Theme.keyPressed : Color.clear)
                }
            }
    }
}

extension ButtonStyle where Self == HoverButtonStyle {
    static var hover: HoverButtonStyle { HoverButtonStyle() }
}

/// Highlights itself while the mouse is over it. It's a small AppKit view because SwiftUI's own
/// hover state needs `@State`, which this toolchain doesn't have. It ignores clicks (they go to the
/// button), and redraws its color when switching between light and dark mode.
struct HoverBackground: NSViewRepresentable {
    var cornerRadius: CGFloat

    func makeNSView(context: Context) -> HoverView {
        let view = HoverView()
        view.cornerRadius = cornerRadius
        return view
    }

    func updateNSView(_ view: HoverView, context: Context) {
        view.cornerRadius = cornerRadius
    }

    final class HoverView: NSView {
        var cornerRadius: CGFloat = Theme.Radius.key { didSet { updateColor() } }
        private var hovering = false {
            didSet {
                guard hovering != oldValue else { return }
                Self.hoveredCount += hovering ? 1 : -1
                updateColor()
            }
        }

        /// How many of these buttons the mouse is over right now (0 or 1). Tab rows check it so a click
        /// on a row's own button (−, ✕, mute…) doesn't also select the row.
        private(set) static var hoveredCount = 0
        static var isAnyHovered: Bool { hoveredCount > 0 }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.cornerCurve = .continuous
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func mouseEntered(with event: NSEvent) { hovering = true }
        override func mouseExited(with event: NSEvent) { hovering = false }
        override func viewDidMoveToWindow() { if window == nil { hovering = false } }
        override func viewDidChangeEffectiveAppearance() { updateColor() }

        /// Clicks pass through to the SwiftUI button on top.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func updateColor() {
            layer?.cornerRadius = cornerRadius
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.backgroundColor = hovering ? Theme.Palette.hover.cgColor : NSColor.clear.cgColor
            }
        }
    }
}
