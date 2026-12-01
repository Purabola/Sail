import SwiftUI
import AppKit

/// A text view that has to be typed into: paste (⌘V, Edit › Paste, Paste and Match Style), dropped
/// text, Services, Writing Tools and completion are all refused, and any single insert of more than
/// 3 characters is ignored, except an input method's (Pinyin, Kana…) composition and the word it
/// commits, as long as they don't grow much past what was being composed (an input method's
/// candidates include the user's Text Replacements). Used for the focus challenge's answers, so
/// they can't come from the clipboard or another app.
final class NoPasteTextView: NSTextView {
    static let maxInsert = 3
    /// An input method is changing or committing its composition: typed, however long.
    private var composing = false

    override func paste(_ sender: Any?) {}
    override func pasteAsPlainText(_ sender: Any?) {}
    override func pasteAsRichText(_ sender: Any?) {}
    override func complete(_ sender: Any?) {}
    override func readSelection(from pboard: NSPasteboard) -> Bool { false }
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool { false }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }

    /// Services may take text out (look up, share) but never put any in.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        returnType == nil ? super.validRequestor(forSendType: sendType, returnType: returnType) : nil
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        let blocked: [Selector] = [#selector(paste(_:)), #selector(pasteAsPlainText(_:)), #selector(pasteAsRichText(_:))]
        if let action = item.action, blocked.contains(action) { return false }
        return super.validateUserInterfaceItem(item)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard Self.allows(string, composedFrom: hasMarkedText() ? markedRange().length : 0) else { return }
        composing = true
        defer { composing = false }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        // With marked text, this is the input method committing a word (中文作业 from zhongwenzuoye).
        let commits = hasMarkedText()
        if commits, !Self.allows(string, composedFrom: markedRange().length) {
            // Far longer than what was typed (a Text Replacement offered as a candidate): keep
            // the typed letters and end the composition.
            unmarkText()
            inputContext?.discardMarkedText()
            return
        }
        guard commits || Self.allows(string) else { return }
        composing = commits
        defer { composing = false }
        super.insertText(string, replacementRange: replacementRange)
    }

    /// The backstop for every other way text arrives (drops, substitutions, undo of a big paste…).
    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard composing || Self.allows(replacementString ?? "") else { return false }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    static func allows(_ string: Any) -> Bool {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        return text.count <= maxInsert
    }

    /// An input method's composition (or the word it commits) from `marked` UTF-16 units already
    /// composed. Typing grows it a key at a time, and conversions keep or shrink the length
    /// (zhong wen zuo ye → 中文作业); twice plus a little lets in date candidates (きょう → 2026年10月28日).
    static func allows(_ string: Any, composedFrom marked: Int) -> Bool {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        return (text as NSString).length <= 2 * marked + 2 * maxInsert
    }

    /// Plain typing only: no smart quotes or dashes (the intention sentence must match exactly),
    /// no autocorrect or inline predictions writing words for you.
    func configureForTyping() {
        isRichText = false
        importsGraphics = false
        allowsImageEditing = false
        usesFindPanel = false
        usesFontPanel = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        smartInsertDeleteEnabled = false
        inlinePredictionType = .no
        writingToolsBehavior = .none
        allowsUndo = true
        drawsBackground = false
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        unregisterDraggedTypes()
    }
}

/// `NoPasteTextView` for SwiftUI. Single-line fields submit on Return (long text still wraps);
/// multi-line ones take Return as a new paragraph. Changing `focusToken` puts the keyboard here.
struct NoPasteField: NSViewRepresentable {
    @Binding var text: String
    var multiline = false
    var monospaced = false
    var fontSize: CGFloat = FocusStyle.FieldSize.answer
    var editable = true
    var caret: Color = .accentColor
    var focusToken = 0
    var onSubmit: () -> Void = {}
    /// Esc that reached the field (an input method passed it on after ending a composition).
    var onCancel: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = multiline
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        let textView = NoPasteTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        textView.configureForTyping()
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = context.coordinator
        textView.string = text
        scroll.documentView = textView
        context.coordinator.textView = textView
        apply(to: textView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        if textView.string != text { textView.string = text }
        apply(to: textView)
        if context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            context.coordinator.takeFocus()
        }
    }

    private func apply(to textView: NSTextView) {
        let base = monospaced ? NSFont.monospacedSystemFont(ofSize: fontSize, weight: .medium)
                              : NSFont.systemFont(ofSize: fontSize, weight: .medium)
        // SF Pro (or SF Mono), like the rest of Sail; the colour is Theme's text token.
        let font = monospaced ? (base.fontDescriptor.withDesign(.monospaced).flatMap { NSFont(descriptor: $0, size: fontSize) } ?? base) : base
        if textView.font != font { textView.font = font }
        textView.textColor = Theme.Palette.text
        textView.insertionPointColor = NSColor(caret)
        if textView.isEditable != editable {
            textView.isEditable = editable
            textView.isSelectable = true
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoPasteField
        weak var textView: NoPasteTextView?
        /// Starts out of step with any token, so a new field takes the keyboard when it appears.
        var focusToken = Int.min

        init(_ parent: NoPasteField) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            if !parent.multiline, textView.string.contains(where: \.isNewline) {
                textView.string = textView.string.filter { !$0.isNewline }
            }
            parent.text = textView.string
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                guard !parent.multiline else { return false }
                parent.onSubmit()
                return true
            case #selector(NSResponder.insertTab(_:)):
                textView.window?.selectNextKeyView(nil)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                textView.window?.selectPreviousKeyView(nil)
                return true
            case #selector(NSResponder.complete(_:)):
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel()
                return true
            default:
                return false
            }
        }

        /// Retries briefly: the card appearing (or the window becoming key) can win the first try.
        func takeFocus() {
            Task { @MainActor [weak self] in
                for delay in [0, 50, 150, 300] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard let textView = self?.textView, let window = textView.window else { continue }
                    if window.firstResponder !== textView { window.makeFirstResponder(textView) }
                }
            }
        }
    }
}

/// A challenge answer box: the no-paste field with a placeholder, or (in design renders, where
/// AppKit can't be drawn) plain text in the same font. It sits in a well (ChallengeWell).
struct ChallengeInput: View {
    @Environment(\.focusSnapshot) private var snapshot
    @Environment(Browser.self) private var browser: Browser?
    @Binding var text: String
    var placeholder: String
    var multiline = false
    var monospaced = false
    var fontSize: CGFloat = FocusStyle.FieldSize.answer
    var editable = true
    var caret: Color = .accentColor
    var focusToken = 0
    var onSubmit: () -> Void = {}

    var body: some View {
        let font = Font.system(size: fontSize, weight: .medium, design: monospaced ? .monospaced : .default)
        ZStack(alignment: .topLeading) {
            if snapshot {
                Text(text.isEmpty ? placeholder : text)
                    .font(font)
                    .foregroundStyle(text.isEmpty ? Theme.textTertiary : Theme.text)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                NoPasteField(text: $text, multiline: multiline, monospaced: monospaced, fontSize: fontSize,
                             editable: editable, caret: caret, focusToken: focusToken, onSubmit: onSubmit,
                             onCancel: { browser?.cancelFocusChallenge() })
                if text.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(Theme.textTertiary)
                        .allowsHitTesting(false)
                }
            }
        }
        .font(font)
        .fontDesign(monospaced ? .monospaced : .default)
    }
}
