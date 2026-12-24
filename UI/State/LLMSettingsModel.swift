import Foundation

/// 原生设置窗口状态（云端大模型配置 + 本地语音转写语言与 Whisper CLI 加速路径）。
@MainActor
@Observable
final class LLMSettingsModel {

    // 云端 LLM 配置（Key 存系统钥匙串，D11）
    var endpointURLString: String
    var modelName: String
    var apiKeyDraft: String = ""
    private(set) var hasSavedAPIKey: Bool

    // 本地语音转写配置
    var transcriptionLanguage: String
    var whisperBinaryPath: String
    var whisperModelPath: String

    // 工程存储位置配置
    var workspacePath: String

    private(set) var statusMessage: String?
    private(set) var isStatusError: Bool = false

    var onSave: ((_ endpoint: String, _ model: String, _ apiKeyDraft: String) -> Result<String, Error>)?
    var onClearKey: (() -> Result<String, Error>)?
    var onSaveTranscription: ((_ language: String, _ binaryPath: String, _ modelPath: String) -> Result<String, Error>)?
    var onBrowseWhisperBinary: (() -> String?)?
    var onBrowseWhisperModel: (() -> String?)?
    var onChooseWorkspaceDirectory: (() -> URL?)?
    var onUpdateWorkspaceDirectory: ((_ url: URL) -> Result<String, Error>)?
    var onResetWorkspaceDirectory: (() -> Result<String, Error>)?
    var onRevealWorkspaceDirectory: (() -> Void)?

    init(
        endpointURLString: String = AppConstants.defaultLLMEndpoint,
        modelName: String = AppConstants.defaultLLMModel,
        hasSavedAPIKey: Bool = false,
        transcriptionLanguage: String = "zh-CN",
        whisperBinaryPath: String = "",
        whisperModelPath: String = "",
        workspacePath: String = ""
    ) {
        self.endpointURLString = endpointURLString
        self.modelName = modelName
        self.hasSavedAPIKey = hasSavedAPIKey
        self.transcriptionLanguage = transcriptionLanguage
        self.whisperBinaryPath = whisperBinaryPath
        self.whisperModelPath = whisperModelPath
        self.workspacePath = workspacePath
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

    func saveTranscription() {
        let lang = transcriptionLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        let bin = whisperBinaryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = whisperModelPath.trimmingCharacters(in: .whitespacesAndNewlines)
        transcriptionLanguage = lang.isEmpty ? "zh-CN" : lang
        whisperBinaryPath = bin
        whisperModelPath = model

        guard let onSaveTranscription else {
            isStatusError = false
            statusMessage = "语音转写设置已更新"
            return
        }
        switch onSaveTranscription(transcriptionLanguage, bin, model) {
        case .success(let msg):
            isStatusError = false
            statusMessage = msg
        case .failure(let err):
            isStatusError = true
            statusMessage = err.localizedDescription
        }
    }

    func browseWhisperBinary() {
        if let path = onBrowseWhisperBinary?() {
            whisperBinaryPath = path
            saveTranscription()
        }
    }

    func browseWhisperModel() {
        if let path = onBrowseWhisperModel?() {
            whisperModelPath = path
            saveTranscription()
        }
    }

    func chooseWorkspaceDirectory() {
        guard let url = onChooseWorkspaceDirectory?() else { return }
        applyWorkspaceResult(onUpdateWorkspaceDirectory?(url) ?? .success("工程存储位置已更新"))
    }

    func resetWorkspaceDirectory() {
        applyWorkspaceResult(onResetWorkspaceDirectory?() ?? .success("已恢复默认工程存储位置"))
    }

    func revealWorkspaceDirectory() {
        onRevealWorkspaceDirectory?()
    }

    private func applyWorkspaceResult(_ result: Result<String, Error>) {
        switch result {
        case .success(let message):
            isStatusError = false
            statusMessage = message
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

    static func isSecureEndpoint(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "https" { return url.host?.isEmpty == false }
        if scheme == "http" {
            let host = url.host?.lowercased() ?? ""
            return host == "localhost" || host == "127.0.0.1" || host == "::1"
        }
        return false
    }
}
