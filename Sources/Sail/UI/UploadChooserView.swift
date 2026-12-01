import SwiftUI
import AppKit

/// The sheet a page's upload button opens first (see UploadChooser): the clipboard (⌘V), the
/// latest files you saved (1, 2, 3), or Finder (Return).
struct UploadChooserView: View {
    let chooser: UploadChooser
    @Environment(\.focusSnapshot) private var snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("Upload a file").font(Theme.Fonts.heading).foregroundStyle(Theme.text)
                Text(chooser.site.isEmpty ? "Pick one, or choose from Finder." : "to \(chooser.site)")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let clipboard = chooser.clipboard {
                group("Clipboard") {
                    row(icon: clipboard.preview, symbol: clipboardSymbol(clipboard), title: clipboardTitle(clipboard),
                        subtitle: clipboardSubtitle(clipboard), key: "⌘V") { chooser.finish(.clipboard) }
                }
            }

            if !chooser.recents.isEmpty {
                group("Recent") {
                    ForEach(Array(chooser.recents.enumerated()), id: \.element.id) { index, file in
                        row(icon: chooser.thumbnails[file.url] ?? NSWorkspace.shared.icon(forFile: file.url.path), symbol: "doc",
                            title: file.name,
                            subtitle: "\(file.folder) · \(file.date.formatted(.relative(presentation: .named)))",
                            key: "\(index + 1)") { chooser.finish(.recent(file.url)) }
                            .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [])
                    }
                }
            }

            HStack(spacing: Theme.Spacing.m) {
                Spacer()
                Button("Cancel") { chooser.finish(.cancel) }
                    .buttonStyle(.key)
                    .keyboardShortcut(.cancelAction)
                // The default button: the one prominent key (the system accent, deepened so white text reads).
                Button(chooser.multiple ? "Choose Files…" : "Choose File…") { chooser.finish(.finder) }
                    .buttonStyle(.key(prominent: Theme.markFill(Color.accentColor)))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Spacing.xl + Theme.Spacing.xs)
        .frame(width: 400)
        .background(Theme.desk)
        .onPasteCommand(of: [.fileURL, .image, .pdf]) { _ in
            chooser.refreshClipboard()
            if chooser.clipboard != nil { chooser.finish(.clipboard) }
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(title).sectionLabel()
                .padding(.leading, Theme.Spacing.xs)
            // Rows sit on the desk (not in a tray: the hover key face must read in light mode too).
            VStack(spacing: Theme.Spacing.xxs) { content() }
        }
    }

    private func row(icon: NSImage?, symbol: String, title: String, subtitle: String, key: String,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.l) {
                Group {
                    if let icon {
                        Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: symbol).font(Theme.Icons.font).imageScale(.large)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                    Text(title).font(Theme.Fonts.row).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                    Text(subtitle).font(Theme.Fonts.detail).foregroundStyle(Theme.textSecondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: Theme.Spacing.m)
                Keycap(text: key)
                    .accessibilityLabel("Shortcut \(key)")
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.s)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowStyle(snapshot: snapshot))
    }

    /// Hover highlight, except in design renders (which can't draw its AppKit view).
    private struct RowStyle: ButtonStyle {
        var snapshot: Bool

        func makeBody(configuration: Configuration) -> some View {
            if snapshot {
                configuration.label
            } else {
                HoverButtonStyle(cornerRadius: Theme.Radius.key).makeBody(configuration: configuration)
            }
        }
    }

    private func clipboardSymbol(_ offer: ClipboardOffer) -> String {
        switch offer.kind {
        case .files: "doc.on.clipboard"
        case .image: "photo.on.rectangle"
        case .pdf: "doc.richtext"
        }
    }

    private func clipboardTitle(_ offer: ClipboardOffer) -> String {
        switch offer.kind {
        case .files(let count):
            if offer.names.count == 1 { return offer.names[0] }
            if offer.names.count > 1 { return "\(offer.names.count) files" }
            return count == 1 ? "File copied in Finder" : "\(count) files copied in Finder"
        case .image: return "Image on the clipboard"
        case .pdf: return "PDF on the clipboard"
        }
    }

    private func clipboardSubtitle(_ offer: ClipboardOffer) -> String {
        switch offer.kind {
        case .files:
            if offer.names.count > 1 { return offer.names.joined(separator: ", ") }
            return offer.names.isEmpty ? "On the clipboard" : "Copied in Finder"
        case .image: return chooser.filter.accepts(.png) ? "Uploads as a PNG" : "Uploads as a JPEG"
        case .pdf: return "Uploads as a PDF"
        }
    }
}

/// The chooser's sheet window. ⌘V reaches it through Edit › Paste, and the clipboard is read right
/// there, inside the paste, so macOS counts it as pasting (no "paste from other apps?" question).
/// Clicking the Clipboard row instead may ask, once. Esc (and ⌘W) cancel.
final class UploadChooserPanel: NSPanel {
    private var chooser: UploadChooser?
    private var choice: UploadChooser.Choice = .cancel
    private var files: [URL]?

    static func present(_ chooser: UploadChooser, on window: NSWindow,
                        done: @escaping (UploadChooser.Choice, [URL]?) -> Void) {
        let panel = UploadChooserPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        panel.chooser = chooser
        let host = NSHostingController(rootView: UploadChooserView(chooser: chooser))
        host.sizingOptions = .preferredContentSize
        panel.contentViewController = host
        chooser.finish = { [weak panel, weak chooser] choice in
            guard let panel, let chooser, panel.chooser != nil else { return }
            panel.chooser = nil
            panel.choice = choice
            panel.files = choice == .finder || choice == .cancel ? nil : chooser.files(for: choice)
            panel.sheetParent?.endSheet(panel)
        }
        window.beginSheet(panel) { [weak panel] _ in
            let choice = panel?.choice ?? .cancel, files = panel?.files
            // After the sheet is gone, so Finder's panel can take its place.
            DispatchQueue.main.async { done(choice, files) }
        }
    }

    override func becomeKey() {
        super.becomeKey()
        chooser?.refreshClipboard()
    }

    @objc func paste(_ sender: Any?) {
        chooser?.refreshClipboard()
        guard chooser?.clipboard != nil else { return NSSound.beep() }
        chooser?.finish(.clipboard)
    }

    override func cancelOperation(_ sender: Any?) {
        chooser?.finish(.cancel)
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(paste(_:)) {
            chooser?.refreshClipboard()
            return chooser?.clipboard != nil
        }
        return super.validateMenuItem(item)
    }
}
