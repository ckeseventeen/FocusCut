import SwiftUI
import AppKit

/// 逐字稿编辑栏（剪辑台左栏：按片段卡片展示，删字即剪画面）。
struct TranscriptPane: View {

    @Environment(\.designTokens) private var tokens
    @Environment(\.isOffscreenShot) private var isOffscreenShot
    let model: EditorModel
    var onOpenSettings: (() -> Void)? = nil
    @FocusState private var isTranscriptFocused: Bool

    init(model: EditorModel, onOpenSettings: (() -> Void)? = nil) {
        self.model = model
        self.onOpenSettings = onOpenSettings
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

            if let pipelineMessage = model.pipelineMessage {
                InlineNotice(
                    kind: .warning,
                    message: pipelineMessage,
                    actionTitle: pipelineMessage.contains("API Key") && onOpenSettings != nil ? "打开设置" : "关闭",
                    action: {
                        if pipelineMessage.contains("API Key"), let onOpenSettings {
                            onOpenSettings()
                        } else {
                            model.clearPipelineMessage()
                        }
                    },
                    secondaryActionTitle: pipelineMessage.contains("API Key") && onOpenSettings != nil ? "关闭" : nil,
                    secondaryAction: { model.clearPipelineMessage() }
                )
            }

            if model.isPendingLLMConsent {
                InlineNotice(
                    kind: .warning,
                    message: "AI 粗剪将上传本条文稿全文到配置的云端大模型（不含音视频）。确认继续吗？",
                    actionTitle: "确认上传粗剪",
                    action: { model.confirmLLMRoughCut() },
                    secondaryActionTitle: "取消",
                    secondaryAction: { model.cancelLLMRoughCut() }
                )
            }

            content

            if model.loadState == .ready {
                footerHints
            }
        }
        .padding(tokens.spacing.panelPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(tokens.palette.chromeBackground)
        .focusable()
        .focused($isTranscriptFocused)
        .focusEffectDisabled()
        .onDeleteCommand { model.cutSelection() }
    }

    // MARK: - 顶栏

    private var toolbar: some View {
        HStack(spacing: tokens.spacing.xs) {
            Text("逐字稿")
                .font(.system(size: tokens.type.body, weight: .semibold))
                .foregroundStyle(tokens.palette.textPrimary)

            if model.loadState == .ready {
                Text("\(model.words.count) 词 · \(Timecode.duration(us: model.timelineDurationUs))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            if model.loadState == .ready {
                Button("去静音", systemImage: "waveform.slash") {
                    model.requestOfflineSilenceCut()
                }
                .buttonStyle(.bordered)
                .help("本地离线自动剪除长静音停顿")
            }
        }
    }

    // MARK: - 主内容

    @ViewBuilder
    private var content: some View {
        switch model.loadState {
        case .empty:
            EmptyStateView(
                systemImage: "waveform.and.mic",
                title: "还没有逐字稿",
                message: "录制完成后会自动生成逐字稿",
                actionTitle: "立即转写",
                action: { model.requestTranscribe() }
            )

        case .transcribing(let doneUs, let totalUs):
            transcribingContent(doneUs: doneUs, totalUs: totalUs)

        case .failed(let reason):
            VStack(alignment: .leading, spacing: tokens.spacing.s) {
                InlineNotice(
                    kind: .danger,
                    message: "转写失败：\(reason)。已有内容没有丢。",
                    actionTitle: "重试",
                    action: { model.requestTranscribe() }
                )
                Spacer(minLength: 0)
            }

        case .ready:
            if model.words.isEmpty {
                EmptyStateView(
                    systemImage: "waveform",
                    title: "暂无识别出文字",
                    message: "未检测到口播内容或尚未下载语音模型；可重新转写，或直接在底部时间轴切分、添加缩放。",
                    actionTitle: "重新转写",
                    action: { model.requestTranscribe() }
                )
            } else if isOffscreenShot {
                segmentsStack
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipped()
            } else {
                ScrollView(.vertical) {
                    segmentsStack
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var segmentsStack: some View {
        let grouped = groupedSegments()
        let orphaned = orphanedWordIndices()

        return VStack(alignment: .leading, spacing: tokens.spacing.xs) {
            ForEach(grouped, id: \.segment.id) { entry in
                segmentCard(segment: entry.segment, wordIndices: entry.indices)
            }

            if !orphaned.isEmpty {
                flowCard(wordIndices: orphaned)
            }
        }
    }

    private func segmentCard(segment: Segment, wordIndices: [Int]) -> some View {
        let isCut = segment.status == .cut
        let isActive = segment.range.contains(model.playheadUs)

        return VStack(alignment: .leading, spacing: tokens.spacing.xs) {
            HStack(spacing: 6) {
                Button(Timecode.string(us: segment.sourceStartUs)) {
                    model.playheadUs = segment.sourceStartUs
                }
                .font(.caption.monospacedDigit())
                .buttonStyle(.plain)
                .foregroundStyle(isCut ? Color.secondary : Color.accentColor)

                if let reason = segment.reason, !reason.isEmpty {
                    Text(reason)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(isCut ? tokens.palette.textWeak : tokens.palette.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if isCut {
                    Button("恢复", systemImage: "arrow.uturn.backward") {
                        model.restore(segmentID: segment.id)
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else if let layout = segment.layout {
                    Button(layout == .iosShowcase ? "iOS" : "Mac", systemImage: layout == .iosShowcase ? "iphone" : "macbook") {
                        model.toggleLayout(segmentID: segment.id)
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("切换该段画面布局")
                }
            }

            if !wordIndices.isEmpty {
                FlowLayout(spacing: 3, lineSpacing: 5) {
                    ForEach(wordIndices, id: \.self) { index in
                        wordChip(at: index)
                    }
                }
            }
        }
        .modifier(SegmentGroupStyle(isCut: isCut, isActive: isActive, isOffscreenShot: isOffscreenShot))
    }

    private func flowCard(wordIndices: [Int]) -> some View {
        GroupBox {
            FlowLayout(spacing: 3, lineSpacing: 5) {
                ForEach(wordIndices, id: \.self) { index in
                    wordChip(at: index)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func transcribingContent(doneUs: Int64, totalUs: Int64) -> some View {
        VStack(alignment: .leading, spacing: tokens.spacing.s) {
            Card(padding: 12) {
                VStack(alignment: .leading, spacing: tokens.spacing.xs) {
                    HStack(spacing: tokens.spacing.xs) {
                        StatusBadge(text: "语音转写中", color: tokens.palette.accent)
                        Spacer(minLength: 0)
                        Text("\(Timecode.duration(us: doneUs)) / \(Timecode.duration(us: totalUs))")
                            .font(.system(size: tokens.type.caption, weight: .semibold, design: .monospaced))
                            .foregroundStyle(tokens.palette.textPrimary)
                        Button("取消", role: .cancel) { model.cancelTranscribing() }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    ProgressBar(fraction: totalUs > 0 ? Double(doneUs) / Double(totalUs) : 0)
                }
            }

            VStack(alignment: .leading, spacing: tokens.spacing.xs) {
                ForEach([0.92, 0.78, 0.85, 0.62, 0.88, 0.54], id: \.self) { fraction in
                    SkeletonBlock(widthFraction: fraction)
                }
            }
            .padding(.top, tokens.spacing.xxs)

            Spacer(minLength: 0)
        }
    }

    private func wordChip(at index: Int) -> some View {
        let word = model.words[index]
        let isCut = model.isWordCut(index)
        let isSelected = model.isWordSelected(index)
        let atPlayhead = model.isWordAtPlayhead(index)

        return Button {
            isTranscriptFocused = true
            let extend = NSEvent.modifierFlags.contains(.shift)
            if isCut, let segmentIndex = model.segmentIndex(containingWordAt: index) {
                model.restore(segmentID: model.timeline.segments[segmentIndex].id)
            } else {
                model.select(wordAt: index, extend: extend)
            }
        } label: {
            Text(word.text)
                .font(.system(size: tokens.type.body, weight: isSelected || atPlayhead ? .semibold : .regular))
                .foregroundStyle(wordColor(isCut: isCut, isSelected: isSelected))
                .strikethrough(isCut, color: tokens.palette.textWeak)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isSelected ? tokens.palette.accentGlow : .clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(isSelected ? tokens.palette.accent.opacity(0.6) : .clear, lineWidth: 1)
                )
                .overlay(alignment: .bottom) {
                    if atPlayhead {
                        Capsule()
                            .fill(tokens.palette.accent)
                            .frame(height: 2)
                            .padding(.horizontal, 2)
                    }
                }
        }
            .buttonStyle(.plain)
            .accessibilityLabel("\(word.text)，\(isCut ? "已剪除" : "保留")，\(Timecode.string(us: word.startUs))")
            .accessibilityHint("单击定位和选择；按住 Shift 连选")
            .help("单击定位；Shift 单击连选；已剪除词可单击恢复")
            .animation(.easeOut(duration: 0.16), value: isCut)
    }

    private var footerHints: some View {
        HStack(spacing: tokens.spacing.xs) {
            Text("单击定位 · ⇧+单击连选 · ⌫剪除")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if model.selectedWordRange != nil {
                Button("剪除选中", systemImage: "scissors", role: .destructive) {
                    model.cutSelection()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.top, tokens.spacing.xxs)
    }

    // MARK: - 段落归组

    private struct SegmentWords {
        let segment: Segment
        let indices: [Int]
    }

    private func groupedSegments() -> [SegmentWords] {
        model.timeline.segments.map { seg in
            SegmentWords(segment: seg, indices: model.words.indices.filter { seg.range.contains(model.words[$0].startUs) })
        }
    }

    private func orphanedWordIndices() -> [Int] {
        model.words.indices.filter { model.segmentIndex(containingWordAt: $0) == nil }
    }

    private func wordColor(isCut: Bool, isSelected: Bool) -> Color {
        isCut ? tokens.palette.textWeak : (isSelected ? tokens.palette.accent : tokens.palette.textPrimary)
    }

    private var validationMessage: String {
        guard let first = model.validationErrors.first else { return "" }
        let suffix = model.validationErrors.count > 1 ? "（共 \(model.validationErrors.count) 处）" : ""
        return "这次改动没有生效，原内容已保留：\(first.description)\(suffix)"
    }
}

private struct SegmentGroupStyle: ViewModifier {

    @Environment(\.designTokens) private var tokens
    let isCut: Bool
    let isActive: Bool
    let isOffscreenShot: Bool

    func body(content: Content) -> some View {
        if isOffscreenShot {
            content
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tokens.palette.cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: tokens.radii.control, style: .continuous)
                        .stroke(
                            isActive && !isCut ? tokens.palette.accent.opacity(0.6) : tokens.palette.border,
                            lineWidth: isActive && !isCut ? 1.25 : 0.75
                        )
                )
                .opacity(isCut ? 0.6 : 1)
        } else {
            GroupBox { content.padding(8) }
                .opacity(isCut ? 0.65 : 1)
                .overlay(alignment: .leading) {
                    if isActive && !isCut {
                        Rectangle()
                            .fill(tokens.palette.accent)
                            .frame(width: 2)
                            .padding(.vertical, 4)
                    }
                }
        }
    }
}
