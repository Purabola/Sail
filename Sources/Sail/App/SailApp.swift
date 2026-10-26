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
                // Links from other apps open as a new tab in this window, not a new window.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .onOpenURL { url in
                    guard url.scheme == "http" || url.scheme == "https" else { return }
                    browser.open(url)
                    NSApp.activate()
                }
        }
        .handlesExternalEvents(matching: [])
        // Sail restores its own tabs and Spaces. macOS's window restoration would also snapshot the
        // whole window as a full-size bitmap (~17 MB on this display) that the app keeps afterwards.
        .restorationBehavior(.disabled)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(after: .windowArrangement) {
                OpenArchiveButton()
                OpenWindowButton(title: "Passwords", id: "passwords")
                OpenWindowButton(title: "History", id: "history", shortcut: "y")
            }
            CommandGroup(replacing: .importExport) {
                OpenWindowButton(title: "Import from Arc…", id: "arc-import")
                Button("Import Passwords…") { browser.importPasswordsFromFile() }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Tab") { browser.commandBar = .newTab }
                    .keyboardShortcut("t")
                Button("Open Location…") { browser.commandBar = .editCurrent }
                    .keyboardShortcut("l")
                Button("Reopen Closed Tab") { browser.reopenClosedTab() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                Divider()
                Button("Close Tab") { browser.closeFrontmost() }
                    .keyboardShortcut("w")
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Copy URL") { browser.copyCurrentURL() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                Divider()
                Button("Find…") { browser.showFind() }
                    .keyboardShortcut("f")
                Button("Find Next") { browser.find() }
                    .keyboardShortcut("g")
                Button("Find Previous") { browser.find(backwards: true) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .printItem) {
                Button("Export as PDF…") { browser.exportPDF() }
                Button("Print…") { browser.printPage() }
                    .keyboardShortcut("p")
            }
            CommandGroup(after: .toolbar) {
                // ⌘= is what you press for ⌘+ on most keyboards (no Shift needed).
                Button("Zoom In") { browser.zoom(step: 1) }
                    .keyboardShortcut("=")
                Button("Zoom Out") { browser.zoom(step: -1) }
                    .keyboardShortcut("-")
                Button("Actual Size") { browser.zoom(step: 0) }
                    .keyboardShortcut("0")
                Divider()
                Button("Toggle Dark Mode") { browser.toggleDarkMode() }
                Button("Web Inspector") { browser.showWebInspector() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Divider()
            }
            CommandMenu("Tabs") {
                Button("Pin / Unpin Tab") { if let tab = browser.selectedTab { browser.togglePin(tab) } }
                    .keyboardShortcut("d")
                Button("Rename Tab") { if let tab = browser.selectedTab { browser.startRename(tab) } }
                Button("New Folder") { browser.newFolder() }
                Divider()
                Button("Add Split View") { browser.startSplit() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Remove from Split View") { if let tab = browser.selectedTab { browser.removeFromSplit(tab) } }
                Button("Switch Split Layout") { browser.toggleSplitLayout() }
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
                Divider()
                ForEach(1...9, id: \.self) { number in
                    Button("Move Tab to Space \(number)") { browser.moveSelectedTab(toSpaceNumber: number) }
                        .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: [.control, .shift])
                }
            }
        }

        SwiftUI.Settings {  // the ⌘, window (qualified: Sail has its own Settings type)
            SettingsView()
                .environment(browser)
        }

        Window("History", id: "history") {
            HistoryView()
                .environment(browser)
        }
        .defaultSize(width: 620, height: 520)
        .restorationBehavior(.disabled)

        Window("Passwords", id: "passwords") {
            PasswordsView()
                .environment(browser)
        }
        .defaultSize(width: 620, height: 480)
        .restorationBehavior(.disabled)

        Window("Import from Arc", id: "arc-import") {
            ArcImportView()
                .environment(browser)
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)

        Window("Archive", id: "archive") {
            ArchiveView()
                .environment(browser)
        }
        .restorationBehavior(.disabled)
        .defaultSize(width: 560, height: 520)
    }
}

/// A menu item that opens one of Sail's windows (menus need a view to reach `openWindow`).
private struct OpenWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    let title: String
    let id: String
    var shortcut: KeyEquivalent? = nil

    var body: some View {
        if let shortcut {
            Button(title) { openWindow(id: id) }.keyboardShortcut(shortcut)
        } else {
            Button(title) { openWindow(id: id) }
        }
    }
}

/// Menu item for the Archive window (menus need a view to reach `openWindow`).
private struct OpenArchiveButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Archive") { openWindow(id: "archive") }
            .keyboardShortcut("a", modifiers: [.command, .option])
    }
}
