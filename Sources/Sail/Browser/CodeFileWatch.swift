import Foundation

/// Wakes the code watch the moment Messages or Mail writes to its database, so a new text is read
/// within milliseconds instead of at the next timed check. Alive only while a code is being looked
/// for: nothing runs between watches.
///
/// kqueue sources (DispatchSource) on each database, its `-wal` file and its folder. FSEvents was
/// tried first and reports nothing for SQLite's in-place writes to a file it keeps open (measured:
/// no event at all, against ~0.3 ms for a kqueue source on the WAL). The folder source notices the
/// WAL being created or replaced, and the file sources are opened again.
@MainActor
final class CodeFileWatch {
    /// For the self-test: drop every change, to check the slow fallback check still finds codes.
    nonisolated(unsafe) static var ignoreEvents = false

    private let databases: [String]
    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var waiter: CheckedContinuation<Void, Never>?
    private var waiterID = 0
    /// A change arrived while nobody was waiting: the next wait returns at once.
    private var pending = false
    private var stopped = false
    /// Changes seen (for the self-test).
    private(set) var changes = 0
    var isWatching: Bool { !sources.isEmpty }

    init(databases: [String]) {
        self.databases = databases
        arm()
    }

    /// Opens a source for every file and folder that exists and isn't watched yet.
    private func arm() {
        guard !stopped else { return }
        let paths = databases.flatMap { [$0, $0 + "-wal", ($0 as NSString).deletingLastPathComponent] }
        for path in paths where sources[path] == nil {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename],
                                                                   queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if !source.data.isDisjoint(with: [.delete, .rename]) {
                        // The file was replaced (a new WAL after a checkpoint): watch the new one.
                        source.cancel()
                        self.sources[path] = nil
                    }
                    self.arm()
                    self.changed()
                }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            sources[path] = source
        }
    }

    private func changed() {
        guard !Self.ignoreEvents, !stopped else { return }
        changes += 1
        if let waiter {
            self.waiter = nil
            waiter.resume()
        } else {
            pending = true
        }
    }

    /// Returns at the next change, or after `seconds` at the latest.
    func wait(upTo seconds: Double) async {
        if pending {
            pending = false
            return
        }
        guard !stopped else { return }
        waiterID += 1
        let id = waiterID
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiter = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, waiterID == id, let waiter else { return }
                self.waiter = nil
                waiter.resume()
            }
        }
    }

    /// Closes every source and wakes anyone waiting.
    func stop() {
        stopped = true
        sources.values.forEach { $0.cancel() }
        sources = [:]
        waiter?.resume()
        waiter = nil
    }
}
