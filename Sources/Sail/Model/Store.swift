import Foundation

/// Reads and writes Sail's single save file, `state.json`.
/// Saves are throttled: a change is written at most a second later, however many follow it
/// (a page whose title ticks every second can't hold saving off). Encoding and writing happen
/// off the main thread, one at a time. `state.previous.json` is the last file that loaded fine.
@MainActor
final class Store {
    /// `~/Library/Application Support/Sail`, or `SAIL_STATE_DIR` (used by the benchmark so it
    /// never touches your real tabs).
    let directory: URL
    private var stateURL: URL { directory.appendingPathComponent("state.json") }
    private var previousURL: URL { directory.appendingPathComponent("state.previous.json") }
    private var pendingSave: Task<Void, Never>?
    private let writer = DispatchQueue(label: "sail.store.writer")
    /// Tab histories, kept out of state.json (TabHistories.swift, PLAN.md §71).
    private(set) lazy var tabHistories = TabHistoryStore(directory: directory)
    /// Set when state.json existed but couldn't be read, and neither could the previous copy:
    /// Sail starts with defaults and says where the unreadable file was kept.
    private(set) var unreadableBackup: URL?
    /// True only when this launch read `state.json` itself (not the fallback copy, not defaults),
    /// so its profile list can be trusted as the complete one.
    private(set) var loadedStateFile = false

    /// A throwaway state dir (SAIL_STATE_DIR, somewhere other than the real one). Developer hooks
    /// that bend focus rules (moving its clock, skipping the challenge) and the focus self-test only
    /// work here, so they can never touch a real running focus.
    let isTestStore: Bool

    init() {
        let real = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sail", isDirectory: true)
        // The account's own folder, from the user database: FileManager follows CFFIXED_USER_HOME,
        // so an environment override could make the real store look like a test one.
        let accountReal: URL? = getpwuid(getuid()).flatMap { pw in
            pw.pointee.pw_dir.map { URL(fileURLWithPath: String(cString: $0), isDirectory: true)
                .appendingPathComponent("Library/Application Support/Sail", isDirectory: true) }
        }
        if let custom = ProcessInfo.processInfo.environment["SAIL_STATE_DIR"] {
            directory = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            directory = real
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let chosen = directory
        isTestStore = [real, accountReal].compactMap { $0 }.allSatisfy { !Self.sameFolder(chosen, $0) }
    }

    /// Same folder by path (symlinks resolved) or, when both exist, by file identity, which also
    /// catches letter case, hard-to-spot aliases and firmlinks.
    private static func sameFolder(_ a: URL, _ b: URL) -> Bool {
        if a.resolvingSymlinksInPath().standardizedFileURL.path
            == b.resolvingSymlinksInPath().standardizedFileURL.path { return true }
        let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let ia = try? a.resourceValues(forKeys: key).fileResourceIdentifier,
              let ib = try? b.resourceValues(forKeys: key).fileResourceIdentifier else { return false }
        return ia.isEqual(ib)
    }

    func load() -> SavedState? {
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return nil }  // first launch
        do {
            let state = try decode(Data(contentsOf: stateURL))
            // This one is good: keep it as the fallback for next time.
            try? FileManager.default.removeItem(at: previousURL)
            try? FileManager.default.copyItem(at: stateURL, to: previousURL)
            loadedStateFile = true
            return state
        } catch {
            // Keep the unreadable file for inspection, then fall back to the last good one.
            let backup = Self.setAside(stateURL)
            print("[store] could not read state.json (\(error)); kept it as \(backup?.lastPathComponent ?? "-")")
            if let data = try? Data(contentsOf: previousURL), let state = try? decode(data) {
                print("[store] using state.previous.json")
                return state
            }
            unreadableBackup = backup
            return nil
        }
    }

    private func decode(_ data: Data) throws -> SavedState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SavedState.self, from: data)
    }

    /// Copies a file that couldn't be read next to it (`name.unreadable-<time>.json`), so it isn't
    /// lost when the next save overwrites it.
    @discardableResult
    nonisolated static func setAside(_ url: URL) -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        let backup = url.deletingLastPathComponent()
            .appendingPathComponent("\(name).unreadable-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.copyItem(at: url, to: backup)
        return backup
    }

    func scheduleSave(_ snapshot: @escaping @MainActor () -> SavedState) {
        guard pendingSave == nil else { return }  // the pending save takes its snapshot when it runs
        pendingSave = Task { @MainActor in
            // 5 s: a burst of changes becomes one write (PLAN.md §71). Quit saves at once (saveNow).
            try? await Task.sleep(for: .seconds(5))
            pendingSave = nil
            guard !Task.isCancelled else { return }
            write(snapshot())
        }
    }

    /// On quit: write now and wait for it.
    func saveNow(_ state: SavedState) {
        pendingSave?.cancel()
        pendingSave = nil
        write(state)
        writer.sync {}
    }

    // The archive lives in its own file so the frequent state.json saves stay small.
    private var archiveURL: URL { directory.appendingPathComponent("archive.json") }

    func loadArchive() -> [ArchiveEntry] {
        guard let data = try? Data(contentsOf: archiveURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode([ArchiveEntry].self, from: data)
        } catch {
            Self.setAside(archiveURL)  // the next archive save would otherwise erase it
            print("[store] could not read archive.json (\(error)); kept a copy")
            return []
        }
    }

    func saveArchive(_ entries: [ArchiveEntry]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try encoder.encode(entries).write(to: archiveURL, options: .atomic)
        } catch {
            print("[store] archive save failed: \(error)")
        }
    }

    // A running focus lives in its own file, written the moment it starts, breaks or ends (not
    // through the 1 s throttle), so quitting or a crash can't lose it. The finished-focus log too.
    var focusURL: URL { directory.appendingPathComponent("focus.json") }
    private var focusLogURL: URL { directory.appendingPathComponent("focus-log.json") }

    func loadFocus() -> FocusSession? {
        guard let data = try? Data(contentsOf: focusURL) else { return nil }
        do {
            return try Self.focusDecoder.decode(FocusSession.self, from: data)
        } catch {
            Self.setAside(focusURL)
            print("[store] could not read focus.json (\(error)); kept a copy")
            return nil
        }
    }

    /// Writes the running focus now (nil removes the file).
    func saveFocus(_ session: FocusSession?) {
        guard let session else {
            try? FileManager.default.removeItem(at: focusURL)
            return
        }
        do {
            try Self.focusEncoder.encode(session).write(to: focusURL, options: .atomic)
        } catch {
            print("[store] focus save failed: \(error)")
        }
    }

    /// Rewrites focus.json if it no longer holds `session` (deleted, emptied or edited while Sail
    /// runs), so the focus still resumes at the next launch. Reads a tiny file; no write if it matches.
    func ensureFocusSaved(_ session: FocusSession) {
        // Compared after the same trip through JSON (a date can come back one bit different).
        let expected = (try? Self.focusEncoder.encode(session)).flatMap { try? Self.focusDecoder.decode(FocusSession.self, from: $0) }
        if let data = try? Data(contentsOf: focusURL), let saved = try? Self.focusDecoder.decode(FocusSession.self, from: data),
           saved == expected ?? session {
            return
        }
        print("[store] focus.json was missing or changed; wrote the running focus again")
        saveFocus(session)
    }

    func loadFocusLog() -> [FocusLog.Entry] {
        guard let data = try? Data(contentsOf: focusLogURL) else { return [] }
        do {
            return try Self.focusDecoder.decode([Lenient<FocusLog.Entry>].self, from: data).compactMap(\.value)
        } catch {
            Self.setAside(focusLogURL)  // the next finished focus would otherwise overwrite the history
            print("[store] could not read focus-log.json (\(error)); kept a copy")
            return []
        }
    }

    func saveFocusLog(_ entries: [FocusLog.Entry]) {
        try? Self.focusEncoder.encode(entries).write(to: focusLogURL, options: .atomic)
    }

    // Fractional seconds: a break that starts mid-second must come back exactly where it was.
    private static let focusEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()
    private static let focusDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    // Screen Time: its own file, written about every two minutes and on quit.
    private var screenTimeURL: URL { directory.appendingPathComponent("screentime.json") }

    func loadScreenTime() -> ScreenTimeLog {
        guard let data = try? Data(contentsOf: screenTimeURL) else { return ScreenTimeLog() }
        do {
            return try Self.focusDecoder.decode(ScreenTimeLog.self, from: data)
        } catch {
            Self.setAside(screenTimeURL)  // the next save would otherwise erase the history
            print("[store] could not read screentime.json (\(error)); kept a copy")
            return ScreenTimeLog()
        }
    }

    /// Off the main thread; `wait` on quit.
    func saveScreenTime(_ log: ScreenTimeLog, wait: Bool = false) {
        let url = screenTimeURL
        nonisolated(unsafe) let log = log
        writer.async {
            do {
                try Self.focusEncoder.encode(log).write(to: url, options: .atomic)
            } catch {
                print("[store] screen time save failed: \(error)")
            }
        }
        if wait { writer.sync {} }
    }

    private func write(_ state: SavedState) {
        let url = stateURL
        nonisolated(unsafe) let state = state
        writer.async {
            do {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                try encoder.encode(state).write(to: url, options: .atomic)
            } catch {
                print("[store] save failed: \(error)")
            }
        }
    }
}
