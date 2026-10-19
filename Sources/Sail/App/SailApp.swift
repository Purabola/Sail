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
                Button("Reopen Closed Tab") { browser.reopenClosedTab() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                Divider()
                Button("Close Tab") { browser.closeSelected() }
                    .keyboardShortcut("w")
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Copy URL") { browser.copyCurrentURL() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
            }
            CommandMenu("Tabs") {
                Button("Pin / Unpin Tab") { if let tab = browser.selectedTab { browser.togglePin(tab) } }
                    .keyboardShortcut("d")
                Button("Rename Tab") { if let tab = browser.selectedTab { browser.startRename(tab) } }
                Button("New Folder") { browser.newFolder() }
                Divider()
                Button("Next Tab") { browser.selectTab(offset: 1) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                Button("Previous Tab") { browser.selectTab(offset: -1) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                ForEach(1...9, id: \.self) { number in
                    Button(number == 9 ? "Last Tab" : "Tab \(number)") { browser.selectTab(number: number) }
                        .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
                }
            }
            CommandMenu("Navigate") {
                Button("Back") { browser.selectedTab?.webView?.goBack() }
                    .keyboardShortcut("[")
                Button("Forward") { browser.selectedTab?.webView?.goForward() }
                    .keyboardShortcut("]")
                Button("Reload") { browser.selectedTab?.webView?.reload() }
                    .keyboardShortcut("r")
                Divider()
                Button("Toggle Sidebar") {
                    browser.sidebarVisible.toggle()
                    browser.sidebarPeek = false
                }
                .keyboardShortcut("s")
            }
            CommandMenu("Spaces") {
                Button("New Space") { browser.newSpace() }
                Button("Edit Space…") { browser.editingSpaceID = browser.space.id }
                Divider()
                Button("Next Space") { browser.switchSpace(offset: 1) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Button("Previous Space") { browser.switchSpace(offset: -1) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                ForEach(1...9, id: \.self) { number in
                    Button("Space \(number)") { browser.switchSpace(number: number) }
                        .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .control)
                }
            }
        }
    }
}
