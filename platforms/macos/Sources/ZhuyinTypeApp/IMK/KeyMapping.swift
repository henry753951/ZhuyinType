import AppKit
import ZhuyinEngine

enum KeyMapping {
    // US ANSI hardware positions; event.characters depends on the client's layout.
    static let printable: [UInt16: Character] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v",
        11: "b", 12: "q", 13: "w", 14: "e", 15: "r", 16: "y", 17: "t",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
        27: "-", 28: "8", 29: "0", 30: "]", 31: "o", 32: "u", 33: "[", 34: "i", 35: "p",
        37: "l", 38: "j", 39: "'", 40: "k", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "n",
        46: "m", 47: ".", 50: "`",
    ]

    /// The number on the numeric keypad's 1–9.  They type in the app, except where they pick: from an open candidate
    /// list and from the symbol picker's highlighted row.
    static func keypadNumber(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Int? {
        guard modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return nil }
        return [83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9][keyCode]
    }

    /// The upper character printed on each key of the US layout.
    static let shifted: [Character: Character] = Dictionary(uniqueKeysWithValues:
        zip(Array("1234567890-=[]\\;',./`"), Array("!@#$%^&*()_+{}|:\"<>?~")))

    /// Decode side-specific flags; IMK events may omit these bits, so native input uses the system snapshot below.
    static func modifierIsDown(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        switch keyCode {
        case 56: return modifiers.rawValue & 0x02 != 0 // NX_DEVICELSHIFTKEYMASK
        case 60: return modifiers.rawValue & 0x04 != 0 // NX_DEVICERSHIFTKEYMASK
        case 57: return modifiers.contains(.capsLock)
        default: return false
        }
    }

    /// Per-key state queries can report right Shift as up; the system flags retain both side bits.
    static func systemModifierIsDown(keyCode: UInt16,
                                     flags: CGEventFlags = CGEventSource.flagsState(.combinedSessionState)) -> Bool {
        modifierIsDown(keyCode: keyCode, modifiers: NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue)))
    }

    static func input(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> KeyInput? {
        if modifiers.contains(.command) { return nil }
        if modifiers.contains(.control) {
            // Control with a symbol key types Chinese punctuation (Control+, is "，"); everything else is the app's.
            guard !modifiers.contains(.option), let character = printable[keyCode], !character.isLetter else { return nil }
            let printed = modifiers.contains(.shift) ? shifted[character] ?? character : character
            return printed.isNumber ? nil : .controlChar(printed)
        }
        if modifiers.contains(.option) {
            if keyCode == 51 { return .optionBackspace }
            // Digit and symbol keys type what is printed on them; every other Option combination is the app's.
            guard let character = printable[keyCode], !character.isLetter else { return nil }
            return .printed(modifiers.contains(.shift) ? shifted[character] ?? character : character)
        }
        if let character = printable[keyCode] {
            if modifiers.contains(.capsLock), character.isLetter { return nil }
            return modifiers.contains(.shift) ? .shiftedChar(character) : .char(character)
        }
        switch keyCode {
        case 36, 76: return modifiers.contains(.shift) ? .shiftEnter : .enter
        case 49: return modifiers.contains(.shift) ? .shiftSpace : .space
        case 51: return .backspace
        case 117: return .forwardDelete
        case 53: return .escape
        case 48: return modifiers.contains(.shift) ? .shiftTab : .tab
        case 123: return modifiers.contains(.shift) ? .shiftLeft : .left
        case 124: return modifiers.contains(.shift) ? .shiftRight : .right
        case 125: return modifiers.contains(.shift) ? .shiftDown : .down
        case 126: return modifiers.contains(.shift) ? .shiftUp : .up
        case 115: return .home
        case 119: return .end
        case 116: return .pageUp
        case 121: return .pageDown
        default: return nil // Includes keypad digits, so the client receives their original events.
        }
    }
}
