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
    /// Set when state.json existed but couldn't be read, and neither could the previous copy:
    /// Sail starts with defaults and says where the unreadable file was kept.
    private(set) var unreadableBackup: URL?
    /// True only when this launch read `state.json` itself (not the fallback copy, not defaults),
    /// so its profile list can be trusted as the complete one.
    private(set) var loadedStateFile = false

    init() {
        if let custom = ProcessInfo.processInfo.environment["SAIL_STATE_DIR"] {
            directory = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Sail", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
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
            try? await Task.sleep(for: .seconds(1))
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
