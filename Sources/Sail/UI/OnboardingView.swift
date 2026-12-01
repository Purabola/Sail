import SwiftUI

/// The first-run setup window (PLAN.md §68; logic in Browser/Onboarding.swift). Plain, one step at
/// a time, each with Skip and Next; Skip Setup or the close button ends it.
struct OnboardingView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    /// One model for the window (this toolchain has no `@State`); reset each time it opens.
    private var model: OnboardingModel { OnboardingModel.shared }
    /// The self-test's renders: draw the model as it is (no reset, no live actions).
    var rendering = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            Text("Step \(model.number) of \(OnboardingStep.allCases.count)")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.textSecondary)
            Text(model.step.title)
                .font(Theme.Fonts.display())
                .foregroundStyle(Theme.text)
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                switch model.step {
                case .welcome: welcome
                case .defaultBrowser: defaultBrowser
                case .permissions: permissions
                case .keychain: keychain
                case .localModel: localModel
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                Button("Skip Setup") { model.finish() }
                Spacer()
                if model.step != .welcome { Button("Back") { model.back() } }
                if !model.isLast { Button("Skip") { model.skip() } }
                Button(model.isLast ? "Done" : "Next") { model.next() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .font(Theme.Fonts.body)
        .foregroundStyle(Theme.text)
        .buttonStyle(.key)
        .padding(Theme.Spacing.xxl)
        .frame(width: 520, height: 420, alignment: .topLeading)
        .background(Theme.desk)
        .task(id: model.step) {  // the local model step looks for a model when it comes up
            if model.step == .localModel, model.modelStatus == .unknown { await model.checkLocalModel() }
        }
        .onChange(of: LocalModel.shared.pull) { _, pull in
            // A download that finished (started here or in Settings) makes the model ready.
            guard !rendering, pull == .done, model.modelStatus == .needsDownload else { return }
            Task { await model.checkLocalModel() }
        }
        .onAppear {
            guard !rendering else { return }
            model.reset()
            model.actions = .live(browser: browser, openWindow: { openWindow(id: $0) })
            model.onFinish = { dismissWindow(id: Onboarding.windowID) }
            Onboarding.markDone(browser)  // seen once: never again by itself, however it ends
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(Theme.textSecondary)
    }

    private func result(_ text: String?, ok: Bool = true) -> some View {
        Group {
            if let text {
                Label(text, systemImage: ok ? "checkmark.circle.fill" : "info.circle")
                    .foregroundStyle(ok ? Theme.success : Theme.textSecondary)
            }
        }
    }

    // MARK: Steps

    @ViewBuilder private var welcome: some View {
        note("A few optional things to set up. Every step can be skipped, and the browser works the whole time. You can run this again from Settings › General.")
        if model.actions.arcDataExists() {
            Text("Arc is on this Mac. Sail can bring over its Spaces, pinned tabs, folders and split views.")
            Button("Import from Arc…") { model.actions.openArcImport() }
        } else {
            note("Coming from Arc? Arc's data wasn't found on this Mac. If you install it later, use File › Import from Arc.")
        }
    }

    @ViewBuilder private var defaultBrowser: some View {
        let _ = browser.defaultBrowserRevision
        if model.actions.isDefaultBrowser() || model.defaultBrowserNow {
            result("Sail is your default browser.")
        } else {
            note("Make Sail the default so links from other apps open here. macOS asks you to confirm.")
            Button("Make Sail the Default Browser…") { Task { await model.makeDefaultBrowser() } }
                .disabled(model.busy)
            result(model.defaultBrowserResult, ok: false)
        }
    }

    @ViewBuilder private var permissions: some View {
        note("Sites can send notifications (Gmail, calendars) and use your location (maps). macOS asks once for Sail; each site still asks you before it gets either.")
        HStack {
            Button("Allow Notifications…") { Task { await model.requestNotifications() } }
            Button("Allow Location…") { Task { await model.requestLocation() } }
        }
        result(model.notificationsResult, ok: model.notificationsResult?.hasPrefix("Notifications allowed") == true)
        result(model.locationResult, ok: model.locationResult?.hasPrefix("Location allowed") == true)
        note("Camera, microphone and screen sharing are asked for later, the first time a site (a video call) needs them.")
    }

    @ViewBuilder private var keychain: some View {
        note("Saved passwords live in one encrypted file on this Mac. Its key is in your Keychain, so macOS asks once whether Sail may use it. Choose “Always Allow” and it never asks again, for any site.")
        Button("Unlock the Password Vault…") { Task { await model.unlockKeychain() } }
            .disabled(model.busy)
        result(model.keychainResult, ok: model.keychainOK == true)
    }

    @ViewBuilder private var localModel: some View {
        note("A small model on this Mac can name tabs and summarize link previews. Nothing is sent anywhere. Sail works fine without it: tabs are named by rules and previews show the page's own facts.")
        switch model.modelStatus {
        case .unknown, .checking:
            ProgressView().controlSize(.small)
        case .ready(let engine):
            result("Ready: Sail uses \(engine == .gateway ? "the model gateway" : "Ollama") on this Mac.")
        case .ollamaMissing:
            note("To use it, install Ollama (free), then come back here (Settings › General › Run Setup Again…).")
            HStack {
                Button("Get Ollama…") { model.actions.openURL(Onboarding.ollamaDownloadPage) }
                Button("Check Again") { Task { await model.checkLocalModel() } }
            }
        case .ollamaNotRunning:
            note("Ollama is installed but not running. Open Ollama, then Check Again.")
            Button("Check Again") { Task { await model.checkLocalModel() } }
        case .needsDownload:
            download
        case .gatewayUnavailable:
            note("Engine is set to the model gateway (Settings › Tab Names), and it isn't answering with the model. Set Engine to Automatic to use Ollama instead.")
            Button("Check Again") { Task { await model.checkLocalModel() } }
        case .unsupportedMac:
            note("Sail's model needs a Mac with Apple silicon. Sail works fine without it.")
        }
    }

    @ViewBuilder private var download: some View {
        switch LocalModel.shared.pull {
        case .pulling(let fraction, let status):
            ProgressView(value: fraction)
            HStack {
                Text(status).foregroundStyle(Theme.textSecondary).font(Theme.Fonts.detail).monospacedDigit()
                Spacer()
                Button("Cancel") { model.cancelDownload() }
            }
        case .failed(let error):
            result("Download failed: \(error)", ok: false)
            downloadButton("Try Again")
        case .cancelled:
            result("Download cancelled.", ok: false)
            downloadButton("Download Again")
        case .done:
            result("Downloaded.")
            Button("Check Again") { Task { await model.checkLocalModel() } }
        case .idle:
            downloadButton("Download Nemotron 3.5 Bolt (\(Onboarding.modelDownloadSize))")
        }
    }

    private func downloadButton(_ title: String) -> some View {
        Button(title) { Task { await model.downloadModel() } }
    }
}

extension View {
    /// Opens the setup window once, a moment after the browser window appears, when
    /// `Onboarding.shouldShow` says so (SailApp).
    func presentsOnboarding(_ browser: Browser) -> some View {
        modifier(OnboardingPresenter(browser: browser))
    }
}

private struct OnboardingPresenter: ViewModifier {
    let browser: Browser
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.task {
            guard !Onboarding.presentedThisLaunch,
                  Onboarding.shouldShow(settings: browser.settings, env: ProcessInfo.processInfo.environment) else { return }
            Onboarding.presentedThisLaunch = true
            try? await Task.sleep(for: .milliseconds(600))  // after the browser window is up
            openWindow(id: Onboarding.windowID)
        }
    }
}
