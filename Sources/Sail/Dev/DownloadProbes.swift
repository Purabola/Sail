import Foundation
import Network
import WebKit

// Downloads' self-test checks (run from `runSelfTest`): a download is "name.crdownload" until it's
// complete. A tiny local server sends half the file, then waits, so the check sees it mid-way.
// Everything goes to a temporary folder, never ~/Downloads.
extension Browser {
    func runDownloadSelfTest(_ check: (Bool, String) -> Void) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sail-download-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let body = Data((0..<200_000).map { UInt8($0 % 251) })
        guard let server = try? HalfServer(body: body, filename: "Setup.dmg"), let port = await server.start() else {
            check(false, "downloads: couldn't start the local test server")
            return
        }
        defer { server.stop() }
        let downloads = Downloads(folder: folder)
        let tab = open(URL(string: "about:blank")!)
        try? await Task.sleep(for: .seconds(1))
        func names() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        }
        func start() async -> Downloads.Item? {
            server.reset()
            guard let url = URL(string: "http://127.0.0.1:\(port)/Setup.dmg") else { return nil }
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                tab.webView?.startDownload(using: URLRequest(url: url)) { download in
                    downloads.track(download)
                    done.resume()
                }
            }
            // Until this download's partial file exists and the server has sent half.
            let item = downloads.items.first
            for _ in 0..<50 {
                if server.halfSent, let partial = item?.destination, partial.pathExtension == Downloads.partialExtension,
                   FileManager.default.fileExists(atPath: partial.path) { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .milliseconds(200))
            return item
        }

        // Half-way: only the partial file; then complete: the real name, the whole file.
        let item = await start()
        let midway = names()
        server.finish()
        for _ in 0..<40 where item?.state == .running { try? await Task.sleep(for: .milliseconds(100)) }
        let done = names()
        let whole = item?.destination.flatMap { try? Data(contentsOf: $0) } == body
        check(midway == ["Setup.dmg.crdownload"] && done == ["Setup.dmg"] && item?.filename == "Setup.dmg"
              && item?.destination?.lastPathComponent == "Setup.dmg" && whole,
              "downloads are .crdownload until complete, then get their name (got \(midway) → \(done))")

        // A second one takes the next name; cancelled half-way, its partial file is deleted.
        let second = await start()
        let secondMidway = names()
        if let second { downloads.cancel(second) }
        try? await Task.sleep(for: .seconds(1))
        // A very long name still fits with ".crdownload" (macOS allows 255 bytes), keeping its extension.
        let long = Downloads.fitting(String(repeating: "数", count: 90) + ".dmg")
        check(long.hasSuffix(".dmg") && long.utf8.count + 11 <= 255 && Downloads.fitting("Setup.dmg") == "Setup.dmg",
              "a very long download name is shortened to fit with .crdownload (\(long.utf8.count) bytes)")
        check(secondMidway == ["Setup 2.dmg.crdownload", "Setup.dmg"] && second?.filename == "Setup 2.dmg"
              && names() == ["Setup.dmg"],
              "a cancelled download's partial file is deleted (got \(secondMidway) → \(names()))")
        close(tab, discard: true)
    }
}

/// Serves one file over HTTP: the headers and the first half at once, the rest on `finish()`.
/// Everything runs on the main queue.
final class HalfServer: @unchecked Sendable {
    private let listener: NWListener
    private let body: Data
    private let filename: String
    private var connection: NWConnection?
    private(set) var halfSent = false
    private var ready = false

    init(body: Data, filename: String) throws {
        listener = try NWListener(using: .tcp, on: .any)
        self.body = body
        self.filename = filename
    }

    /// The port, once listening.
    func start() async -> UInt16? {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.connection?.cancel()
            self.connection = connection
            self.halfSent = false
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                let head = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n"
                    + "Content-Disposition: attachment; filename=\"\(self.filename)\"\r\n"
                    + "Content-Length: \(self.body.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8) + self.body.prefix(self.body.count / 2),
                                completion: .contentProcessed { _ in self.halfSent = true })
            }
        }
        return await withCheckedContinuation { (done: CheckedContinuation<UInt16?, Never>) in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.ready else { return }
                switch state {
                case .ready: self.ready = true; done.resume(returning: self.listener.port?.rawValue)
                case .failed, .cancelled: self.ready = true; done.resume(returning: nil)
                default: break
                }
            }
            listener.start(queue: .main)
        }
    }

    func reset() {
        halfSent = false
    }

    func finish() {
        guard let connection else { return }
        connection.send(content: body.suffix(from: body.count / 2), isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }

    func stop() {
        connection?.cancel()
        listener.cancel()
    }
}
