import AppKit
import ZhuyinEngine

enum PhraseReadingSelfTest {
    private struct Failure: Error, CustomStringConvertible { let description: String }

    static func run(test: (String, () throws -> Void) -> Void) {
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw Failure(description: message) }
        }
        test("phrase reading: the native combo box takes physical Zhuyin keys in either input source") {
            _ = NSApplication.shared
            let window = HeadlessWindow(size: NSSize(width: 320, height: 80))
            let field = PhraseReadingBox(frame: NSRect(x: 10, y: 10, width: 300, height: 24))
            window.contentView?.addSubview(field)
            defer { window.contentView = nil; window.close() }
            field.start()
            field.suggest(["ㄨㄤˊ ㄒㄧㄠˇ ㄇㄧㄥˊ"])
            guard window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else {
                throw Failure(description: "no reading editor")
            }
            try expect(editor.inputContext == nil, "the field still asks the active input method to convert text")
            for characters in ["s", "ㄋ"] {
                editor.selectAll(nil)
                editor.keyDown(with: PracticeKeys.keyDown(1, characters: characters))
                for key in "u3cl3" { editor.keyDown(with: PracticeKeys.keyDown(key)) }
                try expect(field.stringValue == "ㄋㄧˇ ㄏㄠˇ", "direct typing or syllable separation failed")
                editor.keyDown(with: PracticeKeys.keyDown("4"))
                try expect(field.stringValue == "ㄋㄧˇ ㄏㄠˋ", "correcting the tone appended a second tone")
                editor.keyDown(with: PracticeKeys.keyDown(51, characters: "\u{7f}"))
                try expect(field.stringValue == "ㄋㄧˇ ㄏㄠ", "Backspace did not remove just the tone")
            }
            editor.selectAll(nil)
            for key in "18 a86a87" { editor.keyDown(with: PracticeKeys.keyDown(key)) }
            try expect(field.stringValue == "ㄅㄚ ㄇㄚˊ ㄇㄚ˙", "first, second or light tone changed")
        }
        test("phrase reading: pasting and editing only replace the selection, including beside a tone") {
            _ = NSApplication.shared
            let window = HeadlessWindow(size: NSSize(width: 320, height: 80))
            let field = PhraseReadingBox(frame: NSRect(x: 10, y: 10, width: 300, height: 24))
            let word = NSTextField(frame: NSRect(x: 10, y: 42, width: 300, height: 24))
            window.contentView?.addSubview(field)
            window.contentView?.addSubview(word)
            let clipboard = NSPasteboard.withUniqueName()
            defer { clipboard.releaseGlobally(); window.contentView = nil; window.close() }
            field.start(reading: "ㄅㄚ")
            guard window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else {
                throw Failure(description: "missing editor")
            }
            editor.selectAll(nil)
            clipboard.setString("ㄋㄧˇ\nㄏㄠˇ", forType: .string)
            try expect(editor.readSelection(from: clipboard, type: .string), "paste refused")
            try expect(field.stringValue == "ㄋㄧˇ ㄏㄠˇ", "pasting joined the syllables")
            editor.setSelectedRange(NSRange(location: 2, length: 0))
            editor.keyDown(with: PracticeKeys.keyDown("4"))
            try expect(field.stringValue == "ㄋㄧˋ ㄏㄠˇ", "typing before the old tone left two marks")
            editor.setSelectedRange(NSRange(location: 3, length: 1))
            editor.keyDown(with: PracticeKeys.keyDown("6"))
            try expect(field.stringValue == "ㄋㄧˋˊㄏㄠˇ", "a selection removed an adjacent unselected tone")
            editor.setSelectedRange(NSRange(location: 3, length: 1))
            editor.keyDown(with: PracticeKeys.keyDown(" "))
            editor.setSelectedRange(NSRange(location: 4, length: 3))
            for key in "7a8" { editor.keyDown(with: PracticeKeys.keyDown(key)) }
            try expect(AddPhraseCheck.normalized(field.stringValue) == "ㄋㄧˋ ㄇㄚ˙", "initial light tone or replacement failed")
            try expect(window.makeFirstResponder(word) && word.currentEditor() !== editor, "word field inherited reading editor")
            field.suggest(["ㄅㄚ"])
            try expect(AddPhraseCheck.normalized(field.stringValue) == "ㄋㄧˋ ㄇㄚ˙", "focus change lost the edited text")
        }
        test("phrase reading: editing or refreshing a word preserves a custom reading") {
            let field = PhraseReadingBox()
            field.start()
            field.suggest(["ㄋㄧˇ"])
            field.suggest(["ㄋㄧˇ ㄏㄠˇ"])
            try expect(field.stringValue == "ㄋㄧˇ ㄏㄠˇ", "suggestions stopped following the word")
            field.stringValue = "ㄒㄧㄝˋ ㄒㄧㄝˋ"
            field.suggest(["ㄋㄧˇ ㄏㄠˇ"])
            try expect(field.stringValue == "ㄒㄧㄝˋ ㄒㄧㄝˋ", "a manual reading was overwritten")
            field.start(reading: "ㄅㄩˋ")
            field.suggest(["ㄅㄚ"])
            try expect(field.stringValue == "ㄅㄩˋ", "editing or retrying replaced the original reading")
            try expect(AddPhraseCheck.normalized(" ㄋㄧˇㄏㄠˇ　ㄅㄚˉ ˙ㄇㄚ ") == "ㄋㄧˇ ㄏㄠˇ ㄅㄚ ㄇㄚ˙", "paste normalization")
        }
        test("phrase reading: type a custom pronunciation, keep it on failed edits and replace it on success") {
            let engine = try Engine(lexiconText: "ㄅㄚ\t八\t-1\nㄋㄧˇ\t你\t-1\n")
            let original = (word: "你", reading: "ㄅㄩˋ")
            try expect(AddPhraseCheck.save(engine: engine, word: original.word, reading: original.reading, hanOnly: false) == nil,
                       "a reading outside the suggestions was rejected")
            let composer = Composer(engine: engine)
            for key in "1m4" { _ = composer.handle(.char(key)) }
            try expect(composer.presentation.text == "你", "custom pronunciation did not convert")
            for invalid in ["", "abc", "ㄅㄅ", "ㄅㄚ ㄅㄚ", "ㄅㄚ\0ㄩ"] {
                try expect(AddPhraseCheck.save(engine: engine, word: "你", reading: invalid, hanOnly: false, replacing: original) != nil,
                           "invalid reading accepted")
                try expect(engine.userPhrases().first?.reading == original.reading, "failed edit removed original")
            }
            try expect(AddPhraseCheck.save(engine: engine, word: "你", reading: "ㄅㄚ", hanOnly: true, replacing: original) == nil,
                       "valid edit failed")
            try expect(engine.userPhrases().count == 1 && engine.userPhrases().first?.reading == "ㄅㄚ", "edit retained old entry")
            try engine.addUserPhrase(word: original.word, reading: original.reading)
            try expect(AddPhraseCheck.save(engine: engine, word: "你", reading: "ㄅㄚ", hanOnly: false, replacing: original) != nil,
                       "an edit silently merged two readings")
            try expect(engine.userPhrases().count == 2, "duplicate edit deleted the original")
        }
    }
}
