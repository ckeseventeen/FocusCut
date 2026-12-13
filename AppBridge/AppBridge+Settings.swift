import Foundation

/// 云端大模型设置与系统钥匙串存取桥接（D11 / D15）。
@MainActor
extension AppRuntimeBridge {

    static func makeLLMSettingsModel() -> LLMSettingsModel {
        let defaults = UserDefaults.standard
        let storedEndpoint = defaults.string(forKey: AppConstants.llmEndpointDefaultsKey)
            ?? AppConstants.defaultLLMEndpoint
        let storedModel = defaults.string(forKey: AppConstants.llmModelDefaultsKey)
            ?? AppConstants.defaultLLMModel
        let existingKey = KeychainAPIKeyStore.load()
        let model = LLMSettingsModel(
            endpointURLString: storedEndpoint,
            modelName: storedModel,
            hasSavedAPIKey: existingKey?.isEmpty == false
        )
        bindLLMSettingsCallbacks(to: model)
        return model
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
