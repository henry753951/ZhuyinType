import Foundation
enum EngineHost {
    static let userDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
}
@main enum Check {
    static func main() throws {
        let manager = FileManager.default
        let source = URL(fileURLWithPath: "dist/ZhuyinType.app/Contents/Resources")
        defer { try? manager.removeItem(at: EngineHost.userDirectory) }
        precondition(!OfflineModels.available && InstalledModels.current() == nil)
        try OfflineModels.preserve(from: source)
        precondition(OfflineModels.available)
        try OfflineModels.preserve(from: source)
        try manager.removeItem(at: OfflineModels.root.appendingPathComponent("v3/ContextEncoder.mlmodelc/weights/weight.bin"))
        precondition(!OfflineModels.available)
        try OfflineModels.preserve(from: source)
        precondition(OfflineModels.available)
        OfflineModels.reject()
        precondition(!OfflineModels.available)
        try OfflineModels.preserve(from: source)
        precondition(OfflineModels.available)
        let selected = InstalledModels(revision: 2, id: UUID())
        try manager.copyItem(at: OfflineModels.root, to: selected.root)
        try InstalledModels.select(selected)
        precondition(InstalledModels.current() == selected)
        try manager.removeItem(at: selected.root.appendingPathComponent("lm/lm.bin"))
        precondition(InstalledModels.current() == nil && OfflineModels.available)
        try InstalledModels.select(nil)
        precondition(!manager.fileExists(atPath: InstalledModels.pointer.path))
        print("離線資源的備份、切換、缺檔與復原檢查通過")
    }
}
