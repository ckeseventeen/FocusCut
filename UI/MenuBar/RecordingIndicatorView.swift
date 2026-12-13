import SwiftUI

/// 录制状态及暂停、继续、停止操作（自适应卡片，适配 MenuBarExtra 与独立窗口及离屏截图）。
struct RecordingIndicatorView: View {

    @Environment(\.isOffscreenShot) private var isOffscreenShot
    let model: RecorderModel
    var showsLivePreview: Bool = true

    init(model: RecorderModel, showsLivePreview: Bool = true) {
        self.model = model
        self.showsLivePreview = showsLivePreview
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsLivePreview && !isOffscreenShot {
                LiveCompositionPreviewCanvas(model: model, allowManualRefresh: false)
            }

            Card(padding: 12) {
                VStack(spacing: 8) {
                    Label(statusTitle, systemImage: statusSymbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(statusTint)

                    Text(Timecode.string(us: model.recordedDurationUs))
                        .font(.system(.largeTitle, design: .monospaced))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity)

                    Text("\(model.selectedSources.count) 路采集源 · \(Timecode.bytes(model.estimatedBytesPerMinute))/分钟")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                SecondaryButton(
                    title: isRecording ? "暂停" : "继续",
                    systemImage: isRecording ? "pause.fill" : "play.fill",
                    fullWidth: true
                ) {
                    isRecording ? model.pause() : model.resume()
                }

                DangerButton(
                    title: isFinalizing ? "收尾中…" : "停止录制",
                    systemImage: "stop.fill",
                    fullWidth: true
                ) {
                    model.stop()
                }
            }
            .disabled(isFinalizing)
            .opacity(isFinalizing ? 0.55 : 1)

            if isFinalizing {
                ProgressView("正在保存工程元数据并封装分片…")
                    .font(.caption)
            }

            Text("停止 ⌘⇧2 · 缩放打点 ⌥⌘Z")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var isFinalizing: Bool { model.phase == .finalizing }
    private var isRecording: Bool { model.phase == .recording }

    private var statusTitle: String {
        if isRecording { return "正在多轨录制" }
        return isFinalizing ? "正在收尾保存" : "录制已暂停"
    }

    private var statusSymbol: String {
        if isRecording { return "record.circle.fill" }
        return isFinalizing ? "arrow.clockwise.circle" : "pause.circle.fill"
    }

    private var statusTint: Color {
        if isRecording { return .red }
        return isFinalizing ? .accentColor : .orange
    }
}
