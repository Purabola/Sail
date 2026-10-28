import SwiftUI
import AppKit

/// Settings › Shortcuts: every menu command's keys, grouped by menu. Click a shortcut to type a
/// new one; Esc cancels, Delete removes it.
struct ShortcutsSettings: View {
    @Environment(Browser.self) private var browser
    private var recorder: ShortcutRecorder { browser.shortcutRecorder }

    var body: some View {
        let _ = browser.shortcutOverrides
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search shortcuts", text: Bindable(recorder).query).textFieldStyle(.plain)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            .padding([.horizontal, .top], 20)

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
                                Text(row.keys).foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("Fixed")
                    } footer: {
                        Text("These keys can't be changed.").foregroundStyle(.secondary)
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
            .formStyle(.grouped)
        }
        .frame(width: SettingsPage.width, height: 560)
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
        VStack(alignment: .leading, spacing: 6) {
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
                    }
                    .buttonStyle(.borderless)
                    .help(id.defaultBinding.map { "Back to \($0.display)" } ?? "Back to no shortcut")
                }
                recorderButton(id)
            }
            if recorder.recording == id, let hint = recorder.hint {
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
            if let pending = recorder.pending, pending.id == id {
                HStack(spacing: 8) {
                    switch pending.conflict {
                    case .command(let other):
                        Text("\(pending.binding.display) is used by \(pending.conflict.name).")
                            .font(.caption).foregroundStyle(.secondary)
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
                            .font(.caption).foregroundStyle(.secondary)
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
            Text(isRecording ? "Type shortcut…" : browser.binding(id)?.display ?? "None")
                .foregroundStyle(isRecording ? Color.accentColor : browser.binding(id) == nil ? .secondary : .primary)
                .frame(minWidth: 96)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(.primary.opacity(isRecording ? 0.1 : 0.05), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(isRecording ? Color.accentColor : .primary.opacity(0.12)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
