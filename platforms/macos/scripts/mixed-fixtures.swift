// Prepare the dictionary answers and batch input for the repository's synthetic cases.
// Never read a user's actual input, export the system dictionary, or run conversion here.
import Foundation

@main
enum MixedFixtures {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            throw NSError(domain: "mixed-fixtures", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "用法：mixed-fixtures 例句檔 輸出目錄"])
        }
        let source = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var words = Set<String>()
        var expected = ""
        var batch = ""
        let shifted: [Character: Character] = ["@": "2", ":": ";", "_": "-"]
        for line in source.split(whereSeparator: { $0.isNewline }) {
            let fields = line.split(separator: "|", maxSplits: 1)
            guard fields.count == 2, fields[1].allSatisfy({ $0.isASCII }) else {
                throw NSError(domain: "mixed-fixtures", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "例句格式應為「預期文字|標準鍵盤按鍵」。"])
            }
            let keys = fields[1]
            expected += fields[0] + "\n"
            for key in keys {
                if key.isUppercase || shifted[key] != nil {
                    batch += "<S-\(shifted[key].map(String.init) ?? key.lowercased())>"
                } else {
                    batch.append(key)
                }
            }
            batch += "<enter>\n"
            for part in keys.lowercased().split(whereSeparator: { !$0.isLetter }) {
                for i in part.indices {
                    for j in part[i...].prefix(40).indices where j > i {
                        let word = String(part[i...j])
                        if EnglishWords.contains(word) { words.insert(word) }
                    }
                }
            }
        }
        for (name, text) in [("keys.txt", batch), ("expected.txt", expected),
                             ("words.txt", words.sorted().joined(separator: "\n") + "\n")] {
            try text.write(to: output.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
    }
}
