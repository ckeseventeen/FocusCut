import SwiftUI

/// 录制中指示（ui.md §1）。
///
/// 录制开始后菜单栏图标切到录制态，点开看到时长、暂停和停止。
/// 已录时长由采集层写入（`RecorderModel.updateRecordedDuration`），骨架阶段是占位值。
struct RecordingIndicatorView: View {

    @Environment(\.designTokens) private var tokens
    @State private var model: RecorderModel

    init(model: RecorderModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: tokens.spacing.m) {
            Card {
                VStack(alignment: .leading, spacing: tokens.spacing.xs) {
                    HStack(spacing: tokens.spacing.xs) {
                        Circle()
                            .fill(isRecording ? tokens.palette.recording : tokens.palette.warning)
                            .frame(width: tokens.spacing.s, height: tokens.spacing.s)
                        Text(isRecording ? "正在录制" : "已暂停")
                            .font(.system(size: tokens.type.body, weight: .semibold))
                            .foregroundStyle(tokens.palette.textPrimary)
                        Spacer(minLength: 0)
                        Text(Timecode.string(us: model.recordedDurationUs))
                            .font(.system(size: tokens.type.headline, design: .monospaced))
                            .foregroundStyle(tokens.palette.textPrimary)
                    }

                    Text("已选 \(model.selectedSources.count) 个源 · \(Timecode.bytes(model.estimatedBytesPerMinute))/分钟")
                        .font(.system(size: tokens.type.caption))
                        .foregroundStyle(tokens.palette.textSecondary)
                }
            }

            HStack(spacing: tokens.spacing.xs) {
                SecondaryButton(
                    title: isRecording ? "暂停" : "继续",
                    systemImage: isRecording ? "pause.fill" : "play.fill"
                ) {
                    isRecording ? model.pause() : model.resume()
                }
                DangerButton(title: "停止", systemImage: "stop.fill") {
                    model.stop()
                }
            }

            if model.phase == .finalizing {
                Text("正在补齐工程信息…")
                    .font(.system(size: tokens.type.caption))
                    .foregroundStyle(tokens.palette.textSecondary)
            }
        }
    }

    private var isRecording: Bool {
        model.phase == .recording
    }
}
