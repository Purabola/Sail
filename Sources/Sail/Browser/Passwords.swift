import WebKit
import LocalAuthentication

/// Login forms: notice them, fill them on request, and offer to save what you sign in with.
///
/// A script in every frame runs in Sail's own script world (pages can't see or call it). It tells
/// Sail when a frame has a login form and what was submitted on one, and fills a form when asked.
/// Security rules:
/// - The site a message came from is taken from WebKit (`frameInfo.securityOrigin`), never from
///   anything the page says, and a password is only ever sent into a frame of its own site.
/// - When a login form appears, the most recently used saved account for that exact site is filled
///   in (only into empty fields, once per page; Settings can turn this off). Others are in the key
///   button in the URL bar.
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
      // Automatic fill: only when the password field is still empty (never over what you typed).
      window.__sailAutoFill = (username, password) => {
        const passwordField = passwordFields()[0];
        if (passwordField && passwordField.value) return false;
        const usernameField = usernameFor(passwordField);
        if (usernameField && usernameField.value && usernameField.value !== username) return false;
        return window.__sailFill(username, password);
      };
      window.__sailFill = (username, password) => {
        const passwordField = passwordFields()[0];
        const usernameField = usernameFor(passwordField);
        if (usernameField && username) setValue(usernameField, username);
        if (passwordField) setValue(passwordField, password);
        return !!(usernameField || passwordField);
      };

      // Verification code fields: one marked for one-time codes, one named like a code, or a row
      // of single-character boxes. Focusing one asks Sail to look for a code in Messages and Mail.
      const codeWords = /(one.?time|otp|verif|2fa|mfa|two.?factor|security.?code|auth.*code|passcode|sms.?code|^code$|[-_]code|code[-_])/i;
      const isCodeField = (el) => {
        if (!(el instanceof HTMLInputElement) || !['text', 'tel', 'number', ''].includes((el.getAttribute('type') || '').toLowerCase())) return false;
        if ((el.getAttribute('autocomplete') || '').includes('one-time-code')) return true;
        const label = [el.name, el.id, el.placeholder, el.getAttribute('aria-label')].join(' ');
        if (codeWords.test(label)) return true;
        return el.maxLength === 1 && singleBoxes(el).length >= 4;
      };
      const singleBoxes = (el) => {
        const scope = el.form || el.parentElement?.parentElement || document;
        return [...scope.querySelectorAll('input')].filter(i => i.maxLength === 1 && visible(i));
      };
      document.addEventListener('focusin', (e) => { if (isCodeField(e.target)) { lastCodeField = e.target; post({ type: 'code' }); } }, true);
      let lastCodeField = null;
      window.__sailFillCode = (code) => {
        const field = lastCodeField && lastCodeField.isConnected ? lastCodeField
          : [...document.querySelectorAll('input')].find(isCodeField);
        if (!field) return false;
        const boxes = field.maxLength === 1 ? singleBoxes(field) : [];
        if (boxes.length >= code.length) {
          [...code].forEach((digit, i) => setValue(boxes[i], digit));
          boxes[code.length - 1].focus();
        } else {
          setValue(field, code);
        }
        return true;
      };

      // Clicking into a login field asks Sail for the account menu (shown only with 2+ accounts).
      document.addEventListener('mousedown', (e) => {
        const field = e.target;
        if (!(field instanceof HTMLInputElement)) return;
        const password = passwordFields()[0];
        if (field.type === 'password' || (password && field === usernameFor(password))
            || field.getAttribute('autocomplete') === 'username') post({ type: 'pick' });
      }, true);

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
            if type == "code" {  // any https page may ask for a code
                guard origin.protocol == "https" || origin.host == "localhost" else { return }
                MainActor.assumeIsolated { if let tab { tab.browser?.codeFieldFocused(in: tab, frame: frame) } }
                return
            }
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
                    tab.browser?.autofill(tab, site: site)
                case "pick":
                    tab.browser?.showAccountMenu(in: tab, site: site)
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
        // A new page: a code offered for the previous one (e.g. just submitted) goes away.
        if let browser, browser.codeOffer?.tabID == id { browser.dismissCode() }
        codeFrame = nil
        loginFrames = [:]
        loginSites = []
        autofilledSites = []
    }

    /// Fills automatically (only empty fields), in a frame belonging to the login's site.
    /// Returns whether the fields took it (a page may still be drawing its form).
    func autofill(_ login: PasswordStore.Login, password: String) async -> Bool {
        guard let webView, let frame = loginFrame(for: login) else { return false }
        let filled = try? await webView.callAsyncJavaScript(
            "return window.__sailAutoFill ? window.__sailAutoFill(u, p) : false",
            arguments: ["u": login.username, "p": password], in: frame, contentWorld: .defaultClient)
        return (filled as? Bool) ?? false
    }

    /// Fills a saved login into this tab's form, only in a frame belonging to the login's site.
    /// The frame with a login form for this login: its own site, else a form on the same site
    /// under another subdomain.
    func loginFrame(for login: PasswordStore.Login) -> WKFrameInfo? {
        loginFrames[login.site] ?? loginFrames.first { PasswordStore.domain(of: $0.key) == PasswordStore.domain(of: login.site) }?.value
    }

    func fill(_ login: PasswordStore.Login, password: String) {
        guard let webView, let frame = loginFrame(for: login) else { return }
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
            let logins = passwords.logins(near: site)
            loginsCache[site] = logins
            return logins
        }
    }

    func fill(_ login: PasswordStore.Login, in tab: Tab) {
        guard let password = passwords.password(for: login) else { return }
        tab.fill(login, password: password)
        passwords.markUsed(login)
    }

    /// Clicked into a login field: with more than one saved account for the site, a menu right
    /// at the pointer (like Arc's) to pick which one fills in.
    func showAccountMenu(in tab: Tab, site: String) {
        guard let webView = tab.webView, webView.window != nil, visibleTabs.contains(where: { $0 === tab }) else { return }
        let logins = passwords.logins(near: site)
        guard logins.count > 1 else { return }
        let menu = NSMenu()
        let header = NSMenuItem(title: "Fill in a saved account", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for login in logins {
            let item = NSMenuItem(title: login.username.isEmpty ? "(no username)" : login.username,
                                  action: #selector(AccountMenuTarget.pick(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "person.crop.circle", accessibilityDescription: nil)
            if login.site != site { item.toolTip = login.site }
            item.target = AccountMenuTarget.shared
            item.representedObject = { [weak self, weak tab] in
                guard let self, let tab else { return }
                fill(login, in: tab)
                showToast("Auto-filled", symbol: "key.fill")
            } as () -> Void
            menu.addItem(item)
        }
        // At the pointer, just below the click (the field that was clicked).
        let point = webView.convert(webView.window!.mouseLocationOutsideOfEventStream, from: nil)
        menu.popUp(positioning: nil, at: NSPoint(x: point.x, y: point.y - 8), in: webView)
    }

    /// A login form appeared: fill in the saved account for this exact site (the most recently
    /// used one if there are several), once per page.
    func autofill(_ tab: Tab, site: String) {
        guard settings.autofillPasswords, !tab.autofilledSites.contains(site) else { return }
        let candidates = passwords.logins(near: site)
        navigationLog.log("login form on \(site, privacy: .public): \(candidates.count) saved login(s) for this site")
        guard let login = candidates.first, let password = passwords.password(for: login) else { return }
        tab.autofilledSites.insert(site)
        // Pages built with React/Angular often redraw their form just after it appears, clearing
        // an early fill: try a few times over the first seconds, until it sticks.
        Task { @MainActor in
            // Only ever fills empty fields, so checking again is harmless.
            var announced = false
            for delay in [0.0, 0.4, 0.8, 1.5, 3.0] {
                try? await Task.sleep(for: .seconds(delay))
                if await tab.autofill(login, password: password), !announced, visibleTabs.contains(where: { $0 === tab }) {
                    announced = true
                    showToast("Auto-filled", symbol: "key.fill")
                }
            }
            passwords.markUsed(login)
        }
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

/// Runs the closure stored on an account menu item.
final class AccountMenuTarget: NSObject {
    static let shared = AccountMenuTarget()
    @objc func pick(_ item: NSMenuItem) { (item.representedObject as? () -> Void)?() }
}
