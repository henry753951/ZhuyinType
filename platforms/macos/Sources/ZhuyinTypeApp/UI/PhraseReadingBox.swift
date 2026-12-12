import AppKit
import ZhuyinEngine

/// The field editor belongs to this combo box only. The word field keeps its normal input method.
final class PhraseReadingBox: NSComboBox {
    override class var cellClass: AnyClass? {
        get { PhraseReadingCell.self }
        set {}
    }

    /// Follow the first suggestion until a reading is typed, picked, or supplied for editing.
    private var suggested: String?

    func start(reading: String = "") {
        completes = false
        numberOfVisibleItems = 6
        placeholderString = "ㄨㄤˊ ㄒㄧㄠˇ ㄇㄧㄥˊ"
        toolTip = "直接打注音，空白鍵是一聲，6、3、4、7 分別是二聲、三聲、四聲、輕聲"
        setAccessibilityLabel("讀音")
        setAccessibilityHelp(toolTip)
        suggested = reading.isEmpty ? "" : nil
        stringValue = reading
    }

    func suggest(_ readings: [String]) {
        let previous = stringValue
        suggested = previous == suggested ? readings.first ?? "" : nil
        removeAllItems()
        addItems(withObjectValues: readings)
        stringValue = suggested ?? previous
    }
}

private final class PhraseReadingCell: NSComboBoxCell {
    private lazy var editor = PhraseReadingEditor()

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        editor.isFieldEditor = true
        return editor
    }
}

private final class PhraseReadingEditor: NSTextView {
    // Skip system composition even when ZhuyinType itself is the active input source.
    override var inputContext: NSTextInputContext? { nil }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option, .function]),
              let key = event.keyCode == 49 ? Character(" ") : KeyMapping.printable[event.keyCode] else {
            super.keyDown(with: event)
            return
        }
        let mark: String
        switch key {
        case " ": mark = " "
        case "6": mark = "ˊ"
        case "3": mark = "ˇ"
        case "4": mark = "ˋ"
        case "7": mark = "˙"
        default:
            // One symbol at a time uses the engine's keyboard layout, without decoding a word.
            mark = Symbols.displayQuery(String(key))
            guard mark != String(key) else { NSSound.beep(); return }
        }
        var range = selectedRange()
        guard range.location != NSNotFound else { return }
        let text = string as NSString
        func at(_ index: Int) -> String {
            guard (0..<text.length).contains(index) else { return "" }
            return text.substring(with: NSRange(location: index, length: 1))
        }
        let previous = at(range.location - 1)
        var insertion = mark
        if AddPhraseCheck.tones.contains(mark) {
            // Replacing a selection must never delete the tone just outside it.
            if range.length == 0 {
                if AddPhraseCheck.tones.contains(previous) { range = NSRange(location: range.location - 1, length: 1) }
                else if AddPhraseCheck.tones.contains(at(range.location)) { range.length = 1 }
            }
        } else if mark != " ", AddPhraseCheck.tones.contains(previous) {
            let beforeTone = at(range.location - 2)
            let leadingLightTone = previous == "˙" && (beforeTone.isEmpty || beforeTone == " ")
            if !leadingLightTone { insertion = " " + mark }
        }
        insertText(insertion, replacementRange: range)
    }

    // Read plain text even from rich sources. A single-line editor would otherwise discard line breaks
    // between pasted syllables. Keep the user's text intact for correction until the form is submitted.
    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let value = pasteboard.string(forType: .string) else { return super.readSelection(from: pasteboard, type: type) }
        let text = String(value.map { $0.isWhitespace ? Character(" ") : $0 })
        insertText(text, replacementRange: selectedRange())
        return true
    }
}
