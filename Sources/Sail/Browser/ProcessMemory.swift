import Foundation
import Darwin
import WebKit

/// What Sail's processes use, for the Memory window (Window › Memory, PLAN.md section 58).
///
/// Every live tab has a WebContent process of its own (on macOS 27 each tab's configuration gets
/// its own process pool). WebKit's GPU and Networking processes, and those page processes, are XPC
/// services launched by launchd, so they aren't Sail's children; macOS still records Sail as the
/// process "responsible" for them (that's how Activity Monitor groups them), which is how they're
/// found here. Memory is each process's physical footprint, the number Activity Monitor shows
/// (`ri_phys_footprint`, the same as `TASK_VM_INFO.phys_footprint`).
enum ProcessMemory {
    enum Kind: Equatable {
        case app, page, gpu, networking, helper
    }

    struct Process: Identifiable, Equatable {
        let pid: pid_t
        let kind: Kind
        let name: String
        let footprint: UInt64
        var id: pid_t { pid }
    }

    /// Footprint in bytes, or nil when the process is gone (or can't be read).
    static func footprint(of pid: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    private typealias ResponsibleFor = @convention(c) (pid_t) -> pid_t
    /// libsystem's `responsibility_get_pid_responsible_for_pid` (no header in the SDK). Without it
    /// only Sail itself is listed.
    private static let responsibleFor: ResponsibleFor? = dlsym(UnsafeMutableRawPointer(bitPattern: -2),  // RTLD_DEFAULT
                                                               "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: ResponsibleFor.self) }

    /// Sail and every process macOS counts as Sail's (WebKit's, and a few system helpers).
    static func sailProcesses() -> [Process] {
        let me = getpid()
        var pids: [pid_t] = [me]
        if let responsibleFor {
            let count = proc_listallpids(nil, 0)
            var all = [pid_t](repeating: 0, count: Int(max(count, 0)) + 128)
            let found = proc_listallpids(&all, Int32(all.count * MemoryLayout<pid_t>.size))
            pids += all.prefix(Int(max(found, 0))).filter { $0 > 0 && $0 != me && responsibleFor($0) == me }
        }
        return pids.compactMap { pid in
            guard let footprint = footprint(of: pid) else { return nil }
            let name = pid == me ? "Sail" : executableName(pid)
            return Process(pid: pid, kind: pid == me ? .app : kind(of: name), name: name, footprint: footprint)
        }
    }

    private static func executableName(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "pid \(pid)" }
        return URL(fileURLWithPath: String(cString: buffer)).lastPathComponent
    }

    private static func kind(of name: String) -> Kind {
        if name.hasPrefix("com.apple.WebKit.WebContent") { return .page }
        if name == "com.apple.WebKit.GPU" { return .gpu }
        if name == "com.apple.WebKit.Networking" { return .networking }
        return .helper
    }

    /// The page process a tab's web view is in. WebKit's private `_webProcessIdentifier`; when a
    /// WebKit update drops it, `canMapTabs` is false and the window lists processes without tabs.
    static let canMapTabs = WKWebView.instancesRespond(to: Selector(("_webProcessIdentifier")))

    @MainActor static func pagePID(of tab: Tab) -> pid_t? {
        guard canMapTabs, let webView = tab.webView,
              let pid = webView.value(forKey: "_webProcessIdentifier") as? Int32, pid > 0 else { return nil }
        return pid
    }

    /// "1.2 GB", "412 MB", "0 MB" (decimal units, as Activity Monitor).
    static func format(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_000_000
        if mb >= 1000 { return String(format: "%.1f GB", mb / 1000) }
        return "\(Int(mb.rounded())) MB"
    }
}

/// One moment of Sail's memory, as the Memory window shows it.
@MainActor
struct MemorySnapshot {
    /// A page process and the tabs in it (normally one; a popup can share its opener's).
    struct Page: Identifiable {
        let process: ProcessMemory.Process
        let tabs: [Tab]
        var id: pid_t { process.pid }
    }

    var taken = Date.now
    var app: ProcessMemory.Process?
    var gpu: [ProcessMemory.Process] = []
    var networking: [ProcessMemory.Process] = []
    /// Page processes with their tabs, largest first.
    var pages: [Page] = []
    /// Page processes no tab is using: a tab that just went to sleep (WebKit is closing it), a
    /// prewarmed process, an extension's background page. Largest first.
    var otherPages: [ProcessMemory.Process] = []
    /// Everything else macOS counts as Sail's (WebKit's helpers, Metal's compiler…).
    var helpers: [ProcessMemory.Process] = []
    /// Tabs without a page process, most recently used first.
    var asleep: [Tab] = []
    /// Awake tabs whose process couldn't be found (no `_webProcessIdentifier`, or still starting).
    var unmapped: [Tab] = []

    var total: UInt64 {
        ([app].compactMap { $0 } + gpu + networking + pages.map(\.process) + otherPages + helpers).reduce(0) { $0 + $1.footprint }
    }
    var pagesTotal: UInt64 { (pages.map(\.process) + otherPages).reduce(0) { $0 + $1.footprint } }

    /// A page process using far more than a page should (a leak, or a long-open heavy app):
    /// over 1 GB, or over 600 MB and three times the middle page.
    func isLarge(_ page: Page) -> Bool {
        let bytes = page.process.footprint
        if bytes >= 1_000_000_000 { return true }
        let sorted = pages.map(\.process.footprint).sorted()
        guard sorted.count >= 3, bytes >= 600_000_000 else { return false }
        return bytes >= 3 * sorted[sorted.count / 2]
    }

    static func take(_ browser: Browser) -> MemorySnapshot {
        var snapshot = MemorySnapshot()
        let processes = ProcessMemory.sailProcesses()
        snapshot.app = processes.first { $0.kind == .app }
        snapshot.gpu = processes.filter { $0.kind == .gpu }
        snapshot.networking = processes.filter { $0.kind == .networking }
        snapshot.helpers = processes.filter { $0.kind == .helper }.sorted { $0.footprint > $1.footprint }
        let tabs = browser.allTabs
        var tabsByPID: [pid_t: [Tab]] = [:]
        for tab in tabs where tab.isAwake {
            if let pid = ProcessMemory.pagePID(of: tab) { tabsByPID[pid, default: []].append(tab) }
            else { snapshot.unmapped.append(tab) }
        }
        for process in processes where process.kind == .page {
            if let tabs = tabsByPID[process.pid] { snapshot.pages.append(Page(process: process, tabs: tabs)) }
            else { snapshot.otherPages.append(process) }
        }
        snapshot.pages.sort { $0.process.footprint > $1.process.footprint }
        snapshot.otherPages.sort { $0.footprint > $1.footprint }
        snapshot.asleep = tabs.filter { !$0.isAwake }.sorted { $0.lastActive > $1.lastActive }
        return snapshot
    }
}

// MARK: Freeing memory

extension Browser {
    /// What one of the Memory window's actions did.
    struct MemoryResult: Equatable {
        var slept: [UUID] = []
        /// Tabs that were asked for but kept awake, and why.
        var kept: [(id: UUID, reason: String)] = []
        /// Memory of the page processes that have ended since (measured just before).
        var freed: UInt64 = 0
        /// Page processes that were still closing when the result was taken.
        var stillClosing = 0

        static func == (a: MemoryResult, b: MemoryResult) -> Bool {
            a.slept == b.slept && a.freed == b.freed && a.stillClosing == b.stillClosing
                && a.kept.map(\.id) == b.kept.map(\.id) && a.kept.map(\.reason) == b.kept.map(\.reason)
        }
    }

    /// Background tabs that may be put to sleep, oldest (last on screen longest ago) first.
    /// Pinned tabs and class sites sleep like any other. Never the current tab or a split pane
    /// on screen, nor a tab playing sound, in picture in picture or in full screen (the
    /// Hibernator's checks; `reasonToKeepAwake` asks the page itself just before).
    func sleepCandidates() -> [Tab] {
        hibernator.backgroundAwakeTabs()
            .filter { hibernator.quickReasonToKeepAwake($0) == nil }
            .sorted { $0.lastActive < $1.lastActive }
    }

    /// Puts the `count` oldest background tabs to sleep (every one when nil).
    func sleepOldestTabs(_ count: Int?) async -> MemoryResult {
        var result = MemoryResult()
        var chosen: [Tab] = []
        // Already-protected ones are reported too, so the window can say what it left.
        for tab in hibernator.backgroundAwakeTabs() {
            if let reason = hibernator.quickReasonToKeepAwake(tab) { result.kept.append((tab.id, reason.rawValue)) }
        }
        for tab in sleepCandidates() {
            if let count, chosen.count >= count { break }
            if let reason = await hibernator.reasonToKeepAwake(tab) {
                result.kept.append((tab.id, reason.rawValue))
            } else {
                chosen.append(tab)
            }
        }
        return await sleepMeasuring(chosen, into: result)
    }

    /// One row's Sleep button: the tabs in that process, unless one is on screen or in use.
    func sleepTabsFreeingMemory(_ tabs: [Tab]) async -> MemoryResult {
        var result = MemoryResult()
        var chosen: [Tab] = []
        for tab in tabs {
            if let reason = await hibernator.reasonToKeepAwake(tab) { result.kept.append((tab.id, reason.rawValue)) }
            else { chosen.append(tab) }
        }
        return await sleepMeasuring(chosen, into: result)
    }

    /// Reload in a fresh page process: the tab's history and place are kept (as when it sleeps
    /// and wakes), but everything the old process had grown to is given back. A plain reload
    /// stays in the same process, which keeps most of what it had.
    func reloadInFreshProcess(_ tab: Tab) async -> MemoryResult {
        guard tab.isAwake else { return MemoryResult() }
        let before = ProcessMemory.pagePID(of: tab).flatMap { pid in ProcessMemory.footprint(of: pid).map { (pid, $0) } }
        tab.sleep()
        tab.wake()
        var result = MemoryResult()
        if let (pid, bytes) = before {
            let gone = await waitForExit([pid: bytes])
            result.freed = gone.freed
            result.stillClosing = gone.stillRunning
        }
        return result
    }

    private func sleepMeasuring(_ tabs: [Tab], into result: MemoryResult) async -> MemoryResult {
        var result = result
        // Each process's footprint now, for the ones only these tabs use.
        let awakeElsewhere = Set(allTabs.filter { tab in tab.isAwake && !tabs.contains { $0 === tab } }.compactMap(ProcessMemory.pagePID))
        var measured: [pid_t: UInt64] = [:]
        for pid in Set(tabs.compactMap(ProcessMemory.pagePID)) where !awakeElsewhere.contains(pid) {
            measured[pid] = ProcessMemory.footprint(of: pid)
        }
        for tab in tabs {
            tab.sleep()
            result.slept.append(tab.id)
        }
        let gone = await waitForExit(measured)
        result.freed = gone.freed
        result.stillClosing = gone.stillRunning
        return result
    }

    /// Waits (up to 3 s) for these page processes to end; WebKit closes a closed page's process
    /// in well under a second. Returns the footprint they had and how many still run.
    private func waitForExit(_ processes: [pid_t: UInt64]) async -> (freed: UInt64, stillRunning: Int) {
        var running = processes
        for _ in 0..<30 where !running.isEmpty {
            running = running.filter { pid, _ in kill(pid, 0) == 0 || errno != ESRCH }
            if running.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let freed = processes.filter { running[$0.key] == nil }.values.reduce(0, +)
        return (freed, running.count)
    }
}
