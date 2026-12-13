import SwiftUI
import AppKit

/// macOS 原生设置窗口（`⌘,`：AI 接口与系统钥匙串 API Key、工程存储路径与快捷键说明）。
struct SettingsView: View {

    @Bindable var model: LLMSettingsModel
    let workspaceURL: URL

    var body: some View {
        TabView {
            aiSettingsTab
                .tabItem {
                    Label("AI 模型", systemImage: "sparkles")
                }

            generalTab
                .tabItem {
                    Label("通用与快捷键", systemImage: "gearshape")
                }
        }
        .frame(width: 480, height: 320)
    }

    private var aiSettingsTab: some View {
        Form {
            Section("云端文本粗剪接口（OpenAI 兼容格式）") {
                TextField("接口地址", text: $model.endpointURLString)
                    .textFieldStyle(.roundedBorder)

                TextField("模型名称", text: $model.modelName)
                    .textFieldStyle(.roundedBorder)

                SecureField(
                    model.hasSavedAPIKey ? "已保存密钥（留空保持不变，输入新值可覆盖）" : "输入 API Key",
                    text: $model.apiKeyDraft
                )
                .textFieldStyle(.roundedBorder)

                HStack {
                    Label(
                        model.hasSavedAPIKey ? "钥匙串中已保存 API Key" : "尚未保存 API Key",
                        systemImage: model.hasSavedAPIKey ? "key.fill" : "key"
                    )
                    .font(.caption)
                    .foregroundStyle(model.hasSavedAPIKey ? .green : .secondary)

                    Spacer()

                    if model.hasSavedAPIKey {
                        Button("清除密钥", role: .destructive) {
                            model.clearKey()
                        }
                        .buttonStyle(.bordered)
                    }

                    Button("保存设置") {
                        model.save()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            if let message = model.statusMessage {
                Section {
                    Label(message, systemImage: model.isStatusError ? "exclamationmark.triangle" : "checkmark.circle")
                        .foregroundStyle(model.isStatusError ? Color.red : Color.green)
                }
            }

            Section("隐私说明") {
                Text("API Key 仅存入 macOS 系统钥匙串，不会写入工程包或配置文件。点击「AI 粗剪」前会再次确认，仅发送纯文本逐字稿，绝不上传音视频素材。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var generalTab: some View {
        Form {
            Section("工程存储位置") {
                LabeledContent("默认目录") {
                    Text(workspaceURL.path)
                        .font(.caption.monospaced())
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                Button("在访达中显示", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([workspaceURL])
                }
                .buttonStyle(.bordered)
            }

            Section("常用快捷键") {
                LabeledContent("新建录制", value: "⌘N")
                LabeledContent("导入外部素材", value: "⌘I")
                LabeledContent("打开已有工程", value: "⌘O")
                LabeledContent("导出成片", value: "⇧⌘E")
                LabeledContent("停止录制 / 缩放打点", value: "⌘⇧2 / ⌥⌘Z")
            }
        }
        .formStyle(.grouped)
    }
}
