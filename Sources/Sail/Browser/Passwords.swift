import WebKit
import LocalAuthentication

/// Login forms: notice them, fill them on request, and offer to save what you sign in with.
///
/// A script in every frame runs in Sail's own script world (pages can't see or call it). It tells
/// Sail when a frame has a login form and what was submitted on one, and fills a form when asked.
/// Security rules:
/// - The site a message came from is taken from WebKit (`frameInfo.securityOrigin`), never from
///   anything the page says, and a password is only ever sent into a frame of its own site.
/// - Nothing is filled automatically: you choose an account from the key button in the URL bar.
/// - Nothing is saved without asking.
enum Passwords {
    static let handlerName = "sailLogins"

    static let script = WKUserScript(source: """
    (() => {
      const post = (message) => { try { window.webkit.messageHandlers.\(handlerName).postMessage(message); } catch (e) {} };
      const visible = (el) => !!(el.offsetWidth || el.offsetHeight || el.getClientRects().length);
      const passwordFields = () => [...document.querySelectorAll('input[type=password]')].filter(visible);
      const isTextual = (i) => ['text', 'email', 'tel', ''].includes((i.getAttribute('type') || '').toLowerCase());

      // The username field: the last visible text/email field before the password field.
      const usernameFor = (password) => {
        const scope = password ? (password.form || document) : document;
        const fields = [...scope.querySelectorAll('input')].filter(i => isTextual(i) && visible(i));
        const before = password ? fields.filter(i => i.compareDocumentPosition(password) & Node.DOCUMENT_POSITION_FOLLOWING) : fields;
        return before[before.length - 1]
          || document.querySelector('input[autocomplete~="username"], input[type=email]');
      };

      // Tell Sail once that this frame has a login form (also for forms added later by the page).
      let announced = false;
      const announce = () => {
        if (announced) return;
        if (passwordFields().length || document.querySelector('input[autocomplete~="username"]')) {
          announced = true;
          post({ type: 'form' });
        }
      };
      announce();
      new MutationObserver(announce).observe(document.documentElement, { childList: true, subtree: true });

      // Set a value the way typing would, so the page's own scripts notice it.
      const setValue = (field, value) => {
        Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(field, value);
        field.dispatchEvent(new Event('input', { bubbles: true }));
        field.dispatchEvent(new Event('change', { bubbles: true }));
      };
      window.__sailFill = (username, password) => {
        const passwordField = passwordFields()[0];
        const usernameField = usernameFor(passwordField);
        if (usernameField && username) setValue(usernameField, username);
        if (passwordField) setValue(passwordField, password);
        return !!(usernameField || passwordField);
      };

      // Report a sign-in: form submit, a click on a form's button, or Enter in a password field.
      const report = (form) => {
        const candidates = form ? [...form.querySelectorAll('input[type=password]')] : passwordFields();
        const password = candidates.find(f => f.value);
        if (!password) return;
        const username = usernameFor(password);
        post({ type: 'submit', username: username ? username.value : '', password: password.value });
      };
      document.addEventListener('submit', (e) => report(e.target), true);
      document.addEventListener('click', (e) => {
        const button = e.target.closest && e.target.closest('button, input[type=submit]');
        if (button) report(button.form || button.closest('form'));
      }, true);
      document.addEventListener('keydown', (e) => {
        if (e.key === 'Enter' && e.target && e.target.type === 'password') report(e.target.form);
      }, true);
    })();
    """, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient)

    /// Receives the script's messages for one tab. Holds the tab weakly.
    final class Bridge: NSObject, WKScriptMessageHandler {
        weak var tab: Tab?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            // The sending frame's site, from WebKit itself (pages can't fake this).
            let frame = message.frameInfo
            let origin = frame.securityOrigin
            guard PasswordStore.allowsPasswords(scheme: origin.protocol, host: origin.host) else { return }
            let port = origin.port == 0 ? "" : ":\(origin.port)"
            guard let site = PasswordStore.site(for: URL(string: "\(origin.protocol)://\(origin.host)\(port)")) else { return }
            let username = body["username"] as? String ?? ""
            let password = body["password"] as? String ?? ""
            MainActor.assumeIsolated {
                guard let tab else { return }
                switch type {
                case "form":
                    tab.loginFrames[site] = frame
                    tab.loginSites.insert(site)
                case "submit":
                    tab.browser?.loginSubmitted(site: site, username: username, password: password, tab: tab)
                default:
                    break
                }
            }
        }
    }

    /// A sign-in Sail is asking whether to save (shown in a bar above the page).
    struct PendingSave: Equatable {
        var tabID: UUID
        var site: String
        var username: String
        var password: String
        var isUpdate: Bool
    }
}

extension Tab {
    func installPasswordWatcher(on webView: WKWebView) {
        loginBridge.tab = self
        let controller = webView.configuration.userContentController
        controller.addUserScript(Passwords.script)
        controller.add(loginBridge, contentWorld: .defaultClient, name: Passwords.handlerName)
    }

    func removePasswordWatcher(from webView: WKWebView) {
        webView.configuration.userContentController
            .removeScriptMessageHandler(forName: Passwords.handlerName, contentWorld: .defaultClient)
        resetLogins()
    }

    /// A new page replaces the frames that had login forms.
    func resetLogins() {
        loginFrames = [:]
        loginSites = []
    }

    /// Fills a saved login into this tab's form, only in a frame belonging to the login's site.
    func fill(_ login: PasswordStore.Login, password: String) {
        guard let webView, let frame = loginFrames[login.site] else { return }
        webView.callAsyncJavaScript("return window.__sailFill && window.__sailFill(u, p)",
                                    arguments: ["u": login.username, "p": password], in: frame, in: .defaultClient)
    }
}

extension Browser {
    /// Saved logins for the sites with a login form in this tab.
    func savedLogins(for tab: Tab) -> [PasswordStore.Login] {
        let _ = passwordsRevision
        return tab.loginSites.sorted().flatMap { site -> [PasswordStore.Login] in
            if let cached = loginsCache[site] { return cached }
            let logins = passwords.logins(for: site)
            loginsCache[site] = logins
            return logins
        }
    }

    func fill(_ login: PasswordStore.Login, in tab: Tab) {
        guard let password = passwords.password(for: login) else { return }
        tab.fill(login, password: password)
    }

    /// Called when a page reports a sign-in. Asks to save (or update) unless it's already saved,
    /// the site is on the "never" list, or it's the same thing we just asked about.
    func loginSubmitted(site: String, username: String, password: String, tab: Tab) {
        guard !password.isEmpty, !settings.neverSavePasswordSites.contains(site) else { return }
        let existing = passwords.password(for: PasswordStore.Login(site: site, username: username))
        if existing == password { return }
        let pending = Passwords.PendingSave(tabID: tab.id, site: site, username: username, password: password,
                                            isUpdate: existing != nil)
        if pendingSave == pending { return }
        pendingSave = pending
    }

    func savePending() {
        guard let pending = pendingSave else { return }
        passwords.save(site: pending.site, username: pending.username, password: pending.password)
        pendingSave = nil
        passwordsChanged()
    }

    func neverSaveForPendingSite() {
        guard let pending = pendingSave else { return }
        settings.neverSavePasswordSites.insert(pending.site)
        pendingSave = nil
        markDirty()
    }

    func passwordsChanged() {
        loginsCache = [:]
        passwordsRevision += 1
    }

    /// Asks for Touch ID or the Mac password before showing or copying passwords. Lasts 5 minutes.
    func authenticateForPasswords() async -> Bool {
        if let last = passwordsUnlockedAt, Date.now.timeIntervalSince(last) < 300 { return true }
        let context = LAContext()
        guard (try? await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                 localizedReason: "show your saved passwords")) == true else { return false }
        passwordsUnlockedAt = .now
        return true
    }
}
