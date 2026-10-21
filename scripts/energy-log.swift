// Energy logger: what Sail (and any other browser running) costs in energy, CPU and memory,
// sampled every N seconds for a few hours. Writes one JSON line per sample.
//
//   swiftc -O scripts/energy-log.swift -o build/energy-log
//   build/energy-log <hours> <interval-seconds> <out.jsonl>
//
// Per app it adds up every process that app is responsible for (Sail's WebKit page, network and
// GPU processes count as Sail), using the kernel's per-process counters: energy (nJ, the same
// figure Activity Monitor's Energy tab is based on), CPU time and memory footprint. Counters are
// tracked per process, so processes that exit between samples are still counted. Also logged:
// whole-Mac battery draw (voltage × current from the battery), charge, and the frontmost app.
// scripts/energy-report.py turns the file into averages and battery estimates.

import AppKit
import Darwin
import Foundation

let apps = ["Sail", "Arc", "Google Chrome", "Safari", "Firefox", "Brave Browser", "Microsoft Edge"]

let arguments = CommandLine.arguments
guard arguments.count == 4, let hours = Double(arguments[1]), let interval = Double(arguments[2]) else {
    print("usage: energy-log <hours> <interval-seconds> <out.jsonl>")
    exit(2)
}
let output = URL(fileURLWithPath: arguments[3])

// Not in the SDK headers; the kernel's "which app is responsible for this process" lookup.
typealias ResponsibleFunction = @convention(c) (pid_t) -> pid_t
let responsibleFor: ResponsibleFunction? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
    .map { unsafeBitCast($0, to: ResponsibleFunction.self) }

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
func seconds(_ machTime: UInt64) -> Double { Double(machTime) * Double(timebase.numer) / Double(timebase.denom) / 1e9 }

func name(of pid: pid_t) -> String {
    var buffer = [CChar](repeating: 0, count: 256)
    proc_name(pid, &buffer, UInt32(buffer.count))
    return String(cString: buffer)
}

/// Bundle name of the app a process belongs to (WebKit helpers → the browser that started them).
func owningApp(of pid: pid_t) -> String? {
    let owner = responsibleFor?(pid) ?? pid
    let ownerName = name(of: owner > 0 ? owner : pid)
    return apps.first { ownerName == $0 || ownerName.hasPrefix($0 + " ") } ?? (apps.contains(ownerName) ? ownerName : nil)
}

struct Counters { var energy: UInt64; var cpu: UInt64; var footprint: UInt64; var start: UInt64 }

func counters(of pid: pid_t) -> Counters? {
    var info = rusage_info_v6()
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
    }
    guard result == 0 else { return nil }
    return Counters(energy: info.ri_energy_nj, cpu: info.ri_user_time + info.ri_system_time,
                    footprint: info.ri_phys_footprint, start: info.ri_proc_start_abstime)
}

func allPids() -> [pid_t] {
    var pids = [pid_t](repeating: 0, count: 8192)
    let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    return Array(pids.prefix(Int(max(count, 0))))
}

/// Battery: whole-Mac power draw in watts (positive = draining), charge %, on power adapter.
func battery() -> [String: Any] {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    defer { IOObjectRelease(service) }
    func value(_ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
    let voltage = (value("Voltage") as? Int) ?? 0                       // mV
    let amperage = Int(truncatingIfNeeded: (value("InstantAmperage") as? Int) ?? 0)  // mA, negative = draining
    let charge = (value("CurrentCapacity") as? Int) ?? 0
    let external = (value("ExternalConnected") as? Bool) ?? false
    let fullmAh = ((value("BatteryData") as? [String: Any])?["FullChargeCapacity"] as? Int) ?? 0
    return ["watts": Double(-amperage) * Double(voltage) / 1e6, "charge": charge, "plugged": external,
            "full_wh": Double(fullmAh) * Double(voltage) / 1e6]
}

/// Per-process last counters, keyed by pid + start time (pids get reused).
var previous: [String: Counters] = [:]
let end = Date().addingTimeInterval(hours * 3600)
FileManager.default.createFile(atPath: output.path, contents: nil)
let file = try FileHandle(forWritingTo: output)
var first = true
print("logging to \(output.path) for \(hours) h, every \(Int(interval)) s")

while Date() < end {
    var totals: [String: (energy: Double, cpu: Double, footprint: Double, processes: Int)] = [:]
    var seen: [String: Counters] = [:]
    for pid in allPids() where pid > 0 {
        guard let app = owningApp(of: pid), let now = counters(of: pid) else { continue }
        let key = "\(pid)-\(now.start)"
        seen[key] = now
        var total = totals[app] ?? (0, 0, 0, 0)
        if let before = previous[key] {
            total.energy += Double(now.energy &- before.energy) / 1e9   // J
            total.cpu += seconds(now.cpu &- before.cpu)                 // s
        }
        total.footprint += Double(now.footprint) / 1_048_576            // MB
        total.processes += 1
        totals[app] = total
    }
    previous = seen
    if !first {
        let row: [String: Any] = [
            "time": Date().timeIntervalSince1970,
            "interval": interval,
            "front": NSWorkspace.shared.frontmostApplication?.localizedName ?? "",
            "battery": battery(),
            "apps": totals.mapValues { ["energy_j": $0.energy, "cpu_s": $0.cpu, "memory_mb": $0.footprint, "processes": $0.processes] },
        ]
        if let data = try? JSONSerialization.data(withJSONObject: row) {
            file.write(data)
            file.write("\n".data(using: .utf8)!)
        }
    }
    first = false
    Thread.sleep(forTimeInterval: interval)
}
print("done")
