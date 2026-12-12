import Foundation
import SwiftUI

/// No background polling. Checking the catalog and downloading a pack are separate user actions.
@MainActor
final class ModelUpdater: ObservableObject {
    static let shared = ModelUpdater()
    private static let releases = "https://github.com/henry753951/ZhuyinType/releases/download/"
    enum State {
        case idle(String), busy(String), available(ModelPackage)
    }

    @Published private(set) var state: State = .idle("手動檢查與下載")
    var version: String {
        if let installed = EngineHost.installed { return "版本 \(installed.revision)" }
        return hasOverrides ? "自訂資源" : "隨附版本（0）"
    }

    var hasOverrides: Bool {
        ["lexicon.bin", "lexicon.tsv", "reranker/vocab.json", "v3/chars.json"].contains {
            FileManager.default.fileExists(atPath: EngineHost.modelsDirectory.appendingPathComponent($0).path)
        }
    }

    func check() {
        state = .busy("正在檢查…")
        Task {
            do {
                let url = URL(string: Self.releases + "mac-models-v1-feed/catalog.json")!
                let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw ModelPackage.Failure.unavailable }
                guard let encoded = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
                      let key = Data(base64Encoded: encoded) else { throw ModelPackage.Failure.invalid }
                let package = try ModelPackage.verify(data, key: key)
                state = package.revision > (EngineHost.installed?.revision ?? 0) ? .available(package) : .idle("已是最新版本")
            } catch ModelPackage.Failure.incompatible {
                state = .idle("請先更新輸入法")
            } catch ModelPackage.Failure.unavailable {
                state = .idle("暫時無法取得更新清單")
            } catch is URLError {
                state = .idle("連線失敗，請稍後再試")
            } catch {
                state = .idle("更新清單驗證失敗")
            }
        }
    }

    func dismiss() { state = .idle("手動檢查與下載") }

    func download(_ package: ModelPackage) {
        state = .busy("正在下載版本 \(package.revision)…")
        let selection = InstalledModels(revision: package.revision, id: UUID())
        let url = URL(string: Self.releases + "mac-models-\(package.revision)/models.ztpack")!
        Task {
            do {
                let (file, response) = try await URLSession.shared.download(from: url)
                defer { try? FileManager.default.removeItem(at: file) }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ModelPackage.Failure.unavailable }
                state = .busy("正在驗證檔案…")
                try await Task.detached(priority: .utility) {
                    try FileManager.default.createDirectory(at: InstalledModels.store, withIntermediateDirectories: true)
                    try package.unpack(file, to: selection.root)
                }.value
                activate(selection)
            } catch is ModelPackage.Failure {
                state = .idle("下載或驗證失敗，繼續使用原版本")
            } catch {
                state = .idle("無法下載或儲存，請檢查網路與可用空間")
            }
        }
    }

    func activate(_ selection: InstalledModels?) {
        state = .busy("組字結束後套用")
        Task {
            while EngineHost.isLoading || EngineHost.isComposing() {
                try? await Task.sleep(for: .milliseconds(300))
            }
            state = .busy("正在載入…")
            let previous = EngineHost.installed
            EngineHost.switchResources(to: selection) { [self] success in
                state = .idle(success ? "已套用" : "載入失敗，繼續使用原版本")
                if let unused = success ? previous : selection {
                    DispatchQueue.global(qos: .utility).async {
                        // Old mappings remain valid after unlink. A cleanup failure only consumes disk space.
                        try? FileManager.default.removeItem(at: unused.root)
                    }
                }
            }
        }
    }
}

struct ModelUpdateSection: View {
    @ObservedObject private var updater = ModelUpdater.shared

    var body: some View {
        SettingsSection("詞庫與模型") {
            SettingRow(title: "目前版本", value: updater.version)
            switch updater.state {
            case .idle(let message):
                SettingRow(title: "資源更新", subtitle: message) {
                    Button("檢查資源更新") { updater.check() }
                }
                if EngineHost.installed != nil {
                    SettingRow(title: "移除下載的資源") {
                        Button(updater.hasOverrides ? "使用自訂資源" : "使用隨附版本") { updater.activate(nil) }
                    }
                }
            case .busy(let message):
                SettingRow(title: "資源更新", subtitle: message) { ProgressView().controlSize(.small) }
            case .available(let package):
                let size = ByteCountFormatter.string(fromByteCount: Int64(package.bytes), countStyle: .file)
                SettingRow(title: "版本 \(package.revision)", subtitle: updater.hasOverrides ? "下載後優先使用這個版本" : "組字結束後套用") {
                    Button("稍後再說") { updater.dismiss() }
                    Button("下載（\(size)）") { updater.download(package) }
                }
            }
        }
    }
}
