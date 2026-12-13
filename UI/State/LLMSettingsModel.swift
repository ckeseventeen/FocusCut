import Foundation

/// 原生设置窗口状态（大模型接口地址 / 模型名 / 系统钥匙串 API Key 读写）。
///
/// API Key 仅通过桥接回调写入系统钥匙串，不写进 UserDefaults、仓库或工程包（D11）。
@MainActor
@Observable
final class LLMSettingsModel {

    var endpointURLString: String
    var modelName: String
    var apiKeyDraft: String = ""
    private(set) var hasSavedAPIKey: Bool
    private(set) var statusMessage: String?
    private(set) var isStatusError: Bool = false

    var onSave: ((_ endpoint: String, _ model: String, _ apiKeyDraft: String) -> Result<String, Error>)?
    var onClearKey: (() -> Result<String, Error>)?

    init(
        endpointURLString: String = AppConstants.defaultLLMEndpoint,
        modelName: String = AppConstants.defaultLLMModel,
        hasSavedAPIKey: Bool = false
    ) {
        self.endpointURLString = endpointURLString
        self.modelName = modelName
        self.hasSavedAPIKey = hasSavedAPIKey
    }

    func save() {
        let trimmedEndpoint = endpointURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let url = URL(string: trimmedEndpoint), Self.isSecureEndpoint(url) else {
            isStatusError = true
            statusMessage = "接口地址须为有效的 https:// URL（或本机 http://localhost 代理）"
            return
        }
        guard !trimmedModel.isEmpty else {
            isStatusError = true
            statusMessage = "模型名称不能为空"
            return
        }

        endpointURLString = url.absoluteString
        modelName = trimmedModel

        guard let onSave else {
            isStatusError = false
            if !apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                hasSavedAPIKey = true
                apiKeyDraft = ""
            }
            statusMessage = "配置已更新"
            return
        }

        switch onSave(url.absoluteString, trimmedModel, apiKeyDraft) {
        case .success(let message):
            isStatusError = false
            statusMessage = message
            if !apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                hasSavedAPIKey = true
                apiKeyDraft = ""
            }
        case .failure(let error):
            isStatusError = true
            statusMessage = error.localizedDescription
        }
    }

    func clearKey() {
        apiKeyDraft = ""
        guard let onClearKey else {
            hasSavedAPIKey = false
            isStatusError = false
            statusMessage = "已清除钥匙串中的 API Key"
            return
        }

        switch onClearKey() {
        case .success(let message):
            hasSavedAPIKey = false
            isStatusError = false
            statusMessage = message
        case .failure(let error):
            isStatusError = true
            statusMessage = error.localizedDescription
        }
    }

    func clearStatus() {
        statusMessage = nil
        isStatusError = false
    }

    func updateHasSavedKey(_ saved: Bool) {
        hasSavedAPIKey = saved
    }

    static func isSecureEndpoint(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "https" {
            return url.host?.isEmpty == false
        }
        if scheme == "http" {
            let host = url.host?.lowercased() ?? ""
            return host == "localhost" || host == "127.0.0.1" || host == "::1"
        }
        return false
    }
}
