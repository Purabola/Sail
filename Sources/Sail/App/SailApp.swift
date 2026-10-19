import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // When run with `swift run` there's no .app bundle; this makes it a normal foreground app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct SailApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // The App value is created once per launch, so a plain stored model is fine here.
    private let browser = Browser()

    var body: some Scene {
        WindowGroup {
            BrowserView()
                .environment(browser)
                .frame(minWidth: 800, minHeight: 500)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Tab") { browser.commandBar = .newTab }
                    .keyboardShortcut("t")
                Button("Open Location…") { browser.commandBar = .editCurrent }
                    .keyboardShortcut("l")
                Button("Close Tab") { browser.closeSelected() }
                    .keyboardShortcut("w")
            }
            CommandMenu("Navigate") {
                Button("Back") { browser.selectedTab?.webView?.goBack() }
                    .keyboardShortcut("[")
                Button("Forward") { browser.selectedTab?.webView?.goForward() }
                    .keyboardShortcut("]")
                Button("Reload") { browser.selectedTab?.webView?.reload() }
                    .keyboardShortcut("r")
                Divider()
                Button("Next Tab") { browser.selectTab(offset: 1) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                Button("Previous Tab") { browser.selectTab(offset: -1) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Next Space") { browser.switchSpace(offset: 1) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Button("Previous Space") { browser.switchSpace(offset: -1) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Divider()
                Button("Toggle Sidebar") { browser.sidebarVisible.toggle() }
                    .keyboardShortcut("s")
            }
        }
    }
}
