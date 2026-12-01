import SwiftUI
import AppKit

/// The focus timer floating over other apps while Sail isn't in front (inside Sail it's the
/// sidebar card instead). A small borderless panel that never takes focus from the app you're
/// in, on every Space and over full-screen apps. Drag it anywhere: it settles into the nearest
/// screen corner (the corner is saved; the screen is kept while Sail runs). Click it to come back
/// to Sail.
@MainActor
final class FocusPanel {
    let panel: NSPanel
    private weak var browser: Browser?
    private let hosting: NSHostingView<AnyView>
    /// The display it was last dropped on, so showing it again puts it back there (not on the main one).
    private var droppedOn: CGDirectDisplayID?

    init(browser: Browser) {
        self.browser = browser
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 180, height: 50),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.canHide = false  // ⌘H (Hide Sail) is the usual way to leave: keep floating then too
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Dragging is FocusPanelView's own (so it can tell a click from a drag and snap to a corner).
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        hosting = NSHostingView(rootView: AnyView(FocusPill().focusPalette().environment(browser)))
        let container = FocusPanelView()
        container.addSubview(hosting)
        panel.contentView = container
        container.onClick = {
            NSApp.activate()
            // A minimized window wouldn't come back by itself, leaving neither card nor timer.
            if let window = NSWindow.browser {
                if window.isMiniaturized { window.deminiaturize(nil) }
                window.makeKeyAndOrderFront(nil)
            }
        }
        container.onDragEnd = { [weak self] in self?.settleInNearestCorner() }
    }

    var isVisible: Bool { panel.isVisible }

    func show() {
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        if !panel.isVisible || panel.frame.size != size {
            let dropped = NSScreen.screens.first { $0.displayID != nil && $0.displayID == droppedOn }
            let screen = panel.isVisible ? (panel.screen ?? NSScreen.main) : (dropped ?? NSScreen.main)
            panel.setFrame(frame(for: browser?.settings.focusPanelCorner ?? .topRight, size: size, on: screen), display: true)
        }
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }

    func hide() {
        panel.orderOut(nil)
    }

    private func frame(for corner: FocusPanelCorner, size: CGSize, on screen: NSScreen?) -> NSRect {
        let area = (screen ?? NSScreen.screens.first)?.visibleFrame.insetBy(dx: 16, dy: 16) ?? .zero
        let x = corner == .topLeft || corner == .bottomLeft ? area.minX : area.maxX - size.width
        let y = corner == .bottomLeft || corner == .bottomRight ? area.minY : area.maxY - size.height
        return NSRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// After a drag: ease into the closest corner of the screen it was dropped on (no overshoot),
    /// and remember it.
    private func settleInNearestCorner() {
        let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? panel.screen ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        droppedOn = screen?.displayID
        let left = center.x < area.midX
        let bottom = center.y < area.midY
        let corner: FocusPanelCorner = bottom ? (left ? .bottomLeft : .bottomRight) : (left ? .topLeft : .topRight)
        if let browser, browser.settings.focusPanelCorner != corner {
            browser.settings.focusPanelCorner = corner
            browser.markDirty()
        }
        let target = frame(for: corner, size: panel.frame.size, on: screen)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.0)
            panel.animator().setFrame(target, display: true)
        }
    }
}

/// Takes every click on the panel: a click activates Sail, a drag moves the panel.
private final class FocusPanelView: NSView {
    var onClick: () -> Void = {}
    var onDragEnd: () -> Void = {}
    private var startMouse: CGPoint = .zero
    private var startOrigin: CGPoint = .zero
    private var dragged = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        startMouse = NSEvent.mouseLocation
        startOrigin = window?.frame.origin ?? .zero
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        let mouse = NSEvent.mouseLocation
        let dx = mouse.x - startMouse.x, dy = mouse.y - startMouse.y
        if !dragged, hypot(dx, dy) < 3 { return }
        dragged = true
        window?.setFrameOrigin(CGPoint(x: startOrigin.x + dx, y: startOrigin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        if dragged { onDragEnd() } else { onClick() }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }
}
