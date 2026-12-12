import CryptoKit
import Foundation

/// Exercise the shipping verifier and unpacker without the login keychain, active pointer or user data.
enum ModelPackageSelfTest {
    private struct Failure: Error, CustomStringConvertible { let description: String }

    private static func expectFailure(_ expected: ModelPackage.Failure, _ operation: () throws -> Void) throws {
        do {
            try operation()
            throw Failure(description: "accepted a package that should fail with \(expected)")
        } catch let failure as ModelPackage.Failure where failure == expected {
            return
        }
    }

    private struct Fixture {
        let key = Curve25519.Signing.PrivateKey()
        var publicKey: Data { key.publicKey.rawRepresentation }

        // Distinct small bodies let the test check entry boundaries and order independently of the hash check.
        let files = ModelPackage.required.map { path in
            let data = Data(path.utf8)
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return ModelPackage.Entry(path: path, size: data.count, sha256: hash)
        }
        var content: Data { Data(files.flatMap { $0.path.utf8 }) }

        func catalog(entries: [ModelPackage.Entry]? = nil, format: Int = 1, revision: Int = 42) throws -> Data {
            let package = ModelPackage(format: format, revision: revision, files: entries ?? files)
            let payload = try JSONEncoder().encode(package)
            return try JSONEncoder().encode(["payload": payload, "signature": key.signature(for: payload)])
        }

        func withDirectory(_ body: (URL) throws -> Void) throws {
            let manager = FileManager.default
            let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try manager.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: root) }
            try body(root)
        }
    }

    static func run(test: (String, () throws -> Void) -> Void) {
        test("model package: signed catalog and exact contents of every nested file") {
            let fixture = Fixture()
            let package = try ModelPackage.verify(fixture.catalog(), key: fixture.publicKey)
            guard package.revision == 42, package.bytes == fixture.content.count else {
                throw Failure(description: "wrong revision or package size")
            }
            try fixture.withDirectory { root in
                let payload = root.appendingPathComponent("models.ztpack")
                try fixture.content.write(to: payload)
                let destination = root.appendingPathComponent("unpacked")
                try package.unpack(payload, to: destination)
                for entry in fixture.files {
                    let data = try Data(contentsOf: destination.appendingPathComponent(entry.path))
                    guard data == Data(entry.path.utf8) else { throw Failure(description: "wrong file contents") }
                }
            }
        }
        test("model package: reject a different key and a changed catalog with the original signature") {
            let fixture = Fixture()
            let catalog = try fixture.catalog()
            try expectFailure(.invalid) { _ = try ModelPackage.verify(catalog, key: Fixture().publicKey) }
            var envelope = try JSONDecoder().decode([String: Data].self, from: catalog)
            let other = try JSONDecoder().decode([String: Data].self, from: fixture.catalog(revision: 43))
            envelope["payload"] = other["payload"]
            let modified = try JSONEncoder().encode(envelope)
            try expectFailure(.invalid) { _ = try ModelPackage.verify(modified, key: fixture.publicKey) }
        }
        test("model package: reject signed traversal, absolute, hidden and case-colliding paths") {
            let fixture = Fixture()
            guard let first = fixture.files.first else { throw Failure(description: "no required files") }
            for path in ["../escape", "v3/../../escape", "/absolute", "a//b", "a/./b", ".hidden",
                         "a\0b", "v3\\file", first.path.uppercased()] {
                let entry = ModelPackage.Entry(path: path, size: first.size, sha256: first.sha256)
                let catalog = try fixture.catalog(entries: fixture.files + [entry])
                try expectFailure(.invalid) { _ = try ModelPackage.verify(catalog, key: fixture.publicKey) }
            }
        }
        test("model package: reject incompatible versions and missing required files even when signed") {
            let fixture = Fixture()
            try expectFailure(.incompatible) { _ = try ModelPackage.verify(fixture.catalog(format: 2), key: fixture.publicKey) }
            try expectFailure(.invalid) { _ = try ModelPackage.verify(fixture.catalog(revision: 0), key: fixture.publicKey) }
            guard let first = fixture.files.first else { throw Failure(description: "no required files") }
            for entry in [
                ModelPackage.Entry(path: first.path, size: 0, sha256: first.sha256),
                ModelPackage.Entry(path: first.path, size: first.size, sha256: String(repeating: "g", count: 64)),
            ] {
                let catalog = try fixture.catalog(entries: [entry] + fixture.files.dropFirst())
                try expectFailure(.invalid) { _ = try ModelPackage.verify(catalog, key: fixture.publicKey) }
            }
            for index in fixture.files.indices {
                var entries = fixture.files
                entries.remove(at: index)
                try expectFailure(.incomplete) {
                    _ = try ModelPackage.verify(fixture.catalog(entries: entries), key: fixture.publicKey)
                }
            }
        }
        test("model package: remove partial output on late corruption and reject truncated or oversized data") {
            let fixture = Fixture()
            let package = try ModelPackage.verify(fixture.catalog(), key: fixture.publicKey)
            try fixture.withDirectory { root in
                let destination = root.appendingPathComponent("unpacked")
                var modified = fixture.content
                guard let last = modified.indices.last else { throw Failure(description: "empty test payload") }
                modified[last] ^= 1
                for content in [modified, Data(fixture.content.dropLast()), fixture.content + Data([0])] {
                    let payload = root.appendingPathComponent("\(content.count).ztpack")
                    try content.write(to: payload)
                    try expectFailure(content.count == package.bytes ? .invalid : .incomplete) {
                        try package.unpack(payload, to: destination)
                    }
                    guard !FileManager.default.fileExists(atPath: destination.path) else {
                        throw Failure(description: "partial output survived a failed unpack")
                    }
                }
            }
        }
    }
}
