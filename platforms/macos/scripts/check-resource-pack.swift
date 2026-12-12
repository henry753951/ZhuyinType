import Foundation

/// Verify the actual distribution files with the same decoder and public key used by the app.
@main
enum CheckResourcePack {
    enum Failure: Error { case arguments, publicKey, revision }

    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 4, let revision = Int(args[1]) else { throw Failure.arguments }
        let info = try Data(contentsOf: URL(fileURLWithPath: args[2]))
        guard let plist = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
              let encoded = plist["SUPublicEDKey"] as? String,
              let key = Data(base64Encoded: encoded) else { throw Failure.publicKey }
        let root = URL(fileURLWithPath: args[3], isDirectory: true)
        let catalog = try Data(contentsOf: root.appendingPathComponent("catalog.json"))
        let package = try ModelPackage.verify(catalog, key: key)
        guard package.revision == revision else { throw Failure.revision }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try package.unpack(root.appendingPathComponent("models.ztpack"), to: scratch)
        print("已驗證資源版本 \(revision)，共 \(package.files.count) 個檔案。")
    }
}
