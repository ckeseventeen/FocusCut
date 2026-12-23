import SwiftUI

/// 录制控制台右侧检查器中的「隐身提词器与脚本」设置卡片。
struct TeleprompterControlCard: View {

    @Environment(\.designTokens) private var tokens
    let model: TeleprompterModel
    var isRecordingActive: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("隐身提词器")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if model.isEnabled {
                    Text("\(model.document.sentences.count) 句 · \(model.document.technicalVocabulary.count) 术语")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Card(padding: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    ConsoleToggleRow(
                        title: "开启隐身提词器",
                        subtitle: "贴合顶部摄像头下方，录屏成品与共享画面均不可见",
                        isOn: Bindable(model).isEnabled
                    )

                    if model.isEnabled {
                        Divider()
                        modePickerRow

                        Divider()
                        ConsoleToggleRow(
                            title: "鼠标点击穿透",
                            subtitle: "开启后可直接点穿提词浮窗操作下方应用",
                            isOn: Bindable(model).isClickThroughEnabled
                        )

                        if model.mode == .autoScroll {
                            Divider()
                            wpmRow
                        }

                        if isRecordingActive {
                            Divider()
                            livePlaybackControls
                        } else {
                            Divider()
                            scriptEditorSection
                        }
                    }
                }
            }
        }
    }

    private var modePickerRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("提词模式")
                .font(.callout)
            Picker("提词模式", selection: Bindable(model).mode) {
                Text("逐字稿").tag(PrompterMode.script)
                Text("提纲词").tag(PrompterMode.cueCards)
                Text("匀速").tag(PrompterMode.autoScroll)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(modeHintText)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var modeHintText: String {
        switch model.mode {
        case .script:
            return "本地离线语音锚点跟随；自由发挥自动悬停，说回原稿瞬间回接"
        case .cueCards:
            return "仅显示核心提示词，支持关键词触发或手动切换要点"
        case .autoScroll:
            return "按设定语速（WPM）匀速滚动，不依赖麦克风识别"
        }
    }

    private var wpmRow: some View {
        HStack {
            Text("滚动语速")
                .font(.callout)
            Spacer()
            Stepper(
                "\(model.wordsPerMinute) 字/分",
                value: Bindable(model).wordsPerMinute,
                in: 80...360,
                step: 10
            )
            .font(.caption.monospacedDigit())
        }
    }

    private var scriptEditorSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("录制脚本（支持 Markdown # 章节）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 6) {
                    Button { model.previousSentence() } label: {
                        Image(systemName: "chevron.up")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("上一句")

                    Button { model.advanceSentence() } label: {
                        Image(systemName: "chevron.down")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("下一句")
                }
            }

            TextEditor(text: Bindable(model).rawMarkdown)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 112, maxHeight: 168)
                .background(tokens.palette.controlBackground, in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(tokens.palette.border, lineWidth: 0.75)
                )
        }
    }

    private var livePlaybackControls: some View {
        HStack(spacing: 8) {
            Button("上一句", systemImage: "chevron.up") {
                model.previousSentence()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button(isPaused ? "继续跟随" : "暂停跟随", systemImage: isPaused ? "play.fill" : "pause.fill") {
                model.toggleManualPause()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("下一句", systemImage: "chevron.down") {
                model.advanceSentence()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var isPaused: Bool {
        if case .manualPaused = model.trackerState { return true }
        return false
    }
}

/// 菜单栏紧凑面板中的提词器快捷开关。
struct TeleprompterCompactToggleRow: View {

    let model: TeleprompterModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Bindable(model).isEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("开启隐身提词器")
                        .font(.callout)
                    Text("顶置摄像头下方，录屏不可见")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)

            if model.isEnabled {
                HStack(spacing: 8) {
                    Picker("", selection: Bindable(model).mode) {
                        Text("逐字稿").tag(PrompterMode.script)
                        Text("提纲词").tag(PrompterMode.cueCards)
                        Text("匀速").tag(PrompterMode.autoScroll)
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .labelsHidden()

                    Toggle("穿透", isOn: Bindable(model).isClickThroughEnabled)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
            }
        }
    }
}
