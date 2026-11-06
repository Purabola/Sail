import Foundation
import Network
import WebKit

// An OAuth sign-in that runs entirely inside an embedded frame, like FRCDesignApp in Onshape:
// the frame (localhost, a site never visited at the top level) stores its sign-in state in a
// cookie as it redirects to the identity provider (127.0.0.1, the top page's own site, as
// oauth.onshape.com is to cad.onshape.com), which redirects back to the frame's callback; the
// callback signs in only if the cookie came back. Part of SAIL_SELFTEST; alone with
// SAIL_EMBED_SIGNIN_TEST=1.

extension Browser {
    func runEmbedSignInSelfTest(_ check: (Bool, String) -> Void) async {
        guard let server = try? EmbedSignInServer(), let port = await server.start() else {
            check(false, "embedded sign-in test server starts")
            return
        }
        defer { server.stop() }
        let profile = space.profile
        let cookieStore = profile.dataStore.httpCookieStore

        /// Signs in inside the frame from scratch; returns the top page's title, which the callback sets.
        func signIn() async -> String {
            for cookie in await cookieStore.allCookies() where cookie.domain == "localhost" {
                await cookieStore.deleteCookie(cookie)
            }
            let tab = open(URL(string: "http://127.0.0.1:\(port)/embed-top?run=\(UUID().uuidString.prefix(8))")!)
            defer { close(tab, discard: true) }
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(250))
                if tab.title.hasPrefix("embed:") { break }
            }
            return tab.title
        }

        // WebKit's default accept policy: the frame can't store its state, the way the app failed.
        await profile.setCookieAcceptPolicyAndWait(.onlyFromMainDocumentDomain)
        let strict = await signIn()
        // What Sail sets with Prevent cross-site tracking off (the default).
        profile.setPreventsCrossSiteTracking(settings.preventCrossSiteTracking)
        await profile.setCookieAcceptPolicyAndWait(settings.preventCrossSiteTracking ? .onlyFromMainDocumentDomain : .always)
        let sail = await signIn()
        check(strict == "embed: no login cookie",
              "embedded sign-in: the test reproduces the failure under WebKit's default cookie policy (got \(strict))")
        check(settings.preventCrossSiteTracking || sail == "embed: signed in",
              "embedded sign-in: a frame keeps its sign-in cookie through the identity provider and back (got \(sail))")
    }
}

/// The test's two sites on one loopback port. Runs on the main queue.
final class EmbedSignInServer: @unchecked Sendable {
    private let listener: NWListener
    private var ready = false

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback  // both 127.0.0.1 and ::1 (localhost)
        listener = try NWListener(using: parameters)
    }

    func start() async -> UInt16? {
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                let response = self?.respond(to: request) ?? ""
                connection.send(content: Data(response.utf8), isComplete: true,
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

    func stop() { listener.cancel() }

    private func respond(to request: String) -> String {
        let lines = request.components(separatedBy: "\r\n")
        let target = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        func header(_ name: String) -> String {
            lines.first { $0.lowercased().hasPrefix(name.lowercased() + ":") }
                .map { String($0.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces) } ?? ""
        }
        let host = header("Host")
        let port = host.split(separator: ":").last.map(String.init) ?? ""
        let components = URLComponents(string: "http://x" + target)
        let query = { (name: String) in components?.queryItems?.first { $0.name == name }?.value ?? "" }
        let cookies = header("Cookie").split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }

        func page(_ html: String, _ extra: String = "") -> String {
            "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\(extra)Content-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
        }
        func redirect(_ location: String, _ extra: String = "") -> String {
            "HTTP/1.1 302 Found\r\nLocation: \(location)\r\n\(extra)Content-Length: 0\r\nConnection: close\r\n\r\n"
        }
        switch components?.path ?? "/" {
        case "/embed-top":  // the host page (cad.onshape.com)
            return page("""
            <!doctype html><title>embed: waiting</title>
            <script>addEventListener('message', (e) => { document.title = 'embed: ' + e.data })</script>
            <iframe src="http://localhost:\(port)/sign-in?run=\(query("run"))" width="400" height="300"></iframe>
            """)
        case "/sign-in":  // the embedded app starts a sign-in (app.frcdesign.org/auth/sign-in)
            let state = query("run")
            return redirect("http://127.0.0.1:\(port)/authorize?state=\(state)",
                            "Set-Cookie: embed-login=\(state); Max-Age=600; Path=/; HttpOnly; SameSite=None\r\n")
        case "/authorize":  // the identity provider, already signed in (oauth.onshape.com)
            return redirect("http://localhost:\(port)/callback?state=\(query("state"))")
        case "/callback":  // back in the frame: signed in only if the state cookie came back
            let ok = !query("state").isEmpty && cookies.contains("embed-login=\(query("state"))")
            return page("<script>parent.postMessage('\(ok ? "signed in" : "no login cookie")', '*')</script>",
                        "Set-Cookie: embed-login=; Max-Age=0; Path=/; HttpOnly; SameSite=None\r\n")
        default:
            return "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
    }
}
