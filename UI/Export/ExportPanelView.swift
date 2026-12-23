import SwiftUI

/// 导出设置、进度和结果：标准 macOS Sheet 结构（页眉 + 分组表单 + 底部右对齐操作栏）。
struct ExportPanelView: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.isOffscreenShot) private var isOffscreenShot
    let model: ExportModel

    init(model: ExportModel) {
        self.model = model
    }

    var body: some View {
        if isOffscreenShot {
            screenshotContent
        } else {
            nativeContent
        }
    }

    private var nativeContent: some View {
        VStack(spacing: 0) {
            HStack {
                Label("导出成片", systemImage: "square.and.arrow.up")
                    .font(.title3.weight(.semibold))
                Spacer()
                Text("预计 \(Timecode.bytes(model.estimatedBytes))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding()

            Form {
                Section("输出规格") {
                    Picker("格式", selection: Binding(
                        get: { model.spec },
                        set: { model.spec = $0 }
                    )) {
                        ForEach(ExportModel.Spec.allCases) { spec in
                            Text(spec.title).tag(spec)
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(model.isRunning)

                    Text(model.spec.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    LabeledContent("预计文件大小", value: Timecode.bytes(model.estimatedBytes))

                    if model.supportsAudioLoudness {
                        Toggle("人声响度标准化 (-14 LUFS)", isOn: Bindable(model).normalizeLoudness)
                            .disabled(model.isRunning)
                        Text("自动拉齐人声音量并限制真峰值至 -1 dBFS，避免成品忽大忽小")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    LabeledContent("保存位置") {
                        HStack(spacing: 6) {
                            Text(model.destinationDisplayPath)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("更改…") {
                                model.chooseDestination()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(model.isRunning)
                        }
                    }
                }

                phaseSection
            }
            .formStyle(.grouped)

            Divider()

            HStack(spacing: 10) {
                if case .finished = model.phase, model.outputFileURL != nil {
                    Button("在访达中显示", systemImage: "folder") {
                        model.revealOutput()
                    }
                    .buttonStyle(.bordered)
                }

                Spacer(minLength: 0)

                if model.isRunning {
                    Button("取消导出", role: .destructive) {
                        model.cancel()
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                } else {
                    Button("关闭") {
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)

                    primaryActionButton
                }
            }
            .padding()
        }
        .frame(minWidth: 500, idealWidth: 500, maxWidth: 500, minHeight: 380)
    }

    @ViewBuilder
    private var primaryActionButton: some View {
        switch model.phase {
        case .idle:
            Button("开始导出", systemImage: "play.fill") {
                model.start()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        case .failed:
            Button("重试导出", systemImage: "arrow.clockwise") {
                model.retry()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        case .finished:
            Button("再导出一次", systemImage: "arrow.clockwise") {
                model.start()
            }
            .buttonStyle(.borderedProminent)
        case .running:
            EmptyView()
        }
    }

    private var screenshotContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("导出成片", systemImage: "square.and.arrow.up")
                    .font(.title2.weight(.semibold))
                Spacer()
                Text("预计 \(Timecode.bytes(model.estimatedBytes))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Divider()
            Text("输出规格").font(.headline)
            ForEach(ExportModel.Spec.allCases) { spec in
                HStack {
                    Image(systemName: model.spec == spec ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(model.spec == spec ? Color.accentColor : Color.secondary)
                    Text(spec.title)
                    Spacer()
                    Text(spec.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            LabeledContent("保存位置", value: model.destinationDisplayPath)
                .font(.caption)
            Divider()
            screenshotPhase
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.bordered)
                screenshotAction
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var screenshotPhase: some View {
        switch model.phase {
        case .idle:
            Label("原始分轨素材保持只读；成片默认输出到桌面或上方指定路径。", systemImage: "lock.shield")
                .foregroundStyle(.secondary)
        case .running(let doneUs, let totalUs, let remainingUs):
            VStack(alignment: .leading, spacing: 6) {
                ProgressBar(fraction: model.progress)
                Text("已完成 \(Timecode.duration(us: doneUs)) / \(Timecode.duration(us: totalUs)) · 剩余约 \(Timecode.duration(us: remainingUs))")
                    .font(.caption.monospaced())
            }
        case .failed(let reason):
            Label(reason, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
        case .finished:
            Label("成片已生成", systemImage: "checkmark.circle")
                .foregroundStyle(.green)
        }
    }

    @ViewBuilder
    private var screenshotAction: some View {
        switch model.phase {
        case .idle:
            Button("开始导出", systemImage: "play.fill") { model.start() }
                .buttonStyle(.borderedProminent)
        case .running:
            Button("取消导出", systemImage: "xmark", role: .destructive) { model.cancel() }
                .buttonStyle(.bordered)
        case .failed:
            Button("重试导出", systemImage: "arrow.clockwise") { model.retry() }
                .buttonStyle(.borderedProminent)
        case .finished:
            Button("再导出一次", systemImage: "arrow.clockwise") { model.start() }
                .buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    private var phaseSection: some View {
        switch model.phase {
        case .idle:
            Section("导出说明") {
                Label(
                    "原始分轨素材保持只读；成片默认输出到桌面或上方指定路径。",
                    systemImage: "lock.shield"
                )
                .foregroundStyle(.secondary)
            }
        case .running(let doneUs, let totalUs, let remainingUs):
            Section("正在导出") {
                ProgressView(value: model.progress) {
                    Text("导出进度")
                } currentValueLabel: {
                    Text("\(Int((model.progress * 100).rounded()))%")
                        .monospacedDigit()
                }
                LabeledContent("已完成", value: Timecode.duration(us: doneUs))
                LabeledContent("总时长", value: Timecode.duration(us: totalUs))
                LabeledContent("预计剩余", value: Timecode.duration(us: remainingUs))
            }
        case .failed(let reason):
            Section("导出失败") {
                Label(reason, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        case .finished:
            Section("导出完成") {
                Label("成片已生成", systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
                if model.supportsAudioLoudness && model.normalizeLoudness {
                    LabeledContent("音频处理", value: "已标准化至 -14 LUFS")
                }
            }
        }
    }
}
