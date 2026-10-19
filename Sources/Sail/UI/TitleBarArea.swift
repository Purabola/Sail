import SwiftUI
import AppKit

/// Stands in for the hidden title bar in empty spots at the top of the window: drag to move the
/// window, double-click to do what System Settings says ("Double-click a window's title bar to"):
/// Fill (the default here), Zoom, Minimize, or nothing.
struct TitleBarArea: NSViewRepresentable {
    func makeNSView(context: Context) -> AreaView { AreaView() }
    func updateNSView(_ view: AreaView, context: Context) {}

    final class AreaView: NSView {
        /// Window frames from before "Fill", so a second double-click puts the window back.
        private static var framesBeforeFill: [Int: NSRect] = [:]

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                Self.titleBarDoubleClick(window)
            } else {
                window.performDrag(with: event)
            }
        }

        static func titleBarDoubleClick(_ window: NSWindow) {
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize": window.miniaturize(nil)
            case "None": break
            case "Maximize": window.zoom(nil)
            default: toggleFill(window)  // "Fill", or not set
            }
        }

        /// Fill: the window takes the whole screen (minus menu bar and Dock); again restores it.
        private static func toggleFill(_ window: NSWindow) {
            guard let screen = window.screen else { return }
            let fill = screen.visibleFrame
            let key = window.windowNumber
            if abs(window.frame.width - fill.width) < 2, abs(window.frame.height - fill.height) < 2,
               let previous = framesBeforeFill[key] {
                window.setFrame(previous, display: true, animate: true)
                framesBeforeFill[key] = nil
            } else {
                framesBeforeFill[key] = window.frame
                window.setFrame(fill, display: true, animate: true)
            }
        }
    }
}
