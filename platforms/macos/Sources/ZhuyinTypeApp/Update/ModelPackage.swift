import CryptoKit
import Foundation

/// Only signed catalogs describe paths and lengths. The payload is a concatenation of regular files,
/// with no archive links, extensions or executable installer.
struct ModelPackage: Codable {
    struct Entry: Codable {
        let path: String
        let size: Int
        let sha256: String
    }

    private struct Envelope: Decodable {
        let payload: Data
        let signature: Data
    }

    enum Failure: Error { case invalid, incompatible, incomplete, unavailable }
    let format: Int
    let revision: Int
    let files: [Entry]
    var bytes: Int { files.reduce(0) { $0 + $1.size } }
    static let required = [
        "lexicon.bin", "channel.bin", "lm/lm.bin", "lm_chat/lm.bin", "reranker/vocab.json",
        "reranker/config.json", "reranker/RerankerTree.mlmodelc/model.mil", "v3/chars.json",
        "v3/syllables.json", "v3/config.json", "v3/ContextEncoder.mlmodelc/model.mil",
        "v3/SyllableEncoder.mlmodelc/model.mil", "Licenses/SOURCES.md", "lm/NOTICE.md",
        "lm_chat/NOTICE.md", "v3/NOTICE.md", "Licenses/sources.json",
        "reranker/RerankerTree.mlmodelc/weights/weight.bin", "v3/ContextEncoder.mlmodelc/weights/weight.bin",
        "v3/SyllableEncoder.mlmodelc/weights/weight.bin",
    ]

    static func verify(_ data: Data, key: Data) throws -> ModelPackage {
        guard data.count < 512_000 else { throw Failure.invalid }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: key)
        guard publicKey.isValidSignature(envelope.signature, for: envelope.payload) else { throw Failure.invalid }
        let package = try JSONDecoder().decode(Self.self, from: envelope.payload)
        guard package.format == 1 else { throw Failure.incompatible }
        guard (1...999_999_999).contains(package.revision), package.files.count <= 1024 else { throw Failure.invalid }
        var paths = Set<String>()
        for file in package.files {
            let parts = file.path.components(separatedBy: "/")
            guard (0...512_000_000).contains(file.size), file.sha256.count == 64,
                  file.sha256.allSatisfy({ "0123456789abcdef".contains($0) }),
                  !file.path.contains("\0"), !file.path.contains("\\"), file.size > 0 || !required.contains(file.path),
                  file.path.utf8.count <= 512, parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }),
                  paths.insert(file.path.lowercased()).inserted else { throw Failure.invalid }
        }
        guard package.bytes <= 768_000_000, Set(required).isSubset(of: package.files.map(\.path)) else {
            throw Failure.incomplete
        }
        return package
    }

    func unpack(_ payload: URL, to directory: URL) throws {
        let manager = FileManager.default
        let size = try payload.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard size == bytes else { throw Failure.incomplete }
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            let input = try FileHandle(forReadingFrom: payload)
            defer { try? input.close() }
            for entry in files {
                let data = try input.read(upToCount: entry.size) ?? Data()
                let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard data.count == entry.size, hash == entry.sha256 else { throw Failure.invalid }
                let target = directory.appendingPathComponent(entry.path)
                try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .withoutOverwriting)
            }
            guard try input.read(upToCount: 1)?.isEmpty != false else { throw Failure.incomplete }
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }
}
