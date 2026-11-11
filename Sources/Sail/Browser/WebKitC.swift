import Foundation
import WebKit

/// WebKit's C API (WKContext, WKNotificationManager, WKGeolocationManager…), for what WKWebView
/// has no Objective-C API for on macOS: delivering website notifications and giving pages a
/// location. These functions are exported by WebKit.framework but not in the SDK's headers, so
/// they're looked up at run time; a missing one makes `function` return nil and the feature that
/// needs it stays off instead of crashing.
///
/// On Cocoa a WebKit C "Ref" is the API object's Objective-C wrapper, so a WKProcessPool is its
/// WKContextRef, and every Ref is released with WKRelease. On macOS 27 every
/// WKWebViewConfiguration() gets a process pool of its own (none is `_sharedProcessPool`), so
/// there's no one context for all tabs: notifications and location attach to each tab's
/// configuration in Space.makeConfiguration, before its web view exists (popups share their
/// opener's pool).
enum WebKitC {
    typealias Ref = OpaquePointer

    /// The function `name` from WebKit, as the C function type `type`.
    static func function<T>(_ name: String, as type: T.Type) -> T? {
        guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else {  // RTLD_DEFAULT
            NSLog("Sail: WebKit has no %@", name)
            return nil
        }
        return unsafeBitCast(pointer, to: type)
    }

    static let release = function("WKRelease", as: (@convention(c) (Ref?) -> Void).self)
    private static let copyCFString = function("WKStringCopyCFString",
                                               as: (@convention(c) (CFAllocator?, Ref?) -> Unmanaged<CFString>?).self)
    private static let createString = function("WKStringCreateWithCFString", as: (@convention(c) (CFString) -> Ref?).self)

    /// A WKStringRef's text. Releases `ref` (for the results of WebKit's "Copy" functions).
    static func takeString(_ ref: Ref?) -> String? {
        guard let ref else { return nil }
        defer { release?(ref) }
        return copyCFString?(nil, ref)?.takeRetainedValue() as String?
    }

    /// A new WKStringRef (+1: release it with `release`).
    static func makeString(_ text: String) -> Ref? {
        createString?(text as CFString)
    }
}
