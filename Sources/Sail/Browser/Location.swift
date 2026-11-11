import AppKit
import CoreLocation
import WebKit

/// Gives pages a location (navigator.geolocation: Maps' "find me", store finders). WebKit on macOS
/// asks the browser whether a site may have it (TabDelegate's location sheet) but finds no
/// positions itself: it calls a provider the app installs to start and stop updates, and the app
/// hands each position back. Sail's provider is backed by CoreLocation, so macOS asks once
/// (Location Services) the first time a site you allowed wants your location.
///
/// The provider is WebKit's C API (WKGeolocationProviderV1). Each WKWebViewConfiguration gets a
/// process pool of its own, with its own geolocation manager, so it's put on every tab's (popups
/// share their opener's). Positions come from `source`, which the self-test replaces with a fake
/// so it never touches CoreLocation.
@MainActor
final class Location {
    static let shared = Location()

    /// Where positions come from: CoreLocation, or the self-test's fake.
    var source: PositionSource = CoreLocationSource() {
        didSet {
            oldValue.report = nil
            connect(source)
            if !updating.isEmpty {
                oldValue.stop()
                source.setHighAccuracy(!precise.isEmpty)
                source.start()
            }
        }
    }
    /// "macOS isn't letting Sail use your location" was shown (once per run).
    var toldOwnerAboutSettings = false
    /// Every pool with Sail's provider, by its geolocation manager (pools close with their tabs).
    private var pools: [WebKitC.Ref: WeakPool] = [:]
    /// Pools with a page waiting for positions (between WebKit's start and stop), by manager, and
    /// how many starts are open: WebKit keeps each site's watchers apart and may start and stop
    /// once per site on the same manager. Held meanwhile, so the manager is still there for the
    /// next position.
    private var updating: [WebKitC.Ref: (pool: AnyObject, starts: Int)] = [:]
    /// Managers with a page that asked for a precise position (enableHighAccuracy).
    private var precise: Set<WebKitC.Ref> = []
    /// The latest answer while updating, for a page that starts asking meanwhile.
    private var latest: PositionReport?

    private init() { connect(source) }

    private func connect(_ source: PositionSource) {
        source.report = { [weak self] in self?.received($0) }
    }

    /// Puts Sail's provider on this configuration's process pool. Without it, a page you allowed
    /// would wait for a position forever. Does nothing if this WebKit lacks the C functions.
    func provide(for configuration: WKWebViewConfiguration) {
        let pool: AnyObject = configuration.processPool  // its WKContextRef (see WebKitC)
        guard let provider = Self.provider, let setProvider = GeolocationC.setProvider,
              let manager = GeolocationC.manager?(OpaquePointer(Unmanaged.passUnretained(pool).toOpaque())) else { return }
        pools = pools.filter { $0.value.pool != nil }
        pools[manager] = WeakPool(pool: pool)
        setProvider(manager, provider)
    }

    /// WKGeolocationProviderV1 (64-bit): version @0, clientInfo @8 (unused: the callbacks go to
    /// `shared`), startUpdating @16, stopUpdating @24, setEnableHighAccuracy @32. WebKit copies it;
    /// made once.
    private static let provider: UnsafeRawPointer? = {
        guard GeolocationC.manager != nil, GeolocationC.setProvider != nil, GeolocationC.createPosition != nil,
              GeolocationC.didChange != nil, GeolocationC.didFail != nil else { return nil }
        let provider = UnsafeMutableRawPointer.allocate(byteCount: 40, alignment: 8)
        provider.initializeMemory(as: UInt8.self, repeating: 0, count: 40)
        provider.storeBytes(of: Int32(1), toByteOffset: 0, as: Int32.self)
        provider.storeBytes(of: geolocationStart, toByteOffset: 16, as: GeolocationC.Callback.self)
        provider.storeBytes(of: geolocationStop, toByteOffset: 24, as: GeolocationC.Callback.self)
        provider.storeBytes(of: geolocationAccuracy, toByteOffset: 32, as: GeolocationC.AccuracyCallback.self)
        return UnsafeRawPointer(provider)
    }()

    fileprivate func start(_ manager: WebKitC.Ref) {
        guard let pool = pools[manager]?.pool else { return }
        let idle = updating.isEmpty
        updating[manager] = (pool, (updating[manager]?.starts ?? 0) + 1)
        if idle {
            latest = nil
            source.setHighAccuracy(!precise.isEmpty)
            source.start()
        } else {
            // The answer the others already have, rather than waiting for the next one (and not
            // from inside WebKit's start callback).
            DispatchQueue.main.async { [weak self] in
                guard let self, self.updating[manager] != nil, let latest = self.latest else { return }
                self.send(latest, to: [manager])
            }
        }
    }

    fileprivate func stop(_ manager: WebKitC.Ref) {
        guard let open = updating[manager] else { return }
        guard open.starts <= 1 else {
            updating[manager]?.starts -= 1
            return
        }
        updating[manager] = nil
        precise.remove(manager)
        if updating.isEmpty {
            source.stop()
        } else {
            source.setHighAccuracy(!precise.isEmpty)
        }
    }

    /// A page asked for (or no longer needs) a precise position: GPS-like, more power.
    fileprivate func setHighAccuracy(_ high: Bool, for manager: WebKitC.Ref) {
        if high { precise.insert(manager) } else { precise.remove(manager) }
        source.setHighAccuracy(!precise.isEmpty)
    }

    private func received(_ report: PositionReport) {
        guard !updating.isEmpty else { return }
        latest = report
        send(report, to: Array(updating.keys))
        if case .notAllowedByMacOS = report { tellOwnerAboutSettings() }
    }

    private func send(_ report: PositionReport, to managers: [WebKitC.Ref]) {
        switch report {
        case .position(let fix):
            guard let position = Self.position(fix) else { return }
            for manager in managers { GeolocationC.didChange?(manager, position) }
            WebKitC.release?(position)
        case .notAllowedByMacOS:
            fail("macOS isn't letting Sail use your location (System Settings → Privacy & Security → Location Services).", managers)
        case .failed(let message):
            fail(message, managers)
        }
    }

    /// The page's error callback gets POSITION_UNAVAILABLE (code 2) with `message`.
    private func fail(_ message: String, _ managers: [WebKitC.Ref]) {
        guard let text = WebKitC.makeString(message) else { return }
        for manager in managers { GeolocationC.didFail?(manager, text) }
        WebKitC.release?(text)
    }

    /// A WKGeolocationPositionRef (+1) for a CoreLocation fix; altitude, heading and speed only
    /// when CoreLocation has them (it marks the others negative). Nil for a fix with no position.
    static func position(_ fix: CLLocation) -> WebKitC.Ref? {
        guard fix.horizontalAccuracy >= 0 else { return nil }
        return GeolocationC.createPosition?(
            fix.timestamp.timeIntervalSince1970, fix.coordinate.latitude, fix.coordinate.longitude, fix.horizontalAccuracy,
            fix.verticalAccuracy >= 0, fix.altitude,
            fix.verticalAccuracy >= 0, fix.verticalAccuracy,
            fix.course >= 0, fix.course,
            fix.speed >= 0, fix.speed)
    }

    /// Once per run, right after a site you allowed asked: says where to let Sail in, with a
    /// button that opens that page of System Settings. (Left for next time if another sheet is up.)
    private func tellOwnerAboutSettings() {
        guard !toldOwnerAboutSettings, let window = NSWindow.browser, window.attachedSheet == nil else { return }
        toldOwnerAboutSettings = true
        let alert = NSAlert()
        alert.messageText = "macOS isn't letting Sail use your location"
        alert.informativeText = "For sites you allow to find you, turn on Sail in System Settings → Privacy & Security → "
            + "Location Services, then reload the page."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn,
                  let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
            else { return }
            NSWorkspace.shared.open(settings)
        }
    }

    private struct WeakPool {
        weak var pool: AnyObject?
    }
}


/// Something that finds where the Mac is.
@MainActor protocol PositionSource: AnyObject {
    /// Called with each position, or why there's none.
    var report: ((PositionReport) -> Void)? { get set }
    func start()
    func stop()
    /// A precise position (more power) or a rough one, to about a hundred meters.
    func setHighAccuracy(_ high: Bool)
}

enum PositionReport {
    case position(CLLocation)
    /// Location Services is off, or Sail isn't allowed to use it.
    case notAllowedByMacOS
    case failed(String)
}

/// Positions from CoreLocation. Its manager is made only when a page first needs a position, and
/// macOS is asked for permission then, if it hasn't been yet.
@MainActor
final class CoreLocationSource: NSObject, PositionSource, CLLocationManagerDelegate {
    var report: ((PositionReport) -> Void)?
    private var manager: CLLocationManager?
    private var wanted = false
    /// Asked macOS for permission; its answer starts the updates.
    private var waitingForMacOS = false
    private var accuracy = kCLLocationAccuracyHundredMeters

    func start() {
        wanted = true
        let manager = self.manager ?? {
            let made = CLLocationManager()
            made.delegate = self
            self.manager = made
            return made
        }()
        manager.desiredAccuracy = accuracy
        switch manager.authorizationStatus {
        case .notDetermined:
            waitingForMacOS = true
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            // Not from inside WebKit's start callback.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.wanted else { return }
                self.report?(.notAllowedByMacOS)
            }
        default:
            manager.startUpdatingLocation()
        }
    }

    func stop() {
        wanted = false
        manager?.stopUpdatingLocation()
    }

    func setHighAccuracy(_ high: Bool) {
        accuracy = high ? kCLLocationAccuracyBest : kCLLocationAccuracyHundredMeters
        manager?.desiredAccuracy = accuracy
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            guard waitingForMacOS, manager.authorizationStatus != .notDetermined else { return }
            waitingForMacOS = false
            if wanted { start() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        MainActor.assumeIsolated {
            if wanted, let latest = locations.last { report?(.position(latest)) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            guard wanted else { return }
            switch (error as? CLError)?.code {
            case .locationUnknown: break  // CoreLocation keeps trying
            case .denied: report?(.notAllowedByMacOS)
            default: report?(.failed("Sail couldn't find your location: \(error.localizedDescription)"))
            }
        }
    }
}

/// The geolocation part of WebKit's C API (see WebKitC).
private enum GeolocationC {
    typealias Ref = WebKitC.Ref
    typealias Callback = @convention(c) (Ref?, UnsafeRawPointer?) -> Void
    typealias AccuracyCallback = @convention(c) (Ref?, Bool, UnsafeRawPointer?) -> Void

    static let manager = WebKitC.function("WKContextGetGeolocationManager", as: (@convention(c) (Ref?) -> Ref?).self)
    static let setProvider = WebKitC.function("WKGeolocationManagerSetProvider",
                                              as: (@convention(c) (Ref?, UnsafeRawPointer?) -> Void).self)
    /// (timestamp in seconds since 1970, latitude, longitude, accuracy, then a "provides" flag and a
    /// value each for altitude, altitude accuracy, heading and speed).
    static let createPosition = WebKitC.function(
        "WKGeolocationPositionCreate_b",
        as: (@convention(c) (Double, Double, Double, Double, Bool, Double, Bool, Double, Bool, Double, Bool, Double) -> Ref?).self)
    static let didChange = WebKitC.function("WKGeolocationManagerProviderDidChangePosition",
                                            as: (@convention(c) (Ref?, Ref?) -> Void).self)
    static let didFail = WebKitC.function("WKGeolocationManagerProviderDidFailToDeterminePositionWithErrorMessage",
                                          as: (@convention(c) (Ref?, Ref?) -> Void).self)
}

// The provider's callbacks, with the manager of the pool they're for. WebKit calls them on the
// main thread.
private let geolocationStart: GeolocationC.Callback = { manager, _ in
    guard let manager else { return }
    MainActor.assumeIsolated { Location.shared.start(manager) }
}
private let geolocationStop: GeolocationC.Callback = { manager, _ in
    guard let manager else { return }
    MainActor.assumeIsolated { Location.shared.stop(manager) }
}
private let geolocationAccuracy: GeolocationC.AccuracyCallback = { manager, high, _ in
    guard let manager else { return }
    MainActor.assumeIsolated { Location.shared.setHighAccuracy(high, for: manager) }
}
