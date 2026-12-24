import SwiftUI
import AppKit

/// macOS 原生设置窗口（`⌘,`：AI 接口与系统钥匙串 API Key、语音转写语言与 Whisper CLI、工程目录与快捷键）。
struct SettingsView: View {

    @Bindable var model: LLMSettingsModel
    let workspaceURL: URL

    var body: some View {
        TabView {
            aiSettingsTab
                .tabItem {
                    Label("AI 模型", systemImage: "sparkles")
                }

            transcriptionTab
                .tabItem {
                    Label("语音转写", systemImage: "waveform")
                }

            generalTab
                .tabItem {
                    Label("通用与快捷键", systemImage: "gearshape")
                }
        }
        .frame(width: 500, height: 370)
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
                        Button("清除密钥", role: .destructive) { model.clearKey() }
                            .buttonStyle(.bordered)
                    }

                    Button("保存设置") { model.save() }
                        .buttonStyle(.borderedProminent)
                }
            }

            statusBanner

            Section("隐私说明") {
                Text("API Key 仅存入 macOS 系统钥匙串，不会写入工程包或配置文件。点击「AI 粗剪」前会再次确认，仅发送纯文本逐字稿。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var transcriptionTab: some View {
        Form {
            Section("识别语言") {
                Picker("语音识别语言", selection: $model.transcriptionLanguage) {
                    Text("自动检测 / 系统语言").tag("auto")
                    Text("简体中文 (zh-CN)").tag("zh-CN")
                    Text("English (en-US)").tag("en-US")
                    Text("日本語 (ja-JP)").tag("ja-JP")
                }
                .onChange(of: model.transcriptionLanguage) { _, _ in
                    model.saveTranscription()
                }
            }

            Section("本地 Whisper CLI 加速（可选）") {
                HStack {
                    TextField("whisper-cli 路径（留空自动探测）", text: $model.whisperBinaryPath)
                        .textFieldStyle(.roundedBorder)
                    Button("浏览…") { model.browseWhisperBinary() }
                }

                HStack {
                    TextField("模型文件 .bin 路径（留空自动探测）", text: $model.whisperModelPath)
                        .textFieldStyle(.roundedBorder)
                    Button("浏览…") { model.browseWhisperModel() }
                }

                HStack {
                    Text("优先使用本地 Whisper CLI，未配置时回退 macOS 离线语音识别。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("保存转写设置") { model.saveTranscription() }
                        .buttonStyle(.borderedProminent)
                }
            }

            statusBanner
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var statusBanner: some View {
        if let message = model.statusMessage {
            Section {
                Label(message, systemImage: model.isStatusError ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(model.isStatusError ? Color.red : Color.green)
            }
        }
    }

    private var currentWorkspacePath: String {
        model.workspacePath.isEmpty ? workspaceURL.path : model.workspacePath
    }

    private var generalTab: some View {
        Form {
            Section("工程存储位置") {
                LabeledContent("当前目录") {
                    Text(currentWorkspacePath)
                        .font(.caption.monospaced())
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    Button("更改目录…", systemImage: "folder.badge.plus") {
                        model.chooseWorkspaceDirectory()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("在访达中显示", systemImage: "folder") {
                        if model.onRevealWorkspaceDirectory != nil {
                            model.revealWorkspaceDirectory()
                        } else {
                            NSWorkspace.shared.activateFileViewerSelecting([workspaceURL])
                        }
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button("恢复默认") {
                        model.resetWorkspaceDirectory()
                    }
                    .buttonStyle(.bordered)
                }
                Text("切换后，新录制的工程、导入素材和工程库列表将立即使用该目录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            statusBanner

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
