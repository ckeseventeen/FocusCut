import Foundation
import AppKit

/// 云端大模型与离线语音转写设置桥接（D11 / D15）。
@MainActor
extension AppRuntimeBridge {

    static func makeLLMSettingsModel(workspacePath: String = "") -> LLMSettingsModel {
        let defaults = UserDefaults.standard
        let storedEndpoint = defaults.string(forKey: AppConstants.llmEndpointDefaultsKey)
            ?? AppConstants.defaultLLMEndpoint
        let storedModel = defaults.string(forKey: AppConstants.llmModelDefaultsKey)
            ?? AppConstants.defaultLLMModel
        let storedLanguage = defaults.string(forKey: AppConstants.transcriptionLanguageDefaultsKey) ?? "zh-CN"
        let storedBin = defaults.string(forKey: AppConstants.whisperBinaryPathDefaultsKey) ?? ""
        let storedModelPath = defaults.string(forKey: AppConstants.whisperModelPathDefaultsKey) ?? ""
        let existingKey = KeychainAPIKeyStore.load()

        let model = LLMSettingsModel(
            endpointURLString: storedEndpoint,
            modelName: storedModel,
            hasSavedAPIKey: existingKey?.isEmpty == false,
            transcriptionLanguage: storedLanguage,
            whisperBinaryPath: storedBin,
            whisperModelPath: storedModelPath,
            workspacePath: workspacePath
        )
        bindLLMSettingsCallbacks(to: model)
        return model
    }

    func bindWorkspaceSettingsCallbacks() {
        llmSettingsModel.onChooseWorkspaceDirectory = { [weak self] in
            guard let self else { return nil }
            let panel = NSOpenPanel()
            panel.title = "选择工程存储目录"
            panel.prompt = "选择"
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.directoryURL = self.workspaceDirectory
            guard panel.runModal() == .OK else { return nil }
            return panel.url
        }

        llmSettingsModel.onUpdateWorkspaceDirectory = { [weak self] url in
            guard let self else {
                return .failure(NSError(
                    domain: "FocusCut.Workspace",
                    code: 0,
                    userInfo: [NSLocalizedDescriptionKey: "运行时状态已释放"]
                ))
            }
            return self.setWorkspaceDirectory(url)
        }

        llmSettingsModel.onResetWorkspaceDirectory = { [weak self] in
            guard let self else {
                return .failure(NSError(
                    domain: "FocusCut.Workspace",
                    code: 0,
                    userInfo: [NSLocalizedDescriptionKey: "运行时状态已释放"]
                ))
            }
            return self.resetWorkspaceDirectory()
        }

        llmSettingsModel.onRevealWorkspaceDirectory = { [weak self] in
            guard let self else { return }
            NSWorkspace.shared.activateFileViewerSelecting([self.workspaceDirectory])
        }

        recorderModel.onSelectWorkspaceDirectory = { [weak self] url in
            _ = self?.setWorkspaceDirectory(url)
        }

        recorderModel.onBrowseWorkspaceDirectory = { [weak self] in
            guard let self, let url = self.llmSettingsModel.onChooseWorkspaceDirectory?() else { return }
            _ = self.setWorkspaceDirectory(url)
        }

        syncWorkspaceQuickTargets()
    }

    func syncWorkspaceQuickTargets() {
        recorderModel.workspaceDisplayName = WorkspaceRouting.displayLabel(for: workspaceDirectory)
        recorderModel.quickWorkspaceTargets = WorkspaceRouting.discoverRecordingTargets(near: workspaceDirectory)
    }

    static func bindLLMSettingsCallbacks(to model: LLMSettingsModel) {
        model.onSave = { endpoint, modelName, keyDraft in
            do {
                let defaults = UserDefaults.standard
                defaults.set(endpoint, forKey: AppConstants.llmEndpointDefaultsKey)
                defaults.set(modelName, forKey: AppConstants.llmModelDefaultsKey)

                let trimmedKey = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedKey.isEmpty {
                    try KeychainAPIKeyStore.save(key: trimmedKey)
                    return .success("配置与 API Key 已保存到系统钥匙串")
                }
                return .success("模型接口与名称已保存")
            } catch {
                return .failure(error)
            }
        }

        model.onClearKey = {
            do {
                try KeychainAPIKeyStore.deleteThrowing()
                return .success("已从系统钥匙串移除 API Key")
            } catch {
                return .failure(error)
            }
        }

        model.onSaveTranscription = { language, binPath, modelPath in
            let defaults = UserDefaults.standard
            defaults.set(language, forKey: AppConstants.transcriptionLanguageDefaultsKey)
            defaults.set(binPath, forKey: AppConstants.whisperBinaryPathDefaultsKey)
            defaults.set(modelPath, forKey: AppConstants.whisperModelPathDefaultsKey)
            return .success("语音转写配置已保存")
        }

        model.onBrowseWhisperBinary = {
            let panel = NSOpenPanel()
            panel.title = "选择 whisper-cli 可执行文件"
            panel.prompt = "选择"
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            guard panel.runModal() == .OK else { return nil }
            return panel.url?.path
        }

        model.onBrowseWhisperModel = {
            let panel = NSOpenPanel()
            panel.title = "选择 Whisper 模型文件（.bin）"
            panel.prompt = "选择"
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            guard panel.runModal() == .OK else { return nil }
            return panel.url?.path
        }
    }

    func currentLLMClient() -> OpenAICompatibleLLMClient {
        let url = URL(string: llmSettingsModel.endpointURLString)
            ?? URL(string: AppConstants.defaultLLMEndpoint)!
        let modelName = llmSettingsModel.modelName.isEmpty
            ? AppConstants.defaultLLMModel
            : llmSettingsModel.modelName
        return OpenAICompatibleLLMClient(endpoint: url, model: modelName)
    }
}
