import AppKit
import CryptoKit
import Network
import Security

/// Verification codes from Gmail through Google's API (read-only), so emailed codes don't depend on
/// Apple Mail running and fetching.
///
/// The owner makes their own Google Cloud OAuth client (type "Desktop app") and pastes its client ID
/// and secret in Settings › Passwords; Sail ships none. Signing in happens in the browser, with
/// Google sending the answer back to a one-time listener on 127.0.0.1 (loopback redirect with PKCE).
/// The refresh token is kept in the login Keychain. Messages are read only while a code field is
/// focused, only those received since shortly before, and nothing is stored or sent anywhere else.
@MainActor @Observable
final class GmailCodes {
    struct Credentials: Codable, Equatable {
        var clientID: String
        var clientSecret: String
        var refreshToken: String
        var email: String
    }

    struct Failure: Error {
        let message: String
        /// Google no longer accepts the refresh token (revoked, or the client was deleted).
        var signedOut = false
        init(_ message: String, signedOut: Bool = false) {
            self.message = message
            self.signedOut = signedOut
        }
    }

    /// Google's addresses; the self-test points these at a local mock server.
    struct Endpoints {
        var auth: URL
        var token: URL
        var revoke: URL
        var api: URL
        static let google = Endpoints(auth: URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!,
                                      token: URL(string: "https://oauth2.googleapis.com/token")!,
                                      revoke: URL(string: "https://oauth2.googleapis.com/revoke")!,
                                      api: URL(string: "https://gmail.googleapis.com")!)
    }

    /// Where the credentials are kept: the login Keychain, or memory in the self-test.
    struct Store {
        var load: () -> Credentials?
        var save: (Credentials) -> Bool
        var delete: () -> Void

        static let keychain: Store = {
            let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                       kSecAttrService as String: "io.github.purabola.sail.gmail",
                                       kSecAttrAccount as String: "oauth"]
            return Store(load: {
                var query = base
                query[kSecReturnData as String] = true
                query[kSecMatchLimit as String] = kSecMatchLimitOne
                var result: AnyObject?
                guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
                return try? JSONDecoder().decode(Credentials.self, from: data)
            }, save: { credentials in
                guard let data = try? JSONEncoder().encode(credentials) else { return false }
                SecItemDelete(base as CFDictionary)
                var add = base
                add[kSecValueData as String] = data
                add[kSecAttrLabel as String] = "Sail – Gmail verification codes"
                return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
            }, delete: {
                SecItemDelete(base as CFDictionary)
            })
        }()

        static func memory() -> Store {
            final class Box { var value: Credentials? }
            let box = Box()
            return Store(load: { box.value }, save: { box.value = $0; return true }, delete: { box.value = nil })
        }
    }

    // What Settings shows.
    /// The client secret being typed (saved to the Keychain on Connect, never to Sail's settings file).
    var secretDraft = ""
    var isConnecting = false
    /// The last problem or progress note, shown under the Connect button.
    var status: String?

    @ObservationIgnored var endpoints = Endpoints.google
    @ObservationIgnored var store = Store.keychain
    /// How the sign-in page is opened: the default browser (the self-test follows it itself).
    @ObservationIgnored var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Read from the Keychain on first use only (not at launch).
    @ObservationIgnored private var credentials: Credentials?
    @ObservationIgnored private var accessToken: String?
    @ObservationIgnored private var accessExpiry = Date.distantPast
    /// Messages already read in this watch (each is fetched once), by Gmail message id.
    @ObservationIgnored private var seen: [String: OneTimeCodes.Found?] = [:]
    /// For the self-test: how many times the access token was renewed.
    @ObservationIgnored private(set) var refreshes = 0
    @ObservationIgnored private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    // MARK: Connecting

    /// Signs in through the browser and keeps the refresh token. Returns the Gmail address.
    func connect(clientID: String, secret: String) async throws -> Credentials {
        let receiver = try LoopbackReceiver()
        guard let port = await receiver.start() else { throw Failure("Sail couldn't listen on 127.0.0.1 for Google's answer.") }
        defer { receiver.stop() }
        let redirect = "http://127.0.0.1:\(port)"
        let verifier = Self.randomURLSafe(bytes: 48)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded
        let state = Self.randomURLSafe(bytes: 16)
        var components = URLComponents(url: endpoints.auth, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "https://www.googleapis.com/auth/gmail.readonly"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "access_type", value: "offline"),  // a refresh token
            .init(name: "prompt", value: "consent"),       // ...every time, even when signed in before
        ]
        openURL(components.url!)
        guard let answer = await receiver.waitForCallback(timeout: 300) else {
            throw Failure("No answer from Google within 5 minutes. Try Connect again.")
        }
        if let error = answer["error"] { throw Failure("Google stopped the sign-in (\(error)).") }
        guard answer["state"] == state, let code = answer["code"] else { throw Failure("Google's answer didn't match this sign-in. Try again.") }
        let tokens = try await post(endpoints.token, [
            "code": code, "client_id": clientID, "client_secret": secret, "redirect_uri": redirect,
            "grant_type": "authorization_code", "code_verifier": verifier,
        ])
        guard let refresh = tokens["refresh_token"] as? String, let access = tokens["access_token"] as? String else {
            throw Failure("Google didn't send a refresh token.")
        }
        keep(access: access, expiresIn: tokens["expires_in"])
        let profile = try await get("/gmail/v1/users/me/profile", query: [:], token: access)
        let connected = Credentials(clientID: clientID, clientSecret: secret, refreshToken: refresh,
                                    email: profile["emailAddress"] as? String ?? "Gmail")
        guard store.save(connected) else { throw Failure("Sail couldn't save the sign-in to the Keychain.") }
        credentials = connected
        return connected
    }

    /// Forgets the sign-in here and asks Google to revoke it (best effort).
    func disconnect() {
        let token = (credentials ?? store.load())?.refreshToken
        store.delete()
        credentials = nil
        accessToken = nil
        seen = [:]
        if let token {
            let revoke = endpoints.revoke
            Task { _ = try? await post(revoke, ["token": token]) }
        }
    }

    // MARK: Reading codes

    /// A new code watch: messages are fetched again.
    func beginWatch() { seen = [:] }

    /// Codes in Gmail messages received after `since`, newest first.
    func codes(since: Date) async -> Result<[OneTimeCodes.Found], Failure> {
        do {
            let after = Int(since.timeIntervalSince1970)
            // `after:` takes seconds since 1970 (`newer_than:10m` would mean ten months).
            let list = try await api("/gmail/v1/users/me/messages", query: ["q": "after:\(after)", "maxResults": "10"])
            let ids = (list["messages"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            for id in ids where !seen.keys.contains(id) {
                let message = try await api("/gmail/v1/users/me/messages/\(id)", query: ["format": "raw"])
                let received = Date(timeIntervalSince1970: (Double(message["internalDate"] as? String ?? "") ?? 0) / 1000)
                let raw = (message["raw"] as? String).flatMap { Data(base64URLEncoded: $0) } ?? Data()
                let read = OneTimeCodes.code(inMessage: raw, snippet: message["snippet"] as? String ?? "")
                seen[id] = read.code.map { OneTimeCodes.Found(code: $0, source: "Gmail", from: read.from, date: received) }
            }
            return .success(seen.values.compactMap { $0 }.filter { $0.date > since }.sorted { $0.date > $1.date })
        } catch let failure as Failure {
            return .failure(failure)
        } catch {
            return .failure(Failure(error.localizedDescription))
        }
    }

    // MARK: HTTP

    private func api(_ path: String, query: [String: String]) async throws -> [String: Any] {
        guard let saved = credentials ?? store.load() else { throw Failure("Gmail isn't connected.", signedOut: true) }
        credentials = saved
        do {
            return try await get(path, query: query, token: try await token(for: saved))
        } catch let failure as Failure where failure.message == "401" {
            accessToken = nil  // expired early or revoked: renew once
            return try await get(path, query: query, token: try await token(for: saved))
        }
    }

    private func token(for saved: Credentials) async throws -> String {
        if let accessToken, Date.now < accessExpiry { return accessToken }
        let answer = try await post(endpoints.token, [
            "client_id": saved.clientID, "client_secret": saved.clientSecret,
            "refresh_token": saved.refreshToken, "grant_type": "refresh_token",
        ])
        guard let access = answer["access_token"] as? String else {
            throw Failure("Google no longer accepts Sail's Gmail sign-in. Connect again in Settings › Passwords.", signedOut: true)
        }
        refreshes += 1
        keep(access: access, expiresIn: answer["expires_in"])
        return access
    }

    private func keep(access: String, expiresIn: Any?) {
        accessToken = access
        let seconds = (expiresIn as? Double) ?? (expiresIn as? Int).map(Double.init) ?? 3600
        accessExpiry = Date.now.addingTimeInterval(max(0, seconds - 30))
    }

    private func get(_ path: String, query: [String: String], token: String) async throws -> [String: Any] {
        var components = URLComponents(url: endpoints.api.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw Failure("401") }
        guard status == 200, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure("Gmail answered \(status).")
        }
        return json
    }

    private func post(_ url: URL, _ form: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.union(.init(charactersIn: "-._~"))
        request.httpBody = Data(form.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").utf8)
        let (data, response) = try await session.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 400 || status == 401, json["error"] as? String == "invalid_grant" {
            throw Failure("Google no longer accepts Sail's Gmail sign-in. Connect again in Settings › Passwords.", signedOut: true)
        }
        guard status == 200 else {
            let reason = (json["error_description"] as? String) ?? (json["error"] as? String) ?? "HTTP \(status)"
            throw Failure("Google refused: \(reason)")
        }
        return json
    }

    private static func randomURLSafe(bytes count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes).base64URLEncoded
    }
}

/// Waits on 127.0.0.1 for the browser to come back from Google's sign-in with `?code=…&state=…`.
final class LoopbackReceiver: @unchecked Sendable {
    private let listener: NWListener
    private var ready = false
    private var answer: CheckedContinuation<[String: String]?, Never>?
    private var answered = false

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)  // loopback only
        listener = try NWListener(using: parameters)
    }

    func start() async -> UInt16? {
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                let target = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let query = Dictionary(URLComponents(string: target)?.queryItems?.compactMap { item in
                    item.value.map { (item.name, $0) } } ?? [], uniquingKeysWith: { a, _ in a })
                let isAnswer = query["code"] != nil || query["error"] != nil
                let body = isAnswer
                    ? "<!doctype html><meta charset=utf-8><title>Sail</title><body style=\"font:15px -apple-system;margin:40px\">"
                        + (query["error"] == nil ? "Sail is connected to Gmail. You can close this tab." : "Sign-in stopped. You can close this tab.")
                    : "Not found"
                let head = "HTTP/1.1 \(isAnswer ? 200 : 404) OK\r\nContent-Type: text/html; charset=utf-8\r\n"
                    + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + body).utf8), isComplete: true,
                                completion: .contentProcessed { _ in connection.cancel() })
                if isAnswer { self?.finish(query) }
            }
        }
        return await withCheckedContinuation { (done: CheckedContinuation<UInt16?, Never>) in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.ready else { return }
                switch state {
                case .ready: ready = true; done.resume(returning: listener.port?.rawValue)
                case .failed, .cancelled: ready = true; done.resume(returning: nil)
                default: break
                }
            }
            listener.start(queue: .main)
        }
    }

    /// The query of the browser's request, or nil after `timeout` seconds.
    @MainActor func waitForCallback(timeout: Double) async -> [String: String]? {
        await withCheckedContinuation { continuation in
            answer = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                self?.finish(nil)
            }
        }
    }

    private func finish(_ query: [String: String]?) {
        DispatchQueue.main.async { [self] in
            guard !answered, let answer else { return }
            answered = true
            answer.resume(returning: query)
        }
    }

    func stop() { listener.cancel() }
}

extension Data {
    var base64URLEncoded: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded text: String) {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }
}

extension Browser {
    var gmailConnected: Bool { Edition.hasGmailCodes && !settings.gmailAccount.isEmpty }

    /// Settings › Passwords › Connect Gmail.
    func connectGmail() {
        let id = settings.gmailClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = gmail.secretDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !secret.isEmpty else {
            gmail.status = "Paste your OAuth client ID and client secret first."
            return
        }
        gmail.isConnecting = true
        gmail.status = "Finish signing in to Google in the browser tab that opened…"
        Task { @MainActor in
            do {
                let connected = try await gmail.connect(clientID: id, secret: secret)
                settings.gmailAccount = connected.email
                markDirty()
                gmail.secretDraft = ""
                gmail.status = nil
            } catch {
                gmail.status = (error as? GmailCodes.Failure)?.message ?? error.localizedDescription
            }
            gmail.isConnecting = false
        }
    }

    func disconnectGmail() {
        gmail.disconnect()
        settings.gmailAccount = ""
        markDirty()
    }
}
