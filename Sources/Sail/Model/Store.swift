import Foundation

/// Reads and writes Sail's single save file, `state.json`.
/// Saves are debounced: many changes in a row produce one write a second later.
@MainActor
final class Store {
    /// `~/Library/Application Support/Sail`, or `SAIL_STATE_DIR` (used by the benchmark so it
    /// never touches your real tabs).
    let directory: URL
    private var stateURL: URL { directory.appendingPathComponent("state.json") }
    private var pendingSave: Task<Void, Never>?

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
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(SavedState.self, from: data)
        } catch {
            // Keep the unreadable file for inspection instead of silently overwriting it.
            let backup = directory.appendingPathComponent("state.unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: stateURL, to: backup)
            print("[store] could not read state.json (\(error)); saved a copy as \(backup.lastPathComponent)")
            return nil
        }
    }

    func scheduleSave(_ snapshot: @escaping @MainActor () -> SavedState) {
        pendingSave?.cancel()
        pendingSave = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self.write(snapshot())
        }
    }

    func saveNow(_ state: SavedState) {
        pendingSave?.cancel()
        write(state)
    }

    // The archive lives in its own file so the frequent state.json saves stay small.
    private var archiveURL: URL { directory.appendingPathComponent("archive.json") }

    func loadArchive() -> [ArchiveEntry] {
        guard let data = try? Data(contentsOf: archiveURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ArchiveEntry].self, from: data)) ?? []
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
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(state).write(to: stateURL, options: .atomic)
        } catch {
            print("[store] save failed: \(error)")
        }
    }
}
