import SwiftUI
import AppKit

/// Every menu command whose shortcut you can see and change in Settings › Shortcuts. The raw
/// value is what's saved, so don't rename a case.
enum ShortcutID: String, CaseIterable {
    case newTab, openLocation, reopenClosedTab, closeTab, exportPDF, print, importArc, importPasswords
    case copyURL, find, findNext, findPrevious, goToPage
    case zoomIn, zoomOut, actualSize, toggleDarkMode, webInspector
    case pinTab, renameTab, newFolder, addSplit, removeFromSplit, switchSplitLayout, nextTab, previousTab
    case back, forward, reload, toggleSidebar
    case newSpace, editSpace, nextSpace, previousSpace
    case archive, passwords, history, screenTime, memory
    case startFocus, focusBreak, endFocus

    /// The menu item's title.
    var title: String {
        switch self {
        case .newTab: "New Tab"
        case .openLocation: "Open Location…"
        case .reopenClosedTab: "Reopen Closed Tab"
        case .closeTab: "Close Tab"
        case .exportPDF: "Export as PDF…"
        case .print: "Print…"
        case .importArc: "Import from Arc…"
        case .importPasswords: "Import Passwords…"
        case .copyURL: "Copy URL"
        case .find: "Find…"
        case .findNext: "Find Next"
        case .findPrevious: "Find Previous"
        case .goToPage: "Go to Page…"
        case .zoomIn: "Zoom In"
        case .zoomOut: "Zoom Out"
        case .actualSize: "Actual Size"
        case .toggleDarkMode: "Toggle Dark Mode"
        case .webInspector: "Web Inspector"
        case .pinTab: "Pin / Unpin Tab"
        case .renameTab: "Rename Tab"
        case .newFolder: "New Folder"
        case .addSplit: "Add Split View"
        case .removeFromSplit: "Remove from Split View"
        case .switchSplitLayout: "Switch Split Layout"
        case .nextTab: "Next Tab"
        case .previousTab: "Previous Tab"
        case .back: "Back"
        case .forward: "Forward"
        case .reload: "Reload"
        case .toggleSidebar: "Toggle Sidebar"
        case .newSpace: "New Space"
        case .editSpace: "Edit Space…"
        case .nextSpace: "Next Space"
        case .previousSpace: "Previous Space"
        case .archive: "Archive"
        case .passwords: "Passwords"
        case .history: "History"
        case .screenTime: "Screen Time"
        case .memory: "Memory"
        case .startFocus: "Start Focus…"
        case .focusBreak: "Take a Break…"
        case .endFocus: "End Focus…"
        }
    }

    /// The menu it's in, for sections in Settings.
    var group: String {
        switch self {
        case .newTab, .openLocation, .reopenClosedTab, .closeTab, .exportPDF, .print, .importArc, .importPasswords: "File"
        case .copyURL, .find, .findNext, .findPrevious, .goToPage: "Edit"
        case .zoomIn, .zoomOut, .actualSize, .toggleDarkMode, .webInspector: "View"
        case .pinTab, .renameTab, .newFolder, .addSplit, .removeFromSplit, .switchSplitLayout, .nextTab, .previousTab: "Tabs"
        case .back, .forward, .reload, .toggleSidebar: "Navigate"
        case .newSpace, .editSpace, .nextSpace, .previousSpace: "Spaces"
        case .startFocus, .focusBreak, .endFocus: "Focus"
        case .archive, .passwords, .history, .screenTime, .memory: "Window"
        }
    }

    static let groups = ["File", "Edit", "View", "Tabs", "Navigate", "Spaces", "Focus", "Window"]

    var defaultBinding: ShortcutBinding? {
        switch self {
        case .newTab: ShortcutBinding("t")
        case .openLocation: ShortcutBinding("l")
        case .reopenClosedTab: ShortcutBinding("t", [.command, .shift])
        case .closeTab: ShortcutBinding("w")
        case .print: ShortcutBinding("p")
        case .copyURL: ShortcutBinding("c", [.command, .shift])
        case .find: ShortcutBinding("f")
        case .findNext: ShortcutBinding("g")
        case .findPrevious: ShortcutBinding("g", [.command, .shift])
        case .goToPage: ShortcutBinding("g", [.command, .option])  // as in Preview
        // ⌘= is what you press for ⌘+ on most keyboards (no Shift needed).
        case .zoomIn: ShortcutBinding("=")
        case .zoomOut: ShortcutBinding("-")
        case .actualSize: ShortcutBinding("0")
        case .webInspector: ShortcutBinding("i", [.command, .option])
        case .pinTab: ShortcutBinding("d")
        case .addSplit: ShortcutBinding("d", [.command, .shift])
        case .nextTab: ShortcutBinding("down", [.command, .option])
        case .previousTab: ShortcutBinding("up", [.command, .option])
        case .back: ShortcutBinding("[")
        case .forward: ShortcutBinding("]")
        case .reload: ShortcutBinding("r")
        case .toggleSidebar: ShortcutBinding("s")
        case .nextSpace: ShortcutBinding("right", [.command, .option])
        case .previousSpace: ShortcutBinding("left", [.command, .option])
        case .archive: ShortcutBinding("a", [.command, .option])
        case .history: ShortcutBinding("y")
        case .startFocus: ShortcutBinding("f", [.command, .shift])
        case .exportPDF, .importArc, .importPasswords, .toggleDarkMode, .renameTab, .newFolder, .removeFromSplit,
             .switchSplitLayout, .newSpace, .editSpace, .passwords, .focusBreak, .endFocus, .screenTime, .memory: nil
        }
    }

    /// ⌘W stays put: `closeFrontmost()` relies on Close Tab owning ⌘W so Settings, History and
    /// Sail's other windows close with it too.
    var isRebindable: Bool { self != .closeTab }
}

/// One key plus modifiers. `key` is a lowercase character ("t", "=", "["), or a name for keys
/// without one: up, down, left, right, return, tab, space, delete, forwarddelete, escape, home,
/// end, pageup, pagedown, f1…f20. `modifiers` is `EventModifiers.rawValue`.
struct ShortcutBinding: Codable, Hashable {
    var key: String
    var modifiers: Int

    init(_ key: String, _ modifiers: EventModifiers = .command) {
        self.key = key
        self.modifiers = modifiers.intersection([.command, .control, .option, .shift]).rawValue
    }

    var eventModifiers: EventModifiers { EventModifiers(rawValue: modifiers) }

    private static let named: [String: (equivalent: KeyEquivalent, glyph: String)] = [
        "up": (.upArrow, "↑"), "down": (.downArrow, "↓"), "left": (.leftArrow, "←"), "right": (.rightArrow, "→"),
        "return": (.return, "↩"), "tab": (.tab, "⇥"), "space": (.space, "Space"), "delete": (.delete, "⌫"),
        "forwarddelete": (.deleteForward, "⌦"), "escape": (.escape, "⎋"), "home": (.home, "↖"), "end": (.end, "↘"),
        "pageup": (.pageUp, "⇞"), "pagedown": (.pageDown, "⇟"),
    ]

    /// F1 is U+F704 in AppKit's key codes; F2 the next one, and so on.
    private var functionKeyNumber: Int? {
        guard key.count >= 2, key.hasPrefix("f"), let number = Int(key.dropFirst()), (1...20).contains(number) else { return nil }
        return number
    }

    var isFunctionKey: Bool { functionKeyNumber != nil }

    var keyEquivalent: KeyEquivalent? {
        if let named = Self.named[key] { return named.equivalent }
        if let number = functionKeyNumber, let scalar = UnicodeScalar(0xF704 + number - 1) {
            return KeyEquivalent(Character(scalar))
        }
        guard key.count == 1, let character = key.first else { return nil }
        return KeyEquivalent(character)
    }

    var keyboardShortcut: KeyboardShortcut? {
        keyEquivalent.map { KeyboardShortcut($0, modifiers: eventModifiers) }
    }

    /// "⇧⌘G", "⌥⌘↓": modifiers in the order macOS menus show them, then the key.
    var display: String {
        let mods = eventModifiers
        var text = ""
        if mods.contains(.control) { text += "⌃" }
        if mods.contains(.option) { text += "⌥" }
        if mods.contains(.shift) { text += "⇧" }
        if mods.contains(.command) { text += "⌘" }
        if let named = Self.named[key] { return text + named.glyph }
        if let number = functionKeyNumber { return text + "F\(number)" }
        return text + key.uppercased()
    }

    /// The key a key press stands for, ignoring Shift's effect on the character (⇧⌘G is "g" plus
    /// Shift, not "G"). Nil for keys Sail can't show in a menu.
    init?(event: NSEvent) {
        let flags = event.modifierFlags
        var modifiers: EventModifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if let special = event.specialKey {
            let key: String? = switch special {
            case .upArrow: "up"
            case .downArrow: "down"
            case .leftArrow: "left"
            case .rightArrow: "right"
            case .carriageReturn, .enter, .newline: "return"
            case .tab, .backTab: "tab"
            case .delete, .backspace: "delete"
            case .deleteForward: "forwarddelete"
            case .home: "home"
            case .end: "end"
            case .pageUp: "pageup"
            case .pageDown: "pagedown"
            default:
                (0xF704...0xF717).contains(special.rawValue) ? "f\(special.rawValue - 0xF704 + 1)" : nil
            }
            guard let key else { return nil }
            self.init(key, modifiers)
            return
        }
        if event.keyCode == 53 { self.init("escape", modifiers); return }
        guard let typed = event.characters(byApplyingModifiers: [])?.lowercased(), typed.count == 1,
              let character = typed.first, !character.isNewline else { return nil }
        if character == " " { self.init("space", modifiers); return }
        guard !character.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        self.init(typed, modifiers)
    }
}

/// What you changed about one command's shortcut: removed it, or gave it other keys.
/// Saved as the string "removed" or a binding object.
enum ShortcutOverride: Codable, Hashable {
    case removed
    case keys(ShortcutBinding)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let text = try? container.decode(String.self), text == "removed" {
            self = .removed
        } else {
            let binding = try container.decode(ShortcutBinding.self)
            guard binding.keyEquivalent != nil else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown key \(binding.key)")
            }
            self = .keys(binding)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .removed: try container.encode("removed")
        case .keys(let binding): try container.encode(binding)
        }
    }
}

/// Keys that can't be given to a command: the system's and Sail's fixed ones. Shown read-only
/// in Settings › Shortcuts.
enum FixedShortcuts {
    /// Rows for the "Fixed" section: what it does, and its keys.
    static let rows: [(title: String, keys: String)] = [
        ("Close Tab (or the front window)", "⌘W"),
        ("Tab 1–8, Last Tab", "⌘1 … ⌘9"),
        ("Space 1–9", "⌃1 … ⌃9"),
        ("Move Tab to Space 1–9", "⌃⇧1 … ⌃⇧9"),
        ("Settings", "⌘,"),
        ("Quit Sail", "⌘Q"),
        ("Hide Sail / Hide Others", "⌘H / ⌥⌘H"),
        ("Minimize", "⌘M"),
        ("Undo / Redo", "⌘Z / ⇧⌘Z"),
        ("Cut / Copy / Paste / Select All", "⌘X / ⌘C / ⌘V / ⌘A"),
        ("Enter Full Screen", "⌃⌘F"),
        ("Mission Control, switch desktops (macOS)", "⌃↑ ⌃↓ ⌃← ⌃→"),
        ("Screenshots (macOS)", "⇧⌘3 / ⇧⌘4 / ⇧⌘5"),
        ("Leave full screen", "Esc twice"),
        ("Close the command bar or find bar, cancel a split", "Esc"),
        ("Open a link in a background tab", "⌘-click"),
        ("Open a link in a new tab and show it", "⇧⌘-click"),
    ]

    /// Which fixed function owns a binding, if any.
    static func owner(of binding: ShortcutBinding) -> String? {
        let mods = binding.eventModifiers
        if binding.key.count == 1, let digit = Int(binding.key), (1...9).contains(digit) {
            if mods == .command { return "Tab \(digit)" }
            if mods == .control { return "Space \(digit)" }
            if mods == [.control, .shift] { return "Move Tab to Space \(digit)" }
        }
        return reserved[binding]
    }

    private static let reserved: [ShortcutBinding: String] = [
        ShortcutBinding("q"): "Quit Sail",
        ShortcutBinding(","): "Settings",
        ShortcutBinding("h"): "Hide Sail",
        ShortcutBinding("h", [.command, .option]): "Hide Others",
        ShortcutBinding("m"): "Minimize",
        ShortcutBinding("z"): "Undo",
        ShortcutBinding("z", [.command, .shift]): "Redo",
        ShortcutBinding("x"): "Cut",
        ShortcutBinding("c"): "Copy",
        ShortcutBinding("v"): "Paste",
        ShortcutBinding("v", [.command, .option, .shift]): "Paste and Match Style",
        ShortcutBinding("a"): "Select All",
        ShortcutBinding("f", [.command, .control]): "Enter Full Screen",
        ShortcutBinding("space", [.command, .control]): "Emoji & Symbols",
        ShortcutBinding("`"): "Cycle Through Windows",
        ShortcutBinding("tab"): "App Switcher",
        ShortcutBinding("space"): "Spotlight",
        // macOS takes these before any app sees them (its default Mission Control and screenshot keys).
        ShortcutBinding("up", .control): "Mission Control",
        ShortcutBinding("down", .control): "Application Windows",
        ShortcutBinding("left", .control): "Move left a space",
        ShortcutBinding("right", .control): "Move right a space",
        ShortcutBinding("3", [.command, .shift]): "Screenshot",
        ShortcutBinding("4", [.command, .shift]): "Screenshot of an area",
        ShortcutBinding("5", [.command, .shift]): "Screenshot and recording options",
    ]
}

/// Who already has a binding you're about to give a command.
enum ShortcutConflict: Equatable {
    case command(ShortcutID)
    case fixed(String)

    var name: String {
        switch self {
        case .command(let id): id.title.replacingOccurrences(of: "…", with: "")
        case .fixed(let name): name
        }
    }
}

extension Browser {
    /// The keys a command uses now (your change, or its default). Nil: no shortcut.
    func binding(_ id: ShortcutID) -> ShortcutBinding? {
        guard id.isRebindable, let change = shortcutOverrides[id.rawValue] else { return id.defaultBinding }
        switch change {
        case .removed: return nil
        case .keys(let binding): return binding
        }
    }

    func shortcut(_ id: ShortcutID) -> KeyboardShortcut? {
        binding(id)?.keyboardShortcut
    }

    func isShortcutChanged(_ id: ShortcutID) -> Bool {
        id.isRebindable && shortcutOverrides[id.rawValue] != nil
    }

    /// Gives a command other keys (nil removes its shortcut). Its default keys clear the change.
    func setShortcut(_ id: ShortcutID, to binding: ShortcutBinding?) {
        guard id.isRebindable else { return }
        if binding == id.defaultBinding {
            shortcutOverrides[id.rawValue] = nil
        } else {
            shortcutOverrides[id.rawValue] = binding.map(ShortcutOverride.keys) ?? .removed
        }
        shortcutsChanged()
    }

    /// Back to the default keys. If another command has taken them since, nothing changes and
    /// that conflict comes back (Settings then offers Replace, like typing them).
    @discardableResult
    func resetShortcut(_ id: ShortcutID) -> ShortcutConflict? {
        if let keys = id.defaultBinding, let conflict = shortcutConflict(keys, for: id) { return conflict }
        shortcutOverrides[id.rawValue] = nil
        shortcutsChanged()
        return nil
    }

    func resetAllShortcuts() {
        shortcutOverrides = [:]
        shortcutsChanged()
    }

    /// Saves, and makes the menus pick up the new keys now. SwiftUI only copies a menu button's
    /// new shortcut into the real NSMenuItem when AppKit asks the menu to update (when you open
    /// it), so until then the old keys would still work and the new ones wouldn't. Asking every
    /// menu to update, one run-loop turn later (once SwiftUI has seen the change), fixes that.
    private func shortcutsChanged() {
        markDirty()
        DispatchQueue.main.async {
            func update(_ menu: NSMenu?) {
                guard let menu else { return }
                menu.delegate?.menuNeedsUpdate?(menu)
                for item in menu.items { update(item.submenu) }
            }
            update(NSApp.mainMenu)
        }
    }

    /// Who else uses `binding`, other than `id` itself.
    func shortcutConflict(_ binding: ShortcutBinding, for id: ShortcutID) -> ShortcutConflict? {
        if let other = ShortcutID.allCases.first(where: { $0 != id && self.binding($0) == binding }) {
            return other.isRebindable ? .command(other) : .fixed(other.title)
        }
        return FixedShortcuts.owner(of: binding).map(ShortcutConflict.fixed)
    }

    /// A tooltip with the command's current keys: "Reload (⌘R)", or just "Reload" without one.
    func help(_ text: String, _ id: ShortcutID) -> String {
        binding(id).map { "\(text) (\($0.display))" } ?? text
    }
}
