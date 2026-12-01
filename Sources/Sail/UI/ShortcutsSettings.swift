import SwiftUI
import AppKit

/// Settings › Shortcuts: every menu command's keys, grouped by menu. Click a shortcut to type a
/// new one; Esc cancels, Delete removes it.
struct ShortcutsSettings: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    private var recorder: ShortcutRecorder { browser.shortcutRecorder }
    private var mark: Color { Theme.mark(browser.space.color, scheme) }

    var body: some View {
        let _ = browser.shortcutOverrides
        VStack(spacing: 0) {
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: "magnifyingglass")
                    .font(Theme.Icons.font)
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityHidden(true)
                TextField("Search shortcuts", text: Bindable(recorder).query)
                    .textFieldStyle(.plain)
                    .font(Theme.Fonts.body)
            }
            .padding(.horizontal, Theme.Spacing.m)
            .frame(height: Theme.Icons.button)
            .wellSurface()
            .padding([.horizontal, .top], SettingsLayout.margin)

            Form {
                ForEach(ShortcutID.groups, id: \.self) { group in
                    let ids = ShortcutID.allCases.filter { $0.group == group && $0.isRebindable && matches($0) }
                    if !ids.isEmpty {
                        Section(group) {
                            ForEach(ids, id: \.self) { id in row(id) }
                        }
                    }
                }
                let fixed = FixedShortcuts.rows.filter { matches(title: $0.title, keys: $0.keys) }
                if !fixed.isEmpty {
                    Section {
                        ForEach(fixed, id: \.title) { row in
                            HStack {
                                Text(row.title)
                                Spacer()
                                Keycap(text: row.keys)
                            }
                        }
                    } header: {
                        Text("Fixed")
                    } footer: {
                        Text("These keys can't be changed.").foregroundStyle(Theme.textSecondary)
                    }
                }
                Section {
                    HStack {
                        Spacer()
                        Button("Restore All Defaults") {
                            recorder.stop()
                            browser.resetAllShortcuts()
                        }
                        .disabled(!ShortcutID.allCases.contains(where: browser.isShortcutChanged))
                    }
                }
            }
        }
        .settingsPage(height: ShortcutsLayout.pageHeight)
        .onDisappear { recorder.stop() }
    }

    private func matches(_ id: ShortcutID) -> Bool {
        matches(title: "\(id.title) \(id.group)", keys: browser.binding(id)?.display ?? "")
    }

    private func matches(title: String, keys: String) -> Bool {
        let query = recorder.query.trimmingCharacters(in: .whitespaces).lowercased()
        return query.isEmpty || title.lowercased().contains(query) || keys.lowercased().contains(query)
    }

    private func row(_ id: ShortcutID) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                Text(id.title)
                Spacer()
                if browser.isShortcutChanged(id) {
                    Button {
                        recorder.stop()
                        // Its default keys may have gone to another command since: ask, as when typing them.
                        if let conflict = browser.resetShortcut(id), let keys = id.defaultBinding {
                            recorder.pending = (id, keys, conflict)
                        }
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(Theme.Icons.font)
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: ShortcutsLayout.iconButton, height: ShortcutsLayout.iconButton)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.hover)
                    .help(id.defaultBinding.map { "Back to \($0.display)" } ?? "Back to no shortcut")
                    .accessibilityLabel(id.defaultBinding.map { "Back to \($0.display)" } ?? "Back to no shortcut")
                }
                recorderButton(id)
            }
            if recorder.recording == id, let hint = recorder.hint {
                Text(hint).font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
            }
            if let pending = recorder.pending, pending.id == id {
                HStack(spacing: Theme.Spacing.m) {
                    switch pending.conflict {
                    case .command(let other):
                        Text("\(pending.binding.display) is used by \(pending.conflict.name).")
                            .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Button("Replace") {
                            browser.setShortcut(other, to: nil)
                            browser.setShortcut(id, to: pending.binding)
                            recorder.pending = nil
                        }
                        .controlSize(.small)
                        Button("Cancel") { recorder.pending = nil }
                            .controlSize(.small)
                    case .fixed:
                        Text("\(pending.binding.display) is used by \(pending.conflict.name) and can't be changed.")
                            .font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Button("OK") { recorder.pending = nil }
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    private func recorderButton(_ id: ShortcutID) -> some View {
        let isRecording = recorder.recording == id
        return Button {
            if isRecording { recorder.stop() } else { recorder.start(id, browser: browser) }
        } label: {
            // Every slot is a well, so it reads as a field at rest: set keys show as a keycap in it,
            // no shortcut as secondary text; while recording, the well is ringed in the Space's mark.
            Group {
                if isRecording {
                    Text("Type shortcut…")
                        .font(Theme.Fonts.detail)
                        .foregroundStyle(Theme.markText(browser.space.color, scheme))
                } else if let binding = browser.binding(id) {
                    Keycap(text: binding.display)
                } else {
                    Text("None")
                        .font(Theme.Fonts.detail)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(minWidth: ShortcutsLayout.slotWidth)
            .padding(.horizontal, Theme.Spacing.m)
            .frame(height: ShortcutsLayout.slotHeight)
            .background {
                WellSurface(radius: Theme.Radius.control)
                    .overlay {
                        if isRecording {
                            RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).strokeBorder(mark, lineWidth: 1.5)
                        }
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverButtonStyle(cornerRadius: Theme.Radius.control))
        .help(isRecording ? "Esc cancels, Delete removes the shortcut" : "Click to change")
    }
}

/// Listens for the next key press while a shortcut row is recording. The local monitor runs
/// before menu key equivalents, so the keys you type don't also run the command they're bound to.
/// Owned by Browser, with the page's search text: this toolchain has no `@State`.
@MainActor @Observable
final class ShortcutRecorder {
    var query = ""
    private(set) var recording: ShortcutID?
    /// A recorded binding someone else already has, waiting for Replace or Cancel.
    var pending: (id: ShortcutID, binding: ShortcutBinding, conflict: ShortcutConflict)?
    /// Why the last key wasn't taken ("Add ⌘, ⌃ or ⌥").
    private(set) var hint: String?
    @ObservationIgnored private var monitor: Any?
    /// The Settings window the row is in: only keys typed there are recorded.
    @ObservationIgnored private weak var window: NSWindow?

    func start(_ id: ShortcutID, browser: Browser) {
        stop()
        recording = id
        pending = nil
        window = NSApp.keyWindow
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak browser] event in
            guard let self, let browser else { return event }
            return handle(event, browser: browser)
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        hint = nil
        window = nil
    }

    /// Returns nil to swallow the key.
    func handle(_ event: NSEvent, browser: Browser) -> NSEvent? {
        guard let id = recording else { return event }
        // Typing in another window meanwhile (the browser, History, an open panel…): leave it
        // alone and stop recording.
        if event.window?.isBrowserWindow == true || (window != nil && event.window !== window) {
            stop()
            return event
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty && event.keyCode == 53 {  // Esc
            stop()
            return nil
        }
        if modifiers.isEmpty && (event.keyCode == 51 || event.keyCode == 117) {  // Delete, Forward Delete
            browser.setShortcut(id, to: nil)
            stop()
            return nil
        }
        guard let pressed = ShortcutBinding(event: event) else {
            hint = "That key can't be used in a shortcut."
            return nil
        }
        let mods = pressed.eventModifiers
        guard pressed.isFunctionKey || mods.contains(.command) || mods.contains(.control) || mods.contains(.option) else {
            hint = "Add ⌘, ⌃ or ⌥ to the key (or use a function key)."
            return nil
        }
        stop()
        if pressed == browser.binding(id) { return nil }
        if let conflict = browser.shortcutConflict(pressed, for: id) {
            pending = (id, pressed, conflict)
        } else {
            browser.setShortcut(id, to: pressed)
        }
        return nil
    }
}

/// Sizes on the Shortcuts page.
private enum ShortcutsLayout {
    /// Taller than the other pages: the search field sits above the trays.
    static let pageHeight: CGFloat = 560
    /// A shortcut's slot (keycap, "None" or "Type shortcut…").
    static let slotWidth: CGFloat = 136
    static let slotHeight: CGFloat = 24
    /// A small icon button's frame in a tray row.
    static let iconButton: CGFloat = 24
}
