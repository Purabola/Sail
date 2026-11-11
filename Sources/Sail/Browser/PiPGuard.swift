import AppKit
import ObjectiveC

/// Keeps WebKit's picture in picture from crashing Sail (PLAN.md section 56).
///
/// When a page drops its video out of picture in picture without animating (YouTube swapping
/// videos, an element removed, the page closing), WebKit calls `-[WebVideoPresentationInterfaceMacObjC
/// exitPIP]`. If its PiP state still says "entered" (2) while the video view is no longer presented
/// by the PiP view controller (an enter and exit that crossed, e.g. Sail toggling on, off, on
/// within 300 ms), it calls `-[NSViewController dismissViewController:]` on a view controller
/// that isn't presented, AppKit's assertion throws, and the app aborts (Sail-2026-11-10-211952.ips).
///
/// The guard checks that case first. When the video view isn't presented, nothing is on screen to
/// dismiss: it marks the PiP as closing (3) and tells WebKit it closed (`pipDidClose:`, the same
/// callback the PiP window sends when it goes away), so the page gets its video back inline.
/// Every other exit goes to WebKit unchanged. If WebKit's layout ever changes (class, method or
/// ivars missing), the guard isn't installed and WebKit runs as it is.
enum PiPGuard {
    /// Times the guard stepped in (self-test and diagnostics).
    @MainActor static var repairs = 0
    private(set) static var installed = false

    private static let enteredState: Int32 = 2
    private static let exitingState: Int32 = 3

    /// Installs once; safe to call often.
    static func install() { _ = installOnce }

    private static let installOnce: Void = {
        guard let cls = NSClassFromString("WebVideoPresentationInterfaceMacObjC"),
              let method = class_getInstanceMethod(cls, Selector(("exitPIP"))),
              let stateIvar = class_getInstanceVariable(cls, "_pipState"),
              let pipIvar = class_getInstanceVariable(cls, "_pipViewController"),
              let containerIvar = class_getInstanceVariable(cls, "_videoViewContainerController"),
              cls.instancesRespond(to: Selector(("pipDidClose:"))) else {
            print("[pip] WebKit's picture-in-picture layout changed; exit guard not installed")
            return
        }
        typealias Exit = @convention(c) (AnyObject, Selector) -> Void
        typealias DidClose = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Exit.self)
        let stateOffset = ivar_getOffset(stateIvar)
        let pipOffset = ivar_getOffset(pipIvar)
        let containerOffset = ivar_getOffset(containerIvar)
        let block: @convention(block) (AnyObject) -> Void = { object in
            let base = Unmanaged.passUnretained(object).toOpaque()
            let state = base.load(fromByteOffset: stateOffset, as: Int32.self)
            // RetainPtr<T> is one object pointer.
            let pip = base.load(fromByteOffset: pipOffset, as: UnsafeRawPointer?.self)
                .map { Unmanaged<NSViewController>.fromOpaque($0).takeUnretainedValue() }
            let container = base.load(fromByteOffset: containerOffset, as: UnsafeRawPointer?.self)
                .map { Unmanaged<NSViewController>.fromOpaque($0).takeUnretainedValue() }
            let stale = MainActor.assumeIsolated {
                state == enteredState && pip != nil && container != nil && container?.presentingViewController !== pip
            }
            guard stale else { return original(object, Selector(("exitPIP"))) }
            MainActor.assumeIsolated {
                repairs += 1
                FullscreenDiagnostics.shared.note("[repair] picture in picture: WebKit was leaving a PiP whose video view wasn't presented (would have crashed); told WebKit it closed instead")
            }
            base.storeBytes(of: exitingState, toByteOffset: stateOffset, as: Int32.self)
            let didClose = Selector(("pipDidClose:"))
            if let close = class_getMethodImplementation(type(of: object), didClose) {
                unsafeBitCast(close, to: DidClose.self)(object, didClose, pip)
            }
        }
        // Remember which interface objects enter picture in picture (for the self-test).
        if let enter = class_getInstanceMethod(cls, Selector(("enterPIP"))) {
            let originalEnter = unsafeBitCast(method_getImplementation(enter), to: Exit.self)
            let enterBlock: @convention(block) (AnyObject) -> Void = { object in
                MainActor.assumeIsolated { entered.add(object) }
                originalEnter(object, Selector(("enterPIP")))
            }
            method_setImplementation(enter, imp_implementationWithBlock(enterBlock))
        }
        // Self-test only: SAIL_PIP_NO_GUARD=1 leaves WebKit's exit as it is (shows the crash it prevents).
        if ProcessInfo.processInfo.environment["SAIL_PIP_NO_GUARD"] != nil { return }
        method_setImplementation(method, imp_implementationWithBlock(block))
        installed = true
    }()

    /// Self-test only: reproduces the crash's state on a video that is in picture in picture.
    /// WebKit's video-view controller is swapped for one the PiP view controller never presented,
    /// so WebKit's next exit dismisses a view controller that isn't presented (the assertion).
    /// Returns a closure that puts WebKit's own controller back, or nil if no PiP was found.
    @MainActor static func testMakeStale() -> (() -> Void)? {
        guard let cls = NSClassFromString("WebVideoPresentationInterfaceMacObjC"),
              let containerIvar = class_getInstanceVariable(cls, "_videoViewContainerController"),
              healthyController() != nil, let controller = healthyController() else { return nil }
        let base = Unmanaged.passUnretained(controller).toOpaque()
        let offset = ivar_getOffset(containerIvar)
        guard let original = base.load(fromByteOffset: offset, as: UnsafeRawPointer?.self) else { return nil }
        let stand = Unmanaged.passRetained(NSViewController())  // WebKit's RetainPtr holds +1
        base.storeBytes(of: UnsafeRawPointer(stand.toOpaque()), toByteOffset: offset, as: UnsafeRawPointer?.self)
        return { [controller] in
            let here = Unmanaged.passUnretained(controller).toOpaque()
            if here.load(fromByteOffset: offset, as: UnsafeRawPointer?.self) == UnsafeRawPointer(stand.toOpaque()) {
                here.storeBytes(of: original, toByteOffset: offset, as: UnsafeRawPointer?.self)
                stand.release()
            }
        }
    }

    @MainActor private static func healthyController() -> AnyObject? {
        guard let cls = NSClassFromString("WebVideoPresentationInterfaceMacObjC"),
              let stateIvar = class_getInstanceVariable(cls, "_pipState"),
              let pipIvar = class_getInstanceVariable(cls, "_pipViewController"),
              let containerIvar = class_getInstanceVariable(cls, "_videoViewContainerController") else { return nil }
        return livePiPControllers().first { controller in
            let base = Unmanaged.passUnretained(controller).toOpaque()
            guard base.load(fromByteOffset: ivar_getOffset(stateIvar), as: Int32.self) == enteredState,
                  let pip = base.load(fromByteOffset: ivar_getOffset(pipIvar), as: UnsafeRawPointer?.self),
                  let container = base.load(fromByteOffset: ivar_getOffset(containerIvar), as: UnsafeRawPointer?.self) else { return false }
            return Unmanaged<NSViewController>.fromOpaque(container).takeUnretainedValue().presentingViewController
                === Unmanaged<NSViewController>.fromOpaque(pip).takeUnretainedValue()
        }
    }

    /// Self-test only: whether the live PiP's video view is presented the way WebKit expects.
    @MainActor static func testHealthy() -> Bool? {
        guard let cls = NSClassFromString("WebVideoPresentationInterfaceMacObjC"),
              let stateIvar = class_getInstanceVariable(cls, "_pipState"),
              let pipIvar = class_getInstanceVariable(cls, "_pipViewController"),
              let containerIvar = class_getInstanceVariable(cls, "_videoViewContainerController") else { return nil }
        for controller in livePiPControllers() {
            let base = Unmanaged.passUnretained(controller).toOpaque()
            guard base.load(fromByteOffset: ivar_getOffset(stateIvar), as: Int32.self) == enteredState,
                  let pip = base.load(fromByteOffset: ivar_getOffset(pipIvar), as: UnsafeRawPointer?.self),
                  let container = base.load(fromByteOffset: ivar_getOffset(containerIvar), as: UnsafeRawPointer?.self) else { continue }
            return Unmanaged<NSViewController>.fromOpaque(container).takeUnretainedValue().presentingViewController
                === Unmanaged<NSViewController>.fromOpaque(pip).takeUnretainedValue()
        }
        return nil
    }

    /// WebKit's PiP interface objects that entered picture in picture (recorded by the enter hook).
    @MainActor private static func livePiPControllers() -> [AnyObject] {
        entered.allObjects
    }
    @MainActor private static let entered = NSHashTable<AnyObject>.weakObjects()
}
