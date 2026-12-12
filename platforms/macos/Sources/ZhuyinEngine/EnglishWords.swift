import Foundation

/// Local lookups only. The original spelling is retained by Composer, including mixed case.
public enum EnglishWords {
    private static let common: Set<String> = {
        let bundled = Bundle.main.url(forResource: "english-common", withExtension: "txt")
        // The standalone fixture generator runs from the repository root.
        let source = bundled ?? URL(fileURLWithPath: "resources/english-common.txt")
        guard let text = try? String(contentsOf: source, encoding: .utf8) else { return [] }
        return Set(text.split(whereSeparator: { $0.isWhitespace }).map(String.init))
    }()

    private static let words: Set<String> = {
        guard let text = try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8) else { return common }
        var result = common
        result.reserveCapacity(240_000)
        for word in text.split(separator: "\n") where (2...40).contains(word.utf8.count) {
            // Short capitalized names and abbreviations collide with ordinary Zhuyin initials.
            if word.utf8.count < 4 && !word.utf8.allSatisfy({ (97...122).contains($0) }) { continue }
            result.insert(word.lowercased())
        }
        return result
    }()

    public static func prepare() { _ = words }

    static func contains(_ spelling: String) -> Bool {
        let word = spelling.lowercased()
        if words.contains(word) { return true }
        // A trailing s may already be the initial ㄋ of the next syllable. Only accept listed plurals.
        if word.count >= 6 && word.hasSuffix("ing") {
            let stem = String(word.dropLast(3))
            return words.contains(stem) || words.contains(stem + "e")
        }
        return false
    }
}
