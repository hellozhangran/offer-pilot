import Foundation
import Observation

/// 落盘的配置内容（外部 API Key 等）
struct AppConfig: Codable {
    var deepseekKey = ""
    var deepseekModel = "deepseek-flash"
    var deepgramKey = ""
}

/// 配置读写：存到 ~/Library/Application Support/OfferPilot/config.json（权限 600）
/// 不用钥匙串：ad-hoc 签名每次重新编译签名都会变，钥匙串会反复弹授权框
@MainActor
@Observable
final class ConfigStore {
    static let shared = ConfigStore()

    var config: AppConfig

    static let fileURL = URL.applicationSupportDirectory
        .appendingPathComponent("OfferPilot/config.json")

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let saved = try? JSONDecoder().decode(AppConfig.self, from: data) {
            config = saved
        } else {
            config = AppConfig()
        }
    }

    var hasDeepSeek: Bool { !config.deepseekKey.trimmed.isEmpty }
    var hasDeepgram: Bool { !config.deepgramKey.trimmed.isEmpty }

    /// 写回磁盘，并把文件权限收紧到仅本人可读写
    func save() throws {
        let folder = Self.fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: Self.fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.fileURL.path)
    }
}

extension String {
    /// 去掉首尾空白和换行
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
