import SwiftUI
import AppKit
import Network

// First-run setup (PLAN.md §68): SAIL_ONBOARDING_TEST=1, then quit. With SAIL_ONBOARDING=1 as well it
// also checks the window itself (opened by itself, marked done and saved, the browser not blocked).
// Every macOS-facing step runs on stand-ins: never the default-browser switch, Notification Center,
// CoreLocation or the login Keychain. The local model step talks to a stand-in Ollama on a loopback
// port, never the real one at 127.0.0.1:11434.
extension Browser {
    func runOnboardingSelfTest(_ check: (Bool, String) -> Void) async {
        let env = ProcessInfo.processInfo.environment
        guard store.isTestStore else {
            check(false, "onboarding: needs SAIL_STATE_DIR (a throwaway state folder)")
            return
        }

        // 0. A brand-new install (this fresh state folder had no state.json) has setup not done.
        // (Not with SAIL_ONBOARDING=1: the forced window has already marked it done by now.)
        let startedFresh = !store.loadedStateFile && env["SAIL_ONBOARDING"] != "1"
        check(!startedFresh || (!settings.onboardingDone && Onboarding.shouldShow(settings: settings, env: [:])),
              "onboarding: a fresh state folder starts with setup not done and would show it (fresh \(startedFresh), done \(settings.onboardingDone))")

        // 1. When it shows by itself.
        let fresh = Settings()
        var done = Settings()
        done.onboardingDone = true
        check(Onboarding.shouldShow(settings: fresh, env: [:]) && !Onboarding.shouldShow(settings: done, env: [:]),
              "onboarding: shows on a brand-new install, not once done")
        check(!Onboarding.shouldShow(settings: fresh, env: ["SAIL_STATE_DIR": "/tmp/x"])
              && !Onboarding.shouldShow(settings: fresh, env: ["SAIL_BENCH_URLS": "https://example.com"]),
              "onboarding: a throwaway state folder or a benchmark never gets it unasked")
        check(Onboarding.shouldShow(settings: done, env: ["SAIL_ONBOARDING": "1", "SAIL_STATE_DIR": "/tmp/x"])
              && !Onboarding.shouldShow(settings: fresh, env: ["SAIL_ONBOARDING": "0"]),
              "onboarding: SAIL_ONBOARDING=1 forces it, =0 never")
        let decoder = JSONDecoder()
        let legacy = try? decoder.decode(Settings.self, from: Data("{\"sleepAfterMinutes\":30}".utf8))
        let roundTrip = (try? JSONEncoder().encode(fresh)).flatMap { try? decoder.decode(Settings.self, from: $0) }
        check(legacy?.onboardingDone == true && roundTrip?.onboardingDone == false,
              "onboarding: a save file from before setup existed counts as done; a new one's false survives saving (got \(String(describing: legacy?.onboardingDone)), \(String(describing: roundTrip?.onboardingDone)))")

        // 2. The window, when forced (opened by the browser window's presenter).
        if env["SAIL_ONBOARDING"] == "1", NSApp.windows.isEmpty {
            print("[selftest] SKIP onboarding: window checks (a background launch has no browser window to open it from)")
        } else if env["SAIL_ONBOARDING"] == "1" {
            var window: NSWindow?
            for _ in 0..<40 where window == nil {
                try? await Task.sleep(for: .milliseconds(100))
                window = NSApp.windows.first { $0.identifier?.rawValue.contains(Onboarding.windowID) == true && $0.isVisible }
            }
            check(window != nil && settings.onboardingDone, "onboarding: the window opens by itself and marks setup done (window \(window != nil), done \(settings.onboardingDone); windows \(NSApp.windows.map { "\($0.identifier?.rawValue ?? "-")/\($0.isVisible)" }))")
            check(NSApp.modalWindow == nil && window?.sheetParent == nil && NSWindow.browser != nil,
                  "onboarding: not modal, not a sheet; the browser window is still there")
            try? await Task.sleep(for: .milliseconds(1500))  // the 1 s save throttle
            let saved = (try? Data(contentsOf: store.directory.appendingPathComponent("state.json")))
                .flatMap { try? decoder.decode(SavedState.self, from: $0) }
            check(saved?.settings.onboardingDone == true, "onboarding: done is saved to state.json")
            window?.performClose(nil)
            try? await Task.sleep(for: .milliseconds(300))
            check(NSWindow.browser != nil, "onboarding: closing it leaves the browser")
        }

        if let folder = env["SAIL_ONBOARDING_RENDER"] { await renderOnboarding(into: URL(fileURLWithPath: folder, isDirectory: true)) }

        // 3. The steps on stand-ins.
        var calls: [String] = []
        var defaultAnswer: (Bool, String?) = (false, "declined")
        var presence = LocalModel.OllamaPresence.missing
        var engine: LocalModel.Engine?
        var hasModel = false
        var fake = OnboardingModel.Actions()
        fake.makeDefaultBrowser = { calls.append("default"); return defaultAnswer }
        fake.requestNotifications = { calls.append("notifications"); return true }
        fake.requestLocation = { calls.append("location"); return false }
        fake.unlockKeychain = { calls.append("keychain"); return true }
        fake.resolveEngine = { engine }
        fake.detectOllama = { presence }
        fake.ollamaHasModel = { hasModel }
        let model = OnboardingModel()
        model.actions = fake
        var finishes = 0
        model.onFinish = { finishes += 1 }

        check(model.step == .welcome && model.number == 1, "onboarding: starts at Welcome")
        model.next()
        await model.makeDefaultBrowser()
        let declined = model.defaultBrowserResult ?? ""
        defaultAnswer = (true, nil)
        await model.makeDefaultBrowser()
        check(model.step == .defaultBrowser && declined.contains("kept your current browser") && declined.contains("declined")
              && model.defaultBrowserNow && model.defaultBrowserResult == "Sail is now your default browser.",
              "onboarding: default browser shows macOS's answer (declined: \(declined))")
        model.skip()
        check(model.step == .permissions && model.skipped == [.defaultBrowser], "onboarding: Skip moves on and is remembered")
        await model.requestNotifications()
        await model.requestLocation()
        check(model.notificationsResult == "Notifications allowed." && model.locationResult?.hasPrefix("Not allowed") == true,
              "onboarding: permissions show each answer")
        model.next()
        await model.unlockKeychain()
        check(model.step == .keychain && model.keychainOK == true && calls.filter { $0 == "keychain" }.count == 1,
              "onboarding: the keychain step reads the vault key once")
        model.next()
        check(model.step == .localModel && model.isLast, "onboarding: the local model step is last")
        var statuses: [OnboardingModel.ModelStatus] = []
        for (p, e, h) in [(LocalModel.OllamaPresence.missing, LocalModel.Engine?.none, false), (.installedNotRunning, nil, false),
                          (.running, nil, false), (.running, nil, true), (.missing, .gateway, false)] {
            (presence, engine, hasModel) = (p, e, h)
            await model.checkLocalModel()
            statuses.append(model.modelStatus)
        }
        check(statuses == [.ollamaMissing, .ollamaNotRunning, .needsDownload, .ready(.ollama), .ready(.gateway)],
              "onboarding: local model status follows Ollama and the engines (got \(statuses))")
        var setting = "gateway"
        var appleSilicon = true
        model.actions.engineSetting = { setting }
        model.actions.canRunOllamaModel = { appleSilicon }
        (presence, engine, hasModel) = (.running, nil, true)
        await model.checkLocalModel()
        let gatewayOnly = model.modelStatus
        (setting, hasModel, appleSilicon) = ("auto", false, false)
        await model.checkLocalModel()
        let intel = model.modelStatus
        appleSilicon = true
        check(gatewayOnly == .gatewayUnavailable && intel == .unsupportedMac,
              "onboarding: Engine Gateway never offers Ollama; an Intel Mac isn't offered the download (got \(gatewayOnly), \(intel))")
        model.back()
        check(model.step == .keychain, "onboarding: Back goes back")
        model.next()
        model.next()  // Done on the last step
        model.finish()  // a second finish (the close button) does nothing more
        check(model.finished && finishes == 1, "onboarding: Done finishes once (\(finishes))")
        let skipping = OnboardingModel()
        var skipFinishes = 0
        skipping.onFinish = { skipFinishes += 1 }
        skipping.finish()
        check(skipping.finished && skipFinishes == 1 && skipping.step == .welcome, "onboarding: Skip Setup ends it from the first step")
        check(calls == ["default", "default", "notifications", "location", "keychain"], "onboarding: only the steps asked reached the stand-ins (\(calls))")

        // 4. The real keychain action in a throwaway store opens nothing (no Keychain at all).
        let live = OnboardingModel.Actions.live(browser: self, openWindow: { _ in })
        if env["SAIL_TEST_KEYCHAIN"] == nil {
            let opened = await live.unlockKeychain()
            check(!opened, "onboarding: the vault step in a throwaway store never reaches the Keychain")
        } else {
            // The real path against the throwaway keychain file: the same PasswordStore autofill uses.
            let opened = await live.unlockKeychain()
            let again = await live.unlockKeychain()
            check(opened && again && passwords.logins(for: "example.test").isEmpty,
                  "onboarding: the vault step opens the vault in the test keychain, and autofill reuses it (opened \(opened), again \(again))")
        }

        await onboardingSkipAndPersistChecks(check)
        await onboardingDownloadChecks(check)
        await onboardingEngineChecks(check)
    }

    /// 5. The local model step against a stand-in Ollama (the real LocalModel code, a loopback port).
    private func onboardingDownloadChecks(_ check: (Bool, String) -> Void) async {
        guard let server = try? ModelStubServer(), let port = await server.start(),
              let mock = URL(string: "http://127.0.0.1:\(port)") else {
            check(false, "onboarding: couldn't start the stand-in Ollama")
            return
        }
        defer { server.stop() }
        let local = LocalModel.shared
        local.ollamaURL = mock
        local.gatewayURL = mock  // answers 404 for /v1/models: no gateway model
        local.testEndpoint = nil
        server.ollamaModels = []
        guard local.ollamaURL.port == Int(port), local.ollamaURL.port != 11434 else {
            check(false, "onboarding: refusing to pull: Ollama isn't the stand-in (\(local.ollamaURL))")
            return
        }
        let real = OnboardingModel()
        var actions = OnboardingModel.Actions.live(browser: self, openWindow: { _ in })
        actions.openURL = { _ in }
        real.actions = actions
        await real.checkLocalModel()
        check(real.modelStatus == .needsDownload, "onboarding: Ollama without the model offers the download (got \(real.modelStatus))")
        await real.downloadModel()
        check(local.pull == .done && real.modelStatus == .ready(.ollama) && local.activeEngine == .ollama
              && server.pulls.last == LocalModel.ollamaModel,
              "onboarding: the download pulls \(LocalModel.ollamaModel), then it's ready (pull \(local.pull), status \(real.modelStatus), asked \(server.pulls))")
        server.pullMode = .slow
        let pulling = Task { await real.downloadModel() }
        for _ in 0..<30 {
            if case .pulling(let fraction, _) = local.pull, fraction > 0 { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let midway = local.pull
        real.cancelDownload()
        await pulling.value
        check({ if case .pulling(let fraction, _) = midway { return fraction > 0 } else { return false } }() && local.pull == .cancelled,
              "onboarding: Cancel stops a running download (midway \(midway), now \(local.pull))")
    }
}

extension Browser {
    /// Each step as a PNG (ImageRenderer, no window), light and dark, with stand-in answers.
    func renderOnboarding(into folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = OnboardingModel.shared
        for step in OnboardingStep.allCases {
            model.reset()
            var actions = OnboardingModel.Actions()
            actions.arcDataExists = { true }
            actions.detectOllama = { .running }
            model.actions = actions
            for _ in 0..<step.rawValue { model.next() }
            if step == .localModel { await model.checkLocalModel() }
            for dark in [false, true] {
                let renderer = ImageRenderer(content: OnboardingView(rendering: true).environment(self)
                    .environment(\.colorScheme, dark ? .dark : .light))
                renderer.scale = 2
                guard let image = renderer.cgImage,
                      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { continue }
                try? png.write(to: folder.appendingPathComponent("\(step.rawValue + 1)-\(step)-\(dark ? "dark" : "light").png"))
            }
        }
        model.reset()
        print("[onboarding] rendered into \(folder.path)")
    }
}


extension Browser {
    /// Skipping every step finishes setup, marks it done, saves it, and it never shows again on the
    /// next launch (the saved state read back by a second Store). An existing user's state.json
    /// without the key counts as done. The browser keeps working throughout.
    fileprivate func onboardingSkipAndPersistChecks(_ check: (Bool, String) -> Void) async {
        var asked: [String] = []
        var stubs = OnboardingModel.Actions()
        stubs.makeDefaultBrowser = { asked.append("default"); return (true, nil) }
        stubs.requestNotifications = { asked.append("notifications"); return true }
        stubs.requestLocation = { asked.append("location"); return true }
        stubs.unlockKeychain = { asked.append("keychain"); return true }
        stubs.resolveEngine = { asked.append("engine"); return nil }
        stubs.pullModel = { asked.append("pull") }
        let model = OnboardingModel()
        model.actions = stubs
        var finishes = 0
        model.onFinish = { [unowned self] in finishes += 1; Onboarding.markDone(self) }
        for _ in OnboardingStep.allCases { model.skip() }
        check(model.finished && finishes == 1 && model.skipped == Set(OnboardingStep.allCases) && asked.isEmpty,
              "onboarding: skipping every step finishes once, asks macOS nothing (finishes \(finishes), asked \(asked))")
        check(settings.onboardingDone && !Onboarding.shouldShow(settings: settings, env: [:]),
              "onboarding: after Skip, setup is done and wouldn't show again")
        check(NSApp.modalWindow == nil, "onboarding: nothing modal is left behind")
        let tabs = space.today.count
        let tab = open(URL(string: "about:blank")!)
        check(space.today.count == tabs + 1 && selectedTab === tab, "onboarding: the browser still opens and selects a tab")
        close(tab, discard: true)

        saveNow()
        let reloaded = Store().load()
        check(reloaded?.settings.onboardingDone == true
              && reloaded.map { !Onboarding.shouldShow(settings: $0.settings, env: [:]) } == true,
              "onboarding: done is saved and a relaunch (state.json read back) doesn't show it (\(String(describing: reloaded?.settings.onboardingDone)))")
        // The same file as an existing user's from before setup existed: no onboardingDone key.
        let stateURL = store.directory.appendingPathComponent("state.json")
        var legacyDone: Bool?
        if let data = try? Data(contentsOf: stateURL),
           var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           var saved = json["settings"] as? [String: Any], saved["onboardingDone"] != nil {
            saved["onboardingDone"] = nil
            json["settings"] = saved
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            legacyDone = (try? JSONSerialization.data(withJSONObject: json))
                .flatMap { try? decoder.decode(SavedState.self, from: $0) }?.settings.onboardingDone
        }
        check(legacyDone == true, "onboarding: an existing user's full state.json without the key counts as done (\(String(describing: legacyDone)))")
    }

    /// Engine detection, naming and previews off without an engine, the Ollama chat path, and the
    /// download's progress, cancel, success and error, all against stand-ins on loopback ports.
    fileprivate func onboardingEngineChecks(_ check: (Bool, String) -> Void) async {
        guard let gateway = try? ModelStubServer(), let gatewayPort = await gateway.start(),
              let ollama = try? ModelStubServer(), let ollamaPort = await ollama.start(),
              let dead = await ModelStubServer.unusedPort(),
              ![gatewayPort, ollamaPort, dead].contains(where: { [8000, 11434].contains($0) }) else {
            check(false, "onboarding: couldn't start the stand-in engines")
            return
        }
        defer { gateway.stop(); ollama.stop() }
        let local = LocalModel.shared
        local.testEndpoint = nil
        let gatewayUp = URL(string: "http://127.0.0.1:\(gatewayPort)")!
        let ollamaUp = URL(string: "http://127.0.0.1:\(ollamaPort)")!
        let down = URL(string: "http://127.0.0.1:\(dead)")!
        func use(gateway g: URL, ollama o: URL) {
            local.gatewayURL = g
            local.ollamaURL = o
            local.resetForTest()
        }

        // Engine auto-detect.
        gateway.gatewayModels = [LocalModel.defaultModel]
        ollama.ollamaModels = [LocalModel.ollamaModel]
        var results: [String] = []
        func record(_ label: String, _ setting: String) async {
            let engine = await local.resolveEngine(setting: setting)
            results.append("\(label)=\(engine?.rawValue ?? "nil")")
        }
        use(gateway: gatewayUp, ollama: ollamaUp)
        await record("both", "auto")
        check(local.activeEngine == .gateway && local.activeModel == LocalModel.defaultModel, "onboarding: Automatic prefers the gateway when it has the model (\(results))")
        let cancelled = Task { await local.resolveEngine(setting: "auto") }
        cancelled.cancel()
        let cancelledAnswer = await cancelled.value
        check(cancelledAnswer == nil && local.activeEngine == .gateway && local.state == .ready && local.gatewayRunning == true
              && !local.installed.isEmpty,
              "onboarding: a cancelled check leaves the last answer alone (engine \(String(describing: local.activeEngine)), state \(local.state))")
        var textOnly = LinkFacts()
        textOnly.text = String(repeating: "Plain page text. ", count: 20)
        check(Browser.unansweredPhase(textOnly, hasEngine: local.hasEngine) == .failed("The model on this Mac didn't answer in time"),
              "onboarding: an engine that didn't answer a preview is a failure")
        use(gateway: down, ollama: ollamaUp)
        await record("ollamaOnly", "auto")
        check(local.activeEngine == .ollama && local.activeModel == LocalModel.ollamaModel && local.state == .ready,
              "onboarding: gateway down, Ollama with the model: Ollama (\(results))")
        ollama.ollamaModels = []
        await record("ollamaEmpty", "auto")
        check(local.activeEngine == nil && local.state == .missing(LocalModel.ollamaModel),
              "onboarding: Ollama without the model: no engine (state \(local.state))")
        use(gateway: down, ollama: down)
        await record("none", "auto")
        check(local.activeEngine == nil && local.state == .notRunning, "onboarding: both down: no engine (state \(local.state))")
        gateway.gatewayModels = ["some-70b-model"]
        use(gateway: gatewayUp, ollama: down)
        await record("bigOnly", "auto")
        check(local.activeEngine == nil, "onboarding: a gateway with only models too big for Sail: no engine (\(results))")
        gateway.gatewayModels = [LocalModel.defaultModel]
        ollama.ollamaModels = [LocalModel.ollamaModel]
        use(gateway: gatewayUp, ollama: ollamaUp)
        let gatewayHits = gateway.hits.count
        await record("explicitOllama", "ollama")
        check(local.activeEngine == .ollama && gateway.hits.count == gatewayHits,
              "onboarding: Engine Ollama ignores the gateway (asked the gateway \(gateway.hits.count - gatewayHits) times)")
        ollama.ollamaModels = []
        await record("explicitOllamaEmpty", "ollama")
        check(local.activeEngine == nil, "onboarding: Engine Ollama without Ollama's model is none, even with the gateway ready")
        await record("explicitGateway", "gateway")
        check(local.activeEngine == .gateway, "onboarding: Engine Gateway uses the gateway")
        print("[onboarding] engines: \(results.joined(separator: " "))")

        // Naming and previews quietly off with no engine.
        use(gateway: down, ollama: down)
        var started = Date.now
        let noTitle = await local.title(forText: "Unit 4 review packet for chemistry", site: "Schoology",
                                        url: "https://example.test/none", modelFile: "", engine: "auto")
        var pieces = 0
        let noPreview = await local.previewBullets(text: "Some page text", facts: "", title: "A page", site: "example.test",
                                                   product: false, modelFile: "", engine: "auto") { _ in pieces += 1; return true }
        var elapsed = Date.now.timeIntervalSince(started)
        check(noTitle == nil && noPreview == nil && pieces == 0 && local.calls == 0 && elapsed < 5,
              "onboarding: no engine: title and preview are nil, nothing asked (calls \(local.calls), \(String(format: "%.2f", elapsed)) s)")
        check(!local.hasEngine && Browser.unansweredPhase(textOnly, hasEngine: local.hasEngine) == .done,
              "onboarding: no engine: a page preview shows the page's facts, not a failure")
        use(gateway: down, ollama: ollamaUp)  // Ollama runs but hasn't got the model
        started = .now
        let noTitle2 = await local.title(forText: "Unit 4 review packet", site: "Schoology", url: "https://example.test/none2",
                                         modelFile: "", engine: "auto")
        elapsed = Date.now.timeIntervalSince(started)
        check(noTitle2 == nil && local.calls == 0 && ollama.chats.isEmpty && elapsed < 5,
              "onboarding: Ollama without the model: no title, no chat request (calls \(local.calls), chats \(ollama.chats.count))")

        // The Ollama chat path.
        ollama.ollamaModels = [LocalModel.ollamaModel]
        use(gateway: down, ollama: ollamaUp)
        let title = await local.title(forText: "Unit 4 review packet for chemistry", site: "Schoology",
                                      url: "https://example.test/ollama", modelFile: "", engine: "auto")
        let titleAsk = ollama.chats.last
        check(title == "Unit 4 Review Packet" && titleAsk?["model"] as? String == LocalModel.ollamaModel
              && titleAsk?["stream"] as? Bool == false && titleAsk?["think"] as? Bool == false && local.calls == 1,
              "onboarding: a title comes from Ollama's /api/chat (got \(String(describing: title)), asked \(String(describing: titleAsk?["model"])))")
        var seen: [String] = []
        let preview = await local.previewBullets(text: "Page text about the unit", facts: "", title: "Unit 4", site: "example.test",
                                                 product: false, modelFile: "", engine: "auto") { seen.append($0); return true }
        check(preview == "- First fact\n- Second fact" && seen.count >= 2 && ollama.chats.last?["stream"] as? Bool == true
              && local.calls == 2,
              "onboarding: a preview streams from Ollama, thinking left out (got \(String(describing: preview)), \(seen.count) pieces)")
        use(gateway: gatewayUp, ollama: ollamaUp)
        let explicit = await local.title(forText: "Unit 4 review packet", site: "Schoology", url: "https://example.test/explicit",
                                         modelFile: "", engine: "ollama")
        check(explicit == "Unit 4 Review Packet" && !gateway.hits.contains("POST /v1/chat/completions"),
              "onboarding: Engine Ollama names tabs with Ollama, never the gateway (got \(String(describing: explicit)))")

        // The download: progress, Cancel, success, an error line.
        use(gateway: down, ollama: ollamaUp)
        ollama.ollamaModels = []
        ollama.pullMode = .slow
        let first = Task { await local.pullOllamaModel() }
        var fractions: [Double] = []
        for _ in 0..<150 {
            if case .pulling(let fraction, _) = local.pull, fraction > (fractions.last ?? 0) { fractions.append(fraction) }
            if fractions.count >= 3 { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        check(fractions.count >= 3 && fractions == fractions.sorted(), "onboarding: the download's progress rises (\(fractions))")
        local.cancelPull()
        await first.value
        for _ in 0..<50 where !ollama.pullClosed { try? await Task.sleep(for: .milliseconds(20)) }
        check(local.pull == .cancelled && ollama.pullClosed, "onboarding: Cancel ends it and closes the connection (pull \(local.pull), closed \(ollama.pullClosed))")
        ollama.pullMode = .fast
        ollama.chatFails = true  // downloaded, but this Ollama can't run it
        await local.pullOllamaModel()
        check({ if case .failed(let why) = local.pull { return why.contains("couldn't run it") } else { return false } }(),
              "onboarding: a model Ollama can't run fails the download, not Ready (\(local.pull))")
        ollama.chatFails = false
        ollama.ollamaModels = []
        let chatsBefore = ollama.chats.count
        await local.pullOllamaModel()
        let tried = ollama.chats.dropFirst(chatsBefore).contains { ($0["options"] as? [String: Any])?["num_predict"] as? Int == 1 }
        let afterPull = await local.resolveEngine(setting: "auto")
        check(local.pull == .done && afterPull == .ollama && tried,
              "onboarding: a second download completes, runs once, and Ollama is ready (pull \(local.pull), engine \(String(describing: afterPull)), tried \(tried))")
        ollama.pullMode = .error
        await local.pullOllamaModel()
        check(local.pull == .failed("pull model manifest: file does not exist"), "onboarding: an error line fails the download (\(local.pull))")
        use(gateway: down, ollama: down)
        await local.pullOllamaModel()
        check({ if case .failed = local.pull { return true } else { return false } }(), "onboarding: Ollama not running: the download fails (\(local.pull))")
        local.resetForTest()
    }
}

/// A stand-in for both engines on a loopback port. Gateway side: GET /v1/models and POST
/// /v1/chat/completions. Ollama side: /api/version, /api/tags, /api/chat (plain or NDJSON stream,
/// with a `thinking` piece that must be ignored) and /api/pull (fast, slow, or an error line).
/// A nil model list answers 404. Runs on the main queue.
final class ModelStubServer: @unchecked Sendable {
    enum PullMode { case fast, slow, error }
    private let listener: NWListener
    private var ready = false
    private var held: [NWConnection] = []
    var gatewayModels: [String]?
    var ollamaModels: [String]?
    var pullMode = PullMode.fast
    /// /api/chat answers 500 (a model Ollama downloaded but can't load).
    var chatFails = false
    /// The model each /api/pull asked for.
    private(set) var pulls: [String] = []
    /// Each /api/chat body.
    private(set) var chats: [[String: Any]] = []
    /// "METHOD /path" of every request.
    private(set) var hits: [String] = []
    /// The client closed a slow pull's connection.
    private(set) var pullClosed = false

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
    }

    /// A loopback port nothing listens on (a listener opened and closed again).
    static func unusedPort() async -> UInt16? {
        guard let probe = try? ModelStubServer(), let port = await probe.start() else { return nil }
        probe.stop()
        try? await Task.sleep(for: .milliseconds(100))
        return port
    }

    func start() async -> UInt16? {
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            self?.read(connection, Data())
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
        held.forEach { $0.cancel() }
        held = []
        listener.cancel()
    }

    /// Reads until the headers and the whole body (Content-Length) are in.
    private func read(_ connection: NWConnection, _ sofar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, _ in
            guard let self else { return }
            let all = sofar + (data ?? Data())
            let text = String(decoding: all, as: UTF8.self)
            guard let split = text.range(of: "\r\n\r\n") else {
                if !complete { self.read(connection, all) }
                return
            }
            let head = String(text[..<split.lowerBound])
            let length = head.split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
            let body = String(text[split.upperBound...])
            if body.utf8.count < length, !complete { self.read(connection, all); return }
            self.respond(head: head, body: body, on: connection)
        }
    }

    private func respond(head: String, body: String, on connection: NWConnection) {
        let parts = head.split(separator: " ")
        let method = parts.first.map(String.init) ?? "", path = parts.dropFirst().first.map(String.init) ?? "/"
        hits.append("\(method) \(path)")
        let json = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
        func send(_ status: String, _ type: String, _ text: String, complete: Bool = true) {
            let header = complete ? "Content-Length: \(text.utf8.count)\r\n" : ""
            let data = Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\n\(header)Connection: close\r\n\r\n\(text)".utf8)
            connection.send(content: data, isComplete: complete, completion: .contentProcessed { _ in if complete { connection.cancel() } })
        }
        func notFound() { send("404 Not Found", "text/plain", "404 page not found") }
        func line(_ object: [String: Any]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self) + "\n"
        }
        switch (method, path) {
        case ("GET", "/v1/models"):
            guard let models = gatewayModels else { return notFound() }
            send("200 OK", "application/json", line(["object": "list", "data": models.map { ["id": $0, "object": "model"] }]))
        case ("POST", "/v1/chat/completions"):
            guard gatewayModels != nil else { return notFound() }
            send("200 OK", "application/json", line(["choices": [["message": ["role": "assistant", "content": "Gateway Title"]]]]))
        case ("GET", "/api/version"):
            guard ollamaModels != nil else { return notFound() }
            send("200 OK", "application/json", "{\"version\":\"0.0.0-test\"}")
        case ("GET", "/api/tags"):
            guard let models = ollamaModels else { return notFound() }
            send("200 OK", "application/json", line(["models": models.map { ["name": $0, "model": $0, "capabilities": ["completion"]] }]))
        case ("POST", "/api/chat"):
            guard ollamaModels != nil else { return notFound() }
            chats.append(json ?? [:])
            if chatFails { return send("500 Internal Server Error", "application/json", "{\"error\":\"unable to load model\"}") }
            if json?["stream"] as? Bool == true {
                let pieces = [line(["message": ["role": "assistant", "content": "", "thinking": "Let me think."], "done": false]),
                              line(["message": ["role": "assistant", "content": "- First fact\n"], "done": false]),
                              line(["message": ["role": "assistant", "content": "- Second fact"], "done": false]),
                              line(["message": ["role": "assistant", "content": ""], "done": true])]
                send("200 OK", "application/x-ndjson", pieces.joined())
            } else {
                send("200 OK", "application/json", line(["message": ["role": "assistant", "content": "Unit 4 Review Packet."], "done": true]))
            }
        case ("POST", "/api/pull"):
            pulls.append(json?["model"] as? String ?? "?")
            switch pullMode {
            case .fast:
                ollamaModels = (ollamaModels ?? []) + [json?["model"] as? String ?? LocalModel.ollamaModel]
                send("200 OK", "application/x-ndjson", """
                    {"status":"pulling manifest"}
                    {"status":"pulling abc","digest":"sha256:abc","completed":0,"total":1000}
                    {"status":"pulling abc","digest":"sha256:abc","completed":1000,"total":1000}
                    {"status":"verifying sha256 digest"}
                    {"status":"success"}

                    """)
            case .error:
                send("200 OK", "application/x-ndjson", "{\"status\":\"pulling manifest\"}\n{\"error\":\"pull model manifest: file does not exist\"}\n")
            case .slow:
                // A piece every 150 ms that never finishes; notes when the client hangs up.
                held.append(connection)
                pullClosed = false
                connection.stateUpdateHandler = { [weak self] state in
                    switch state { case .failed, .cancelled: self?.pullClosed = true; default: break }
                }
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, complete, error in
                    if complete || error != nil { self?.pullClosed = true }
                }
                send("200 OK", "application/x-ndjson", "{\"status\":\"pulling manifest\"}\n", complete: false)
                func piece(_ n: Int) {
                    guard n < 10, !pullClosed else { return }
                    connection.send(content: Data("{\"status\":\"pulling abc\",\"completed\":\(n * 100),\"total\":1000}\n".utf8),
                                    completion: .contentProcessed { _ in })
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { piece(n + 1) }
                }
                piece(1)
            }
        default:
            notFound()
        }
    }
}
