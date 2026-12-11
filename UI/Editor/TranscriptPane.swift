import SwiftUI
import AppKit

/// 文稿区（ui.md §1「剪辑台」左栏）。
///
/// 交互（ui.md §2）：
/// - 单击词 → 预览跳到该词对应的时间点
/// - Shift+单击连选（代替拖拽划选），按 Delete → 对应片段标记为 cut
/// - 单击灰色删除线的文字 → 恢复该片段
struct TranscriptPane: View {

    @Environment(\.designTokens) private var tokens
    @State private var model: EditorModel

    init(model: EditorModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: tokens.spacing.s) {
            toolbar

            if !model.validationErrors.isEmpty {
                InlineNotice(
                    kind: .danger,
                    message: validationMessage,
                    actionTitle: "知道了",
                    action: { model.dismissValidationErrors() }
                )
            }

            content

            if model.loadState == .ready {
                Text("单击跳到该处 · Shift+单击连选 · Delete 剪掉所选 · 点删除线恢复")
                    .font(.system(size: tokens.type.caption))
                    .foregroundStyle(tokens.palette.textWeak)
                    .lineSpacing(tokens.type.bodyLineSpacing)
            }
        }
        .padding(tokens.spacing.panelPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(tokens.palette.cardBackground)
        .onDeleteCommand { model.cutSelection() }
    }

    // MARK: - 工具栏

    private var toolbar: some View {
        HStack(spacing: tokens.spacing.xs) {
            SectionLabel(text: "文稿")
            if model.loadState == .ready {
                Text("\(model.words.count) 词 · \(Timecode.duration(us: model.timelineDurationUs))")
                    .font(.system(size: tokens.type.caption))
                    .foregroundStyle(tokens.palette.textWeak)
            }
            Spacer(minLength: 0)
            Button {
                model.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .buttonStyle(.plain)
            .disabled(!model.canUndo)
            .foregroundStyle(model.canUndo ? tokens.palette.textSecondary : tokens.palette.textWeak)
            .help("撤销")

            Button {
                model.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .buttonStyle(.plain)
            .disabled(!model.canRedo)
            .foregroundStyle(model.canRedo ? tokens.palette.textSecondary : tokens.palette.textWeak)
            .help("重做")
        }
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        switch model.loadState {
        case .empty:
            EmptyStateView(
                systemImage: "text.alignleft",
                title: "还没有逐字稿",
                message: "录制完成后会自动生成逐字稿",
                actionTitle: "立即转写",
                action: { model.startTranscribing() }
            )

        case .transcribing(let doneUs, let totalUs):
            transcribingContent(doneUs: doneUs, totalUs: totalUs)

        case .failed(let reason):
            VStack(alignment: .leading, spacing: tokens.spacing.s) {
                InlineNotice(
                    kind: .danger,
                    message: "转写失败：\(reason)。已有内容没有丢。",
                    actionTitle: "重试",
                    action: { model.startTranscribing() }
                )
                Spacer(minLength: 0)
            }

        case .ready:
            // 骨架阶段不用 ScrollView：它由 AppKit 支撑，离屏渲染下不出内容，
            // 截图里文稿区会是一片空白。超出部分先裁掉，长文稿的滚动由 T-24 处理。
            FlowLayout(spacing: tokens.spacing.xxs, lineSpacing: tokens.spacing.xs) {
                ForEach(model.words.indices, id: \.self) { index in
                    wordChip(at: index)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
        }
    }

    private func transcribingContent(doneUs: Int64, totalUs: Int64) -> some View {
        VStack(alignment: .leading, spacing: tokens.spacing.s) {
            HStack(spacing: tokens.spacing.xs) {
                Text("正在转写 \(Timecode.duration(us: doneUs)) / \(Timecode.duration(us: totalUs))")
                    .font(.system(size: tokens.type.caption))
                    .foregroundStyle(tokens.palette.textSecondary)
                Spacer(minLength: 0)
                Button("取消") { model.cancelTranscribing() }
                    .buttonStyle(.plain)
                    .font(.system(size: tokens.type.caption, weight: .semibold))
                    .foregroundStyle(tokens.palette.accent)
            }

            ProgressBar(fraction: totalUs > 0 ? Double(doneUs) / Double(totalUs) : 0)

            VStack(alignment: .leading, spacing: tokens.spacing.xs) {
                ForEach([0.92, 0.78, 0.85, 0.6, 0.88, 0.5], id: \.self) { fraction in
                    SkeletonBlock(widthFraction: fraction)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func wordChip(at index: Int) -> some View {
        let word = model.words[index]
        let isCut = model.isWordCut(index)

        return Text(word.text)
            .font(.system(size: tokens.type.body))
            .foregroundStyle(wordColor(isCut: isCut, isSelected: model.isWordSelected(index)))
            .strikethrough(isCut, color: tokens.palette.textWeak)
            .padding(.horizontal, tokens.spacing.xxs)
            .padding(.vertical, tokens.spacing.xxs)
            .background(
                RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                    .fill(model.isWordSelected(index) ? tokens.palette.accent.opacity(0.16) : .clear)
            )
            .overlay(alignment: .bottom) {
                if model.isWordAtPlayhead(index) {
                    Rectangle()
                        .fill(tokens.palette.accent)
                        .frame(height: 2)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                let extend = NSEvent.modifierFlags.contains(.shift)
                if isCut, let segmentIndex = model.segmentIndex(containingWordAt: index) {
                    model.restore(segmentID: model.timeline.segments[segmentIndex].id)
                } else {
                    model.select(wordAt: index, extend: extend)
                }
            }
            .animation(.easeOut(duration: 0.18), value: isCut)
    }

    private func wordColor(isCut: Bool, isSelected: Bool) -> Color {
        if isCut { return tokens.palette.textWeak }
        if isSelected { return tokens.palette.accent }
        return tokens.palette.textPrimary
    }

    private var validationMessage: String {
        guard let first = model.validationErrors.first else { return "" }
        let suffix = model.validationErrors.count > 1 ? "（共 \(model.validationErrors.count) 处）" : ""
        return "这次改动没有生效，原内容已保留：\(first.description)\(suffix)"
    }
}
