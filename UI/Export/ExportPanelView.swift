import SwiftUI

/// 导出面板（ui.md §1）。
///
/// 选规格 → 显示预计大小 → 开始导出 → 进度与剩余时间 → 失败可重试。
/// 骨架阶段状态流转是真的，导出本身不接——W2 的 T-14 落地。
struct ExportPanelView: View {

    @Environment(\.designTokens) private var tokens
    @State private var model: ExportModel

    init(model: ExportModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: tokens.spacing.m) {
            Text("导出")
                .font(.system(size: tokens.type.title, weight: .semibold))
                .foregroundStyle(tokens.palette.textPrimary)

            specPicker

            Text("预计大小 \(Timecode.bytes(model.estimatedBytes))")
                .font(.system(size: tokens.type.caption))
                .foregroundStyle(tokens.palette.textSecondary)

            phaseContent

            Spacer(minLength: 0)

            actions
        }
        .padding(tokens.spacing.panelPadding)
        .frame(width: tokens.metrics.exportWidth, alignment: .leading)
        .background(tokens.palette.windowBackground)
    }

    // MARK: - 规格

    private var specPicker: some View {
        VStack(alignment: .leading, spacing: tokens.spacing.xs) {
            SectionLabel(text: "规格")
            HStack(spacing: tokens.spacing.xs) {
                ForEach(ExportModel.Spec.allCases) { spec in
                    Button {
                        self.model.spec = spec
                    } label: {
                        VStack(alignment: .leading, spacing: tokens.spacing.xxs) {
                            Text(spec.title)
                                .font(.system(size: tokens.type.body, weight: .semibold))
                            Text(spec.detail)
                                .font(.system(size: tokens.type.caption))
                                .foregroundStyle(tokens.palette.textSecondary)
                        }
                        .foregroundStyle(tokens.palette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(tokens.spacing.s)
                        .background(tokens.palette.cardBackground)
                        .clipShape(RoundedRectangle(cornerRadius: tokens.radii.card, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: tokens.radii.card, style: .continuous)
                                .stroke(
                                    self.model.spec == spec ? tokens.palette.accent : tokens.palette.border,
                                    lineWidth: self.model.spec == spec ? 2 : 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 阶段

    @ViewBuilder
    private var phaseContent: some View {
        switch model.phase {
        case .idle:
            Text("导出不会修改原始素材，只在工程包里生成新文件。")
                .font(.system(size: tokens.type.caption))
                .foregroundStyle(tokens.palette.textSecondary)
                .lineSpacing(tokens.type.bodyLineSpacing)

        case .running(let doneUs, let totalUs, let remainingUs):
            VStack(alignment: .leading, spacing: tokens.spacing.xs) {
                ProgressBar(fraction: model.progress)
                Text("已完成 \(Timecode.duration(us: doneUs)) / \(Timecode.duration(us: totalUs)) · 剩余约 \(Timecode.duration(us: remainingUs))")
                    .font(.system(size: tokens.type.caption, design: .monospaced))
                    .foregroundStyle(tokens.palette.textSecondary)
            }

        case .failed(let reason):
            InlineNotice(kind: .danger, message: reason)

        case .finished:
            HStack(spacing: tokens.spacing.xs) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(tokens.palette.success)
                Text("导出完成")
                    .font(.system(size: tokens.type.body))
                    .foregroundStyle(tokens.palette.textPrimary)
            }
        }
    }

    // MARK: - 操作

    @ViewBuilder
    private var actions: some View {
        switch model.phase {
        case .idle:
            PrimaryButton(title: "开始导出", systemImage: "play.fill") {
                self.model.start()
            }
        case .running:
            SecondaryButton(title: "取消", systemImage: "xmark") {
                self.model.cancel()
            }
        case .failed:
            PrimaryButton(title: "重试", systemImage: "arrow.clockwise") {
                self.model.retry()
            }
        case .finished:
            SecondaryButton(title: "再导出一次", systemImage: "arrow.clockwise") {
                self.model.start()
            }
        }
    }
}
