import AppKit
import SwiftUI

/// The script editor: plain text, with headings set a little heavier and cues, separators and comments in quieter
/// colours. Styling never changes the text. Paste brings in plain text only; undo, Find, spelling and input methods
/// are the text view's own.
struct ScriptTextView: NSViewRepresentable {
    @Binding var text: String
    var reveal: EditorReveal?
    var onCaretChange: (Int) -> Void

    static let font = NSFont(descriptor: NSFont.systemFont(ofSize: 16).fontDescriptor.withDesign(.serif)!, size: 16)!
    static let headingFont = NSFont(descriptor: NSFont.systemFont(ofSize: 17, weight: .semibold).fontDescriptor.withDesign(.serif)!, size: 17)!

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = EditorTextView(usingTextLayoutManager: true)
        textView.delegate = context.coordinator
        textView.textStorage?.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isContinuousSpellCheckingEnabled = true
        // `---` starts a new card; it must not turn into a dash.
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.drawsBackground = false
        textView.font = Self.font
        textView.textColor = .labelColor
        textView.defaultParagraphStyle = Self.paragraph
        textView.typingAttributes = Self.base
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel("Script text")
        textView.setAccessibilityHelp("Start a line with # for a new section. Put reminders in square brackets.")
        textView.string = text
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        context.coordinator.textView = textView

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 24, right: 0)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let textView = coordinator.textView else { return }
        // A change from outside, such as a restored version. The old undo steps would not fit the new text.
        if textView.string != text, !textView.hasMarkedText() {
            let selection = textView.selectedRange()
            textView.string = text
            textView.setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: 0))
            coordinator.undo.removeAllActions()
        }
        if let reveal, reveal.id != coordinator.shownReveal {
            coordinator.shownReveal = reveal.id
            let length = (textView.string as NSString).length
            let location = min(reveal.location, length)
            let range = NSRange(location: location, length: min(reveal.length, length - location))
            textView.window?.makeFirstResponder(textView)
            textView.setSelectedRange(range)
            guard reveal.scrolls else { return }
            // From the end, the smallest scroll that shows the range puts it at the top of the view.
            textView.scrollToEndOfDocument(nil)
            textView.scrollRangeToVisible(range)
            if range.length > 0 { textView.showFindIndicator(for: range) }
        }
    }

    // MARK: Styling

    private static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 6
        return style
    }()

    private static let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph]
    private static let cue = try! NSRegularExpression(pattern: #"\[[^\]\n]*\]?"#)
    private static let comment = try! NSRegularExpression(pattern: #"<!--.*?(-->|$)"#)

    /// Restyles whole lines, so a change to a line's first character restyles all of it.
    static func style(_ storage: NSTextStorage, in range: NSRange) {
        let string = storage.string as NSString
        storage.addAttributes(base, range: range)
        string.enumerateSubstrings(in: range, options: [.byLines]) { line, lineRange, _, _ in
            guard let line else { return }
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            if trimmed.hasPrefix("#") {
                storage.addAttribute(.font, value: headingFont, range: lineRange)
                let marks = trimmed.prefix { $0 == "#" }.count + (line.count - trimmed.count)
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: NSRange(location: lineRange.location, length: min(marks, lineRange.length)))
                return
            }
            if trimmed.count >= 3, trimmed.allSatisfy({ $0 == "-" || $0 == " " }) {
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: lineRange)
                return
            }
            for match in cue.matches(in: storage.string, range: lineRange) {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: match.range)
            }
            for match in comment.matches(in: storage.string, range: lineRange) {
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: match.range)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        var parent: ScriptTextView
        weak var textView: EditorTextView?
        /// Each script gets its own undo history, so Undo never reaches into a script that is no longer open.
        let undo = UndoManager()
        var shownReveal: UUID?

        init(_ parent: ScriptTextView) {
            self.parent = parent
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            parent.text = textView.string
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView else { return }
            parent.onCaretChange(textView.selectedRange().location)
        }

        func textStorage(_ storage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
            guard editedMask.contains(.editedCharacters) else { return }
            // Leave text being composed with an input method alone until it is committed.
            if textView?.hasMarkedText() == true { return }
            let string = storage.string as NSString
            let range = string.paragraphRange(for: NSRange(location: min(editedRange.location, string.length), length: min(editedRange.length, string.length - min(editedRange.location, string.length))))
            ScriptTextView.style(storage, in: range)
        }
    }
}

/// Takes plain text only, from paste and from drags. Files dropped on it go to the library, which imports them.
final class EditorTextView: NSTextView {
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [.string] }
}
