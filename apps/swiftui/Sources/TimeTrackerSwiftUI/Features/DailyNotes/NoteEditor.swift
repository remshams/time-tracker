import AppKit
import SwiftUI
import TrackerClient

/// The plain-text editor of a daily note, used on "Today's notes" and on the Quick Track note card.
///
/// It wraps an `NSTextView`, because SwiftUI's `TextEditor` can't indent the wrapped lines of a list item. A line that
/// starts with "- " is a list item (`DailyNoteList`): its wrapped lines start under the text after the marker, and
/// Return continues or ends the list. The text stays plain; the indent is a paragraph style the view applies after each
/// edit. Tab, Esc and ⌘↩ call the closures when they're set; without one, the key does what it does in a text view.
struct NoteEditor: NSViewRepresentable {
    let text: String
    let setText: (String) -> Void
    /// Whether the editor should have keyboard focus. The editor takes or gives up the focus when this changes.
    let isFocused: Bool
    let accessibilityLabel: String
    /// Set on the text view itself, so UI tests can type into it.
    let accessibilityIdentifier: String
    /// The text view is at least this tall, so a click anywhere in the editor's box places the cursor.
    var minHeight: CGFloat = 0
    /// The editor grows with its text up to this height, then scrolls.
    var maxHeight: CGFloat = .infinity
    /// Reports when the user moves the keyboard focus into or out of the editor.
    var onFocusChange: (Bool) -> Void = { _ in }
    var onTab: (() -> Void)?
    var onEscape: (() -> Void)?
    var onCommandReturn: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NoteEditorBox {
        let textView = NoteTextView(usingTextLayoutManager: false)
        let coordinator = context.coordinator
        textView.delegate = coordinator
        // The closures read the current `parent`, so updates don't need to set them again.
        textView.onCommandReturn = {
            guard let action = coordinator.parent.onCommandReturn else { return false }
            action()
            return true
        }
        textView.onFocusChange = { focused in
            // The focus can change while SwiftUI updates the views, such as when an editor goes away.
            DispatchQueue.main.async { coordinator.parent.onFocusChange(focused) }
        }
        textView.font = TextRole.noteEditor
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityIdentifier(accessibilityIdentifier)
        let box = NoteEditorBox()
        let scrollView = box.scrollView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = textView
        return box
    }

    func updateNSView(_ box: NoteEditorBox, context: Context) {
        context.coordinator.parent = self
        guard let textView = box.scrollView.documentView as? NoteTextView else { return }
        textView.setAccessibilityLabel(accessibilityLabel)
        textView.minSize = NSSize(width: 0, height: max(0, minHeight - 2 * NoteEditorBox.inset))
        if textView.string != text {
            let selection = textView.selectedRange()
            textView.string = text
            let length = (text as NSString).length
            textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
            NoteEditor.applyListIndent(textView)
        }
        context.coordinator.follow(isFocused: isFocused, textView: textView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NoteEditorBox, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite,
            let textView = nsView.scrollView.documentView as? NSTextView, let storage = textView.textStorage
        else { return nil }
        let padding = 2 * ((textView.textContainer?.lineFragmentPadding ?? 0) + NoteEditorBox.inset)
        let bounds = storage.boundingRect(
            with: NSSize(width: max(0, width - padding), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        var height = bounds.height + 2 * NoteEditorBox.inset
        // The bounds leave out the empty line after a final line break, where the cursor sits.
        if storage.length == 0 || storage.string.last?.isNewline == true {
            height += NSLayoutManager().defaultLineHeight(for: TextRole.noteEditor)
        }
        return CGSize(width: width, height: min(max(ceil(height), minHeight), maxHeight))
    }

    /// The paragraph style of a list item: its wrapped lines start under the text after the marker.
    private static let listParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.headIndent = (DailyNoteList.marker as NSString).size(withAttributes: [.font: TextRole.noteEditor]).width
        return style
    }()

    /// Indents the wrapped lines of each list item by the width of the marker, so they start under the item's text.
    /// While an input method composes text, the text stays as it is: styling it would end the composition.
    static func applyListIndent(_ textView: NSTextView) {
        guard let storage = textView.textStorage, !textView.hasMarkedText() else { return }
        let font = TextRole.noteEditor
        let string = storage.string as NSString
        storage.beginEditing()
        storage.setAttributes(
            [.font: font, .paragraphStyle: NSParagraphStyle.default, .foregroundColor: NSColor.textColor],
            range: NSRange(location: 0, length: storage.length))
        for range in DailyNoteList.itemRanges(storage.string) {
            // The paragraph style covers the line break too, so the whole paragraph has one style.
            storage.addAttribute(.paragraphStyle, value: listParagraphStyle, range: string.paragraphRange(for: range))
        }
        storage.endEditing()
        textView.typingAttributes = [.font: font, .foregroundColor: NSColor.textColor]
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteEditor
        /// The focus the editor last asked for, so the editor acts only when it changes, like an `onChange`.
        private var requestedFocus: Bool?

        init(_ parent: NoteEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            NoteEditor.applyListIndent(textView)
            parent.setText(textView.string)
            // SwiftUI asks `sizeThatFits` again when the editor's view says its size changed.
            (textView.enclosingScrollView?.superview as? NoteEditorBox)?.invalidateIntrinsicContentSize()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                return continueList(textView)
            case #selector(NSResponder.insertTab(_:)):
                guard let onTab = parent.onTab else { return false }
                onTab()
                return true
            case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)):
                guard let onEscape = parent.onEscape else { return false }
                onEscape()
                return true
            default:
                return false
            }
        }

        /// Return in a list: starts the next item, or ends the list on an empty item. Elsewhere the text view inserts
        /// the line break.
        private func continueList(_ textView: NSTextView) -> Bool {
            guard !textView.hasMarkedText(),
                let edit = DailyNoteList.returnEdit(textView.string, selection: textView.selectedRange()),
                textView.shouldChangeText(in: edit.range, replacementString: edit.replacement)
            else { return false }
            textView.replaceCharacters(in: edit.range, with: edit.replacement)
            textView.didChangeText()
            let end = edit.range.location + (edit.replacement as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))
            return true
        }

        func follow(isFocused: Bool, textView: NoteTextView) {
            textView.wantsFocus = isFocused
            guard isFocused != requestedFocus else { return }
            requestedFocus = isFocused
            // A new editor joins the window in this update, so the focus moves on the next turn of the run loop.
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window else { return }
                if isFocused, window.firstResponder !== textView {
                    window.makeFirstResponder(textView)
                } else if !isFocused, window.firstResponder === textView {
                    window.makeFirstResponder(nil)
                }
            }
        }
    }
}

/// The view of `NoteEditor`: the scroll view with a margin around it, so scrolled text keeps its distance to the box's
/// border. A click in the margin places the cursor at the nearest visible text, so a click anywhere in the box does.
final class NoteEditorBox: NSView {
    static let inset = Spacing.small
    let scrollView = NSScrollView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(scrollView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        scrollView.frame = bounds.insetBy(dx: Self.inset, dy: Self.inset)
        window?.invalidateCursorRects(for: self)
    }

    private var textView: NSTextView? { scrollView.documentView as? NSTextView }

    /// The margin shows the I-beam, like the text. The scroll view sets its own cursors.
    override func resetCursorRects() {
        let text = scrollView.frame
        for strip in [
            NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: text.minY - bounds.minY),
            NSRect(x: bounds.minX, y: text.maxY, width: bounds.width, height: bounds.maxY - text.maxY),
            NSRect(x: bounds.minX, y: text.minY, width: text.minX - bounds.minX, height: text.height),
            NSRect(x: text.maxX, y: text.minY, width: bounds.maxX - text.maxX, height: text.height),
        ] where !strip.isEmpty {
            addCursorRect(strip, cursor: .iBeam)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let textView, let window else { return super.mouseDown(with: event) }
        // The click is in the margin. Moving it into the visible text keeps a scrolled note where it is.
        let point = textView.convert(event.locationInWindow, from: nil)
        let visible = textView.visibleRect
        let clamped = NSPoint(
            x: min(max(point.x, visible.minX), visible.maxX), y: min(max(point.y, visible.minY), visible.maxY - 1))
        guard window.makeFirstResponder(textView) else { return }
        textView.setSelectedRange(NSRange(location: textView.characterIndexForInsertion(at: clamped), length: 0))
    }
}

/// The text view inside `NoteEditor`. It reports focus changes and takes ⌘↩ before the menus do.
final class NoteTextView: NSTextView {
    var onFocusChange: ((Bool) -> Void)?
    /// Handles ⌘↩ and returns whether it did.
    var onCommandReturn: (() -> Bool)?
    /// Whether the editor asked for the focus. A view that joins a window takes it then.
    var wantsFocus = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wantsFocus, let window, window.firstResponder !== self {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.wantsFocus, let window = self.window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocusChange?(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocusChange?(false) }
        return resigned
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, window?.firstResponder === self,
            ["\r", "\u{3}"].contains(event.charactersIgnoringModifiers), onCommandReturn?() == true
        {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
