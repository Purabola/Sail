import Foundation

// SailWatch (PLAN.md section 70): runs only while a focus does. Sail starts it with its own pid;
// it waits for that process to exit (a kqueue source, nothing polls). If Sail exits while
// focus.json still holds a focus that hasn't ended, it reopens Sail. Sail stops it when the focus
// ends and on logout, restart and shutdown. A plain quit leaves `focus-watch-quit` in the state
// folder: that always reopens (a sanity cap of 20 in 5 minutes). An exit without it (a crash)
// counts toward 3 reopenings in 5 minutes, then it gives up, so a crash at launch can't loop.
//
//   SailWatch --pid <sail pid> --focus <focus.json> --state <dir> --app <Sail.app> [--dry-run <file>]

func argument(_ name: String) -> String? {
    let args = CommandLine.arguments
    guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
    return args[index + 1]
}

guard let pidText = argument("--pid"), let pid = pid_t(pidText), pid > 1,
      let focusPath = argument("--focus"), let stateDir = argument("--state"), let appPath = argument("--app")
else {
    FileHandle.standardError.write("usage: SailWatch --pid <pid> --focus <file> --state <dir> --app <app> [--dry-run <file>]\n".data(using: .utf8)!)
    exit(2)
}
let dryRun = argument("--dry-run")
let historyURL = URL(fileURLWithPath: stateDir).appendingPathComponent("focus-watch.json")
let cleanQuitURL = URL(fileURLWithPath: stateDir).appendingPathComponent("focus-watch-quit")
let updateURL = URL(fileURLWithPath: stateDir).appendingPathComponent("focus-watch-update")

func note(_ line: String) {
    guard let dryRun else { return }
    let text = line + "\n"
    if let handle = FileHandle(forWritingAtPath: dryRun) {
        handle.seekToEndOfFile()
        handle.write(text.data(using: .utf8)!)
        try? handle.close()
    } else {
        try? text.write(toFile: dryRun, atomically: true, encoding: .utf8)
    }
}

/// focus.json holds a focus that hasn't been ended.
func focusRunning() -> Bool {
    guard let data = FileManager.default.contents(atPath: focusPath),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
    if let ended = object["endedAt"], !(ended is NSNull) { return false }
    return object["start"] != nil
}

/// Sail left the quit note in the last minute (it quit on purpose, not by crashing). Read once.
func quitOnPurpose() -> Bool {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: cleanQuitURL.path) else { return false }
    try? FileManager.default.removeItem(at: cleanQuitURL)
    let written = attributes[.modificationDate] as? Date ?? .distantPast
    return Date().timeIntervalSince(written) < 60
}

/// Reopenings in the last 5 minutes (crashes and quits kept apart); this one is added if allowed.
func allowedToReopen(onPurpose: Bool) -> Bool {
    let now = Date().timeIntervalSince1970
    let saved = ((try? Data(contentsOf: historyURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [Double]] }) ?? [:]
    let key = onPurpose ? "quits" : "crashes"
    var times = (saved[key] ?? []).filter { now - $0 < 300 }
    guard times.count < (onPurpose ? 20 : 3) else { return false }
    times.append(now)
    var all = saved
    all[key] = times
    if let data = try? JSONSerialization.data(withJSONObject: all) { try? data.write(to: historyURL, options: .atomic) }
    return true
}

/// Sail left the update note (Sail's App/Updates.swift): an update was ready to install when it
/// exited, and the installer is replacing the app right now. Wait until the app is another build than
/// the one in the note, so a half-replaced or old one isn't opened; after 20 s, go on anyway.
func waitForUpdate() {
    guard let old = try? String(contentsOf: updateURL, encoding: .utf8) else { return }
    try? FileManager.default.removeItem(at: updateURL)
    let plist = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/Info.plist")
    for _ in 0..<80 {
        let info = (try? Data(contentsOf: plist)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
        if let build = info?["CFBundleVersion"] as? String, build != old {
            Thread.sleep(forTimeInterval: 0.5)
            note("update installed")
            return
        }
        Thread.sleep(forTimeInterval: 0.25)
    }
    note("update not installed after 20 s")
}

func reopen() {
    // An update in progress may have the bundle missing for a moment: try a few times, then by ID.
    for attempt in 0..<4 {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = FileManager.default.fileExists(atPath: appPath) ? [appPath] : ["-b", "io.github.purabola.sail"]
        do {
            try open.run()
            open.waitUntilExit()
            if open.terminationStatus == 0 { return }
        } catch {}
        Thread.sleep(forTimeInterval: Double(attempt + 1))
    }
}

func sailExited() {
    guard focusRunning() else {
        note("focus over; standing down")
        exit(0)
    }
    let onPurpose = quitOnPurpose()
    guard allowedToReopen(onPurpose: onPurpose) else {
        note(onPurpose ? "reopened after 20 quits in 5 minutes; giving up" : "crashed 3 times in 5 minutes; giving up")
        exit(0)
    }
    note(onPurpose ? "quit on purpose" : "exited without quitting")
    waitForUpdate()
    if dryRun != nil {
        note("would relaunch \(appPath)")
    } else {
        reopen()
    }
    exit(0)
}

let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
source.setEventHandler { sailExited() }
source.resume()
// Sail may already be gone (it quit between starting this and the source arming).
if kill(pid, 0) != 0, errno == ESRCH { sailExited() }
note("watching \(pid)")
dispatchMain()
