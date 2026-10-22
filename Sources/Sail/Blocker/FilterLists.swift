import CryptoKit
import Foundation

/// The filter lists Sail blocks with, and how they're kept up to date on disk.
enum FilterLists {
    struct Source: Sendable {
        let name: String
        let url: URL
    }

    static let sources = [
        Source(name: "easylist", url: URL(string: "https://easylist.to/easylist/easylist.txt")!),
        Source(name: "easyprivacy", url: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!),
    ]

    /// Lists are re-checked at most this often.
    static let updateInterval: TimeInterval = 7 * 24 * 60 * 60

    /// HTTP validators from the last download, so an unchanged list costs a 304 and no bytes.
    struct Validators: Codable, Sendable, Equatable {
        var etag: String?
        var lastModified: String?
    }

    /// Ephemeral: no cookies or cache shared with browsing.
    private static let session = URLSession(configuration: .ephemeral)

    /// Downloads `source` into `file` if it changed. Returns the new validators, or nil on failure
    /// (the existing file, if any, is left alone).
    static func download(_ source: Source, to file: URL, validators: Validators?) async -> Validators? {
        var request = URLRequest(url: source.url, timeoutInterval: 60)
        let haveFile = FileManager.default.fileExists(atPath: file.path)
        if haveFile, let validators {
            if let etag = validators.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            if let date = validators.lastModified { request.setValue(date, forHTTPHeaderField: "If-Modified-Since") }
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            if http.statusCode == 304 && haveFile {
                print("[blocker] \(source.name): not modified")
                return validators
            }
            // Refuse anything that isn't a filter list (captive portals, error pages).
            guard http.statusCode == 200, data.starts(with: Data("[Adblock".utf8)) else {
                print("[blocker] \(source.name): download failed (HTTP \(http.statusCode))")
                return nil
            }
            try data.write(to: file, options: .atomic)
            print("[blocker] \(source.name): downloaded \(data.count / 1024) KB")
            return Validators(etag: http.value(forHTTPHeaderField: "ETag"),
                              lastModified: http.value(forHTTPHeaderField: "Last-Modified"))
        } catch {
            print("[blocker] \(source.name): download failed (\(error.localizedDescription))")
            return nil
        }
    }

    /// Reads every list from `directory`, plus a key identifying this exact input + converter.
    /// Nil if any list is missing.
    static func read(from directory: URL) -> (texts: [(name: String, text: String)], key: String)? {
        var texts: [(name: String, text: String)] = []
        var hash = SHA256()
        hash.update(data: Data("converter \(FilterConverter.version) \(FilterConverter.maxRulesPerList)".utf8))
        // A list that hasn't downloaded yet is left out; the others still block.
        for source in sources {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent("\(source.name).txt")) else {
                continue
            }
            hash.update(data: Data(source.name.utf8))
            hash.update(data: data)
            texts.append((source.name, String(decoding: data, as: UTF8.self)))
        }
        guard !texts.isEmpty else { return nil }
        let key = hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
        return (texts, key)
    }
}
