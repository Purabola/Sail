import Foundation
import Network

/// Answers every request with the same status and an HTML or JSON body, like a login
/// redirect or error pages (status 0: takes the connection and never answers). Runs on the main queue.
final class CannedServer: @unchecked Sendable {
    private let listener: NWListener
    private let status: Int
    private let contentType: String
    private var ready = false
    /// Connections a status-0 server holds open without answering.
    private var held: [NWConnection] = []

    init(status: Int, contentType: String) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)  // loopback only
        listener = try NWListener(using: parameters)
        self.status = status
        self.contentType = contentType
    }

    func start() async -> UInt16? {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: .main)
            // Status 0: take the connection and never answer.
            guard self.status != 0 else { self.held.append(connection); return }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                let body = self.contentType.hasPrefix("application/json") ? "{\"error\": \"no\"}" : "<html>Sign in</html>"
                let location = self.status == 302 ? "Location: https://example.com/login\r\n" : ""
                let head = "HTTP/1.1 \(self.status) X\r\nContent-Type: \(self.contentType)\r\n\(location)"
                    + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + body).utf8), isComplete: true,
                                completion: .contentProcessed { _ in connection.cancel() })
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

    func stop() {
        listener.cancel()
        held.forEach { $0.cancel() }
        held = []
    }
}
