import Foundation

/// The active pointer is committed only after all components load. Older apps ignore incompatible formats.
struct InstalledModels: Codable, Equatable {
    let revision: Int
    let id: UUID
    static let store = EngineHost.userDirectory.appendingPathComponent("ResourcePacks/v1")
    static let pointer = store.appendingPathComponent("active.json")
    var root: URL { Self.store.appendingPathComponent(id.uuidString) }

    static func current() -> Self? {
        guard let data = try? Data(contentsOf: pointer),
              let selection = try? JSONDecoder().decode(Self.self, from: data),
              ModelPackage.required.allSatisfy({ FileManager.default.fileExists(atPath: selection.root.appendingPathComponent($0).path) })
        else { return nil }
        return selection
    }

    static func select(_ selection: Self?) throws {
        if let selection {
            try JSONEncoder().encode(selection).write(to: pointer, options: .atomic)
        } else if FileManager.default.fileExists(atPath: pointer.path) {
            try FileManager.default.removeItem(at: pointer)
        }
    }
}

/// Preserve the offline kit once, before switching from the legacy full appcast to program-only
/// updates. On APFS FileManager copies can share the original file blocks. Never mutate a kit in use.
enum OfflineModels {
    static let root = InstalledModels.store.appendingPathComponent("baseline")
    /// A corrupt kit must not shadow the emergency lexicon even if the disk is read-only.
    private static let rejected = NSLock()
    private static var failed = false

    static func reject() { rejected.withLock { failed = true } }

    static var available: Bool {
        guard !rejected.withLock({ failed }) else { return false }
        return isComplete(root)
    }

    static func isComplete(_ root: URL) -> Bool {
        ModelPackage.required.allSatisfy { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }
    }

    static func preserve(from source: URL) throws {
        guard !available, isComplete(source) else { return }
        let manager = FileManager.default
        let stage = InstalledModels.store.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: stage) }
        for name in ["lexicon.bin", "lexicon.json", "channel.bin", "channel.json", "lm", "lm_chat", "reranker", "v3", "Licenses", "manifest.json"] {
            try manager.copyItem(at: source.appendingPathComponent(name), to: stage.appendingPathComponent(name))
        }
        guard isComplete(stage) else { throw ModelPackage.Failure.incomplete }
        // Move the broken directory aside only after the replacement is ready. The app bundle
        // remains usable across an interruption between the two renames.
        let stale = InstalledModels.store.appendingPathComponent(UUID().uuidString)
        if manager.fileExists(atPath: root.path) { try manager.moveItem(at: root, to: stale) }
        try manager.moveItem(at: stage, to: root)
        rejected.withLock { failed = false }
        try? manager.removeItem(at: stale)
    }
}
